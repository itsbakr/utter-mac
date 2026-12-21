import Foundation
import Testing
@testable import UtterCore

/// What a mark costs once it must outlast a power cut (SPEC 14.7, 14.15): 100 marks, what a mark every 100 ms writes
/// in 10 s, committed with `synchronous=NORMAL` (the old setting), with `FULL` (every commit now) and through
/// `addMark` (`FULL` with `fullfsync`). It writes to disk for real, so it runs only with `UTTER_MEASURE_SYNC=1` and
/// prints its numbers instead of judging them. On an Apple silicon Mac under heavy load: NORMAL 28 ms in all
/// (median 0.08 ms), FULL 22 ms (median 0.11 ms), FULL with fullfsync 1.86 s (median 22 ms, at most 32 ms).
@Suite struct MeetingStoreDurabilityTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["UTTER_MEASURE_SYNC"] == "1"))
    func aMarkEvery100msForTenSeconds() async throws {
        for mode in ["NORMAL", "FULL", "addMark"] {
            let files = MeetingSamples.temporaryFiles()
            defer { try? FileManager.default.removeItem(at: files.base) }
            let store = try MeetingStore(files: files, clock: ManualMeetingClock(start: MeetingSamples.start))
            let meeting = MeetingSamples.meeting()
            try await store.insertMeeting(meeting)
            try await store.measureExecute(mode == "NORMAL" ? "PRAGMA synchronous=NORMAL;" : "PRAGMA synchronous=FULL;")
            var costs: [Duration] = []
            for index in 0..<100 {
                let mark = MeetingMark(meetingID: meeting.id, kind: .dictated, track: .me, startMs: index * 100,
                                       endMs: index * 100 + 50)
                let start = ContinuousClock.now
                if mode == "addMark" { try await store.addMark(mark) } else { try await store.insertPlainly(mark) }
                costs.append(ContinuousClock.now - start)
            }
            let sorted = costs.sorted()
            let total = costs.reduce(Duration.zero, +)
            print("durability \(mode): total \(total), median \(sorted[50]), p90 \(sorted[90]), max \(sorted[99])")
        }
    }
}

extension MeetingStore {
    fileprivate func measureExecute(_ sql: String) throws {
        try db.exec(sql)
    }

    /// A mark in an ordinary commit, as every write but marks and deletes commits.
    fileprivate func insertPlainly(_ mark: MeetingMark) throws {
        try transaction {
            try db.run("INSERT INTO marks (meeting_id, kind, track, start_ms, end_ms) VALUES (?, ?, ?, ?, ?)",
                       [.text(mark.meetingID.uuidString), .text(mark.kind.rawValue), .optional(mark.track?.rawValue),
                        .int(mark.startMs), .optional(mark.endMs)])
        }
    }
}
