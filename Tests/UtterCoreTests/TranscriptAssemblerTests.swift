import Foundation
import Testing
@testable import UtterCore

@Suite struct TranscriptAssemblerTests {
    private let meetingID = MeetingID()

    private func line(_ id: Int64, _ track: Track, _ startMs: Int, _ text: String, speaker: String? = nil,
                      hidden: SegmentHidden? = nil, engine: TranscriptEngine = .groq) -> TranscriptSegment {
        TranscriptSegment(id: id, meetingID: meetingID, chunkID: ChunkID(), track: track, startMs: startMs,
                          endMs: startMs + 1_500, text: text, engine: engine, speaker: speaker, hidden: hidden)
    }

    private func turns(_ items: [TranscriptItem]) -> [(String, [Int64])] {
        items.compactMap { item in
            guard case .turn(let turn) = item else { return nil }
            return (turn.speaker, turn.lines.map(\.segmentID))
        }
    }

    @Test func consecutiveLinesOfOneSpeakerMakeATurn() throws {
        let segments = [
            line(4, .them, 6_000, "Great, let's start with the roadmap."),
            line(1, .them, 0, "Hi Ben, can you hear me?"),
            line(2, .them, 2_000, "I think the call dropped for a second."),
            line(3, .me, 4_000, "Yes, I can hear you now."),
        ]
        let items = TranscriptAssembler.items(segments: segments, marks: [], chunks: [], showHidden: false)
        #expect(items.count == 3)
        let first = try #require(items.first)
        guard case .turn(let turn) = first else { Issue.record("expected a turn"); return }
        #expect(turn.track == .them && turn.speaker == "Them" && turn.startMs == 0 && turn.endMs == 3_500)
        #expect(turn.lines.map(\.text) == ["Hi Ben, can you hear me?", "I think the call dropped for a second."])
        #expect(turns(items).map(\.0) == ["Them", "You", "Them"])
        #expect(items.map(\.startMs) == [0, 4_000, 6_000])
    }

    @Test func renamedSpeakersShowTheirNames() {
        let segments = [
            line(1, .them, 0, "Morning all.", speaker: "Ana"),
            line(2, .them, 1_600, "Shall we begin?", speaker: "Ana"),
            line(3, .them, 3_200, "One moment, joining from the car.", speaker: nil),
            line(4, .me, 5_000, "Sure, no rush.", speaker: "Me"),
        ]
        let items = TranscriptAssembler.items(segments: segments, marks: [], chunks: [], showHidden: false)
        let grouped = turns(items)
        #expect(grouped.map(\.0) == ["Ana", "Them", "Me"])
        #expect(grouped.map(\.1) == [[1, 2], [3], [4]])
    }

    @Test func dictatedAndPausedMarksSplitTurnsAndComeFirst() {
        let dictated = MeetingMark(meetingID: meetingID, kind: .dictated, track: .me, startMs: 2_000, endMs: 5_000)
        let paused = MeetingMark(meetingID: meetingID, kind: .paused, startMs: 9_000)
        let segments = [
            line(1, .them, 0, "Here is the plan for Friday."),
            line(2, .them, 3_000, "We split the work in two."),
            line(3, .them, 9_000, "Back again after the break."),
        ]
        let items = TranscriptAssembler.items(segments: segments, marks: [paused, dictated], chunks: [], showHidden: false)
        #expect(items.count == 5)
        #expect(items[1] == .mark(dictated))
        #expect(items[3] == .mark(paused))
        #expect(items.map(\.startMs) == [0, 2_000, 3_000, 9_000, 9_000])
        #expect(turns(items).map(\.1) == [[1], [2], [3]])
    }

