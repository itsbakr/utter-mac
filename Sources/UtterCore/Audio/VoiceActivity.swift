import Foundation

/// Streaming energy VAD over 20 ms frames (320 samples) with an adaptive noise floor.
///
/// A frame is voiced above `max(floor + 10, -55)` dBFS, with 100 ms hangover. The floor starts at -60 dBFS, drops
/// at once to anything quieter and rises 0.05 dB per frame, clamped to -80...-45 dBFS. Meetings pass -62 dBFS
/// (`meetingAbsoluteThreshold`) instead of -55: a call app's voice processing can leave the raw mic much quieter.
/// The following refinements keep pauses and quiet rooms from being mistaken for speech.
/// - The floor follows the average power of the last 100 ms, not single frames, whose random dips
///   put it several dB under the real room level.
/// - For the first 300 ms of sound it rises 1 dB per frame, so it settles on the room before the
///   0.25 s voiced check can be fooled. Speech that starts in that window stays voiced: the threshold
///   never passes -35 dBFS, and the floor falls back at the first gap between words.
/// - Frames under -70 dBFS never move the floor or count toward those 300 ms. After start the mic
///   delivers about 160 ms of near silence and a ramp (-87, -63 dBFS) that would otherwise pin the
///   floor near -80 and turn every room into speech.
/// - The floor stops at -45 dBFS: background as loud as the voice (cafe, TV) keeps everything voiced,
///   so trimming never removes words.
public struct VoiceActivityDetector: Sendable {
    public static let frameSamples = 320
    public static let frameDuration: TimeInterval = 0.02
    static let initialFloor: Float = -60
    static let floorRange: ClosedRange<Float> = -80 ... -45
    static let floorRisePerFrame: Float = 0.05
    static let settleFrames = 15
    static let settleRisePerFrame: Float = 1
    static let marginDB: Float = 10
    /// Dictation's lowest voiced level.
    public static let absoluteThreshold: Float = -55
    /// The meeting recorder's lowest voiced level (SPEC 14.6).
    public static let meetingAbsoluteThreshold: Float = -62
    static let belowRoom: Float = -70
    static let hangoverFrames = 5
    static let floorWindow = 5

    private var pending: [Int16] = []
    private var floor = initialFloor
    private var hangover = 0
    private var recentPower: [Float] = []
    private var recentIndex = 0
    private var acousticFrames = 0
    private let threshold: Float

    public init(absoluteThreshold: Float = VoiceActivityDetector.absoluteThreshold) {
        threshold = absoluteThreshold
        pending.reserveCapacity(Self.frameSamples)
    }

    /// Feed any number of samples; returns the frames completed by them.
    public mutating func feed(_ samples: ArraySlice<Int16>) -> [VADFrame] {
        var frames: [VADFrame] = []
        frames.reserveCapacity((pending.count + samples.count) / Self.frameSamples)
        var rest = samples
        if !pending.isEmpty {
            let need = Self.frameSamples - pending.count
            pending.append(contentsOf: rest.prefix(need))
            rest = rest.dropFirst(need)
            guard pending.count == Self.frameSamples else { return frames }
            frames.append(classify(pending[...]))
            pending.removeAll(keepingCapacity: true)
        }
        while rest.count >= Self.frameSamples {
            frames.append(classify(rest.prefix(Self.frameSamples)))
            rest = rest.dropFirst(Self.frameSamples)
        }
        pending.append(contentsOf: rest)
        return frames
    }

    private mutating func classify(_ frame: ArraySlice<Int16>) -> VADFrame {
        let db = Self.rmsDBFS(frame)
        let voiced: Bool
        if db > max(floor + Self.marginDB, threshold) {
            hangover = Self.hangoverFrames
            voiced = true
        } else if hangover > 0 {
            hangover -= 1
            voiced = true
        } else {
            voiced = false
        }
        if db >= Self.belowRoom {
            acousticFrames += 1
            let level = smoothedLevel(adding: db)
            let rise = acousticFrames <= Self.settleFrames ? Self.settleRisePerFrame : Self.floorRisePerFrame
            floor = level < floor ? level : floor + rise
            floor = min(max(floor, Self.floorRange.lowerBound), Self.floorRange.upperBound)
        }
        return VADFrame(rmsDBFS: db, voiced: voiced)
    }

    /// Average power of the last `floorWindow` acoustic frames, in dBFS.
    private mutating func smoothedLevel(adding db: Float) -> Float {
        let power = pow(10, db / 10)
        if recentPower.count < Self.floorWindow {
            recentPower.append(power)
        } else {
            recentPower[recentIndex] = power
            recentIndex = (recentIndex + 1) % Self.floorWindow
        }
        let mean = recentPower.reduce(0, +) / Float(recentPower.count)
        return 10 * log10(mean)
    }

    /// Whole-buffer analysis with a fresh detector. A trailing partial frame is ignored.
    public static func analyze(_ audio: PCMAudio,
                               absoluteThreshold: Float = VoiceActivityDetector.absoluteThreshold) -> [VADFrame] {
        var detector = VoiceActivityDetector(absoluteThreshold: absoluteThreshold)
        return detector.feed(audio.samples[...])
    }

    public static func longestVoicedRun(_ frames: [VADFrame]) -> TimeInterval {
        var tracker = VoicedRunTracker()
        frames.forEach { tracker.add($0) }
        return tracker.longestRun
    }

    public static func voicedDuration(_ frames: [VADFrame]) -> TimeInterval {
        Double(frames.lazy.filter(\.voiced).count) * frameDuration
    }

    /// RMS level of Int16 samples in dBFS; digital silence reports -120.
    public static func rmsDBFS<C: Collection>(_ samples: C) -> Float where C.Element == Int16 {
        guard !samples.isEmpty else { return -120 }
        var sum: Float = 0
        for sample in samples {
            let x = Float(sample)
            sum += x * x
        }
        guard sum > 0 else { return -120 }
        let rms = (sum / Float(samples.count)).squareRoot() / 32_768
        return max(-120, 20 * log10(rms))
    }
}

/// Voiced totals and the longest voiced run, tolerating gaps of up to 60 ms inside a run.
/// Shared by the streaming recorder and `VoiceActivityDetector.longestVoicedRun`.
public struct VoicedRunTracker: Sendable {
    public static let maxGapFrames = 3

    public private(set) var voicedFrames = 0
    public private(set) var longestRunFrames = 0
    private var index = 0
    private var runStart = 0
    private var lastVoiced = -1

    public init() {}

    public mutating func add(_ frame: VADFrame) {
        defer { index += 1 }
        guard frame.voiced else { return }
        voicedFrames += 1
        if lastVoiced < 0 || index - lastVoiced - 1 > Self.maxGapFrames { runStart = index }
        lastVoiced = index
        longestRunFrames = max(longestRunFrames, index - runStart + 1)
    }

    public var voicedDuration: TimeInterval { Double(voicedFrames) * VoiceActivityDetector.frameDuration }
    public var longestRun: TimeInterval { Double(longestRunFrames) * VoiceActivityDetector.frameDuration }
}
