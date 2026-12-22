import Foundation

// What `yapnip-cli meeting replay` and `meeting summarize` report: every Groq call, the chunks, the transcript with
// each line's lag, a check against the turn times of a synthetic meeting, and the summary. The tool fills these
// values; their text and JSON forms live here so they can be tested.

// MARK: - Calls

/// One Groq call as the meeting commands print it. Never holds audio, prompts or answers.
public struct MeetingCliCall: Codable, Sendable, Equatable {
    public enum Service: String, Codable, Sendable { case whisper, chat }

    public var service: Service
    public var model: String
    /// The meeting prompt a chat call used ("final_summary"), when known.
    public var prompt: String?
    /// A chat call that asked for a JSON object; false for the plain Markdown retry.
    public var json: Bool?
    /// Seconds of audio a Whisper call sent.
    public var audioSeconds: Double?
    /// What Groq bills for a Whisper call that went through: at least 10 s.
    public var billedSeconds: Double?
    public var promptTokens: Int?
    public var completionTokens: Int?
    /// "ok", "ok, cut off", "429, retry after 12 s", "timeout".
    public var status: String
    public var ok: Bool
    /// Request to answer, milliseconds.
    public var ms: Int

    public init(service: Service, model: String, prompt: String? = nil, json: Bool? = nil, audioSeconds: Double? = nil,
                billedSeconds: Double? = nil, promptTokens: Int? = nil, completionTokens: Int? = nil, status: String,
                ok: Bool, ms: Int) {
        self.service = service
        self.model = model
        self.prompt = prompt
        self.json = json
        self.audioSeconds = audioSeconds
        self.billedSeconds = billedSeconds
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
        self.status = status
        self.ok = ok
        self.ms = ms
    }

    /// A failed call's status: the HTTP status or the kind of failure, never Groq's message.
    public static func status(for error: any Error) -> String {
        if error is CancellationError { return "cancelled" }
        guard let error = error as? GroqError else { return "failed" }
        switch error {
        case .rateLimited(let retryAfter?): return "429, retry after \(MeetingCliText.number(retryAfter)) s"
        case .rateLimited(nil): return "429"
        case .unauthorized: return "401, key rejected"
        case .missingKey: return "no key"
        case .badRequest(let status, _), .server(let status): return "HTTP \(status)"
        case .invalidPrompt: return "invalid prompt"
        case .timeout: return "timeout"
        case .offline: return "offline"
        case .transport: return "network error"
        case .cancelled: return "cancelled"
        case .decoding: return "unreadable answer"
        }
    }

    /// "whisper  whisper-large-v3     31.2 s audio, billed 31.2 s    ok  1,204 ms".
    public var line: String {
        typealias T = MeetingCliText
        var detail: [String] = []
        switch service {
        case .whisper:
            if let audioSeconds { detail.append(T.number(audioSeconds) + " s audio") }
            if let billedSeconds { detail.append("billed " + T.number(billedSeconds) + " s") }
        case .chat:
            if let prompt { detail.append(prompt) }
            if let json { detail.append(json ? "json" : "markdown") }
            if let promptTokens, let completionTokens {
                detail.append(T.grouped(promptTokens) + " + " + T.grouped(completionTokens) + " tokens")
            }
        }
        return T.pad(service.rawValue, 9) + T.pad(model, 24) + T.pad(detail.joined(separator: ", "), 42) + status
            + "  " + T.grouped(ms) + " ms"
    }

    public struct Totals: Codable, Sendable, Equatable {
        public var whisper: Int
        public var chat: Int
        /// Billed seconds of the Whisper calls that went through.
        public var billedSeconds: Double
        public var tokens: Int

        public init(whisper: Int = 0, chat: Int = 0, billedSeconds: Double = 0, tokens: Int = 0) {
            self.whisper = whisper
            self.chat = chat
            self.billedSeconds = billedSeconds
            self.tokens = tokens
        }

        public var calls: Int { whisper + chat }
    }

