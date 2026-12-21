import Foundation

/// When a meeting chunk closes (SPEC 14.9, NOTETAKER.md 3.2). Amounts called "voiced" are island audio: the voiced
/// runs with their padding and the short pauses kept between them, which is what Whisper is sent and bills.
public struct MeetingChunkerConfig: Sendable, Equatable {
    /// Island audio a chunk collects before it closes at the next pause.
    public var targetVoicedMs: Int
    /// The target while the meeting window is visible (the app also asks for a healthy budget).
    public var visibleTargetVoicedMs: Int
    /// Island audio at which a chunk closes without a pause, on the quietest 100 ms of the last 2 s.
    public var hardCutVoicedMs: Int
    /// A pause this long closes a chunk that is due; the cut lands halfway into it, as `ChunkPlanner` does.
    public var cutPauseMs: Int
    /// For latency: a chunk this long in wall time closes at the next pause once it holds `wallFlushMinVoicedMs`.
    public var wallFlushMs: Int
    public var wallFlushMinVoicedMs: Int
    /// A chunk this long in wall time closes at the next pause with any voiced audio at all (a sparse track).
    public var wallFlushHardMs: Int

    public init(targetVoicedMs: Int = 60_000, visibleTargetVoicedMs: Int = 30_000, hardCutVoicedMs: Int = 75_000,
                cutPauseMs: Int = 400, wallFlushMs: Int = 90_000, wallFlushMinVoicedMs: Int = 8_000,
                wallFlushHardMs: Int = 180_000) {
        self.targetVoicedMs = targetVoicedMs
        self.visibleTargetVoicedMs = visibleTargetVoicedMs
        self.hardCutVoicedMs = hardCutVoicedMs
        self.cutPauseMs = cutPauseMs
        self.wallFlushMs = wallFlushMs
        self.wallFlushMinVoicedMs = wallFlushMinVoicedMs
        self.wallFlushHardMs = wallFlushHardMs
    }

    /// The longest a chunk stays open, from its first frame to the frame that closes it: it is due by
    /// `wallFlushHardMs`, a pause shorter than `cutPauseMs` can start just then, and with no pause long enough to cut
    /// at, its island audio grows with wall time until the hard cut at `hardCutVoicedMs`. Audio older than this is in
    /// a closed chunk (or was silence): what the summary and the note enhancer wait for before they read a stretch
    /// of the transcript as final.
    public var longestOpenMs: Int { wallFlushHardMs + cutPauseMs + hardCutVoicedMs }

    /// How long after a dictation take ends its held frames can take to reach the chunker: the recorder's hold-back
    /// and its next cycles after the closed mark went out, with room to spare.
    static let takeReleaseMs = 5_000

    /// The recorder closes a take that still has no end after 20 minutes of wall time (`MeetingRecorder`), and the
    /// meeting's time never runs ahead of wall time: a `dictated` mark without an end has ended by this long after
    /// its start, a minute later than the recorder for its housekeeping.
    static let openTakeLimitMs = 21 * 60_000

    /// How far into the meeting a track's frames have reached its chunker once `recordedMs` is recorded, which is
    /// where `longestOpenMs` counts from. The recorder holds the mic's frames from the start of a dictation take
    /// until the take ends, then lets them go together (the take's span unvoiced) soon after its closed mark: while
    /// a `dictated` mark is open (at most `openTakeLimitMs`), and for `takeReleaseMs` after its end, the Me chunker
    /// may have seen nothing past its start, so a chunk open when the take began stays open as long as the take.
    static func framesReachedMs(_ track: Track, recordedMs: Int, marks: [MeetingMark]) -> Int {
        guard track == .me else { return recordedMs }
        let held = marks.filter { holds($0, at: recordedMs) }
        return min(recordedMs, held.map(\.startMs).min() ?? recordedMs)
    }

    /// The earliest `recordedMs` at which `framesReachedMs` is `ms` or more: `ms`, or later when takes that started
    /// before it hold the mic's frames back.
    static func reachedAt(_ track: Track, ms: Int, marks: [MeetingMark]) -> Int {
        guard track == .me else { return ms }
        var at = ms
        while let release = marks.filter({ $0.startMs < ms && holds($0, at: at) }).map(released).max() { at = release }
        return at
    }

    /// The mark is a dictation take whose frames the recorder still holds at `recordedMs`.
    private static func holds(_ mark: MeetingMark, at recordedMs: Int) -> Bool {
        mark.kind == .dictated && mark.track != .them && released(mark) > recordedMs
    }

    /// When the recorder has let the take's frames go.
    private static func released(_ mark: MeetingMark) -> Int {
        (mark.endMs ?? mark.startMs + openTakeLimitMs) + takeReleaseMs
    }
}

