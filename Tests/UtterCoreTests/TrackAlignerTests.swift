import Foundation
import Testing
@testable import UtterCore

/// Both tracks on one 16 kHz timeline by host time (SPEC 14.7): jitter is ignored, late sources are padded, drift
/// overlap is dropped, both tracks end together, and a pause writes nothing.
@Suite struct TrackAlignerTests {
    private static let ms: UInt64 = 1_000_000
    private static let base: UInt64 = 7_200_000_000_000   // an arbitrary host time, two hours after boot
    private static let batch = 320                        // 20 ms at 16 kHz

    private static func host(ms value: Double) -> UInt64 { base + UInt64((value * 1_000_000).rounded()) }

    /// A 20 ms batch of a low hum whose value never reaches `marker`.
    private static func hum(_ index: Int) -> [Int16] {
        (0..<batch).map { Int16(truncatingIfNeeded: (index * batch + $0) % 200 - 100) }
    }

    // MARK: Jitter

    @Test func jitteredHostTimesKeepBothTracksWithinOneSample() {
        var aligner = TrackAligner()
        var jitter = AlignerJitter(seed: 11)
        var me: [Int16] = []
        var them: [Int16] = []
        let marker = Int16.max
        for index in 0..<500 {   // 10 s of 20 ms batches from both sources, stamped up to 3 ms off
            var piece = Self.hum(index)
            if index == 250 { piece[17] = marker }   // the same instant on both tracks, 5 s in
            let trueMs = Double(index * 20)
            me += aligner.place(piece, track: .me, hostNanos: Self.host(ms: trueMs + jitter.next()))
            them += aligner.place(piece, track: .them, hostNanos: Self.host(ms: trueMs + jitter.next()))
        }
        // Nothing padded or dropped: jitter under 80 ms never moves samples.
        #expect(me.count == 500 * Self.batch && them.count == 500 * Self.batch)
        #expect(aligner.sampleCount(.me) == me.count && aligner.sampleCount(.them) == them.count)
        let meMarker = me.firstIndex(of: marker)
        let themMarker = them.firstIndex(of: marker)
        #expect(meMarker == 250 * Self.batch + 17)
        if let meMarker, let themMarker { #expect(abs(meMarker - themMarker) <= 1) }
    }

    @Test func theFirstBufferFromEitherSourceIsMeetingTimeZero() {
        var aligner = TrackAligner()
        #expect(!aligner.hasOrigin && aligner.position(hostNanos: Self.base) == nil)
        // An empty batch cannot start the timeline.
        #expect(aligner.place([], track: .me, hostNanos: Self.base).isEmpty && !aligner.hasOrigin)
        #expect(aligner.place(Self.hum(0), track: .them, hostNanos: Self.host(ms: 40)).count == Self.batch)
        #expect(aligner.position(hostNanos: Self.host(ms: 40)) == 0)
        #expect(aligner.position(hostNanos: Self.host(ms: 1_040)) == 16_000)
        // The mic's first buffer 300 ms later lands 300 ms in.
        let me = aligner.place(Self.hum(1), track: .me, hostNanos: Self.host(ms: 340))
        #expect(me.count == 4_800 + Self.batch && me.prefix(4_800).allSatisfy { $0 == 0 })
        // A later anchor changes nothing.
        aligner.anchor(hostNanos: Self.host(ms: 5_000))
        #expect(aligner.position(hostNanos: Self.host(ms: 40)) == 0)
    }

    @Test func anchorStartsATimelineWithNoAudio() {
        var aligner = TrackAligner()
        aligner.anchor(hostNanos: Self.base)
        // Both silent sources are padded up to where the recorder asks, once past the threshold.
        #expect(aligner.place([], track: .me, hostNanos: Self.host(ms: 50)).isEmpty)
        #expect(aligner.place([], track: .me, hostNanos: Self.host(ms: 2_000)).count == 32_000)
        #expect(aligner.place([], track: .them, hostNanos: Self.host(ms: 2_000)).count == 32_000)
        #expect(aligner.sampleCount(.me) == 32_000 && aligner.sampleCount(.them) == 32_000)
    }

    // MARK: Late sources

    @Test func aLateSourceIsPaddedToItsHostTimePosition() {
        var aligner = TrackAligner()
        for index in 0..<100 { _ = aligner.place(Self.hum(index), track: .me, hostNanos: Self.host(ms: Double(index * 20))) }
        // Them starts 1.5 s late: exactly 1.5 s of silence first.
        let first = aligner.place(Self.hum(0), track: .them, hostNanos: Self.host(ms: 1_500))
        #expect(first.count == 24_000 + Self.batch)
        #expect(first.prefix(24_000).allSatisfy { $0 == 0 } && Array(first.suffix(Self.batch)) == Self.hum(0))
        for index in 1..<25 {
            #expect(aligner.place(Self.hum(index), track: .them, hostNanos: Self.host(ms: 1_500 + Double(index * 20))).count
                == Self.batch)
        }
        #expect(aligner.sampleCount(.them) == 32_000)
        // The tap stops for 300 ms, then delivers at its true time: 300 ms of silence, then the batch on time.
        let after = aligner.place(Self.hum(40), track: .them, hostNanos: Self.host(ms: 2_300))
        #expect(after.count == 4_800 + Self.batch)
        #expect(aligner.sampleCount(.them) == 36_800 + Self.batch)
        #expect(aligner.position(hostNanos: Self.host(ms: 2_300)) == 36_800)
        // A 60 ms hiccup is jitter: no padding, and the track simply continues.
        let hiccup = aligner.place(Self.hum(41), track: .them, hostNanos: Self.host(ms: 2_380))
        #expect(hiccup == Self.hum(41))
    }

