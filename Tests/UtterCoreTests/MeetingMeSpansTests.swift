import Foundation
import Testing
@testable import UtterCore

/// The You track's dictated and muted spans (SPEC 14.7) on a real `TrackAligner` timeline, placed the way the
/// recorder places host times: open and closed `dictated` marks, takes across pauses, late and repeated starts, ends
/// ahead of now, the 20 minute limit, mute, stop, and the frames the spans force unvoiced or hold back.
@Suite struct MeetingMeSpansTests {
    static let meeting = MeetingID(uuidString: "00000000-0000-0000-0000-0000000000A1")!

    /// Host nanoseconds `ms` milliseconds after an arbitrary point.
    static func host(_ ms: Int) -> UInt64 { 5_000_000_000 + UInt64(ms) * 1_000_000 }

    /// The recorder's side: an aligner anchored at 0 ms (so a host time at `ms` sits at sample `ms * 16`), the
    /// position the recorder computes, and every mark in the order it would be saved.
    final class Recording {
        var aligner: TrackAligner
        var spans: MeetingMeSpans
        var marks: [MeetingMark] = []

        init(anchorMs: Int? = 0, startSample: Int = 0, openTakeLimit: UInt64 = MeetingMeSpans.openTakeLimitNanos) {
            aligner = TrackAligner(startSample: startSample)
            spans = MeetingMeSpans(meetingID: MeetingMeSpansTests.meeting, openTakeLimit: openTakeLimit)
            if let anchorMs { aligner.anchor(hostNanos: MeetingMeSpansTests.host(anchorMs)) }
        }

        func position(_ hostNanos: UInt64) -> Int {
            max(aligner.startSample, aligner.position(hostNanos: hostNanos) ?? aligner.startSample)
        }

        func started(_ ms: Int, now: Int) {
            marks += spans.takeStarted(at: host(ms), now: host(now), position: position)
        }
        func ended(_ ms: Int, now: Int) { marks += spans.takeEnded(at: host(ms), now: host(now), position: position) }
        func tick(_ now: Int) { marks += spans.tick(now: host(now), position: position) }

        func pause(_ now: Int) {
            aligner.pause(hostNanos: host(now))
            marks += spans.paused(at: host(now), position: position)
        }

        func resume(_ now: Int) {
            aligner.resume(hostNanos: host(now))
            marks += spans.resumed(at: host(now), position: position)
        }

        func mute(_ now: Int) { spans.muted(at: host(now), position: position) }
        func unmute(_ now: Int) { marks += spans.unmuted(at: host(now), position: position) }
        func stop(_ now: Int) { marks += spans.stopped(at: host(now), position: position) }

        func expire(_ now: Int) -> Bool {
            let result = spans.expireOpenTake(now: host(now), position: position)
            marks += result.marks
            return result.expired
        }

        var forced: [Range<Int>] { spans.forcedRanges(position: position) }
        func limit(_ limit: Int) -> Int { spans.releaseLimit(limit, position: position) }
    }

    static func open(_ startMs: Int) -> MeetingMark {
        MeetingMark(meetingID: meeting, kind: .dictated, track: .me, startMs: startMs)
    }

    static func dictated(_ startMs: Int, _ endMs: Int) -> MeetingMark {
        MeetingMark(meetingID: meeting, kind: .dictated, track: .me, startMs: startMs, endMs: endMs)
    }

    static func muted(_ startMs: Int, _ endMs: Int) -> MeetingMark {
        MeetingMark(meetingID: meeting, kind: .micMuted, track: .me, startMs: startMs, endMs: endMs)
    }

    // MARK: Takes while recording

    @Test func aTakeGoesOutOpenOnceItRecordsThenClosedWithTheSameStart() {
        let recording = Recording()
        // Reported at its own host time: nothing recorded yet, so the mark waits for the next drain.
        recording.started(1_000, now: 1_000)
        #expect(recording.marks.isEmpty && recording.spans.hasOpenTake)
        recording.tick(1_020)
        #expect(recording.marks == [Self.open(1_000)])
        recording.ended(3_000, now: 3_000)
        #expect(recording.marks == [Self.open(1_000), Self.dictated(1_000, 3_000)])
        #expect(recording.spans.knownRanges == [16_000..<48_000] && recording.spans.dictatedSpans == 1)
        #expect(!recording.spans.hasOpenTake)
    }