/// Cuts one track into chunks by voiced time, not wall time (SPEC 14.9, NOTETAKER.md 3.2), so a sparse track sends
/// few requests and a busy one sends about 60 s of speech each. A chunk closes at the first pause of at least 400 ms
/// once its island audio reaches the target (60 s, 30 s while the meeting window shows), at 75 s of island audio on
/// the quietest 100 ms of the last 2 s, after 90 s of wall time holding 8 s of islands or 180 s holding any voice
/// (both at the next pause), and at `flush()` (pause and stop) with whatever it holds.
///
/// Silence before a chunk's first voiced frame is dropped as it arrives (300 ms are kept for padding), so chunks
/// start near speech and a silent stretch makes no chunk at all. Every chunk it returns holds voiced audio and a
/// `TrimMap.islands` map of it, with status `pending`. Decisions are made frame by frame, so how the frames are
/// batched never changes the chunks: `plan` on the files gives what streaming gave.
public struct MeetingChunker: Sendable {
    public let meetingID: MeetingID
    public let track: Track
    public let config: MeetingChunkerConfig
    /// The 30 s target while the meeting window shows. The app clears it when the budget is tight.
    public var windowVisible = false

    /// Meeting sample of `frames[0]`; nil before the first batch.
    private var start: Int?
    /// The open chunk's frames.
    private var frames: [VADFrame] = []
    private var meter = IslandMeter()
    private var voicedFrames = 0
    /// Index in `frames` of the current unvoiced run.
    private var pauseStart: Int?
    /// Index in `frames` where the chunk became due: from there a long enough pause closes it.
    private var dueFrom: Int?

    private static let frameSamples = VoiceActivityDetector.frameSamples
    private static let frameMs = MeetingTimeline.ms(fromSample: VoiceActivityDetector.frameSamples)

    public init(meetingID: MeetingID, track: Track, config: MeetingChunkerConfig = .init()) {
        self.meetingID = meetingID
        self.track = track
        self.config = config
    }

    /// Feeds one batch of the track's frames and returns the chunks it closed. Batches follow each other on the
    /// meeting timeline; a batch that leaves a hole closes the open chunk first and starts again at its own start,
    /// and frames already seen are skipped. Batches of the other track are ignored.
    public mutating func append(_ batch: TrackVADBatch) -> [ChunkJob] {
        guard batch.track == track else { return [] }
        var jobs: [ChunkJob] = []
        var incoming = batch.frames[...]
        var batchStart = batch.startSample
        if let expected = nextSample, batchStart != expected {
            if batchStart < expected {
                let seen = (expected - batchStart + Self.frameSamples - 1) / Self.frameSamples
                incoming = incoming.dropFirst(seen)
                batchStart += seen * Self.frameSamples
            }
            if batchStart != expected, !incoming.isEmpty {
                if let job = flush() { jobs.append(job) }
                reset(at: batchStart)
            }
        } else if start == nil {
            reset(at: batchStart)
        }
        var queue = Array(incoming)
        var index = 0
        while index < queue.count {
            let frame = queue[index]
            index += 1
            guard let (job, rest) = step(frame) else { continue }
            jobs.append(job)
            // The frames after the cut belong to the next chunk: feed them again.
            queue = rest + queue[index...]
            index = 0
        }
        return jobs
    }

    /// Closes the open chunk (at pause and at stop). Nil when it holds no voiced frame. The next batch continues
    /// the timeline where this chunk ended.
    public mutating func flush() -> ChunkJob? {
        guard let start else { return nil }
        let job = voicedFrames > 0 ? makeJob(count: frames.count) : nil
        reset(at: start + frames.count * Self.frameSamples)
        return job
    }

    /// Plans a track's chunks from its PCM file (crash recovery, replay): the meeting VAD over the samples from
    /// `fromSample` to the end of the file, chunked as `append` would, then flushed. `silenced` ranges (dictated
    /// spans) read as silence, as the recorder marks their frames unvoiced; for a mark a crash left open, pass
    /// `sampleRange(openEnd:)` with the file's length, so it runs to the end. Throws when the file cannot be read.
    public static func plan(meetingID: MeetingID, track: Track, reader: MeetingPCMReader, fromSample: Int,
                            config: MeetingChunkerConfig = .init(), silenced: [Range<Int>] = []) throws -> [ChunkJob] {
        let total = reader.sampleCount(meetingID, track)
        let block = 10 * MeetingTimeline.sampleRate
        var detector = VoiceActivityDetector(absoluteThreshold: VoiceActivityDetector.meetingAbsoluteThreshold)
        var chunker = MeetingChunker(meetingID: meetingID, track: track, config: config)
        var jobs: [ChunkJob] = []
        var position = max(0, fromSample)
        var frameStart = position
        while position < total {
            let end = min(total, position + block)
            let samples = try reader.read(meetingID, track, range: position..<end, silenced: silenced)
            guard !samples.isEmpty else { break }
            let frames = detector.feed(samples[...])
            if !frames.isEmpty {
                jobs += chunker.append(TrackVADBatch(track: track, startSample: frameStart, frames: frames))
                frameStart += frames.count * Self.frameSamples
            }
            position += samples.count
        }
        if let last = chunker.flush() { jobs.append(last) }
        return jobs
    }

    // MARK: - One frame

    /// The sample after the last frame seen; nil before the first batch.
    private var nextSample: Int? { start.map { $0 + frames.count * Self.frameSamples } }

