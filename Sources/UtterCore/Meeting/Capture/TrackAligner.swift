// Adapted from SystemAudioKit `Sources/SystemAudioKit/AlignedTrackWriter.swift` at f3c7693 (MIT, Copyright (c) 2026
// Lukasz Piera): the 80 ms gap tolerance, silence up to the host-time position of a late buffer, and padding every
// track to the stop time. Changed to a pure value type over 16 kHz Int16 samples that drops overlap from clock
// drift as well, keeps pauses off the timeline and leaves file IO to the recorder.

import Foundation

/// Places each source's samples on the meeting timeline by host time (nanoseconds): pads gaps over 80 ms with
/// silence, drops overlap from drift, pads both tracks to the stop time; pause writes nothing (NOTETAKER.md 2.5,
/// SPEC 14.7).
///
/// Meeting time 0 (or `startSample` when a recording resumes after sleep) is the host time of the first buffer from
/// either source. Every later batch is compared with the position its host time maps to: a source more than
/// `lateThresholdMs` behind (a tap that stopped delivering, a device switch) gets silence first, so its samples land
/// where they belong; a source more than the threshold ahead (its clock drifting faster than the host clock, about
/// 70 ms an hour at 20 ppm) loses the overlap. Differences under the threshold are scheduling jitter and are ignored,
/// so a steady source is written sample for sample. Pauses are not on the timeline: the position at the pause is
/// where the next batch after `resume` continues, and audio captured while paused is never placed.
///
/// `hostNanos` is the host time of the batch's first sample, in nanoseconds of the host clock (both sources use the
/// same clock). An empty batch places nothing, but it still pads a track that has fallen behind `hostNanos`, which is
/// how a silent or missing source keeps its file in step. Each call returns exactly what to append to the track's
/// file; `sampleCount` is the file length so far.
public struct TrackAligner: Sendable {
    /// Lateness or overlap (in samples) that is treated as jitter.
    public let lateThresholdSamples: Int
    /// The timeline position of the first buffer: 0 for a new recording, the existing length after sleep.
    public let startSample: Int
    public private(set) var isPaused = false
    public private(set) var isFinished = false

    private var segments: [Segment] = []
    private var written: [Track: Int]
    /// Tracks still shedding an overlap that was larger than their last batch.
    private var dropping: Set<Track> = []

    /// One stretch of recording between a start or resume and the next pause.
    private struct Segment: Sendable {
        var hostStart: UInt64
        var sampleStart: Int
        /// The pause that ended this stretch; nil while recording.
        var hostEnd: UInt64?
    }

    public init(lateThresholdMs: Int = 80, startSample: Int = 0) {
        lateThresholdSamples = max(0, lateThresholdMs) * MeetingTimeline.samplesPerMs
        self.startSample = max(0, startSample)
        written = [.me: self.startSample, .them: self.startSample]
    }

    /// Whether meeting time has been tied to a host time yet (the first buffer, or `anchor`).
    public var hasOrigin: Bool { !segments.isEmpty }

    /// Samples written to the track so far, padding included.
    public func sampleCount(_ track: Track) -> Int { written[track] ?? startSample }

    /// Ties meeting time to `hostNanos` when no source has delivered yet, so a recording whose sources never start
    /// still advances. Does nothing once the timeline has an origin.
    public mutating func anchor(hostNanos: UInt64) {
        guard segments.isEmpty, !isFinished else { return }
        segments = [Segment(hostStart: hostNanos, sampleStart: startSample, hostEnd: isPaused ? hostNanos : nil)]
    }

    /// The timeline sample a host time maps to: pauses are skipped, a time inside a pause maps to the pause's
    /// position, and a time before the origin maps before `startSample`. Nil until the timeline has an origin.
    public func position(hostNanos: UInt64) -> Int? {
        guard let first = segments.first else { return nil }
        if hostNanos < first.hostStart { return first.sampleStart - Self.samples(first.hostStart - hostNanos) }
        for segment in segments.reversed() where hostNanos >= segment.hostStart {
            let end = segment.hostEnd.map { min(hostNanos, $0) } ?? hostNanos
            return segment.sampleStart + Self.samples(end - segment.hostStart)
        }
        return first.sampleStart
    }