    @Test func aStartReportedLateGoesOutAtOnceAtTheTakesStart() {
        let recording = Recording()
        recording.started(1_000, now: 1_300)
        #expect(recording.marks == [Self.open(1_000)])
    }

    /// Follow-up 5: a second start with an earlier host time while the take's mark is out used to save a second
    /// open mark over the first. It now saves one closed mark from the earlier start up to the first.
    @Test func anEarlierSecondStartAddsAClosedLeadMarkAndNoSecondOpenMark() {
        let recording = Recording()
        recording.started(2_000, now: 2_100)
        recording.started(1_500, now: 2_200)
        // A later start belongs to the same take and changes nothing.
        recording.started(2_500, now: 2_300)
        recording.ended(4_000, now: 4_000)
        #expect(recording.marks == [Self.open(2_000), Self.dictated(1_500, 2_000), Self.dictated(2_000, 4_000)])
        #expect(recording.marks.filter { $0.endMs == nil }.count == 1)
        let known = recording.spans.knownRanges.sorted { $0.lowerBound < $1.lowerBound }
        #expect(known == [24_000..<32_000, 32_000..<64_000])
        // An even earlier start after that extends the lead again, from the new earliest start.
        let again = Recording()
        again.started(2_000, now: 2_100)
        again.started(1_500, now: 2_200)
        again.started(1_200, now: 2_300)
        #expect(again.marks == [Self.open(2_000), Self.dictated(1_500, 2_000), Self.dictated(1_200, 1_500)])
    }

    @Test func anEarlierStartBeforeTheMarkIsOutMovesTheTake() {
        let recording = Recording()
        recording.started(2_000, now: 2_000)
        recording.started(1_800, now: 2_000)
        #expect(recording.marks == [Self.open(1_800)])
        recording.ended(2_500, now: 2_600)
        #expect(recording.marks == [Self.open(1_800), Self.dictated(1_800, 2_500)])
    }

    @Test func aTakeThatEndedBeforeItsMarkWentOutGetsOneClosedMark() {
        let recording = Recording()
        recording.started(1_000, now: 1_000)
        recording.ended(1_010, now: 1_015)
        #expect(recording.marks == [Self.dictated(1_000, 1_010)])
    }

    // MARK: Pause

    /// Follow-up 6: a take that starts in the same millisecond as a pause and ends before the resume recorded
    /// nothing, and leaves no mark at all (it used to leave a closed mark that started and ended at the same time).
    @Test func aTakeStartedAtThePauseThatEndsWhilePausedLeavesNoMark() {
        let recording = Recording()
        recording.started(5_000, now: 5_000)
        recording.pause(5_000)
        recording.ended(5_400, now: 5_500)
        recording.resume(8_000)
        recording.tick(8_100)
        recording.stop(9_000)
        #expect(recording.marks.isEmpty)
        #expect(recording.spans.dictatedSpans == 0 && recording.spans.knownRanges.isEmpty)
    }

    /// Follow-up 6, the take going on: its mark goes out from the resume position once it records, and no empty
    /// mark is left at the pause.
    @Test func aTakeStartedAtThePauseThatGoesOnRecordsFromTheResume() {
        let recording = Recording()
        recording.started(5_000, now: 5_000)
        recording.pause(5_000)
        recording.resume(8_000)
        #expect(recording.marks.isEmpty)
        recording.tick(8_020)
        recording.ended(9_000, now: 9_000)
        #expect(recording.marks == [Self.open(5_000), Self.dictated(5_000, 6_000)])
        #expect(recording.marks.allSatisfy { mark in mark.endMs.map { $0 > mark.startMs } ?? true })
    }

    @Test func aTakeBegunWhilePausedRecordsFromTheResume() {
        let recording = Recording()
        recording.pause(1_000)
        recording.started(2_000, now: 2_000)
        recording.resume(3_000)
        #expect(recording.marks.isEmpty)
        recording.tick(3_020)
        recording.ended(4_000, now: 4_000)
        #expect(recording.marks == [Self.open(1_000), Self.dictated(1_000, 2_000)])
    }

    @Test func aTakeBegunWhilePausedThatEndsBeforeTheResumeLeavesNoMark() {
        let recording = Recording()
        recording.pause(1_000)
        recording.started(2_000, now: 2_000)
        recording.ended(2_500, now: 2_600)
        recording.resume(3_000)
        recording.tick(3_100)
        #expect(recording.marks.isEmpty && !recording.spans.hasOpenTake)
    }