    @Test func failedChunksBecomeGapLines() {
        let failed = ChunkJob(meetingID: meetingID, track: .them, startSample: 960_000, endSample: 1_600_000,
                              trimMap: TrimMap(pieces: [TrimMap.Piece(start: 992_000, count: 160_000),
                                                        TrimMap.Piece(start: 1_400_000, count: 96_000)], gapSamples: 4_800),
                              voicedMs: 14_000, status: .failed, attempts: 5, failure: "HTTP 500")
        let pending = ChunkJob(meetingID: meetingID, track: .me, startSample: 0, endSample: 480_000,
                               trimMap: .whole(start: 0, count: 480_000), voicedMs: 20_000)
        let skipped = ChunkJob(meetingID: meetingID, track: .me, startSample: 480_000, endSample: 960_000,
                               trimMap: .whole(start: 480_000, count: 480_000), voicedMs: 0, status: .skipped)
        let segments = [line(1, .them, 50_000, "Before the gap."), line(2, .them, 100_000, "After the gap.")]
        let items = TranscriptAssembler.items(segments: segments, marks: [], chunks: [pending, failed, skipped],
                                              showHidden: false)
        #expect(items.count == 3)
        #expect(items[1] == .gap(chunkID: failed.id, track: .them, startMs: 62_000, endMs: 93_500))
        #expect(items[1].id == "gap-\(failed.id.uuidString)")
    }

    @Test func hiddenLinesShowOnlyWhenAskedAndDeletedOnesNever() throws {
        let segments = [
            line(1, .them, 0, "We should move the launch review to Thursday."),
            line(2, .me, 100, "Move the launch review to Thursday.", hidden: .echo),
            line(3, .them, 4_000, "Thanks for watching.", hidden: .hallucination),
            line(4, .me, 6_000, "Something private.", hidden: .deleted),
            line(5, .me, 8_000, "Sounds good to me.", engine: .apple),
        ]
        let visible = TranscriptAssembler.items(segments: segments, marks: [], chunks: [], showHidden: false)
        #expect(turns(visible).map(\.1) == [[1], [5]])
        let all = TranscriptAssembler.items(segments: segments, marks: [], chunks: [], showHidden: true)
        #expect(turns(all).map(\.1) == [[1], [2], [3], [5]])
        guard case .turn(let echo) = all[1] else { Issue.record("expected a turn"); return }
        #expect(echo.lines.first?.hidden == .echo)
        guard case .turn(let last) = try #require(all.last) else { Issue.record("expected a turn"); return }
        #expect(last.lines.first?.engine == .apple)

        #expect(TranscriptAssembler.hiddenCount(segments) == 2)
        #expect(TranscriptAssembler.words(segments) == 8 + 4)
    }

    /// Lines split at the trim's cuts interleave with the other track turn by turn; two lines of one speaker with
    /// nothing from the other track between them stay one turn, and nothing is merged back.
    @Test func splitLinesInterleaveTurnByTurn() {
        let segments = [
            line(1, .me, 1_000, "Morning Ben, thanks for making time."),
            line(2, .me, 13_020, "Right, so this time we move it indoors."),
            line(3, .me, 26_000, "Great, Saturday the twentieth."),
            line(4, .me, 40_000, "Let's print three hundred."),
            line(5, .me, 42_100, "And leave a stack at the library."),
            line(6, .them, 5_200, "Morning Ana, happy to."),
            line(7, .them, 17_400, "The community hall works for me."),
            line(8, .them, 29_100, "Ten to two sounds good."),
            line(9, .them, 45_000, "Good idea."),
        ]
        let items = TranscriptAssembler.items(segments: segments, marks: [], chunks: [], showHidden: false)
        #expect(turns(items).map(\.0) == ["You", "Them", "You", "Them", "You", "Them", "You", "Them"])
        #expect(turns(items).map(\.1) == [[1], [6], [2], [7], [3], [8], [4, 5], [9]])
        let texts = items.flatMap { item -> [String] in
            guard case .turn(let turn) = item else { return [] }
            return turn.lines.map(\.text)
        }
        #expect(texts.count == segments.count)
    }

    @Test func linesAtTheSameTimeKeepAStableOrder() {
        let segments = [line(2, .them, 1_000, "Them at one."), line(1, .me, 1_000, "You at one.")]
        let items = TranscriptAssembler.items(segments: segments, marks: [], chunks: [], showHidden: false)
        #expect(turns(items).map(\.0) == ["You", "Them"])
        #expect(TranscriptAssembler.items(segments: [], marks: [], chunks: [], showHidden: true).isEmpty)
    }
}
