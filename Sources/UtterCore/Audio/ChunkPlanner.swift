import Foundation

/// Decides progressive cut points: first pause of at least 400 ms after 25 s of chunk audio,
/// else a hard cut at 40 s on the quietest 100 ms window of the last 2 s.
///
/// A pause cut lands 200 ms into the pause (the middle of its first 400 ms), so it is known as soon as
/// the pause qualifies. A pause that began before the 25 s mark counts from the mark.
public struct ChunkPlanner: Sendable {
    public static let minChunkFrames = 1_250       // 25 s
    public static let maxChunkFrames = 2_000       // 40 s
    public static let pauseFrames = 20             // 400 ms
    public static let hardCutSearchFrames = 100    // 2 s
    public static let quietWindowFrames = 5        // 100 ms

    private var index = 0
    private var chunkStart = 0
    private var pauseStart: Int?
    /// Linear power of the most recent frames, oldest first; at most `hardCutSearchFrames`.
    private var recentPower: [Float] = []

    public init() { recentPower.reserveCapacity(Self.hardCutSearchFrames + 1) }

    /// Feed frames as they arrive; returns frame indexes (from the start of the take) where a cut should happen.
    public mutating func feed(_ frames: [VADFrame]) -> [Int] {
        var cuts: [Int] = []
        for frame in frames {
            if let cut = step(frame) { cuts.append(cut) }
        }
        return cuts
    }

    private mutating func step(_ frame: VADFrame) -> Int? {
        let i = index
        index += 1
        recentPower.append(pow(10, frame.rmsDBFS / 10))
        if recentPower.count > Self.hardCutSearchFrames { recentPower.removeFirst() }

        if frame.voiced {
            pauseStart = nil
        } else if pauseStart == nil {
            pauseStart = i
        }

        if let pauseStart {
            let eligible = max(pauseStart, chunkStart + Self.minChunkFrames)
            if i - eligible + 1 >= Self.pauseFrames {
                return cut(at: eligible + Self.pauseFrames / 2)
            }
        }
        if i - chunkStart + 1 >= Self.maxChunkFrames {
            return cut(at: quietestWindowCentre(endingAt: i))
        }
        return nil
    }

    private mutating func cut(at frame: Int) -> Int {
        chunkStart = frame
        return frame
    }

    private func quietestWindowCentre(endingAt last: Int) -> Int {
        let window = Self.quietWindowFrames
        let firstIndex = last - recentPower.count + 1
        guard recentPower.count >= window else { return last + 1 }
        var best = Float.infinity
        var bestStart = 0
        for start in 0...(recentPower.count - window) {
            let sum = recentPower[start..<(start + window)].reduce(0, +)
            if sum < best {
                best = sum
                bestStart = start
            }
        }
        return firstIndex + bestStart + window / 2
    }

    /// Offline planning for retries and yapnip-cli: sample offsets of the cuts.
    public static func plan(_ audio: PCMAudio) -> [Int] {
        var planner = ChunkPlanner()
        return planner.feed(VoiceActivityDetector.analyze(audio)).map { $0 * VoiceActivityDetector.frameSamples }
    }
}
