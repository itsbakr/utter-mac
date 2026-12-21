import Foundation
import Testing
@testable import UtterCore

/// Meeting retention (`MeetingRetention.plan`, `MeetingStore.purge`, NOTETAKER.md 5.4): audio by its setting,
/// never while chunks are pending or the meeting is live, notes kept by default, whole meetings by the notes
/// setting, and what a purge does to the folder.
@Suite struct MeetingRetentionTests {
    private static let now = MeetingSamples.start

    // MARK: Plan

    @Test func defaultsDeleteAudioAfterSevenDaysAndKeepTheNotes() {
        let six = meeting("Design sync", endedDaysAgo: 6)
        let eight = meeting("Pricing review", endedDaysAgo: 8)
        let year = meeting("Hiring sync", endedDaysAgo: 400)
        let plan = MeetingRetention.plan(meetings: [six, eight, year], backlogs: [:], settings: NotetakerSettings(), now: Self.now)
        #expect(plan == MeetingRetention.Result(audioDeleted: [year.id, eight.id]))
    }

    @Test func audioWithPendingChunksIsKept() {
        let eight = meeting("Pricing review", endedDaysAgo: 8)
        let forty = meeting("Hiring sync", endedDaysAgo: 40)
        var settings = NotetakerSettings()
        settings.notesRetention = .days30
        let plan = MeetingRetention.plan(meetings: [eight, forty], backlogs: [eight.id: 2, forty.id: 1], settings: settings,
                                         now: Self.now)
        #expect(plan == MeetingRetention.Result(keptPending: [forty.id, eight.id]))
        // A meeting with no unfinished chunks left goes as usual.
        let done = MeetingRetention.plan(meetings: [eight, forty], backlogs: [eight.id: 0], settings: settings, now: Self.now)
        #expect(done == MeetingRetention.Result(audioDeleted: [eight.id], meetingsDeleted: [forty.id]))
    }

