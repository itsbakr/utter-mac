import Foundation
import os
import UtterCore
import UtterUI

/// What a recording's pipeline tells the coordinator, in stream order.
enum MeetingPipelineUpdate: Sendable {
    /// Voice on a track, at most once a second per track, for the call detector and the silence stop.
    case voiced(Track, Date)
    /// The recorder's health changed (the call's audio, the mic, headphones).
    case health(MeetingCaptureHealth)
    /// Recorded time, pauses excluded, every 250 ms.
    case recordedMs(Int)
    /// The meeting's row is gone (deleted while it recorded).
    case gone
}

/// One recording's pipeline (SPEC 14.7, 14.9): drains the recorder's events in order, writes every mark before the
/// VAD batches that follow it, feeds each track's `MeetingChunker`, queues the chunks they close with the
/// transcriber, flushes both chunkers at a pause and once the recorder's events end, and saves the recorded time
/// every 10 s. A mark the store could not write holds the next chunks back until it is written, so a dictated span
/// is never sent; chunks the store refused are queued again with the next ones. An actor, so none of this runs on
/// the main thread.
actor MeetingPipeline {
    nonisolated let meetingID: MeetingID
    nonisolated let updates: AsyncStream<MeetingPipelineUpdate>
    private let continuation: AsyncStream<MeetingPipelineUpdate>.Continuation
    private let store: MeetingStore
    private let transcriber: MeetingTranscriber
    private var chunkers: [Track: MeetingChunker]
    private var throttle = MeetingAppVoiceThrottle()
    private var unwrittenMarks: [MeetingMark] = []
    private var unqueued: [ChunkJob] = []
    private var savedAt: Date?
    private var gone = false
    private let log = Logger(subsystem: AppIdentity.bundleID, category: "meeting.pipeline")

    init(meetingID: MeetingID, store: MeetingStore, transcriber: MeetingTranscriber, windowVisible: Bool) {
        self.meetingID = meetingID
        self.store = store
        self.transcriber = transcriber
        var chunkers: [Track: MeetingChunker] = [:]
        for track in Track.allCases {
            var chunker = MeetingChunker(meetingID: meetingID, track: track)
            chunker.windowVisible = windowVisible
            chunkers[track] = chunker
        }
        self.chunkers = chunkers
        (updates, continuation) = AsyncStream.makeStream(of: MeetingPipelineUpdate.self)
    }

    /// The 30 s chunk target while the meeting window shows (SPEC 14.9).
    func setWindowVisible(_ visible: Bool) {
        for track in Track.allCases { chunkers[track]?.windowVisible = visible }
    }

    /// Runs until the recorder's events end (after its stop), then flushes both tracks and queues the rest.
    func run(_ events: AsyncStream<MeetingRecorderEvent>) async {
        for await event in events {
            await handle(event)
        }
        await flush()
        continuation.finish()
    }

    private func handle(_ event: MeetingRecorderEvent) async {
        switch event {
        case .mark(let mark):
            await write(mark)
            // Every frame recorded before a pause has arrived by its mark.
            if mark.kind == .paused { await flush() }
        case .vad(let batch):
            let now = Date()
            if batch.frames.contains(where: \.voiced), throttle.admit(batch.track, at: now) {
                continuation.yield(.voiced(batch.track, now))
            }
            guard var chunker = chunkers[batch.track] else { return }
            let jobs = chunker.append(batch)
            chunkers[batch.track] = chunker
            if !jobs.isEmpty { await queue(jobs) }
        case .playbackBarrier(let endSample, let reply):
            reply.resume(returning: endSample)
        case .health(let health):
            continuation.yield(.health(health))
        case .recordedMs(let ms):
            continuation.yield(.recordedMs(ms))
            await saveRecordedMs(ms)
        }
    }

    /// Every mark in stream order, the open one included: the store keeps one row per span and closes it in place.
    private func write(_ mark: MeetingMark) async {
        guard !gone else { return }
        unwrittenMarks.append(mark)
        _ = await writeMarks()
    }

    /// True once every mark so far is stored.
    private func writeMarks() async -> Bool {
        while let mark = unwrittenMarks.first {
            do {
                try await store.addMark(mark)
                unwrittenMarks.removeFirst()
            } catch {
                if MeetingCoordinator.isGone(error) {
                    markGone()
                } else {
                    log.error("mark not saved: \(Self.code(error), privacy: .public)")
                }
                return false
            }
        }
        return true
    }

    private func queue(_ jobs: [ChunkJob]) async {
        guard !gone else { return }
        unqueued.append(contentsOf: jobs)
        guard await writeMarks(), !unqueued.isEmpty else { return }
        let batch = unqueued
        do {
            try await transcriber.enqueue(batch)
            unqueued.removeFirst(batch.count)
        } catch {
            if MeetingCoordinator.isGone(error) { return markGone() }
            log.error("chunks not queued: \(batch.count, privacy: .public), \(Self.code(error), privacy: .public)")
        }
    }

    /// Retains the final marks and chunks for a retry if SQLite was unavailable during the drain.
    func retryFinalWrites() async -> Bool {
        await queue([])
        return unwrittenMarks.isEmpty && unqueued.isEmpty
    }

    private func flush() async {
        var jobs: [ChunkJob] = []
        for track in Track.allCases {
            guard var chunker = chunkers[track] else { continue }
            if let job = chunker.flush() { jobs.append(job) }
            chunkers[track] = chunker
        }
        if !jobs.isEmpty || !unqueued.isEmpty || !unwrittenMarks.isEmpty { await queue(jobs) }
    }

    /// Includes marks SQLite has refused so playback still silences those dictated spans.
    func playbackMarks() async throws -> [MeetingMark] {
        // A later event can successfully retry these while the database read is suspended.
        let pending = unwrittenMarks
        let saved = try await store.marks(meetingID: meetingID)
        return saved + pending
    }

    private func saveRecordedMs(_ ms: Int) async {
        let now = Date()
        guard !gone, savedAt.map({ now.timeIntervalSince($0) >= MeetingAppTiming.recordedMsSave }) ?? true else { return }
        savedAt = now
        do {
            _ = try await store.modifyMeeting(meetingID) { $0.recordedMs = max($0.recordedMs, ms) }
        } catch {
            if MeetingCoordinator.isGone(error) { markGone() }
        }
    }

    private func markGone() {
        guard !gone else { return }
        gone = true
        unqueued.removeAll()
        unwrittenMarks.removeAll()
        continuation.yield(.gone)
    }

    /// The SQLite or `MeetingStoreError` code, never a message.
    static func code(_ error: Error) -> String {
        switch error {
        case MeetingStoreError.open(let code), MeetingStoreError.sqlite(let code): "sqlite \(code)"
        case MeetingStoreError.notFound: "not found"
        default: String(describing: type(of: error))
        }
    }
}