    @Test func aTakeAcrossAPauseClosesAtThePauseAndOpensAgainAfterTheResume() {
        let recording = Recording()
        recording.started(1_000, now: 1_100)
        recording.pause(2_000)
        recording.resume(5_000)
        recording.tick(5_020)
        recording.ended(6_000, now: 6_000)
        #expect(recording.marks == [Self.open(1_000), Self.dictated(1_000, 2_000), Self.open(2_000),
                                    Self.dictated(2_000, 3_000)])
    }

    @Test func aLateStartForATakeBegunBeforeThePauseClosesWhatItRecordedAtOnce() {
        let recording = Recording()
        recording.pause(2_000)
        recording.started(1_500, now: 2_500)
        #expect(recording.marks == [Self.dictated(1_500, 2_000)])
        recording.resume(3_000)
        recording.tick(3_020)
        recording.ended(4_000, now: 4_000)
        #expect(recording.marks == [Self.dictated(1_500, 2_000), Self.open(2_000), Self.dictated(2_000, 3_000)])
    }

    // MARK: Ends

    @Test func anEndAheadOfNowWaitsAndHoldsTheFramesUntilItComes() {
        let recording = Recording()
        recording.started(1_000, now: 1_100)
        recording.ended(2_300, now: 2_000)
        #expect(recording.marks == [Self.open(1_000)])
        #expect(recording.forced.contains(16_000..<Int.max) && recording.limit(50_000) == 16_000)
        recording.tick(2_100)
        #expect(recording.marks.count == 1)
        recording.tick(2_300)
        #expect(recording.marks == [Self.open(1_000), Self.dictated(1_000, 2_300)])
        #expect(recording.limit(50_000) == 50_000 && recording.forced == [16_000..<36_800])
    }

    @Test func aPauseCutsAnEndThatHasNotComeYet() {
        let recording = Recording()
        recording.started(1_000, now: 1_100)
        recording.ended(2_300, now: 2_000)
        recording.pause(2_100)
        #expect(recording.marks == [Self.open(1_000), Self.dictated(1_000, 2_100)])
    }

    @Test func anEndFurtherAheadThanFiveSecondsIsNotBelieved() {
        let recording = Recording()
        recording.started(1_000, now: 1_100)
        recording.ended(100_000, now: 2_000)
        recording.tick(7_000)
        #expect(recording.marks == [Self.open(1_000), Self.dictated(1_000, 7_000)])
    }

    @Test func aTakeStillOpenAfterTwentyMinutesLostItsEnd() {
        let limit = MeetingMeSpans.openTakeLimitNanos
        let limitMs = Int(limit / 1_000_000)
        let recording = Recording()
        recording.started(1_000, now: 1_100)
        #expect(!recording.expire(1_000 + limitMs))
        #expect(recording.expire(1_001 + limitMs))
        #expect(recording.marks == [Self.open(1_000), Self.dictated(1_000, 1_000 + limitMs)])
        #expect(!recording.spans.hasOpenTake && !recording.expire(2_000 + limitMs))
    }

    // MARK: Stop

    @Test func stopClosesEveryTakeAndTheMuteAndLaterCallsDoNothing() {
        let recording = Recording()
        recording.started(1_000, now: 1_100)
        recording.ended(3_000, now: 2_000)
        recording.started(2_500, now: 2_600)
        recording.mute(2_700)
        recording.stop(2_800)
        #expect(recording.marks == [Self.open(1_000), Self.open(2_500), Self.dictated(1_000, 2_800),
                                    Self.dictated(2_500, 2_800), Self.muted(2_700, 2_800)])
        let count = recording.marks.count
        recording.started(3_000, now: 3_100)
        recording.tick(3_200)
        recording.ended(3_300, now: 3_300)
        recording.unmute(3_400)
        recording.stop(3_500)
        #expect(recording.marks.count == count && recording.forced.allSatisfy { $0.upperBound != Int.max })
    }

    @Test func stopWhilePausedClosesNothingThatRecordedNothing() {
        let recording = Recording()
        recording.started(1_000, now: 1_100)
        recording.pause(2_000)
        recording.stop(3_000)
        #expect(recording.marks == [Self.open(1_000), Self.dictated(1_000, 2_000)])
    }

    // MARK: Mute

    @Test func muteGoesOutAsOneClosedSpanWhenItEnds() {
        let recording = Recording()
        recording.mute(1_000)
        #expect(recording.marks.isEmpty && recording.spans.isMuted)
        #expect(recording.forced == [16_000..<Int.max] && recording.spans.knownRanges.isEmpty)
        recording.unmute(3_000)
        #expect(recording.marks == [Self.muted(1_000, 3_000)] && recording.spans.mutedSpans == 1)
        #expect(recording.spans.knownRanges == [16_000..<48_000])
        recording.unmute(3_500)
        recording.mute(4_000)
        recording.unmute(4_000)
        #expect(recording.marks.count == 1 && recording.spans.mutedSpans == 1)
    }

    // MARK: Frames

    @Test func framesWaitForTheEarliestTakeNotYetClosed() {
        let recording = Recording()
        #expect(recording.limit(50_000) == 50_000 && recording.forced.isEmpty)
        recording.started(1_000, now: 1_100)
        #expect(recording.limit(50_000) == 16_000 && recording.limit(8_000) == 8_000)
        #expect(recording.forced == [16_000..<Int.max])
        recording.ended(2_000, now: 2_100)
        #expect(recording.limit(50_000) == 50_000 && recording.forced == [16_000..<32_000])
    }

    @Test func pruneDropsSpansEndingBeforeTheFloor() {
        let recording = Recording()
        recording.started(1_000, now: 1_100)
        recording.ended(2_000, now: 2_100)
        recording.mute(3_000)
        recording.unmute(4_000)
        recording.spans.prune(below: 32_000)
        #expect(recording.spans.knownRanges == [48_000..<64_000])
        recording.spans.prune(below: 64_000)
        #expect(recording.spans.knownRanges.isEmpty)
    }

    @Test func aTakeBeforeTheTimelineHasAnOriginGoesOutWhenRecordingBegins() {
        // A resumed meeting at 10 s whose sources have not delivered yet.
        let recording = Recording(anchorMs: nil, startSample: 160_000)
        recording.started(500, now: 500)
        recording.tick(900)
        #expect(recording.marks.isEmpty && recording.limit(400_000) == 160_000)
        recording.aligner.anchor(hostNanos: Self.host(1_000))
        recording.tick(1_000)
        #expect(recording.marks.isEmpty)
        recording.tick(1_020)
        recording.ended(2_000, now: 2_000)
        #expect(recording.marks == [Self.open(10_000), Self.dictated(10_000, 11_000)])
    }

    // MARK: Any order

    /// Random but repeatable sequences of starts, ends, drains, pauses, resumes and mutes, as a key held and
    /// released at any moment can produce them: no mark is ever empty, every open mark is closed again with the same
    /// start by the stop, and nothing comes after the stop.
    @Test func anySequenceLeavesNoEmptyMarkAndNoOpenOne() {
        var random = SeededRandom(seed: 0x5EED)
        for _ in 0..<300 {
            let recording = Recording()
            var now = 0
            var paused = false
            for _ in 0..<60 {
                now += random.next(in: 0...700)
                switch random.next(in: 0...9) {
                case 0, 1: recording.started(max(0, now - random.next(in: 0...2_000)), now: now)
                case 2, 3: recording.ended(max(0, now + random.next(in: 0...1_100) - 500), now: now)
                case 4, 5: recording.tick(now)
                case 6:
                    if !paused {
                        recording.pause(now)
                        paused = true
                    }
                case 7:
                    if paused {
                        recording.resume(now)
                        paused = false
                    }
                case 8: recording.mute(now)
                default: recording.unmute(now)
                }
            }
            recording.stop(now + random.next(in: 0...300))
            let marks = recording.marks
            #expect(marks.allSatisfy { $0.track == .me && $0.startMs >= 0 })
            #expect(marks.allSatisfy { mark in mark.endMs.map { $0 > mark.startMs } ?? (mark.kind == .dictated) })
            for (index, mark) in marks.enumerated() where mark.endMs == nil {
                let closed = marks[(index + 1)...].contains {
                    $0.kind == .dictated && $0.startMs == mark.startMs && $0.endMs != nil
                }
                #expect(closed)
            }
            let count = marks.count
            recording.started(now + 400, now: now + 500)
            recording.tick(now + 600)
            #expect(recording.marks.count == count)
        }
    }
}

/// A small linear congruential generator, so the sequences are the same on every run.
struct SeededRandom {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next(in range: ClosedRange<Int>) -> Int {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        let span = UInt64(range.upperBound - range.lowerBound + 1)
        return range.lowerBound + Int((state >> 33) % span)
    }
}
