import Foundation
import UtterCore
import UtterUI

/// Crash recovery, the retention purge and the hourly pass (SPEC 14.7, 14.15). Recovery runs once at launch, before
/// any new meeting can start: for each meeting left recording or paused it closes the marks a crash left open at
/// the end of their track, plans each track from the end of its last stored chunk, queues those chunks, marks the
/// meeting cut short, and only then purges, so recovered backlogs keep their audio. Unfinished summaries follow.
extension MeetingCoordinator {
    func recoverAtLaunch(_ cutShort: [MeetingRecord]) async {
        guard let services else { return }
        let store = services.store
        let pending = (try? await store.backlogs()) ?? [:]
        let meetings = (try? await store.meetings(limit: 500)) ?? []
        let cutShortIDs = Set(cutShort.map(\.id))
        for meeting in meetings where pending[meeting.id] != nil || cutShortIDs.contains(meeting.id) {
            try? await seedContext(meeting, store: store)
        }
        await services.transcriber.update(options: transcriberOptions())
        for meeting in cutShort { await recover(meeting, services: services) }
        if !cutShort.isEmpty { log.notice("meetings recovered: \(cutShort.count, privacy: .public)") }
        await purge()
        // A crash right after the last chunk leaves its pending time behind; no caughtUp comes for it.
        let recoveredMeetings = (try? await store.meetings(limit: 500)) ?? []
        for meeting in recoveredMeetings
        where (meeting.state == .transcribing || meeting.state == .interrupted) && meeting.pendingSeconds > 0 {
            let pending = (try? await services.transcriber.backlog(meetingID: meeting.id))?.chunks ?? 0
            if pending == 0 { try? await store.setPendingSeconds(0, meetingID: meeting.id) }
        }
        let jobKeys = ((try? await store.pendingJobs()) ?? []).map(\.key)
        for id in MeetingAppFinish.meetingsToFinish(meetings: recoveredMeetings, jobKeys: jobKeys) { finish(id) }
        resumeSummaries()
        archivePass(recoveredMeetings)
        refreshBacklogs()
        model.touchList()
    }

    /// One meeting cut short: marks closed, both tracks planned and queued, then `interrupted`.
    private func recover(_ meeting: MeetingRecord, services: MeetingServices) async {
        let id = meeting.id
        let store = services.store
        let reader = services.reader
        do {
            let marks = try await store.marks(meetingID: id)
            let chunks = try await store.chunks(meetingID: id)
            let counts = await Task.detached(priority: .utility) {
                Dictionary(uniqueKeysWithValues: Track.allCases.map { ($0, reader.sampleCount(id, $0)) })
            }.value
            let plan = MeetingAppRecovery.plan(marks: marks, chunks: chunks, sampleCounts: counts)
            for mark in plan.closedMarks { try await store.addMark(mark) }
            let tracks = plan.tracks
            let jobs = try await Task.detached(priority: .utility) {
                try tracks.flatMap { track in
                    try MeetingChunker.plan(meetingID: id, track: track.track, reader: reader,
                                            fromSample: track.fromSample, silenced: track.silenced)
                }
            }.value
            if !jobs.isEmpty { try await services.transcriber.enqueue(jobs) }
            _ = try await store.modifyMeeting(id) { record in
                record.state = .interrupted
                record.recordedMs = max(record.recordedMs, plan.recordedMs)
                if record.endedAt == nil {
                    record.endedAt = record.startedAt.addingTimeInterval(Double(record.recordedMs) / 1_000)
                }
            }
            model.recovered.insert(id)
            log.info("meeting recovered: \(plan.closedMarks.count, privacy: .public) marks closed, \(jobs.count, privacy: .public) chunks queued")
        } catch {
            if Self.isGone(error) { return }
            // The meeting stays live in the store and is tried again at the next launch.
            log.error("meeting not recovered: \(MeetingPipeline.code(error), privacy: .public)")
        }
    }

    /// The retention purge (SPEC 14.15): at launch after recovery, hourly and when a retention setting changes.
    func purge() async {
        guard let store else { return }
        do {
            let result = try await store.purge(settings: notetaker, now: Date())
            for id in result.meetingsDeleted { meetingGone(id) }
            if !result.audioDeleted.isEmpty || !result.meetingsDeleted.isEmpty {
                log.info("""
                    meeting purge: audio of \(result.audioDeleted.count, privacy: .public), \
                    \(result.meetingsDeleted.count, privacy: .public) meetings
                    """)
                model.touchList()
                for id in result.audioDeleted { model.touch(id) }
            }
            warnAboutPendingAudio(result.keptPending)
        } catch {
            log.error("meeting purge failed: \(MeetingPipeline.code(error), privacy: .public)")
        }
    }

    /// Audio kept past its time because its transcript never finished, after 30 days: said once per launch.
    private func warnAboutPendingAudio(_ kept: [MeetingID]) {
        guard !pendingAudioWarned, !kept.isEmpty, let store else { return }
        Task {
            var count = 0
            for id in kept {
                guard let meeting = try? await store.meeting(id),
                      let chunks = try? await store.chunks(meetingID: id) else { continue }
                let gaps = chunks.filter { $0.status == .failed }.count
                if MeetingAppRetention.warnsPending(meeting, gaps: gaps, now: Date()) { count += 1 }
            }
            guard count > 0, !pendingAudioWarned else { return }
            pendingAudioWarned = true
            let meetings = count == 1 ? "1 meeting" : "\(count.formatted()) meetings"
            show(MeetingPillNotice(symbol: "waveform.badge.exclamationmark", tone: .warn,
                                   message: "Audio of \(meetings) is kept for unfinished transcripts or retries",
                                   problem: true, action: .openNotes, duration: 8))
            log.notice("meeting audio kept for pending transcripts: \(count, privacy: .public)")
        }
    }

    /// Every hour: the purge, summaries left after a failed call, and audio not archived yet.
    func hourly() async {
        await purge()
        resumeSummaries()
        guard let store else { return }
        archivePass((try? await store.meetings(limit: 500)) ?? [])
    }

    /// Meetings settled on PCM get their AAC archive (an archive that failed is tried again here).
    private func archivePass(_ meetings: [MeetingRecord]) {
        for meeting in meetings where meeting.audioState == .pcm && !meeting.state.isLive
            && meeting.state != .transcribing && live?.id != meeting.id && slept?.id != meeting.id
            && !finishing.contains(meeting.id) {
            archiveIfSettled(meeting.id)
        }
    }
}