    /// Adds one frame; on a cut, returns the closed chunk and the frames after the cut (the open chunk is then
    /// empty and starts at the cut).
    private mutating func step(_ frame: VADFrame) -> (ChunkJob, [VADFrame])? {
        frames.append(frame)
        meter.add(voiced: frame.voiced)
        let index = frames.count - 1
        if frame.voiced {
            voicedFrames += 1
            pauseStart = nil
        } else if pauseStart == nil {
            pauseStart = index
        }
        guard voicedFrames > 0 else {
            dropLeadingSilence()
            return nil
        }
        let islandMs = MeetingTimeline.ms(fromSample: meter.samples)
        if dueFrom == nil, isDue(islandMs: islandMs, wallMs: frames.count * Self.frameMs) { dueFrom = index }
        let pauseFrames = max(1, (config.cutPauseMs + Self.frameMs - 1) / Self.frameMs)
        if let dueFrom, let pauseStart {
            let from = max(pauseStart, dueFrom)
            if index - from + 1 >= pauseFrames { return cut(at: from + pauseFrames / 2) }
        }
        if islandMs >= config.hardCutVoicedMs { return cut(at: quietestWindowCentre()) }
        return nil
    }

    private func isDue(islandMs: Int, wallMs: Int) -> Bool {
        let target = windowVisible ? config.visibleTargetVoicedMs : config.targetVoicedMs
        return islandMs >= target
            || (wallMs >= config.wallFlushMs && islandMs >= config.wallFlushMinVoicedMs)
            || wallMs >= config.wallFlushHardMs
    }

    /// Before the first voiced frame only the padding `TrimMap.islands` can use is worth keeping.
    private mutating func dropLeadingSilence() {
        let keep = IslandMeter.padFrames
        guard frames.count > keep, let start else { return }
        let drop = frames.count - keep
        frames.removeFirst(drop)
        self.start = start + drop * Self.frameSamples
        meter = IslandMeter()
        for _ in frames { meter.add(voiced: false) }
        pauseStart = 0
    }

    private mutating func cut(at index: Int) -> (ChunkJob, [VADFrame]) {
        let index = min(max(1, index), frames.count)
        let job = makeJob(count: index)
        let rest = Array(frames[index...])
        reset(at: (start ?? 0) + index * Self.frameSamples)
        return (job, rest)
    }

    /// Centre of the quietest 100 ms window among the last 2 s of frames, the earliest on a tie (`ChunkPlanner`'s
    /// hard cut).
    private func quietestWindowCentre() -> Int {
        let window = ChunkPlanner.quietWindowFrames
        let first = max(0, frames.count - ChunkPlanner.hardCutSearchFrames)
        guard frames.count - first >= window else { return frames.count }
        let power = frames[first...].map { pow(10, $0.rmsDBFS / 10) }
        var best = Float.infinity
        var bestStart = 0
        for start in 0...(power.count - window) {
            let sum = power[start..<(start + window)].reduce(0, +)
            if sum < best {
                best = sum
                bestStart = start
            }
        }
        return first + bestStart + window / 2
    }

    private func makeJob(count: Int) -> ChunkJob {
        let start = start ?? 0
        let kept = Array(frames[0..<count])
        let voiced = kept.lazy.filter(\.voiced).count
        return ChunkJob(meetingID: meetingID, track: track, startSample: start,
                        endSample: start + count * Self.frameSamples,
                        trimMap: .islands(frames: kept, startSample: start), voicedMs: voiced * Self.frameMs)
    }

    private mutating func reset(at sample: Int) {
        start = sample
        frames.removeAll(keepingCapacity: true)
        meter = IslandMeter()
        voicedFrames = 0
        pauseStart = nil
        dueFrom = nil
    }
}

extension MeetingChunker {
    /// The upload length `TrimMap.islands` (default padding and gaps) gives the frames added so far, kept up to date
    /// frame by frame so the chunker can tell when a chunk reaches its target without rebuilding the map.
    private struct IslandMeter: Sendable, Equatable {
        static let padFrames = 15        // 300 ms
        static let keepGapFrames = 60    // pauses under 1.2 s are kept
        static let gapSamples = 4_800    // 300 ms of silence between islands

        /// Upload samples of the islands already closed, the silence after each included.
        private var closed = 0
        /// First frame of the open island.
        private var islandStart: Int?
        /// The frame after the last voiced frame.
        private var voicedEnd = 0
        /// Frames added.
        private(set) var count = 0

        mutating func add(voiced: Bool) {
            let index = count
            count += 1
            guard voiced else { return }
            if let islandStart {
                let paddedEnd = voicedEnd + Self.padFrames
                let paddedStart = index - Self.padFrames
                if paddedStart - paddedEnd >= Self.keepGapFrames {
                    closed += (paddedEnd - islandStart) * VoiceActivityDetector.frameSamples + Self.gapSamples
                    self.islandStart = paddedStart
                }
            } else {
                islandStart = max(0, index - Self.padFrames)
            }
            voicedEnd = index + 1
        }

        /// Samples the upload of the frames so far would hold.
        var samples: Int {
            guard let islandStart else { return closed }
            return closed + (min(voicedEnd + Self.padFrames, count) - islandStart) * VoiceActivityDetector.frameSamples
        }
    }
}
