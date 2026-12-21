import Foundation

public enum SilenceTrimmer {
    static let paddingSamples = 2_400          // 150 ms
    static let longPauseFrames = 75            // 1.5 s
    static let keptPauseSideFrames = 15        // 0.3 s on each side, 0.6 s in total

    /// Trims leading and trailing silence (keeping 150 ms of padding) and shortens pauses over 1.5 s to 0.6 s.
    /// Returns empty audio when no frame is voiced, so callers can skip the upload.
    /// `frames` must come from `VoiceActivityDetector` over the same samples.
    public static func trim(_ audio: PCMAudio, frames: [VADFrame]) -> PCMAudio {
        let samples = audio.samples
        let frameSamples = VoiceActivityDetector.frameSamples
        guard let first = frames.firstIndex(where: \.voiced),
              let last = frames.lastIndex(where: \.voiced) else { return PCMAudio() }

        let start = min(samples.count, max(0, first * frameSamples - paddingSamples))
        let end = min(samples.count, (last + 1) * frameSamples + paddingSamples)
        guard start < end else { return PCMAudio() }

        var out: [Int16] = []
        out.reserveCapacity(end - start)
        var cursor = start
        var index = first
        while index <= last {
            guard !frames[index].voiced else { index += 1; continue }
            let pauseStart = index
            while index <= last, !frames[index].voiced { index += 1 }
            guard index - pauseStart > longPauseFrames else { continue }
            let cutFrom = min(end, (pauseStart + keptPauseSideFrames) * frameSamples)
            let cutTo = min(end, (index - keptPauseSideFrames) * frameSamples)
            if cutFrom > cursor { out.append(contentsOf: samples[cursor..<cutFrom]) }
            cursor = max(cursor, cutTo)
        }
        if cursor < end { out.append(contentsOf: samples[cursor..<end]) }
        return PCMAudio(samples: out)
    }
}