    public static func totals(_ calls: [MeetingCliCall]) -> Totals {
        calls.reduce(into: Totals()) { totals, call in
            switch call.service {
            case .whisper:
                totals.whisper += 1
                totals.billedSeconds += call.billedSeconds ?? 0
            case .chat:
                totals.chat += 1
                totals.tokens += (call.promptTokens ?? 0) + (call.completionTokens ?? 0)
            }
        }
    }

    /// "Groq calls: 6 Whisper (billed 182.4 s), 2 chat (3,402 tokens), 8 of --max-calls 14".
    public static func totalsLine(_ calls: [MeetingCliCall], maxCalls: Int) -> String {
        let totals = totals(calls)
        return "Groq calls: \(totals.whisper) Whisper (billed \(MeetingCliText.number(totals.billedSeconds)) s), "
            + "\(totals.chat) chat (\(MeetingCliText.grouped(totals.tokens)) tokens), \(totals.calls) of --max-calls \(maxCalls)"
    }
}

// MARK: - Expected turns

/// The turn times of a synthetic meeting (`scripts/make-synthetic-meeting.sh` writes `turns.json`): who spoke on
/// which track and when, in meeting milliseconds.
public struct MeetingCliTurns: Codable, Sendable, Equatable {
    public struct Turn: Codable, Sendable, Equatable {
        public var track: Track
        public var speaker: String?
        public var startMs: Int
        public var endMs: Int
        public var text: String?

        public init(track: Track, speaker: String? = nil, startMs: Int, endMs: Int, text: String? = nil) {
            self.track = track
            self.speaker = speaker
            self.startMs = startMs
            self.endMs = endMs
            self.text = text
        }
    }

    public var turns: [Turn]
    public var durationMs: Int?
    /// The You track holds a quiet delayed copy of Them (speakers without headphones).
    public var echo: Bool?

    public init(turns: [Turn], durationMs: Int? = nil, echo: Bool? = nil) {
        self.turns = turns
        self.durationMs = durationMs
        self.echo = echo
    }

    public static func read(_ data: Data) throws(MeetingCliUsageError) -> MeetingCliTurns {
        guard let file = try? JSONDecoder().decode(MeetingCliTurns.self, from: data), !file.turns.isEmpty else {
            throw MeetingCliUsageError("not a turns file: expected {\"turns\": [{\"track\", \"startMs\", \"endMs\"}]}")
        }
        return file
    }
}

/// Whether the transcript put each expected turn on the right track at the right time: a turn matches when a
/// visible line on its track starts within `toleranceMs` of it. A turn with no line starting near it can still have
/// a line of its own that starts too early or too late (a start that Whisper put in a pause the upload cut out maps
/// to the end of the speech before it), or share a line with the turn before it on its track. Lines that fall in no
/// turn of their own track (an echo copy that was not hidden, a hallucination) are strays.
public struct MeetingCliTurnCheck: Codable, Sendable, Equatable {
    public struct Row: Codable, Sendable, Equatable {
        /// The turn's number in the file, from 1.
        public var turn: Int
        public var track: Track
        public var startMs: Int
        /// The start of the turn's own line minus the turn's start: the nearest line start on its track within the
        /// tolerance, else the nearest start of a line on its track that no other turn starts, that overlaps the
        /// turn and that begins after the track's turn before it ended (give or take the tolerance) and before the
        /// track's next turn. Nil when it has no line of its own.
        public var offsetMs: Int?
        /// No line of its own, but one on its track runs across its start: Whisper joined it to the line before,
        /// across the other track's turn that the trimmed upload cut out.
        public var merged: Bool

        public init(turn: Int, track: Track, startMs: Int, offsetMs: Int?, merged: Bool) {
            self.turn = turn
            self.track = track
            self.startMs = startMs
            self.offsetMs = offsetMs
            self.merged = merged
        }
    }

    public struct Stray: Codable, Sendable, Equatable {
        public var track: Track
        public var startMs: Int
        public var endMs: Int
        public var text: String

        public init(track: Track, startMs: Int, endMs: Int, text: String) {
            self.track = track
            self.startMs = startMs
            self.endMs = endMs
            self.text = text
        }
    }

    public static let defaultToleranceMs = 1_000

    public var toleranceMs: Int
    public var rows: [Row]
    public var strays: [Stray]