// MARK: - Transcript events, summaries and archives

/// The transcript's events fanned out (SPEC 14.9, 14.11, 14.12): new lines move the summary's part maps (coalesced
/// over 5 s) and My thoughts' enhancement, a stopped meeting finishes once its transcript catches up, and its audio
/// is archived afterwards. Events of meetings that no longer exist are ignored.
extension MeetingCoordinator {
    func playbackSnapshot(_ id: MeetingID) async throws -> (marks: [MeetingMark], endSample: Int?) {
        guard let store else { throw MeetingStoreError.notFound }
        if let recording = live, recording.id == id {
            let endSample = await recording.recorder.playbackSampleLimit()
            if recording.stopping { await recording.drain?.value }
            let marks = try await recording.pipeline.playbackMarks()
            return (marks, endSample)
        }
        return (try await store.marks(meetingID: id), nil)
    }

    func transcriptEvent(_ event: MeetingTranscriptEvent) {
        switch event {
        case .saved(let id, _):
            model.touch(id)
            advanceSummary(id)
            notesUpdated(id)
            refreshBacklogs()
        case .hidden(let id, _, _):
            model.touch(id)
        case .gap(let id, _):
            model.touch(id)
            refreshBacklogs()
        case .waiting(let reason, let until):
            model.transcriptWait = MeetingModel.TranscriptWait(reason: reason, until: until)
            log.info("transcript waits: \(String(describing: reason), privacy: .public)")
            model.touchList()
            updateChunkTargets()
        case .resumed:
            model.transcriptWait = nil
            model.touchList()
            updateChunkTargets()
        case .caughtUp(let id):
            caughtUp(id)
        }
    }

