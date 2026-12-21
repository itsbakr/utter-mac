import Foundation

// Speech islands of a meeting chunk and the trimmed time Whisper answers in (SPEC 14.9, NOTETAKER.md 3.2). A chunk
// uploads only its islands: voiced runs with some room tone around them, short pauses kept as they are, long ones
// cut out. Whisper's segment times are in that trimmed time; `meetingMs(uploadSeconds:)` maps them back across the
// removed gaps, so every line lands at the meeting time it was said.

extension TrimMap {
    /// The speech islands of one chunk's VAD frames (20 ms each, the first at meeting sample `startSample`): every
    /// voiced run padded by `padMs` on both sides (never past the chunk's frames), islands less than `keepGapMs`
    /// apart merged with the pause between them kept, longer pauses cut out and replaced by `gapMs` of silence in the
    /// upload. Frames with no voiced frame give an empty map: there is nothing to upload.
    public static func islands(frames: [VADFrame], startSample: Int, padMs: Int = 300, keepGapMs: Int = 1_200,
                               gapMs: Int = 300) -> TrimMap {
        let frameSamples = VoiceActivityDetector.frameSamples
        let gapSamples = max(0, gapMs) * MeetingTimeline.samplesPerMs
        let pad = Self.frameCount(ceilingOf: padMs)
        let keepGap = Self.frameCount(ceilingOf: keepGapMs)
        var islands: [Range<Int>] = []
        var index = 0
        while index < frames.count {
            guard frames[index].voiced else {
                index += 1
                continue
            }
            let runStart = index
            while index < frames.count, frames[index].voiced { index += 1 }
            let padded = max(0, runStart - pad)..<min(frames.count, index + pad)
            if let last = islands.last, padded.lowerBound - last.upperBound < keepGap {
                islands[islands.count - 1] = last.lowerBound..<max(last.upperBound, padded.upperBound)
            } else {
                islands.append(padded)
            }
        }
        let pieces = islands.map { Piece(start: startSample + $0.lowerBound * frameSamples, count: $0.count * frameSamples) }
        return TrimMap(pieces: pieces, gapSamples: gapSamples)
    }

    /// A time in the upload (seconds from its start, as Whisper's segments give it) in meeting milliseconds. A time
    /// inside a piece maps into that piece; a time in the silence between two pieces maps to the nearer edge (the end
    /// of the piece before in the first half, the start of the piece after in the second); times before the upload
    /// or past its end clamp to the first piece's start or the last piece's end.
    public func meetingMs(uploadSeconds: Double) -> Int {
        guard let first = pieces.first, let last = pieces.last else { return 0 }
        guard uploadSeconds.isFinite else { return Self.ms(uploadSeconds > 0 ? last.end : first.start) }
        let position = max(0, uploadSeconds) * Double(MeetingTimeline.sampleRate)
        var cursor = 0.0
        for (index, piece) in pieces.enumerated() {
            let pieceEnd = cursor + Double(piece.count)
            if position < pieceEnd { return Self.ms(Double(piece.start) + position - cursor) }
            guard index + 1 < pieces.count else { break }
            let gap = Double(gapSamples)
            if position < pieceEnd + gap / 2 { return Self.ms(piece.end) }
            if position < pieceEnd + gap { return Self.ms(pieces[index + 1].start) }
            cursor = pieceEnd + gap
        }
        return Self.ms(last.end)
    }

    /// The upload: each piece's samples from `read` (given the piece's meeting-time range), back to back with
    /// `gapSamples` of silence between neighbours. A short read (a file that ends early) is padded with silence and a
    /// long one cut, so the upload always holds `trimmedCount` samples and Whisper's times map back exactly.
    public func upload(_ read: (Range<Int>) throws -> [Int16]) rethrows -> [Int16] {
        var out: [Int16] = []
        out.reserveCapacity(trimmedCount)
        for (index, piece) in pieces.enumerated() {
            if index > 0 { out.append(contentsOf: repeatElement(0, count: gapSamples)) }
            let samples = try read(piece.start..<piece.end)
            out.append(contentsOf: samples.prefix(piece.count))
            if samples.count < piece.count { out.append(contentsOf: repeatElement(0, count: piece.count - samples.count)) }
        }
        return out
    }

    /// Whole 20 ms frames covering `ms`, rounded up.
    private static func frameCount(ceilingOf ms: Int) -> Int {
        let frameMs = MeetingTimeline.ms(fromSample: VoiceActivityDetector.frameSamples)
        return (max(0, ms) + frameMs - 1) / frameMs
    }

    private static func ms(_ sample: Int) -> Int { ms(Double(sample)) }

    /// Rounded to the nearest millisecond: Whisper's centisecond times are not exact in binary.
    private static func ms(_ sample: Double) -> Int {
        Int((sample / Double(MeetingTimeline.samplesPerMs)).rounded())
    }
}