    public init(toleranceMs: Int, rows: [Row], strays: [Stray]) {
        self.toleranceMs = toleranceMs
        self.rows = rows
        self.strays = strays
    }

    public static func check(_ turns: [MeetingCliTurns.Turn], segments: [TranscriptSegment],
                             toleranceMs: Int = defaultToleranceMs) -> MeetingCliTurnCheck {
        let visible = segments.filter { $0.hidden == nil }
        // Each turn's nearest line start within the tolerance, as an index into `visible`.
        let near = turns.map { turn in
            visible.indices.filter { visible[$0].track == turn.track }
                .map { (line: $0, distance: abs(visible[$0].startMs - turn.startMs)) }
                .filter { $0.distance <= toleranceMs }.min { $0.distance < $1.distance }?.line
        }
        let claimed = Set(near.compactMap { $0 })
        let rows = turns.enumerated().map { index, turn in
            let lines = visible.filter { $0.track == turn.track }
            let neighbours = turns.filter { $0.track == turn.track }
            // Times are good to about the tolerance: a line that begins in the last moments of the track's turn
            // before still begins after it.
            let before = neighbours.filter { $0.startMs < turn.startMs }.map(\.endMs).max().map { $0 - toleranceMs }
            let after = neighbours.filter { $0.startMs > turn.startMs }.map(\.startMs).min()
            let own = near[index].map { visible[$0] } ?? visible.indices.filter { candidate in
                let line = visible[candidate]
                return line.track == turn.track && !claimed.contains(candidate)
                    && (before.map { line.startMs >= $0 } ?? true) && (after.map { line.startMs < $0 } ?? true)
                    && line.startMs < turn.endMs && max(line.startMs, line.endMs) > turn.startMs
            }.map { visible[$0] }.min { abs($0.startMs - turn.startMs) < abs($1.startMs - turn.startMs) }
            if let own {
                return Row(turn: index + 1, track: turn.track, startMs: turn.startMs,
                           offsetMs: own.startMs - turn.startMs, merged: false)
            }
            let merged = lines.contains { $0.startMs < turn.startMs && $0.endMs > turn.startMs }
            return Row(turn: index + 1, track: turn.track, startMs: turn.startMs, offsetMs: nil, merged: merged)
        }
        let strays = visible.filter { line in
            !turns.contains { turn in
                turn.track == line.track && line.startMs <= turn.endMs + toleranceMs
                    && max(line.startMs, line.endMs) >= turn.startMs - toleranceMs
            }
        }.map { Stray(track: $0.track, startMs: $0.startMs, endMs: $0.endMs, text: $0.text) }
        return MeetingCliTurnCheck(toleranceMs: toleranceMs, rows: rows, strays: strays)
    }

    /// The turns with a line on their track starting within the tolerance.
    public var matched: Int { matchedOffsets.count }

    /// The middle of the matched turns' distances from their lines, in milliseconds.
    public var medianOffsetMs: Int? {
        let sorted = matchedOffsets.sorted()
        return sorted.isEmpty ? nil : sorted[(sorted.count - 1) / 2]
    }

    public var worstOffsetMs: Int? { matchedOffsets.max() }

    private var matchedOffsets: [Int] { rows.compactMap { $0.offsetMs.map(abs) }.filter { $0 <= toleranceMs } }