    /// `transcriptAdvanced` at most once every 5 s per meeting; it maps parts that became final, quietly.
    private func advanceSummary(_ id: MeetingID) {
        guard let services else { return }
        var debounce = advances[id] ?? MeetingAppDebounce(delay: MeetingAppTiming.summaryCoalesce, mode: .coalesce)
        let wake = debounce.touch(at: Date())
        advances[id] = debounce
        guard let wake else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, wake.at.timeIntervalSinceNow)))
            guard let self, var debounce = self.advances[id], debounce.fire(wake.token) else { return }
            self.advances[id] = debounce
            await services.summary.transcriptAdvanced(id)
            self.scheduleEngineWake(id)
        }
    }

    func notesUpdated(_ id: MeetingID) {
        guard let services, live?.id == id, live?.stopping == false else { return }
        Task {
            await services.enhancer.enhanceReady(id)
            scheduleEngineWake(id)
        }
    }

    /// One timer covers both engines. Transcript events and note saves also prompt their next pass.
    func scheduleEngineWake(_ id: MeetingID) {
        guard let services, let live, live.id == id, !live.stopping else { return }
        engineWake?.cancel()
        engineWake = nil
        guard !live.paused else { return }
        engineWake = Task { [weak self] in
            async let summary = services.summary.nextWake(id)
            async let notes = services.enhancer.nextWake(id)
            let deadline = await [summary, notes].compactMap { $0 }.min()
            guard let deadline else { return }
            try? await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
            guard let self, !Task.isCancelled else { return }
            self.engineWake = nil
            self.advanceSummary(id)
            self.notesUpdated(id)
        }
    }

    func refreshBacklogs() {
        guard let store else { return }
        Task {
            guard let backlogs = try? await store.backlogs(), backlogs != model.backlogs else { return }
            let previous = model.backlogs
            model.backlogs = backlogs
            for id in Set(previous.keys).union(backlogs.keys) where previous[id] != backlogs[id] {
                model.touch(id)
            }
        }
    }

    /// A meeting's queue emptied. Only a stopped meeting that still waits for its summary finishes; the audio of a
    /// settled meeting is archived either way.
    private func caughtUp(_ id: MeetingID) {
        guard let store, live?.id != id else { return }
        refreshBacklogs()
        Task {
            let meeting: MeetingRecord
            do {
                guard let saved = try await store.meeting(id) else { return meetingGone(id) }
                meeting = saved
            } catch {
                log.error("caught-up meeting not read: \(MeetingPipeline.code(error), privacy: .public)")
                return
            }
            model.touch(id)
            // A slept meeting waits for its card: Resume keeps recording into the same files.
            guard slept?.id != id, resumingID != id, live?.id != id, stoppedWrites[id] == nil else { return }
            if MeetingAppFinish.finishesOnCaughtUp(state: meeting.state, finishing: finishing.contains(id)) {
                finish(id)
            } else {
                archiveIfSettled(id)
            }
            if stoppedRecently[id] != nil {
                guard let backlog = try? await store.backlogs() else { return }
                let pending = backlog[id] ?? 0
                // Read again after the wait: another caughtUp may have taken the stop meanwhile.
                guard let stop = stoppedRecently[id] else { return }
                switch MeetingAppFinish.wordsCheck(stoppedAt: stop.at, now: Date(), pendingChunks: pending) {
                case .now:
                    stoppedRecently[id] = nil
                    checkWords(id, voicedMs: stop.voicedMs)
                case .later:
                    break
                case .never:
                    stoppedRecently[id] = nil
                }
            }
        }
    }

    /// The summary, then My thoughts' enhancement once the summary is queued, then the archive (SPEC 14.11, 14.12).
    /// Idempotent per meeting. A failure keeps the meeting summarizing; the network coming back, a saved key, the
    /// hourly pass and the next launch try again.
    func finish(_ id: MeetingID, force: Bool = false) {
        guard let services, resumingID != id, slept?.id != id, stoppedWrites[id] == nil,
              force || (live?.id != id && !finishing.contains(id)) else { return }
        if !force { finishing.insert(id) }
        model.summaryFailures[id] = nil
        model.touch(id)
        Task {
            do {
                _ = try await services.summary.finish(id, force: force)
                model.summaryFailures[id] = nil
            } catch {
                await summaryFailed(id, error)
            }
            if !force { finishing.remove(id) }
            model.stages[id] = nil
            model.touch(id)
            archiveIfSettled(id)
            if !force { try? await services.enhancer.finish(id) }
            model.touch(id)
        }
    }

    /// Update summary or Regenerate (SPEC 14.12).
    func regenerate(_ id: MeetingID) {
        guard let services, resumingID != id, slept?.id != id, stoppedWrites[id] == nil else { return }
        model.summaryFailures[id] = nil
        model.touch(id)
        Task {
            do {
                _ = try await services.summary.regenerate(id)
            } catch {
                await summaryFailed(id, error)
            }
            model.stages[id] = nil
            model.touch(id)
        }
    }

    private func summaryFailed(_ id: MeetingID, _ error: Error) async {
        guard let store else { return }
        do {
            guard try await store.meeting(id) != nil else { return meetingGone(id) }
        } catch {
            log.error("summary meeting not read: \(MeetingPipeline.code(error), privacy: .public)")
        }
        guard let sentence = MeetingAppFailure.summary(error) else { return }
        model.summaryFailures[id] = sentence
        log.error("summary not written: \(MeetingAppFailure.code(error), privacy: .public)")
    }

    func summaryStage(_ id: MeetingID, _ stage: SummaryStage) {
        model.stages[id] = stage
        if case .readingParts(_, let total) = stage { model.partsTotal[id] = total }
        model.touch(id)
    }

    /// Meetings left summarizing after a failed call, and stopped ones whose transcript completed without a
    /// `caughtUp`, tried again (network back, key saved, every hour).
    func resumeSummaries() {
        guard let services else { return }
        let store = services.store
        Task {
            let meetings = (try? await store.meetings(limit: 500)) ?? []
            let backlogs = (try? await store.backlogs()) ?? [:]
            let skip = finishing.union([live?.id, slept?.id, resumingID].compactMap { $0 }).union(stoppedWrites.keys)
            for id in MeetingAppFinish.meetingsToResume(meetings: meetings, backlogs: backlogs, excluding: skip) {
                finish(id)
            }
            let statuses = (try? await store.enhanceStatuses()) ?? []
            for id in MeetingAppFinish.meetingsToEnhance(statuses, excluding: skip.union(finishing)) {
                try? await services.enhancer.finish(id)
                model.touch(id)
            }
        }
    }

    /// AAC once the transcript is complete, unless the audio goes right away or a gap still needs the PCM.
    func archiveIfSettled(_ id: MeetingID) {
        guard let store else { return }
        let retention = notetaker.audioRetention
        Task {
            guard let meeting = try? await store.meeting(id) else { return }
            guard let backlogs = try? await store.backlogs(),
                  let chunks = try? await store.chunks(meetingID: id) else { return }
            let gaps = chunks.filter { $0.status == .failed }.count
            guard live?.id != id, slept?.id != id, resumingID != id, stoppedWrites[id] == nil,
                  MeetingAppFinish.shouldArchive(meeting, pendingChunks: backlogs[id], gaps: gaps,
                                                 retention: retention) else { return }
            do {
                let state = try await store.archiveAudio(id)
                if state != meeting.audioState { model.touch(id) }
            } catch {
                if Self.isGone(error) { return }
                log.error("audio not archived: \(MeetingPipeline.code(error), privacy: .public)")
            }
        }
    }

    /// Started by mistake? with the words, once the transcript completed within 2 minutes of Stop.
    func checkWords(_ id: MeetingID, voicedMs: Int) {
        guard let store else { return }
        Task {
            guard let chunks = try? await store.chunks(meetingID: id),
                  chunks.allSatisfy({ $0.status.isSettled && $0.status != .failed }),
                  let meeting = try? await store.meeting(id), !meeting.state.isLive,
                  let segments = try? await store.segments(meetingID: id, includeHidden: false) else { return }
            let words = TranscriptAssembler.words(segments)
            if MeetingSafety.isMistakenStart(voicedMs: voicedMs, words: words) { showMistakenStart(id) }
        }
    }

    /// Keeps the chunkers' 30 s target only while the window shows and Groq's budget is not holding the transcript.
    func updateChunkTargets() {
        guard let live else { return }
        let visible = windows[live.id]?.isVisible == true && model.transcriptWait == nil
        let pipeline = live.pipeline
        Task { await pipeline.setWindowVisible(visible) }
    }
}
