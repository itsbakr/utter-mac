import Foundation

/// Per track: meeting-threshold VAD, levels about 15 times a second, and frames forced unvoiced in dictated or
/// muted spans, as `TrackVADBatch` values (NOTETAKER.md 2.4 and 2.5, SPEC 14.6).
///
/// The recorder feeds it exactly what it appends to the track's file, padding included and in order, so the frames
/// match what `MeetingChunker.plan` finds when it reads the file back after a crash. Frames are the detector's 20 ms
/// frames on the meeting timeline: the first starts at the first `startSample` fed, and a trailing partial frame
/// waits for the next call. A call whose `startSample` does not follow on from the previous one starts a new frame
/// grid with a fresh detector.
///
/// The threshold is the meeting one (-62 dBFS): a call app's voice processing can leave the raw mic about 29 dB
/// quieter than dictation hears it. A frame that overlaps any `unvoiced` range (meeting-time samples) is reported
/// unvoiced with its level kept, and never counts toward `voicedMs`. Levels are the loudest frame since the last
/// level on `MeetingLevelScale`, one every 1/15 s of audio; a call that covers several returns the latest.
public struct MeetingTrackProcessor: Sendable {
    /// Levels per second of audio.
    public static let levelsPerSecond = 15

    public let track: Track
    /// Voiced time so far, after forced spans.
    public private(set) var voicedMs = 0

    private let threshold: Float
    private var detector: VoiceActivityDetector
    /// The sample after the last one fed; nil before the first call.
    private var fedUntil: Int?
    /// Where the detector's next frame starts on the timeline.
    private var frameStart = 0
    /// Audio since the last level, in 1/150 s: a frame adds 3, a level is due at 10 (exactly 15 a second).
    private var levelPhase = 0
    private var levelPeakDBFS: Float = -120

    private static let phasePerFrame = 3
    private static let phasePerLevel = 10
    private static let frameMs = MeetingTimeline.ms(fromSample: VoiceActivityDetector.frameSamples)

    public init(track: Track, absoluteThreshold: Float = VoiceActivityDetector.meetingAbsoluteThreshold) {
        self.track = track
        threshold = absoluteThreshold
        detector = VoiceActivityDetector(absoluteThreshold: absoluteThreshold)
    }

    /// The timeline sample where the next frame will start.
    public var nextFrameStart: Int { frameStart }

    public mutating func process(_ samples: [Int16], startSample: Int, unvoiced: [Range<Int>])
        -> (batch: TrackVADBatch, level: Float?) {
        if fedUntil != startSample {
            if fedUntil != nil { detector = VoiceActivityDetector(absoluteThreshold: threshold) }
            frameStart = startSample
        }
        fedUntil = startSample + samples.count
        var frames = detector.feed(samples[...])
        let batchStart = frameStart
        let size = VoiceActivityDetector.frameSamples
        var level: Float?
        for index in frames.indices {
            let start = batchStart + index * size
            if frames[index].voiced, Self.overlaps(start..<(start + size), unvoiced) { frames[index].voiced = false }
            if frames[index].voiced { voicedMs += Self.frameMs }
            levelPeakDBFS = max(levelPeakDBFS, frames[index].rmsDBFS)
            levelPhase += Self.phasePerFrame
            if levelPhase >= Self.phasePerLevel {
                levelPhase -= Self.phasePerLevel
                level = MeetingLevelScale.level(dBFS: levelPeakDBFS)
                levelPeakDBFS = -120
            }
        }
        frameStart += frames.count * size
        return (TrackVADBatch(track: track, startSample: batchStart, frames: frames), level)
    }

    /// Whether `frame` shares at least one sample with any of `spans`.
    public static func overlaps(_ frame: Range<Int>, _ spans: [Range<Int>]) -> Bool {
        spans.contains { !$0.isEmpty && $0.lowerBound < frame.upperBound && frame.lowerBound < $0.upperBound }
    }
}