    @Test func liveMeetingsAreNeverTouched() {
        var settings = NotetakerSettings()
        settings.audioRetention = .afterTranscript
        settings.notesRetention = .days30
        let recording = meeting("Standup", endedDaysAgo: 40, state: .recording)
        let paused = meeting("Standup", endedDaysAgo: 40, state: .paused)
        #expect(MeetingRetention.plan(meetings: [recording, paused], backlogs: [recording.id: 3], settings: settings,
                                      now: Self.now) == MeetingRetention.Result())
    }

    @Test func onceTranscribedWaitsForTheMeetingToSettle() {
        var settings = NotetakerSettings()
        settings.audioRetention = .afterTranscript
        let minute = 1.0 / 1_440
        let justEnded = meeting("Just ended", endedDaysAgo: 5 * minute)
        let settled = meeting("Settled", endedDaysAgo: 20 * minute)
        let touched = meeting("Touched", endedDaysAgo: 20 * minute, updatedMinutesAgo: 3)
        let transcribing = meeting("Transcribing", endedDaysAgo: 20 * minute, state: .transcribing)
        let pending = meeting("Pending", endedDaysAgo: 20 * minute)
        let plan = MeetingRetention.plan(meetings: [justEnded, settled, touched, transcribing, pending],
                                         backlogs: [pending.id: 1], settings: settings, now: Self.now)
        #expect(plan.audioDeleted == [settled.id])
        #expect(Set(plan.keptPending) == [transcribing.id, pending.id])
        #expect(plan.meetingsDeleted.isEmpty)
    }

    @Test func daysCountFromTheEndAndKeepKeeps() {
        var settings = NotetakerSettings()
        settings.audioRetention = .days30
        let twentyNine = meeting("Design sync", endedDaysAgo: 29.9)
        let thirty = meeting("Pricing review", endedDaysAgo: 30)
        #expect(MeetingRetention.plan(meetings: [twentyNine, thirty], backlogs: [:], settings: settings, now: Self.now)
            == MeetingRetention.Result(audioDeleted: [thirty.id]))
        settings.audioRetention = .keep
        let decade = meeting("Old call", endedDaysAgo: 3_650)
        #expect(MeetingRetention.plan(meetings: [decade], backlogs: [:], settings: settings, now: Self.now)
            == MeetingRetention.Result())

        // A meeting cut short counts from its start plus the recorded time.
        settings.audioRetention = .days7
        var short = meeting("Cut short", endedDaysAgo: 7)
        short.endedAt = nil
        short.startedAt = Self.now.addingTimeInterval(-7 * 86_400 - 600)
        short.recordedMs = 1_200_000
        #expect(MeetingRetention.endDate(short) == Self.now.addingTimeInterval(-7 * 86_400 + 600))
        #expect(MeetingRetention.plan(meetings: [short], backlogs: [:], settings: settings, now: Self.now).audioDeleted.isEmpty)
        short.recordedMs = 300_000
        #expect(MeetingRetention.plan(meetings: [short], backlogs: [:], settings: settings, now: Self.now).audioDeleted == [short.id])
    }

    @Test func notesRetentionDeletesWholeMeetings() {
        var settings = NotetakerSettings()
        settings.notesRetention = .days90
        let recent = meeting("Design sync", endedDaysAgo: 89)
        let old = meeting("Pricing review", endedDaysAgo: 91)
        let gone = meeting("Hiring sync", endedDaysAgo: 120, audio: .deleted)
        let plan = MeetingRetention.plan(meetings: [recent, old, gone], backlogs: [:], settings: settings, now: Self.now)
        #expect(plan == MeetingRetention.Result(audioDeleted: [recent.id], meetingsDeleted: [gone.id, old.id]))
        settings.notesRetention = .year1
        #expect(MeetingRetention.plan(meetings: [old], backlogs: [:], settings: settings, now: Self.now).meetingsDeleted.isEmpty)
    }

    @Test func audioAlreadyGoneIsNotListedAgain() {
        let deleted = meeting("Design sync", endedDaysAgo: 8, audio: .deleted)
        let m4a = meeting("Pricing review", endedDaysAgo: 8, audio: .m4a)
        #expect(MeetingRetention.plan(meetings: [deleted, m4a], backlogs: [:], settings: NotetakerSettings(), now: Self.now)
            == MeetingRetention.Result(audioDeleted: [m4a.id]))
    }

    @Test func gapsKeepThePCMTheirRetryNeedsForThirtyDays() {
        var settings = NotetakerSettings()
        settings.audioRetention = .afterTranscript
        let minute = 1.0 / 1_440
        let archived = meeting("Hiring sync", endedDaysAgo: 40 * minute, audio: .m4a)
        let clean = meeting("Design sync", endedDaysAgo: 30 * minute)
        let gapped = meeting("Pricing review", endedDaysAgo: 20 * minute)
        let gaps = [gapped.id: 2, archived.id: 1]
        // Delete once transcribed: a gap is not transcribed yet, so its audio stays and is listed as kept.
        #expect(MeetingRetention.plan(meetings: [gapped, clean, archived], backlogs: [:], gaps: gaps, settings: settings,
                                      now: Self.now)
            == MeetingRetention.Result(audioDeleted: [archived.id, clean.id], keptPending: [gapped.id]))
        // Until 30 days after the meeting, then it goes with its gaps.
        let late = meeting("Pricing review", endedDaysAgo: 29.9)
        let month = meeting("Budget review", endedDaysAgo: 30)
        #expect(MeetingRetention.plan(meetings: [late, month], backlogs: [:], gaps: [late.id: 1, month.id: 1],
                                      settings: settings, now: Self.now)
            == MeetingRetention.Result(audioDeleted: [month.id], keptPending: [late.id]))

        // 7 days: the same 30 days for a meeting with gaps; 30 days and Keep are unchanged.
        settings.audioRetention = .days7
        let week = meeting("Pricing review", endedDaysAgo: 8)
        let plain = meeting("Design sync", endedDaysAgo: 8)
        let old = meeting("Budget review", endedDaysAgo: 31)
        #expect(MeetingRetention.plan(meetings: [week, plain, old], backlogs: [:], gaps: [week.id: 1, old.id: 3],
                                      settings: settings, now: Self.now)
            == MeetingRetention.Result(audioDeleted: [old.id, plain.id], keptPending: [week.id]))
        settings.audioRetention = .days30
        #expect(MeetingRetention.plan(meetings: [month], backlogs: [:], gaps: [month.id: 1], settings: settings,
                                      now: Self.now) == MeetingRetention.Result(audioDeleted: [month.id]))
        settings.audioRetention = .keep
        #expect(MeetingRetention.plan(meetings: [old], backlogs: [:], gaps: [old.id: 1], settings: settings, now: Self.now)
            == MeetingRetention.Result())

        // Gaps never hold back a meeting the notes setting deletes whole.
        settings.notesRetention = .days30
        #expect(MeetingRetention.plan(meetings: [old], backlogs: [:], gaps: [old.id: 1], settings: settings, now: Self.now)
            == MeetingRetention.Result(meetingsDeleted: [old.id]))
    }

    @Test func theFooterKnowsWhenGapAudioGoes() {
        var settings = NotetakerSettings()
        settings.audioRetention = .afterTranscript
        let gapped = meeting("Pricing review", endedDaysAgo: 2)
        let deadline = MeetingRetention.endDate(gapped).addingTimeInterval(30 * 86_400)
        #expect(MeetingRetention.gapAudioDeadline(gapped, gaps: 2, settings: settings) == deadline)
        settings.audioRetention = .days7
        #expect(MeetingRetention.gapAudioDeadline(gapped, gaps: 1, settings: settings) == deadline)
        #expect(MeetingRetention.gapAudioDeadline(gapped, gaps: 0, settings: settings) == nil)
        #expect(MeetingRetention.gapAudioDeadline(meeting("Hiring sync", endedDaysAgo: 2, audio: .m4a), gaps: 1,
                                                  settings: settings) == nil)
        for kept in [MeetingAudioRetention.days30, .keep] {
            settings.audioRetention = kept
            #expect(MeetingRetention.gapAudioDeadline(gapped, gaps: 1, settings: settings) == nil, "\(kept)")
        }
    }

    // MARK: Purge

    @Test func purgeKeepsAGapsPCMUntilItIsTranscribedOrItsAudioIsDeleted() async throws {
        let files = MeetingSamples.temporaryFiles()
        defer { try? FileManager.default.removeItem(at: files.base) }
        let store = try MeetingStore(files: files, clock: ManualMeetingClock(start: Self.now))
        var settings = NotetakerSettings()
        settings.audioRetention = .afterTranscript
        let retried = meeting("Pricing review", endedDaysAgo: 1)
        let dismissed = meeting("Hiring sync", endedDaysAgo: 1)
        var failed: [MeetingID: ChunkJob] = [:]
        for item in [retried, dismissed] {
            try await store.insertMeeting(item)
            try files.ensureFolder(item.id)
            try Data([1, 2, 3, 4]).write(to: files.pcm(item.id, .them))
            let chunk = ChunkJob(meetingID: item.id, track: .them, startSample: 0, endSample: 160_000,
                                 trimMap: .whole(start: 0, count: 160_000), voicedMs: 8_000, status: .failed,
                                 failure: "timeout")
            try await store.insertChunk(chunk)
            failed[item.id] = chunk
        }
        #expect(try await store.gaps() == [retried.id: 1, dismissed.id: 1])

        // Within the hour of "Delete once transcribed", Retry still has its audio.
        let byID = [retried.id, dismissed.id].sorted { $0.uuidString < $1.uuidString }
        #expect(try await store.purge(settings: settings, now: Self.now) == MeetingRetention.Result(keptPending: byID))
        for item in [retried, dismissed] {
            #expect(FileManager.default.fileExists(atPath: files.pcm(item.id, .them).path))
            #expect(try await store.meeting(item.id)?.audioState == .pcm)
        }

        // Its retry comes back transcribed: the next purge deletes the audio.
        var done = try #require(failed[retried.id])
        done.status = .done
        done.failure = nil
        _ = try await store.completeChunk(done, segments: [])
        // Delete audio lets the other one go at once; its gap line stays without Retry.
        #expect(try await store.deleteAudio(dismissed.id) == .deleted)
        #expect(!FileManager.default.fileExists(atPath: files.pcm(dismissed.id, .them).path))
        #expect(try await store.gaps() == [dismissed.id: 1])
        #expect(try await store.purge(settings: settings, now: Self.now) == MeetingRetention.Result(audioDeleted: [retried.id]))
        #expect(!FileManager.default.fileExists(atPath: files.pcm(retried.id, .them).path))
        #expect(try await store.meeting(retried.id)?.audioState == .deleted)
    }

    @Test func deleteAudioWaitsForALiveOrPendingMeeting() async throws {
        let files = MeetingSamples.temporaryFiles()
        defer { try? FileManager.default.removeItem(at: files.base) }
        let store = try MeetingStore(files: files, clock: ManualMeetingClock(start: Self.now))
        let live = meeting("Standup", endedDaysAgo: 0, state: .recording)
        let pending = meeting("Pricing review", endedDaysAgo: 1)
        for item in [live, pending] {
            try await store.insertMeeting(item)
            try files.ensureFolder(item.id)
            try Data([1, 2]).write(to: files.pcm(item.id, .me))
        }
        try await store.insertChunk(ChunkJob(meetingID: pending.id, track: .me, startSample: 0, endSample: 160_000,
                                             trimMap: .whole(start: 0, count: 160_000), voicedMs: 8_000))
        #expect(try await store.deleteAudio(live.id) == .pcm)
        #expect(try await store.deleteAudio(pending.id) == .pcm)
        for item in [live, pending] { #expect(FileManager.default.fileExists(atPath: files.pcm(item.id, .me).path)) }
        await #expect(throws: MeetingStoreError.notFound) { try await store.deleteAudio(MeetingID()) }
    }

    @Test func purgeDeletesAudioFilesButKeepsTheMeetingAndPendingAudio() async throws {
        let files = MeetingSamples.temporaryFiles()
        defer { try? FileManager.default.removeItem(at: files.base) }
        let store = try MeetingStore(files: files, clock: ManualMeetingClock(start: Self.now))
        let old = meeting("Pricing review", endedDaysAgo: 8)
        let pending = meeting("Hiring sync", endedDaysAgo: 9)
        let fresh = meeting("Design sync", endedDaysAgo: 1)
        for item in [old, pending, fresh] {
            try await store.insertMeeting(item)
            for url in [files.pcm(item.id, .me), files.m4a(item.id, .them), files.diagnostics(item.id)] {
                try files.ensureFolder(item.id)
                try Data([1, 2, 3, 4]).write(to: url)
            }
        }
        try await store.insertChunk(ChunkJob(meetingID: pending.id, track: .them, startSample: 0, endSample: 160_000,
                                             trimMap: .whole(start: 0, count: 160_000), voicedMs: 8_000))

        let result = try await store.purge(settings: NotetakerSettings(), now: Self.now)
        #expect(result == MeetingRetention.Result(audioDeleted: [old.id], keptPending: [pending.id]))
        let fm = FileManager.default
        #expect(!fm.fileExists(atPath: files.pcm(old.id, .me).path) && !fm.fileExists(atPath: files.m4a(old.id, .them).path))
        #expect(fm.fileExists(atPath: files.diagnostics(old.id).path))
        #expect(try await store.meeting(old.id)?.audioState == .deleted)
        for item in [pending, fresh] {
            #expect(fm.fileExists(atPath: files.pcm(item.id, .me).path) && fm.fileExists(atPath: files.m4a(item.id, .them).path))
            #expect(try await store.meeting(item.id)?.audioState == .pcm)
        }
        // Nothing more to do the second time.
        #expect(try await store.purge(settings: NotetakerSettings(), now: Self.now)
            == MeetingRetention.Result(keptPending: [pending.id]))
    }

    @Test func purgeDeletesExpiredMeetingsWholeAndStrayWorkKeys() async throws {
        let files = MeetingSamples.temporaryFiles()
        defer { try? FileManager.default.removeItem(at: files.base) }
        let store = try MeetingStore(files: files, clock: ManualMeetingClock(start: Self.now))
        let expired = meeting("Pricing review", endedDaysAgo: 40)
        let kept = meeting("Design sync", endedDaysAgo: 10)
        for item in [expired, kept] {
            try await store.insertMeeting(item)
            try await store.saveNotes(MeetingNotes(meetingID: item.id, body: "- annual plan first", lineStamps: [],
                                                   updatedAt: item.startedAt))
            try files.ensureFolder(item.id)
            try files.createProtectedFile(files.diagnostics(item.id))
        }
        let orphan = LLMJobRecord(key: "gone/summary", meetingID: MeetingID(), kind: "summary", priority: .finalSummary,
                                  model: "openai/gpt-oss-120b", createdAt: Self.now)
        let cross = LLMJobRecord(key: "cross/ask", meetingID: nil, kind: "ask", priority: .foreground,
                                 model: "openai/gpt-oss-120b", createdAt: Self.now)
        try await store.saveJob(orphan)
        try await store.saveJob(cross)

        var settings = NotetakerSettings()
        settings.notesRetention = .days30
        settings.audioRetention = .keep
        let result = try await store.purge(settings: settings, now: Self.now)
        #expect(result == MeetingRetention.Result(meetingsDeleted: [expired.id]))
        #expect(try await store.meeting(expired.id) == nil)
        #expect(try await store.meetingCount() == 1)
        #expect(!FileManager.default.fileExists(atPath: files.folder(expired.id).path))
        #expect(FileManager.default.fileExists(atPath: files.folder(kept.id).path))
        #expect(try await store.search("annual").map(\.meetingID) == [kept.id])
        #expect(try await store.job(key: orphan.key) == nil)
        #expect(try await store.job(key: cross.key) == cross)

        // With the default settings nothing of the kept meeting goes but its audio.
        #expect(try await store.purge(settings: NotetakerSettings(), now: Self.now)
            == MeetingRetention.Result(audioDeleted: [kept.id]))
        #expect(try await store.notes(meetingID: kept.id) != nil)
    }

    // MARK: Fixture

    private func meeting(_ title: String, endedDaysAgo days: Double, state: MeetingState = .ready,
                         audio: MeetingAudioState = .pcm, updatedMinutesAgo: Double? = nil) -> MeetingRecord {
        let ended = Self.now.addingTimeInterval(-days * 86_400)
        let started = ended.addingTimeInterval(-1_800)
        return MeetingRecord(title: title, startedAt: started, endedAt: ended, recordedMs: 1_800_000, state: state,
                             source: .menu, audioState: audio, createdAt: started,
                             updatedAt: updatedMinutesAgo.map { Self.now.addingTimeInterval(-$0 * 60) } ?? ended)
    }
}