    public var text: String {
        typealias T = MeetingCliText
        let tolerance = T.number(Double(toleranceMs) / 1_000) + " s"
        var lines = ["turns    \(matched) of \(rows.count) have a line on their track starting within \(tolerance)"]
        if let median = medianOffsetMs, let worst = worstOffsetMs {
            lines[0] += "; offsets median " + T.number(Double(median) / 1_000) + " s, worst "
                + T.number(Double(worst) / 1_000) + " s"
        }
        for row in rows {
            let turn = "  turn \(row.turn), \(row.track.label) at \(MeetingTimeline.stamp(ms: row.startMs)): "
            if let offset = row.offsetMs {
                guard abs(offset) > toleranceMs else { continue }
                lines.append(turn + "its line starts " + T.number(Double(abs(offset)) / 1_000) + " s "
                    + (offset < 0 ? "early" : "late") + ", at " + MeetingTimeline.stamp(ms: row.startMs + offset))
            } else {
                lines.append(turn + (row.merged ? "no line of its own (joined to the line before)"
                    : "no line on its track near it"))
            }
        }
        for stray in strays {
            lines.append("  stray [\(MeetingTimeline.stamp(ms: stray.startMs))] \(stray.track.label): \(stray.text)"
                + " (no \(stray.track.label) turn there)")
        }
        if strays.isEmpty { lines.append("  no stray lines") }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Whisper's answers

/// Whisper's answer for each chunk of a replay (`meeting replay --answers`): the chunk and its trim map, and the
/// segments and word times Groq sent back, in upload seconds. With the tracks this is enough to build the lines
/// again offline (another split rule, the start rule for answers without words) without calling Groq.
public struct MeetingCliAnswers: Codable, Sendable, Equatable {
    public struct Answer: Codable, Sendable, Equatable {
        public var track: Track
        /// The chunk's meeting-time samples, end exclusive.
        public var startSample: Int
        public var endSample: Int
        public var trimMap: TrimMap
        public var model: WhisperModel
        public var text: String
        public var segments: [WhisperSegment]?
        public var words: [WhisperWord]?

        public init(track: Track, startSample: Int, endSample: Int, trimMap: TrimMap, model: WhisperModel, text: String,
                    segments: [WhisperSegment]?, words: [WhisperWord]?) {
            self.track = track
            self.startSample = startSample
            self.endSample = endSample
            self.trimMap = trimMap
            self.model = model
            self.text = text
            self.segments = segments
            self.words = words
        }

        /// The answer to `chunk`'s request.
        public init(_ chunk: ChunkJob, response: TranscriptionResponse) {
            self.init(track: chunk.track, startSample: chunk.startSample, endSample: chunk.endSample,
                      trimMap: chunk.trimMap, model: response.model, text: response.text, segments: response.segments,
                      words: response.words)
        }
    }

    public var answers: [Answer]

    public init(answers: [Answer]) {
        self.answers = answers
    }

    /// The chunk a request was for: the first of `chunks` not answered yet whose upload is as long as the request's
    /// audio (both count the same samples).
    public static func chunk(for request: TranscriptionRequest, in chunks: [ChunkJob], answered: [Answer]) -> ChunkJob? {
        chunks.first { chunk in
            chunk.uploadSeconds == request.audio.duration
                && !answered.contains { $0.track == chunk.track && $0.startSample == chunk.startSample }
        }
    }

    /// In time order, You first at the same time.
    public func data() throws -> Data {
        try MeetingCliText.json(MeetingCliAnswers(answers: answers.sorted {
            ($0.startSample, $0.track.rawValue) < ($1.startSample, $1.track.rawValue)
        }))
    }

    public static func read(_ data: Data) throws(MeetingCliUsageError) -> MeetingCliAnswers {
        guard let file = try? JSONDecoder().decode(MeetingCliAnswers.self, from: data) else {
            throw MeetingCliUsageError("not an answers file: expected {\"answers\": [...]} from meeting replay --answers")
        }
        return file
    }
}

// MARK: - The plan

/// The chunks a recording of these tracks makes and when each one closes: each track goes through the meeting VAD
/// (`MeetingTrackProcessor`) and `MeetingChunker` in the recorder's 100 ms batches, and the open chunk closes at the
/// end of its audio, as at stop. The meeting window is taken as closed, with a 60 s chunk target.
public struct MeetingCliReplayPlan: Sendable, Equatable {
    public struct Planned: Sendable, Equatable {
        public var job: ChunkJob
        /// Meeting time when the chunker closed it: the end of the batch that closed it.
        public var readyMs: Int

        public init(job: ChunkJob, readyMs: Int) {
            self.job = job
            self.readyMs = readyMs
        }
    }

    /// The recorder hands each track over in 100 ms batches.
    public static let batchSamples = MeetingTimeline.sampleRate / 10

    /// In the order they close, You first at the same time.
    public var chunks: [Planned]
    /// Voiced time per track at the meeting threshold.
    public var voicedMs: [Track: Int]
    /// The longer track's length.
    public var durationMs: Int

    public init(meetingID: MeetingID, tracks: [Track: PCMAudio], config: MeetingChunkerConfig = .init()) {
        var chunks: [Planned] = []
        var voiced: [Track: Int] = [:]
        for track in Track.allCases {
            guard let samples = tracks[track]?.samples else { continue }
            var processor = MeetingTrackProcessor(track: track)
            var chunker = MeetingChunker(meetingID: meetingID, track: track, config: config)
            var start = 0
            while start < samples.count {
                let end = min(samples.count, start + Self.batchSamples)
                let batch = processor.process(Array(samples[start..<end]), startSample: start, unvoiced: []).batch
                let readyMs = MeetingTimeline.ms(fromSample: end)
                chunks += chunker.append(batch).map { Planned(job: $0, readyMs: readyMs) }
                start = end
            }
            if let last = chunker.flush() {
                chunks.append(Planned(job: last, readyMs: MeetingTimeline.ms(fromSample: samples.count)))
            }
            voiced[track] = processor.voicedMs
        }
        self.chunks = chunks.sorted { ($0.readyMs, $0.job.track.rawValue) < ($1.readyMs, $1.job.track.rawValue) }
        voicedMs = voiced
        durationMs = MeetingTimeline.ms(fromSample: tracks.values.map(\.samples.count).max() ?? 0)
    }
}

// MARK: - The replay report

/// What `meeting replay` measured: the tracks, the chunks, every call, the lines with their lag, the turn check
/// and the summary. Text for people, or one JSON document.
public struct MeetingCliReplayReport: Codable, Sendable, Equatable {
    public struct Audio: Codable, Sendable, Equatable {
        public var track: Track
        public var file: String
        public var seconds: Double
        public var voicedSeconds: Double

        public init(track: Track, file: String, seconds: Double, voicedSeconds: Double) {
            self.track = track
            self.file = file
            self.seconds = seconds
            self.voicedSeconds = voicedSeconds
        }
    }

    public struct Chunk: Codable, Sendable, Equatable {
        public var track: Track
        public var startMs: Int
        public var endMs: Int
        public var uploadSeconds: Double
        public var voicedMs: Int
        /// Meeting time when the chunker closed it: a realtime replay queues it then.
        public var readyMs: Int
        public var status: ChunkStatus
        public var model: WhisperModel?
        public var billedSeconds: Double?
        public var attempts: Int
        public var failure: String?
        public var lines: Int

        public init(track: Track, startMs: Int, endMs: Int, uploadSeconds: Double, voicedMs: Int, readyMs: Int,
                    status: ChunkStatus, model: WhisperModel? = nil, billedSeconds: Double? = nil, attempts: Int = 0,
                    failure: String? = nil, lines: Int = 0) {
            self.track = track
            self.startMs = startMs
            self.endMs = endMs
            self.uploadSeconds = uploadSeconds
            self.voicedMs = voicedMs
            self.readyMs = readyMs
            self.status = status
            self.model = model
            self.billedSeconds = billedSeconds
            self.attempts = attempts
            self.failure = failure
            self.lines = lines
        }

        /// The row of `job` as the store has it, closed at `readyMs`, with `lines` saved lines.
        public init(_ job: ChunkJob, readyMs: Int, lines: Int = 0) {
            self.init(track: job.track, startMs: job.startMs, endMs: job.endMs, uploadSeconds: job.uploadSeconds,
                      voicedMs: job.voicedMs, readyMs: readyMs, status: job.status, model: job.model,
                      billedSeconds: job.billedSeconds, attempts: job.attempts, failure: job.failure, lines: lines)
        }
    }

    /// A line of the assembled transcript, or a gap line for a chunk that failed five times.
    public struct Line: Codable, Sendable, Equatable {
        public var track: Track
        public var label: String
        public var startMs: Int
        public var endMs: Int
        public var text: String
        public var hidden: SegmentHidden?
        public var gap: Bool?
        /// Seconds from the end of the line's speech to the moment it was saved, in a realtime replay.
        public var lagSeconds: Double?

        public init(track: Track, label: String, startMs: Int, endMs: Int, text: String, hidden: SegmentHidden? = nil,
                    gap: Bool? = nil, lagSeconds: Double? = nil) {
            self.track = track
            self.label = label
            self.startMs = startMs
            self.endMs = endMs
            self.text = text
            self.hidden = hidden
            self.gap = gap
            self.lagSeconds = lagSeconds
        }
    }

    /// How far one track's visible lines came behind the speech.
    public struct Lag: Codable, Sendable, Equatable {
        public var track: Track
        public var lines: Int
        public var medianSeconds: Double
        public var worstSeconds: Double

        public init(track: Track, lines: Int, medianSeconds: Double, worstSeconds: Double) {
            self.track = track
            self.lines = lines
            self.medianSeconds = medianSeconds
            self.worstSeconds = worstSeconds
        }
    }

    public var realtime: Bool
    public var audio: [Audio]
    public var durationMs: Int
    public var maxCalls: Int
    public var summarize: Bool
    public var chunks: [Chunk]
    public var calls: [MeetingCliCall] = []
    public var lines: [Line] = []
    /// Every saved line, hidden ones included, as `meeting summarize` reads them.
    public var segments: [TranscriptSegment] = []
    public var turnCheck: MeetingCliTurnCheck?
    public var summary: MeetingCliSummary?
    /// Why there is no summary when one was asked for.
    public var summaryError: String?
    /// Why the run stopped before the transcript was complete.
    public var stopped: String?
    /// Seconds from the start of the replay until the transcript was complete.
    public var transcriptSeconds: Double?

    public init(realtime: Bool, audio: [Audio], durationMs: Int, maxCalls: Int, summarize: Bool, chunks: [Chunk]) {
        self.realtime = realtime
        self.audio = audio
        self.durationMs = durationMs
        self.maxCalls = maxCalls
        self.summarize = summarize
        self.chunks = chunks
    }

    /// Chat calls a summary of a meeting this long needs at the least: one part summary per 10 minutes when there
    /// is more than one part, then the summary and the title.
    public static func summaryCalls(durationMs: Int) -> Int {
        let parts = max(1, (durationMs + 599_999) / 600_000)
        return (parts > 1 ? parts : 0) + 2
    }

    /// Calls the run needs when nothing fails: one per chunk, and the summary's.
    public var plannedCalls: Int { chunks.count + (summarize ? Self.summaryCalls(durationMs: durationMs) : 0) }

    public var totals: MeetingCliCall.Totals { MeetingCliCall.totals(calls) }

    /// The assembled transcript (`TranscriptAssembler.items`) as report lines: each turn's lines under its label,
    /// and a line for each gap. `savedAtMs` maps a line's row ID to when it was saved on the replay's clock, in
    /// meeting milliseconds; a line found there gets its lag behind the end of its speech.
    public static func lines(_ items: [TranscriptItem], savedAtMs: [Int64: Int] = [:]) -> [Line] {
        items.flatMap { item -> [Line] in
            switch item {
            case .turn(let turn):
                turn.lines.map { line in
                    Line(track: turn.track, label: turn.speaker, startMs: line.startMs, endMs: line.endMs,
                         text: line.text, hidden: line.hidden,
                         lagSeconds: savedAtMs[line.segmentID].map { Double($0 - line.endMs) / 1_000 })
                }
            case .gap(_, let track, let startMs, let endMs):
                [Line(track: track, label: track.label, startMs: startMs, endMs: endMs,
                      text: "Couldn't transcribe \(MeetingTimeline.stamp(ms: startMs)) to "
                          + "\(MeetingTimeline.stamp(ms: endMs)).", gap: true)]
            case .mark:
                []
            }
        }
    }

    /// Median and worst lag of each track's visible lines that have one.
    public var lag: [Lag] {
        Track.allCases.compactMap { track in
            let lags = lines.filter { $0.track == track && $0.hidden == nil }.compactMap(\.lagSeconds).sorted()
            guard !lags.isEmpty else { return nil }
            let middle = lags.count / 2
            let median = lags.count % 2 == 1 ? lags[middle] : (lags[middle - 1] + lags[middle]) / 2
            return Lag(track: track, lines: lags.count, medianSeconds: median, worstSeconds: lags[lags.count - 1])
        }
    }

    /// The tracks and the plan, printed before the first call.
    public var header: String {
        typealias T = MeetingCliText
        var out = audio.map { audio in
            T.pad(audio.track.label, 9) + T.pad(audio.file, 18) + T.number(audio.seconds) + " s, voiced "
                + T.number(audio.voicedSeconds) + " s"
        }
        let counts = Track.allCases.map { track in "\(track.label) \(chunks.filter { $0.track == track }.count)" }
        let upload = chunks.reduce(0) { $0 + $1.uploadSeconds }
        out.append(T.pad("plan", 9) + "\(chunks.count) \(chunks.count == 1 ? "chunk" : "chunks") ("
            + counts.joined(separator: ", ") + ") with "
            + T.number(upload) + " s to upload; \(plannedCalls) calls if nothing fails, of --max-calls \(maxCalls)")
        out.append(T.pad("mode", 9) + (realtime ? "realtime: each chunk is queued when the recorder would close it"
            : "fast: every chunk is queued at once"))
        return out.joined(separator: "\n")
    }

    /// Everything after the calls: chunks, transcript, lag, turn check, summary and the call totals.
    public var body: String {
        typealias T = MeetingCliText
        var out = ["", "chunks"]
        for chunk in chunks {
            var row = "  " + T.pad(chunk.track.label, 6)
                + T.pad(MeetingTimeline.stamp(ms: chunk.startMs) + " to " + MeetingTimeline.stamp(ms: chunk.endMs), 16)
                + T.pad("upload " + T.number(chunk.uploadSeconds) + " s", 16)
                + T.pad(chunk.model.map { $0 == .turbo ? "turbo" : "v3" } ?? "-", 7)
                + T.pad(chunk.billedSeconds.map { "billed " + T.number($0) + " s" } ?? "", 16)
                + chunk.status.rawValue + (chunk.failure.map { " (\($0))" } ?? "")
                + ", \(chunk.lines) \(chunk.lines == 1 ? "line" : "lines")"
            if realtime { row += ", queued at " + MeetingTimeline.stamp(ms: chunk.readyMs) }
            out.append(row)
        }
        out += ["", "transcript"]
        if lines.isEmpty { out.append("  no lines") }
        for line in lines {
            var text = "  [\(MeetingTimeline.stamp(ms: line.startMs))] \(line.label): \(line.text)"
            if let hidden = line.hidden { text += "  (hidden: \(hidden.rawValue))" }
            if let lag = line.lagSeconds, line.hidden == nil { text += "  (+" + T.number(lag) + " s)" }
            out.append(text)
        }
        var timing: [String] = []
        let lags = lag
        if !lags.isEmpty {
            timing.append("lag      " + lags.map { lag in
                "\(lag.track.label) median " + T.number(lag.medianSeconds) + " s, worst " + T.number(lag.worstSeconds)
                    + " s over \(lag.lines) lines"
            }.joined(separator: "; "))
        }
        if let transcriptSeconds {
            timing.append("done     the transcript was complete " + T.number(transcriptSeconds) + " s after the start")
        }
        if !timing.isEmpty { out += [""] + timing }
        if let turnCheck { out += ["", turnCheck.text] }
        if let summary {
            out += ["", summary.text]
        } else if let summaryError {
            out += ["", "summary  none: " + summaryError]
        }
        if let stopped { out += ["", "stopped  " + stopped] }
        out += ["", MeetingCliCall.totalsLine(calls, maxCalls: maxCalls)]
        return out.joined(separator: "\n")
    }

    /// The report as one JSON document, with the lag and the call totals.
    public func json() throws -> Data {
        try MeetingCliText.json(Document(report: self, lag: lag, totals: totals))
    }

    private struct Document: Encodable {
        let report: MeetingCliReplayReport
        let lag: [Lag]
        let totals: MeetingCliCall.Totals

        func encode(to encoder: any Encoder) throws {
            try report.encode(to: encoder)
            var container = encoder.container(keyedBy: Keys.self)
            try container.encode(lag, forKey: .lag)
            try container.encode(totals, forKey: .totals)
        }

        enum Keys: String, CodingKey { case lag, totals }
    }
}
