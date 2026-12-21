import Foundation
import Testing
@testable import UtterCore

@Suite struct TrimMapTests {
    /// 20 ms frames: voiced runs at the given frame ranges, silence elsewhere.
    private func frames(count: Int, voiced runs: [Range<Int>]) -> [VADFrame] {
        (0..<count).map { index in
            let voiced = runs.contains { $0.contains(index) }
            return VADFrame(rmsDBFS: voiced ? -20 : -75, voiced: voiced)
        }
    }

    private let frame = VoiceActivityDetector.frameSamples
    /// 10 s into the meeting.
    private let start = 160_000

    /// Runs at 2 to 3 s, 4 to 5 s and 7 to 7.5 s of an 8 s chunk: the 1 s pause stays, the 2 s one goes.
    private var map: TrimMap {
        TrimMap.islands(frames: frames(count: 400, voiced: [100..<150, 200..<250, 350..<375]), startSample: start)
    }

    @Test func islandsPadVoiceAndKeepShortPauses() {
        #expect(map.gapSamples == 4_800)
        #expect(map.pieces == [TrimMap.Piece(start: start + 85 * frame, count: 180 * frame),
                               TrimMap.Piece(start: start + 335 * frame, count: 55 * frame)])
        #expect(map.trimmedCount == 80_000)
    }

    @Test func paddingStopsAtTheChunkEdges() {
        let edges = TrimMap.islands(frames: frames(count: 200, voiced: [0..<10, 195..<200]), startSample: 0)
        #expect(edges.pieces == [TrimMap.Piece(start: 0, count: 25 * frame), TrimMap.Piece(start: 180 * frame, count: 20 * frame)])
    }

    @Test func pausesOfTwelveHundredMsOrMoreAreCut() {
        // Padded edges 59 frames apart merge; 60 apart (1.2 s) are cut.
        let merged = TrimMap.islands(frames: frames(count: 300, voiced: [20..<40, 129..<150]), startSample: 0)
        #expect(merged.pieces.count == 1)
        let cut = TrimMap.islands(frames: frames(count: 300, voiced: [20..<40, 130..<150]), startSample: 0)
        #expect(cut.pieces.count == 2)
        let custom = TrimMap.islands(frames: frames(count: 300, voiced: [20..<40, 130..<150]), startSample: 0, padMs: 0,
                                     keepGapMs: 2_000, gapMs: 100)
        #expect(custom.pieces == [TrimMap.Piece(start: 20 * frame, count: 130 * frame)])
        #expect(custom.gapSamples == 1_600)
    }

    @Test func noVoiceGivesNothingToUpload() {
        let empty = TrimMap.islands(frames: frames(count: 200, voiced: []), startSample: start)
        #expect(empty.pieces.isEmpty && empty.trimmedCount == 0)
        #expect(empty.meetingMs(uploadSeconds: 1) == 0)
        #expect(empty.upload { _ in Issue.record("nothing to read"); return [] }.isEmpty)
    }

    @Test func segmentTimesMapBackAcrossRemovedGaps() {
        // Piece one: 11.7 to 15.3 s of meeting time, upload 0 to 3.6 s. The 0.3 s gap, then piece two: 16.7 to 17.8 s.
        #expect(map.meetingMs(uploadSeconds: 0) == 11_700)
        #expect(map.meetingMs(uploadSeconds: 2) == 13_700)
        #expect(map.meetingMs(uploadSeconds: 0.123_4) == 11_823)
        #expect(map.meetingMs(uploadSeconds: 3.599) == 15_299)
        #expect(map.meetingMs(uploadSeconds: 3.65) == 15_300)    // first half of the gap: the end before it
        #expect(map.meetingMs(uploadSeconds: 3.8) == 16_700)     // second half: the start after it
        #expect(map.meetingMs(uploadSeconds: 3.9) == 16_700)
        #expect(map.meetingMs(uploadSeconds: 4.4) == 17_200)
        #expect(map.meetingMs(uploadSeconds: 5.0) == 17_800)
        #expect(map.meetingMs(uploadSeconds: 9) == 17_800)
        #expect(map.meetingMs(uploadSeconds: -1) == 11_700)
        #expect(map.meetingMs(uploadSeconds: .infinity) == 17_800)
        #expect(map.meetingMs(uploadSeconds: .nan) == 11_700)
    }

    @Test func wholeMapsLinearly() {
        let whole = TrimMap.whole(start: 32_000, count: 160_000)
        #expect(whole.meetingMs(uploadSeconds: 2.5) == 4_500)
        #expect(whole.upload { range in [Int16](repeating: 1, count: range.count) }.count == 160_000)
    }

    @Test func uploadIsThePiecesWithSilenceBetween() throws {
        var asked: [Range<Int>] = []
        let samples = map.upload { range in
            asked.append(range)
            return [Int16](repeating: 7, count: range.count)
        }
        #expect(asked == [start + 85 * frame..<start + 265 * frame, start + 335 * frame..<start + 390 * frame])
        #expect(samples.count == map.trimmedCount)
        #expect(samples[0..<57_600].allSatisfy { $0 == 7 })
        #expect(samples[57_600..<62_400].allSatisfy { $0 == 0 })
        #expect(samples[62_400...].allSatisfy { $0 == 7 })
    }

    @Test func shortReadsArePaddedAndLongOnesCut() {
        let pieces = TrimMap(pieces: [TrimMap.Piece(start: 0, count: 4), TrimMap.Piece(start: 10, count: 3)], gapSamples: 2)
        let samples = pieces.upload { range in range.lowerBound == 0 ? [1, 2] : [5, 6, 7, 8, 9] }
        #expect(samples == [1, 2, 0, 0, 0, 0, 5, 6, 7])
    }

    @Test func readErrorsPropagate() {
        struct Unreadable: Error {}
        #expect(throws: Unreadable.self) { _ = try map.upload { _ in throw Unreadable() } }
    }
}
