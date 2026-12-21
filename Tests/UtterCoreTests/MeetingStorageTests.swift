import Foundation
import Testing
@testable import UtterCore

/// Free space and lost audio while a meeting records (SPEC 14.7): the start check, the recording's storage problem
/// (low space, failing writes, removed files) and the `not_saved` marks.
@Suite struct MeetingStorageTests {
    static let meeting = MeetingID(uuidString: "00000000-0000-0000-0000-0000000000B2")!
    static let second: UInt64 = 1_000_000_000

    // MARK: Rules

    @Test func bothTracksTakeThreePointEightFourMegabytesAMinute() {
        #expect(MeetingStorage.bytesPerMinute == 3_840_000)
        // 30 minutes of recording is less than the 500 MB floor, so the floor decides.
        #expect(MeetingStorage.warnBelowBytes == 500_000_000)
        #expect(MeetingStorage.minutes(3_840_000 * 25 + 1) == 25 && MeetingStorage.minutes(-5) == 0)
    }

    @Test func aMeetingDoesNotStartUnderOneGigabyte() {
        #expect(MeetingStorage.startCheck(availableBytes: 999_999_999) == .full)
        #expect(MeetingStorage.startCheck(availableBytes: 0) == .full)
        // Unknown never stops a start.
        #expect(MeetingStorage.startCheck(availableBytes: nil) == .ok)
    }

    @Test func aStartWarnsWhenTheMeetingMayNotFitAboveTheWarningLine() {
        // 1 GB: 500 MB above the line, 130 minutes.
        #expect(MeetingStorage.startCheck(availableBytes: 1_000_000_000) == .low(minutesLeft: 130))
        #expect(MeetingStorage.startCheck(availableBytes: 1_000_000_000, wantMinutes: 120) == .ok)
        #expect(MeetingStorage.startCheck(availableBytes: 1_400_000_000) == .low(minutesLeft: 234))
        #expect(MeetingStorage.startCheck(availableBytes: 1_500_000_000) == .ok)
    }

    // MARK: The watch

    @Test func lowSpaceWarnsUnderTheLineAndClearsOnlyWellAboveIt() {
        var watch = MeetingStorageWatch()
        watch.observe(availableBytes: 600_000_000)
        #expect(watch.problem == nil)
        watch.observe(availableBytes: 499_000_000)
        #expect(watch.problem == .low(minutesLeft: 129))
        // Just above the line: still low, so a disk at the edge does not flap.
        watch.observe(availableBytes: 550_000_000)
        #expect(watch.problem == .low(minutesLeft: 143))
        // An unreadable value changes nothing.
        watch.observe(availableBytes: nil)
        #expect(watch.problem == .low(minutesLeft: 143))
        watch.observe(availableBytes: 600_000_001)
        #expect(watch.problem == nil)
    }

    @Test func failingWritesReportTheLossInTenSecondStepsAndClearAfterThirtySeconds() {
        var watch = MeetingStorageWatch()
        watch.observe(lostMs: 0, at: 0)
        #expect(watch.problem == nil)
        watch.observe(lostMs: 100, at: Self.second)
        #expect(watch.problem == .writeFailing(lostMs: 0))
        watch.observe(lostMs: 12_300, at: 2 * Self.second)
        #expect(watch.problem == .writeFailing(lostMs: 10_000))
        // Writes work again: the problem stays 30 s.
        watch.observe(lostMs: 12_300, at: 31 * Self.second)
        #expect(watch.problem == .writeFailing(lostMs: 10_000))
        watch.observe(lostMs: 12_300, at: 32 * Self.second)
        #expect(watch.problem == nil)
        // A new loss reports the total.
        watch.observe(lostMs: 25_000, at: 40 * Self.second)
        #expect(watch.problem == .writeFailing(lostMs: 20_000))
    }

    @Test func theWorstProblemShows() {
        var watch = MeetingStorageWatch()
        watch.observe(availableBytes: 100_000_000)
        #expect(watch.problem == .low(minutesLeft: 26))
        watch.observe(lostMs: 1_000, at: Self.second)
        #expect(watch.problem == .writeFailing(lostMs: 0))
        watch.observe(filesRemoved: true)
        #expect(watch.problem == .filesRemoved)
        watch.observe(filesRemoved: false)
        watch.observe(lostMs: 1_000, at: 40 * Self.second)
        #expect(watch.problem == .low(minutesLeft: 26))
    }