    @Test func aSlowClockIsPaddedBackOntoTheTimeline() {
        var aligner = TrackAligner()
        var written = 0
        var worst = 0
        // 320 samples every 20.4 ms of host time: the source runs 2% slow.
        for index in 0..<1_000 {
            let host = Self.host(ms: Double(index) * 20.4)
            written += aligner.place(Self.hum(index), track: .me, hostNanos: host).count
            let expectedEnd = (aligner.position(hostNanos: host) ?? 0) + Self.batch
            worst = max(worst, abs(expectedEnd - written))
        }
        #expect(written > 1_000 * Self.batch)
        #expect(worst <= aligner.lateThresholdSamples + 1)
    }

    // MARK: Drift

    @Test func driftAheadIsDropped() {
        var aligner = TrackAligner()
        var written = 0
        var worst = 0
        var drops = 0
        // 320 samples every 19.6 ms of host time: the source's clock runs 2% fast.
        for index in 0..<1_000 {
            let host = Self.host(ms: Double(index) * 19.6)
            let out = aligner.place(Self.hum(index), track: .me, hostNanos: host)
            if out.count < Self.batch { drops += 1 }
            // Dropped samples are always the oldest of the batch.
            if !out.isEmpty { #expect(Array(out) == Array(Self.hum(index).suffix(out.count))) }
            written += out.count
            let expectedEnd = (aligner.position(hostNanos: host) ?? 0) + Self.batch
            worst = max(worst, written - expectedEnd)
        }
        #expect(drops > 0)
        #expect(written < 1_000 * Self.batch)
        // Never more than the threshold ahead, and the end lines up with the host clock.
        #expect(worst <= aligner.lateThresholdSamples)
        let end = (aligner.position(hostNanos: Self.host(ms: 999 * 19.6)) ?? 0) + Self.batch
        #expect(abs(end - written) <= aligner.lateThresholdSamples)
    }

    @Test func aLargeOverlapIsShedAcrossBatches() {
        var aligner = TrackAligner()
        _ = aligner.place([Int16](repeating: 1, count: 16_000), track: .me, hostNanos: Self.base)
        // The next batch claims to start 500 ms earlier than the track already reaches: 8000 samples overlap,
        // so it and the batches after it are dropped until the track is back on its position.
        var kept = 0
        for index in 0..<40 {
            kept += aligner.place(Self.hum(index), track: .me, hostNanos: Self.host(ms: 500 + Double(index * 20))).count
        }
        #expect(kept == 40 * Self.batch - 8_000)
        #expect(aligner.sampleCount(.me) == aligner.position(hostNanos: Self.host(ms: 1_300)))
    }

    // MARK: Finish

    @Test func bothTracksArePaddedToTheStopTime() {
        var aligner = TrackAligner()
        for index in 0..<500 { _ = aligner.place(Self.hum(index), track: .me, hostNanos: Self.host(ms: Double(index * 20))) }
        for index in 0..<300 { _ = aligner.place(Self.hum(index), track: .them, hostNanos: Self.host(ms: Double(index * 20))) }
        let padding = aligner.finish(hostNanos: Self.host(ms: 10_500))
        #expect(padding[.me]?.count == 8_000 && padding[.them]?.count == 72_000)
        #expect(padding.values.allSatisfy { $0.allSatisfy { $0 == 0 } })
        #expect(aligner.sampleCount(.me) == 168_000 && aligner.sampleCount(.them) == 168_000)
        // Nothing is placed after the stop, and a second finish adds nothing.
        #expect(aligner.place(Self.hum(0), track: .me, hostNanos: Self.host(ms: 10_600)).isEmpty)
        #expect(aligner.finish(hostNanos: Self.host(ms: 20_000)).isEmpty)
        #expect(aligner.isFinished && aligner.sampleCount(.me) == 168_000)
    }

    @Test func aTrackPastTheStopTimeSetsTheEnd() {
        var aligner = TrackAligner()
        _ = aligner.place([Int16](repeating: 3, count: 16_000), track: .me, hostNanos: Self.base)
        _ = aligner.place([Int16](repeating: 3, count: 8_000), track: .them, hostNanos: Self.base)
        // Stopped 200 ms in, but Me already holds 1 s (buffered audio stamped before the stop).
        let padding = aligner.finish(hostNanos: Self.host(ms: 200))
        #expect(padding[.me]?.isEmpty == true && padding[.them]?.count == 8_000)
        #expect(aligner.sampleCount(.me) == aligner.sampleCount(.them))
    }

    // MARK: Pause

    @Test func pauseWritesNothingAndResumeContinuesAtThePausePosition() {
        var aligner = TrackAligner()
        for index in 0..<50 {
            _ = aligner.place(Self.hum(index), track: .me, hostNanos: Self.host(ms: Double(index * 20)))
            _ = aligner.place(Self.hum(index), track: .them, hostNanos: Self.host(ms: Double(index * 20)))
        }
        aligner.pause(hostNanos: Self.host(ms: 1_000))
        #expect(aligner.isPaused)
        // Audio captured while paused, and catch-up padding, place nothing.
        #expect(aligner.place(Self.hum(60), track: .me, hostNanos: Self.host(ms: 1_200)).isEmpty)
        #expect(aligner.place([], track: .them, hostNanos: Self.host(ms: 30_000)).isEmpty)
        #expect(aligner.sampleCount(.me) == 16_000 && aligner.sampleCount(.them) == 16_000)
        #expect(aligner.position(hostNanos: Self.host(ms: 30_000)) == 16_000)

        aligner.resume(hostNanos: Self.host(ms: 61_000))
        // A batch that straddles the resume keeps only what came after it.
        let straddle = aligner.place(Self.hum(70), track: .me, hostNanos: Self.host(ms: 60_990))
        #expect(straddle == Array(Self.hum(70).suffix(160)))
        #expect(aligner.place(Self.hum(71), track: .me, hostNanos: Self.host(ms: 61_010)) == Self.hum(71))
        // The minute of pause is not on the timeline: no padding for it.
        #expect(aligner.place(Self.hum(72), track: .them, hostNanos: Self.host(ms: 61_000)) == Self.hum(72))
        #expect(aligner.sampleCount(.me) == 16_480 && aligner.sampleCount(.them) == 16_320)
        #expect(aligner.position(hostNanos: Self.host(ms: 62_000)) == 32_000)
        // Times before the pause still map to where they were recorded.
        #expect(aligner.position(hostNanos: Self.host(ms: 500)) == 8_000)
    }

    @Test func stoppingWhilePausedEndsAtThePausePosition() {
        var aligner = TrackAligner()
        _ = aligner.place([Int16](repeating: 5, count: 8_000), track: .me, hostNanos: Self.base)
        aligner.pause(hostNanos: Self.host(ms: 1_000))
        let padding = aligner.finish(hostNanos: Self.host(ms: 90_000))
        #expect(padding[.me]?.count == 8_000 && padding[.them]?.count == 16_000)
        #expect(aligner.sampleCount(.them) == 16_000)
    }

    @Test func aPauseBeforeAnyAudioStillAnchorsTheTimeline() {
        var aligner = TrackAligner()
        aligner.pause(hostNanos: Self.base)
        aligner.resume(hostNanos: Self.host(ms: 5_000))
        #expect(aligner.place(Self.hum(0), track: .me, hostNanos: Self.host(ms: 5_000)) == Self.hum(0))
        #expect(aligner.position(hostNanos: Self.host(ms: 6_000)) == 16_000)
    }

    // MARK: Resume after sleep

    @Test func aResumedRecordingContinuesAfterTheExistingSamples() {
        var aligner = TrackAligner(startSample: 48_000)
        #expect(aligner.sampleCount(.me) == 48_000 && aligner.sampleCount(.them) == 48_000)
        #expect(aligner.place(Self.hum(0), track: .them, hostNanos: Self.base) == Self.hum(0))
        let me = aligner.place(Self.hum(1), track: .me, hostNanos: Self.host(ms: 500))
        #expect(me.count == 8_000 + Self.batch)
        #expect(aligner.position(hostNanos: Self.base) == 48_000)
        let padding = aligner.finish(hostNanos: Self.host(ms: 1_000))
        #expect(padding[.them]?.count == 16_000 - Self.batch)
        #expect(aligner.sampleCount(.me) == 64_000)
    }
}

/// Deterministic host-time jitter between -3 and +3 ms.
private struct AlignerJitter {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> Double {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Double(state >> 33) / Double(1 << 31) * 6 - 3
    }
}