    /// The samples to append for a batch whose first sample was captured at `hostNanos`: silence then the batch when
    /// the track is late, the batch without its overlap when the track is ahead, otherwise the batch as is. Nothing
    /// while paused or after `finish`.
    public mutating func place(_ samples: [Int16], track: Track, hostNanos: UInt64) -> [Int16] {
        guard !isPaused, !isFinished else { return [] }
        if segments.isEmpty {
            guard !samples.isEmpty else { return [] }
            anchor(hostNanos: hostNanos)
        }
        let current = segments[segments.count - 1]
        var input = samples[...]
        var host = hostNanos
        if segments.count > 1, host < current.hostStart {
            // Captured before the last resume, so while paused: never recorded.
            let skip = Self.samples(current.hostStart - host)
            guard skip < input.count else { return [] }
            input = input.dropFirst(skip)
            host = current.hostStart
        }
        let expected = host >= current.hostStart
            ? current.sampleStart + Self.samples(host - current.hostStart)
            : current.sampleStart - Self.samples(current.hostStart - host)
        let count = sampleCount(track)
        let gap = expected - count
        if gap > lateThresholdSamples {
            dropping.remove(track)
            var out = [Int16](repeating: 0, count: gap)
            out.append(contentsOf: input)
            written[track] = count + out.count
            return out
        }
        guard !input.isEmpty else { return [] }
        if gap < -lateThresholdSamples || (gap < 0 && dropping.contains(track)) {
            // The whole overlap goes, over several batches when one is shorter, so the track ends up back on its
            // host-time position instead of just inside the threshold.
            let drop = min(input.count, -gap)
            if drop < -gap { dropping.insert(track) } else { dropping.remove(track) }
            let out = Array(input.dropFirst(drop))
            written[track] = count + out.count
            return out
        }
        dropping.remove(track)
        written[track] = count + input.count
        return Array(input)
    }

    /// Stops the timeline at `hostNanos`: `place` writes nothing until `resume`.
    public mutating func pause(hostNanos: UInt64) {
        guard !isPaused, !isFinished else { return }
        if segments.isEmpty { anchor(hostNanos: hostNanos) }
        let last = segments.count - 1
        segments[last].hostEnd = max(hostNanos, segments[last].hostStart)
        isPaused = true
    }

    /// Continues the timeline at the pause's position; batches captured before `hostNanos` are dropped.
    public mutating func resume(hostNanos: UInt64) {
        guard isPaused, !isFinished else { return }
        isPaused = false
        dropping.removeAll()
        guard let last = segments.last, let pausedAt = last.hostEnd else { return }
        let position = last.sampleStart + Self.samples(pausedAt - last.hostStart)
        segments.append(Segment(hostStart: max(hostNanos, pausedAt), sampleStart: position, hostEnd: nil))
    }

    /// Ends the timeline at `hostNanos` (the pause's position when paused) and returns the silence each track still
    /// needs so both end together: at the stop time, or at the longer track when one already reaches past it. Both
    /// tracks are present in the result; later calls return nothing.
    public mutating func finish(hostNanos: UInt64) -> [Track: [Int16]] {
        guard !isFinished else { return [:] }
        isFinished = true
        let stop = max(startSample, position(hostNanos: hostNanos) ?? startSample)
        let end = max(stop, written.values.max() ?? startSample)
        var padding: [Track: [Int16]] = [:]
        for track in Track.allCases {
            let need = end - sampleCount(track)
            padding[track] = need > 0 ? [Int16](repeating: 0, count: need) : []
            written[track] = end
        }
        return padding
    }

    /// Nanoseconds to 16 kHz samples, rounded to the nearest sample.
    static func samples(_ nanos: UInt64) -> Int {
        let bounded = min(nanos, 1 << 50)   // about 13 days, far past any meeting; keeps the product in range
        return Int((bounded * UInt64(MeetingTimeline.samplesPerMs) + 500_000) / 1_000_000)
    }
}