    @Test func syncAndFinalSizeFailuresAreReportedWithoutInventingLostAudio() {
        var watch = MeetingStorageWatch()
        watch.observe(availableBytes: 100_000_000)
        #expect(watch.failure == nil)
        watch.observe(syncFailed: true)
        #expect(watch.problem == .syncFailed && watch.failure == .syncFailed)
        watch.observe(syncFailed: false)
        #expect(watch.problem == .low(minutesLeft: 26) && watch.failure == nil)
        watch.observe(lostMs: 100, at: Self.second)
        watch.observe(syncFailed: true)
        #expect(watch.failure == .writeFailing(lostMs: 0))
        watch.observe(finalSizeFailed: true)
        #expect(watch.problem == .finalSizeFailed && watch.failure == .finalSizeFailed)
        watch.observe(filesRemoved: true)
        #expect(watch.failure == .filesRemoved)
    }

    // MARK: Lost audio marks

    static func notSaved(_ startMs: Int, _ endMs: Int) -> MeetingMark {
        MeetingMark(meetingID: meeting, kind: .notSaved, startMs: startMs, endMs: endMs)
    }

    @Test func aLossGoesOutAtOnceAndAgainWithTheSameStartWhenItStopsGrowing() {
        var lost = MeetingLostAudio(meetingID: Self.meeting)
        let found = lost.add([16_000..<17_600])
        #expect(found == [Self.notSaved(1_000, 1_100)])
        // Growing by less than 10 s: no new save until it stops.
        let grew = lost.add([17_600..<19_200])
        let stopped = lost.add([])
        #expect(grew.isEmpty && stopped == [Self.notSaved(1_000, 1_200)])
        let later = lost.add([]) + lost.finish()
        #expect(later.isEmpty)
    }

    @Test func bothTracksLosingTheSameSpanMakeOneMark() {
        var lost = MeetingLostAudio(meetingID: Self.meeting)
        let found = lost.add([16_000..<17_600, 15_990..<17_590])
        #expect(found == [Self.notSaved(999, 1_100)])
        // Once saved, its start is its key and never moves.
        let grew = lost.add([15_900..<19_200])
        let last = lost.finish()
        #expect(grew.isEmpty && last == [Self.notSaved(999, 1_200)])
    }

    @Test func aLongLossIsSavedAgainEveryTenSeconds() {
        var lost = MeetingLostAudio(meetingID: Self.meeting)
        var marks: [MeetingMark] = []
        // A full disk for 25 s, found a second at a time.
        for second in 0..<25 {
            marks += lost.add([(second * 16_000)..<((second + 1) * 16_000)])
        }
        marks += lost.add([])
        #expect(marks == [Self.notSaved(0, 1_000), Self.notSaved(0, 11_000), Self.notSaved(0, 21_000),
                          Self.notSaved(0, 25_000)])
    }

    @Test func lossesMoreThanASecondApartAreSeparateSpans() {
        var lost = MeetingLostAudio(meetingID: Self.meeting)
        var marks = lost.add([0..<1_600])
        // Exactly a second later still joins; more than that does not.
        marks += lost.add([17_600..<17_700])
        marks += lost.add([33_701..<35_300])
        marks += lost.finish()
        #expect(marks == [Self.notSaved(0, 100), Self.notSaved(0, 1_107), Self.notSaved(2_106, 2_207)])
        // One before the open span by more than a second gets its own mark.
        var late = MeetingLostAudio(meetingID: Self.meeting)
        _ = late.add([160_000..<161_600])
        let older = late.add([0..<1_600])
        #expect(older == [Self.notSaved(0, 100)])
    }

    /// The store keeps one row per lost span, replaced in place as it grows, and the mic's silent spans beside it.
    @Test func theNewMarksAreSavedAndReplacedInPlace() async throws {
        #expect(MeetingMarkKind.notSaved.rawValue == "not_saved" && MeetingMarkKind.micSilent.rawValue == "mic_silent")
        let files = MeetingSamples.temporaryFiles()
        defer { try? FileManager.default.removeItem(at: files.base) }
        let store = try MeetingStore(files: files, clock: ManualMeetingClock(start: MeetingSamples.start))
        let meeting = MeetingSamples.meeting()
        try await store.insertMeeting(meeting)
        var lost = MeetingLostAudio(meetingID: meeting.id)
        var marks: [MeetingMark] = []
        for second in 0..<12 {
            marks += lost.add([(second * 16_000)..<((second + 1) * 16_000)])
        }
        marks += lost.finish()
        marks.append(MeetingMark(meetingID: meeting.id, kind: .micSilent, track: .me, startMs: 30_000, endMs: 95_000))
        for mark in marks { try await store.addMark(mark) }
        let saved = try await store.marks(meetingID: meeting.id)
        #expect(marks.count == 4)
        #expect(saved.map(\.kind) == [.notSaved, .micSilent])
        #expect(saved.map(\.endMs) == [12_000, 95_000] && saved.map(\.track) == [nil, .me])
    }
}
