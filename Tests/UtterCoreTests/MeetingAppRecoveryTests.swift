import Foundation
import Testing
@testable import UtterCore

// Crash recovery's plan (SPEC 14.7, 14.9): open marks close at their own track's length first, each track plans
// from its last stored chunk, and only dictated spans on the Me track read as silence.

private let meeting = MeetingID(uuidString: "6E1D0C9A-1111-4F00-8000-000000000001")!

private func chunk(_ track: Track, _ start: Int, _ end: Int) -> ChunkJob {
    ChunkJob(meetingID: meeting, track: track, startSample: start, endSample: end,
             trimMap: .whole(start: start, count: end - start), voicedMs: (end - start) / 16)
}

@Suite struct MeetingAppRecoveryTests {
    @Test func openMarksCloseAtTheirOwnTracksLength() {
        let marks = [
            MeetingMark(meetingID: meeting, kind: .dictated, track: .me, startMs: 1_000),
            MeetingMark(meetingID: meeting, kind: .gap, track: nil, startMs: 2_000),
            MeetingMark(meetingID: meeting, kind: .systemSilent, track: .them, startMs: 500, endMs: 900),
        ]
        let plan = MeetingAppRecovery.plan(marks: marks, chunks: [], sampleCounts: [.me: 48_001, .them: 64_000])
        // me.pcm is 48,001 samples: 3,000.06 ms, rounded up; the gap has no track, so the longer file
        #expect(plan.closedMarks == [
            MeetingMark(meetingID: meeting, kind: .dictated, track: .me, startMs: 1_000, endMs: 3_001),
            MeetingMark(meetingID: meeting, kind: .gap, track: nil, startMs: 2_000, endMs: 4_000),
        ])
        #expect(plan.recordedMs == 4_000)
    }

    @Test func eachTrackPlansFromItsLastStoredChunk() {
        let chunks = [chunk(.me, 0, 16_000), chunk(.me, 16_000, 40_000), chunk(.them, 0, 24_000)]
        let plan = MeetingAppRecovery.plan(marks: [], chunks: chunks, sampleCounts: [.me: 80_000, .them: 80_000])
        #expect(plan.tracks.map(\.track) == [.me, .them])
        #expect(plan.tracks.map(\.fromSample) == [40_000, 24_000])
        #expect(plan.tracks.allSatisfy { $0.silenced.isEmpty })
    }

    @Test func aTrackWithNoChunkPlansFromTheStart() {
        let plan = MeetingAppRecovery.plan(marks: [], chunks: [chunk(.them, 0, 8_000)], sampleCounts: [:])
        #expect(plan.tracks.first { $0.track == .me }?.fromSample == 0)
        #expect(plan.recordedMs == 0)
    }

    @Test func dictatedSpansSilenceTheMeTrackOnlyAndOpenOnesRunToTheirClose() {
        let marks = [
            MeetingMark(meetingID: meeting, kind: .dictated, track: .me, startMs: 1_000, endMs: 2_000),
            MeetingMark(meetingID: meeting, kind: .micMuted, track: .me, startMs: 2_500, endMs: 3_000),
            MeetingMark(meetingID: meeting, kind: .dictated, track: .me, startMs: 4_000),
        ]
        let plan = MeetingAppRecovery.plan(marks: marks, chunks: [], sampleCounts: [.me: 80_000, .them: 80_000])
        let me = plan.tracks.first { $0.track == .me }
        #expect(me?.silenced == [16_000..<32_000, 64_000..<80_000])
        #expect(plan.tracks.first { $0.track == .them }?.silenced == [])
    }

    @Test func aMarkPastTheFileNeverEndsBeforeItStarts() {
        let marks = [MeetingMark(meetingID: meeting, kind: .dictated, track: .me, startMs: 9_000)]
        let plan = MeetingAppRecovery.plan(marks: marks, chunks: [], sampleCounts: [.me: 16_000, .them: 16_000])
        #expect(plan.closedMarks.first?.endMs == 9_000)
        #expect(plan.tracks.first?.silenced == [])
    }
}
