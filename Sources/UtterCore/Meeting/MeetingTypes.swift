import Foundation

// Shared value types of the Notetaker (SPEC 14). Behaviour lives with each type's owner in its own file, as
// extensions; these declarations are the data every part agrees on: the store saves them, the transcriber and
// the engines produce them, the app and the Hub show them.

// MARK: - Identity

/// A meeting's ID. It also names the meeting's folder under `Meetings/`.
public typealias MeetingID = UUID
public typealias ChunkID = UUID

/// The two recorded tracks, never mixed: `me` is the microphone, `them` the call's audio from the process tap.
public enum Track: String, Codable, Sendable, CaseIterable, Hashable {
    case me, them

    /// The transcript label before any rename.
    public var label: String {
        switch self {
        case .me: "You"
        case .them: "Them"
        }
    }

    /// The other track (echo checks compare a line with the other track's lines).
    public var other: Track { self == .me ? .them : .me }
}

/// Meeting time on the 16 kHz timeline of both tracks: sample 0 is the first buffer from either source, pauses
/// are not on the timeline, and `ms = sample / 16`.
public enum MeetingTimeline {
    public static let sampleRate = 16_000
    public static let samplesPerMs = 16

    public static func ms(fromSample sample: Int) -> Int { sample / samplesPerMs }
    public static func sample(fromMs ms: Int) -> Int { ms * samplesPerMs }

    /// "12:31", or "1:02:05" past an hour, as citation chips and transcript times show it.
    public static func stamp(ms: Int) -> String {
        let seconds = max(0, ms) / 1_000
        let (h, m, s) = (seconds / 3_600, seconds / 60 % 60, seconds % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// Parses "12:31" or "1:02:05" (the form prompts cite) into milliseconds; nil for anything else.
    public static func ms(fromStamp stamp: String) -> Int? {
        let parts = stamp.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count) else { return nil }
        var values: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.allSatisfy({ $0.isASCII && $0.isNumber }), let value = Int(part) else { return nil }
            values.append(value)
        }
        guard values.dropFirst().allSatisfy({ $0 < 60 }) else { return nil }
        return values.reduce(0) { $0 * 60 + $1 } * 1_000
    }
}

// MARK: - Meetings

public enum MeetingState: String, Codable, Sendable, CaseIterable {
    case recording, paused, transcribing, summarizing, ready, interrupted, failed

    /// The recorder is running (paused counts: the meeting is not over).
    public var isLive: Bool { self == .recording || self == .paused }
}

/// Where a start came from. Every start goes through the same coordinator call and shows the consent card.
public enum MeetingStartSource: String, Codable, Sendable, CaseIterable {
    case menu, hub, shortcut, voice, detected, calendar

    /// Starts that open the meeting window at once. The shortcut, a voice command and the call card leave the call
    /// app in front; the pill opens the window on a click.
    public var opensWindow: Bool { self == .menu || self == .hub || self == .calendar }

    /// Starts that could be accidental (a mistaken chord or phrase): the consent card offers Undo.
    public var offersUndo: Bool { self == .shortcut || self == .voice }
}

public enum MeetingTitleSource: String, Codable, Sendable { case auto, calendar, user }

/// What the system audio tap delivered for a meeting.
public enum SystemAudioStatus: String, Codable, Sendable {
    /// Heard the call (or nothing was playing).
    case ok
    /// The zero watchdog gave up after two rebuilds while other apps played sound: mic only.
    case silent
    /// System Audio Recording is not allowed: mic only.
    case denied
    /// Not recorded on purpose.
    case off
}

public enum MeetingAudioState: String, Codable, Sendable { case pcm, m4a, deleted }

/// A call app as the Notetaker names it: the owner app of the process on the mic ("us.zoom.xos", "Zoom").
public struct CallApp: Codable, Sendable, Hashable {
    public var bundleID: String
    public var name: String

    public init(bundleID: String, name: String) {
        self.bundleID = bundleID
        self.name = name
    }
}

/// One row of `meetings` (SPEC 14.15).
public struct MeetingRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: MeetingID
    public var title: String
    public var titleSource: MeetingTitleSource
    public var startedAt: Date
    public var endedAt: Date?
    /// Recorded time in milliseconds, pauses excluded.
    public var recordedMs: Int
    public var state: MeetingState
    public var source: MeetingStartSource
    /// The bound call app: the one offered, or the known call app on the mic at start. Nil for manual notes.
    public var app: CallApp?
    public var calendarEventID: String?
    public var attendees: [String]
    public var systemAudio: SystemAudioStatus
    /// Output went to headphones; nil when unknown.
    public var headphones: Bool?
    /// Bumped by edits to the transcript (rename, delete a line) or to My thoughts. Artifacts record the revision
    /// they read, so the Summary tab can offer "Update summary".
    public var revision: Int
    /// Audio seconds still waiting for transcription ("Transcribing, 12 min left").
    public var pendingSeconds: Double
    public var audioState: MeetingAudioState
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: MeetingID = MeetingID(), title: String, titleSource: MeetingTitleSource = .auto, startedAt: Date,
                endedAt: Date? = nil, recordedMs: Int = 0, state: MeetingState = .recording,
                source: MeetingStartSource, app: CallApp? = nil, calendarEventID: String? = nil, attendees: [String] = [],
                systemAudio: SystemAudioStatus = .ok, headphones: Bool? = nil, revision: Int = 0,
                pendingSeconds: Double = 0, audioState: MeetingAudioState = .pcm, createdAt: Date? = nil,
                updatedAt: Date? = nil) {
        self.id = id
        self.title = title
        self.titleSource = titleSource
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.recordedMs = recordedMs
        self.state = state
        self.source = source
        self.app = app
        self.calendarEventID = calendarEventID
        self.attendees = attendees
        self.systemAudio = systemAudio
        self.headphones = headphones
        self.revision = revision
        self.pendingSeconds = pendingSeconds
        self.audioState = audioState
        self.createdAt = createdAt ?? startedAt
        self.updatedAt = updatedAt ?? startedAt
    }
}

// MARK: - Chunks and transcript

public enum ChunkStatus: String, Codable, Sendable, CaseIterable {
    case pending, sending, done, local, failed, skipped

    /// Nothing more will come for this chunk unless the user retries it: summaries may treat its time as final.
    public var isSettled: Bool { self != .pending && self != .sending }
}

public enum TranscriptEngine: String, Codable, Sendable { case groq, apple }

/// The meeting-time pieces a trimmed chunk kept, in order (SPEC 14.9). The upload is the pieces back to back
/// with `gapSamples` of silence between neighbours; Whisper's segment times are in that trimmed time and map back
/// through the pieces. Mapping and building live with `MeetingChunker` (an extension in `Transcript/TrimMap+Mapping.swift`).
public struct TrimMap: Codable, Sendable, Equatable {
    public struct Piece: Codable, Sendable, Equatable {
        /// First kept sample on the meeting timeline.
        public var start: Int
        public var count: Int

        public init(start: Int, count: Int) {
            self.start = start
            self.count = count
        }

        public var end: Int { start + count }
    }

    public var pieces: [Piece]
    /// Silence placed between two pieces in the upload (300 ms, 4,800 samples, for meetings).
    public var gapSamples: Int

    public init(pieces: [Piece], gapSamples: Int) {
        self.pieces = pieces
        self.gapSamples = gapSamples
    }

    /// One untrimmed range.
    public static func whole(start: Int, count: Int) -> TrimMap {
        TrimMap(pieces: [Piece(start: start, count: count)], gapSamples: 0)
    }

    /// Samples in the upload, gaps included.
    public var trimmedCount: Int {
        pieces.reduce(0) { $0 + $1.count } + max(0, pieces.count - 1) * gapSamples
    }
}

/// One row of `chunks`: a durable unit of transcription work for one track (SPEC 14.9).
public struct ChunkJob: Codable, Sendable, Equatable, Identifiable {
    public var id: ChunkID
    public var meetingID: MeetingID
    public var track: Track
    /// Meeting-time samples the chunk covers, end exclusive; the upload is cut from them with `trimMap`.
    public var startSample: Int
    public var endSample: Int
    public var trimMap: TrimMap
    public var voicedMs: Int
    public var status: ChunkStatus
    public var engine: TranscriptEngine?
    public var model: WhisperModel?
    /// Audio seconds Groq billed (at least 10 per request).
    public var billedSeconds: Double?
    /// Failed sends, not counting rate limits and offline waits; 5 make the chunk `failed`.
    public var attempts: Int
    /// Not sent again before this time (a 429's retry-after, a backoff).
    public var retryAfter: Date?
    /// A short reason for the gap line and the logs ("timeout", "HTTP 500"), never transcript text.
    public var failure: String?
    /// The Whisper prompt that was sent, for the transparency view.
    public var whisperPrompt: String?

    public init(id: ChunkID = ChunkID(), meetingID: MeetingID, track: Track, startSample: Int, endSample: Int,
                trimMap: TrimMap, voicedMs: Int, status: ChunkStatus = .pending, engine: TranscriptEngine? = nil,
                model: WhisperModel? = nil, billedSeconds: Double? = nil, attempts: Int = 0, retryAfter: Date? = nil,
                failure: String? = nil, whisperPrompt: String? = nil) {
        self.id = id
        self.meetingID = meetingID
        self.track = track
        self.startSample = startSample
        self.endSample = endSample
        self.trimMap = trimMap
        self.voicedMs = voicedMs
        self.status = status
        self.engine = engine
        self.model = model
        self.billedSeconds = billedSeconds
        self.attempts = attempts
        self.retryAfter = retryAfter
        self.failure = failure
        self.whisperPrompt = whisperPrompt
    }

    public var startMs: Int { MeetingTimeline.ms(fromSample: startSample) }
    public var endMs: Int { MeetingTimeline.ms(fromSample: endSample) }
    /// Seconds of audio in the upload.
    public var uploadSeconds: Double { Double(trimMap.trimmedCount) / Double(MeetingTimeline.sampleRate) }
}

/// Why a transcript line is not shown. Hidden lines are kept, never deleted.
public enum SegmentHidden: String, Codable, Sendable {
    case echo, deleted, hallucination
}

/// One row of `segments`: a line of one track in meeting time.
public struct TranscriptSegment: Codable, Sendable, Equatable, Identifiable {
    /// Row ID; nil until the store saves the segment.
    public var id: Int64?
    public var meetingID: MeetingID
    public var chunkID: ChunkID
    public var track: Track
    public var startMs: Int
    public var endMs: Int
    public var text: String
    public var engine: TranscriptEngine
    /// A renamed label ("Ana"); nil shows the track's label.
    public var speaker: String?
    public var hidden: SegmentHidden?

    public init(id: Int64? = nil, meetingID: MeetingID, chunkID: ChunkID, track: Track, startMs: Int, endMs: Int,
                text: String, engine: TranscriptEngine = .groq, speaker: String? = nil, hidden: SegmentHidden? = nil) {
        self.id = id
        self.meetingID = meetingID
        self.chunkID = chunkID
        self.track = track
        self.startMs = startMs
        self.endMs = endMs
        self.text = text
        self.engine = engine
        self.speaker = speaker
        self.hidden = hidden
    }

    /// The label the transcript shows.
    public var label: String { speaker ?? track.label }
}

/// How the transcript reads in every meeting prompt (summary, enhanced notes, Ask), so cited times parse back:
/// one line per segment, "[12:31] Them: text", with the shown label (a rename when there is one).
public enum MeetingTranscriptText {
    public static func line(_ segment: TranscriptSegment) -> String {
        "[\(MeetingTimeline.stamp(ms: segment.startMs))] \(segment.label): \(segment.text.trimmingCharacters(in: .whitespacesAndNewlines))"
    }

    /// Visible segments in time order, one line each.
    public static func lines(_ segments: [TranscriptSegment]) -> String {
        segments.filter { $0.hidden == nil }
            .sorted { ($0.startMs, $0.track.rawValue) < ($1.startMs, $1.track.rawValue) }
            .map(line)
            .joined(separator: "\n")
    }
}

/// VAD frames of one track from the recorder, for the chunker: 20 ms frames (320 samples) in order, the first
/// at `startSample` on the meeting timeline. Frames in dictated or muted spans arrive unvoiced.
public struct TrackVADBatch: Sendable, Equatable {
    public var track: Track
    public var startSample: Int
    public var frames: [VADFrame]

    public init(track: Track, startSample: Int, frames: [VADFrame]) {
        self.track = track
        self.startSample = startSample
        self.frames = frames
    }

    /// The sample after the last frame.
    public var endSample: Int { startSample + frames.count * VoiceActivityDetector.frameSamples }
}

/// A BM25 match among one meeting's segments (lower `rank` is better, as SQLite's `bm25()` returns it).
public struct SegmentHit: Sendable, Equatable {
    public var segment: TranscriptSegment
    public var rank: Double

    public init(segment: TranscriptSegment, rank: Double) {
        self.segment = segment
        self.rank = rank
    }
}

public enum MeetingMarkKind: String, Codable, Sendable, CaseIterable {
    case dictated
    case paused
    case gap
    case systemSilent = "system_silent"
    case micMuted = "mic_muted"
    case resumed
    /// Audio that never reached the files (the disk was full, or writing failed); `track` nil for both.
    case notSaved = "not_saved"
    /// You while the meeting mic delivered nothing but exact zeros (a mute switch, an input level at zero).
    case micSilent = "mic_silent"
}

/// One row of `marks`: an event on the timeline the transcript shows as a marker. Dictated spans are also zeroed
/// in the upload of the Me track.
public struct MeetingMark: Codable, Sendable, Equatable {
    public var meetingID: MeetingID
    public var kind: MeetingMarkKind
    /// The track the mark belongs to (dictated is always `me`); nil for both.
    public var track: Track?
    public var startMs: Int
    public var endMs: Int?
    public var label: String?

    public init(meetingID: MeetingID, kind: MeetingMarkKind, track: Track? = nil, startMs: Int, endMs: Int? = nil,
                label: String? = nil) {
        self.meetingID = meetingID
        self.kind = kind
        self.track = track
        self.startMs = startMs
        self.endMs = endMs
        self.label = label
    }

    /// Meeting-time samples the mark covers; open marks end at `openEnd`.
    public func sampleRange(openEnd: Int) -> Range<Int> {
        let start = MeetingTimeline.sample(fromMs: startMs)
        let end = endMs.map(MeetingTimeline.sample(fromMs:)) ?? openEnd
        return start..<max(start, end)
    }
}

/// A transcript line as the Transcript tab and the prompts see it.
public struct TranscriptLine: Codable, Sendable, Equatable, Identifiable {
    public var segmentID: Int64
    public var startMs: Int
    public var endMs: Int
    public var text: String
    public var engine: TranscriptEngine
    public var hidden: SegmentHidden?

    public init(segmentID: Int64, startMs: Int, endMs: Int, text: String, engine: TranscriptEngine = .groq,
                hidden: SegmentHidden? = nil) {
        self.segmentID = segmentID
        self.startMs = startMs
        self.endMs = endMs
        self.text = text
        self.engine = engine
        self.hidden = hidden
    }

    public var id: Int64 { segmentID }
}

/// Consecutive lines of one speaker (`TranscriptAssembler`).
public struct TranscriptTurn: Codable, Sendable, Equatable, Identifiable {
    public var track: Track
    /// The shown label: "You", "Them" or a rename.
    public var speaker: String
    public var lines: [TranscriptLine]

    public init(track: Track, speaker: String, lines: [TranscriptLine]) {
        self.track = track
        self.speaker = speaker
        self.lines = lines
    }

    public var id: Int64 { lines.first?.segmentID ?? -1 }
    public var startMs: Int { lines.first?.startMs ?? 0 }
    public var endMs: Int { lines.last?.endMs ?? 0 }
}

/// One entry of the assembled transcript, in time order.
public enum TranscriptItem: Sendable, Equatable, Identifiable {
    case turn(TranscriptTurn)
    case mark(MeetingMark)
    /// A chunk that failed five times: "Couldn't transcribe 1:02 to 1:31. Retry".
    case gap(chunkID: ChunkID, track: Track, startMs: Int, endMs: Int)

    public var id: String {
        switch self {
        case .turn(let turn): "turn-\(turn.id)"
        case .mark(let mark): "mark-\(mark.kind.rawValue)-\(mark.track?.rawValue ?? "both")-\(mark.startMs)"
        case .gap(let chunkID, _, _, _): "gap-\(chunkID.uuidString)"
        }
    }

    public var startMs: Int {
        switch self {
        case .turn(let turn): turn.startMs
        case .mark(let mark): mark.startMs
        case .gap(_, _, let start, _): start
        }
    }
}

// MARK: - Notes, artifacts and answers

/// The stamp of one line of My thoughts (SPEC 14.11).
public struct LineStamp: Codable, Sendable, Equatable {
    /// A stable paragraph ID ("L3"), kept while the line is edited.
    public var id: String
    /// Meeting time when the line was first typed; nil for lines typed after stop.
    public var ms: Int?
    /// Hash of the line's text when it was last enhanced or stamped; an enhancement keyed to another hash is stale.
    public var hash: String

    public init(id: String, ms: Int?, hash: String) {
        self.id = id
        self.ms = ms
        self.hash = hash
    }
}

/// One row of `notes`: the user's own text, never rewritten by Yapnip.
public struct MeetingNotes: Codable, Sendable, Equatable {
    public var meetingID: MeetingID
    /// Markdown as typed.
    public var body: String
    /// One stamp per non-empty line, in line order.
    public var lineStamps: [LineStamp]
    public var updatedAt: Date
    /// The number the next new line's ID takes ("L7"): above every number ever given, so the ID of a deleted
    /// line is never given again and its enhancement cannot attach to another line.
    public var nextLineNumber: Int

    public init(meetingID: MeetingID, body: String, lineStamps: [LineStamp], updatedAt: Date, nextLineNumber: Int = 1) {
        self.meetingID = meetingID
        self.body = body
        self.lineStamps = lineStamps
        self.updatedAt = updatedAt
        self.nextLineNumber = nextLineNumber
    }

    /// Notes saved before `nextLineNumber` existed decode it as 1.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        meetingID = try c.decode(MeetingID.self, forKey: .meetingID)
        body = try c.decode(String.self, forKey: .body)
        lineStamps = try c.decode([LineStamp].self, forKey: .lineStamps)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        nextLineNumber = try c.decodeIfPresent(Int.self, forKey: .nextLineNumber) ?? 1
    }
}

public enum ArtifactKind: String, Codable, Sendable, CaseIterable {
    case part, group, summary, enhancement, title, skill
}

/// One row of `artifacts`: generated text keyed by what it read, never overwriting the user's input.
public struct Artifact: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var meetingID: MeetingID
    public var kind: ArtifactKind
    /// Part or group index for `part` and `group`.
    public var partIndex: Int?
    /// The note line for `enhancement`; the skill's slash name for `skill`.
    public var lineID: String?
    /// The parsed answer in the shapes below (`PartSummary`, `MeetingSummaryDoc`, `NoteEnhancement`).
    public var json: String?
    /// Rendered or edited Markdown.
    public var markdown: String?
    /// `MeetingRecord.revision` when the input was read.
    public var inputRevision: Int
    /// Transcript time the input covered up to.
    public var inputThroughMs: Int?
    public var model: String
    /// `MeetingPrompt.version` of the prompt used.
    public var promptVersion: String
    public var tokens: Int?
    /// The user edited it: automatic updates never replace it.
    public var edited: Bool
    public var superseded: Bool
    public var createdAt: Date

    public init(id: UUID = UUID(), meetingID: MeetingID, kind: ArtifactKind, partIndex: Int? = nil, lineID: String? = nil,
                json: String? = nil, markdown: String? = nil, inputRevision: Int, inputThroughMs: Int? = nil,
                model: String, promptVersion: String, tokens: Int? = nil, edited: Bool = false, superseded: Bool = false,
                createdAt: Date) {
        self.id = id
        self.meetingID = meetingID
        self.kind = kind
        self.partIndex = partIndex
        self.lineID = lineID
        self.json = json
        self.markdown = markdown
        self.inputRevision = inputRevision
        self.inputThroughMs = inputThroughMs
        self.model = model
        self.promptVersion = promptVersion
        self.tokens = tokens
        self.edited = edited
        self.superseded = superseded
        self.createdAt = createdAt
    }
}

/// A transcript time a bullet or an answer cites. Models cite "mm:ss"; parsers convert with `MeetingTimeline`.
public struct Citation: Codable, Sendable, Equatable, Hashable {
    public var ms: Int
    /// The supporting words, when the model gave them and they passed the checks.
    public var quote: String?

    public init(ms: Int, quote: String? = nil) {
        self.ms = ms
        self.quote = quote
    }

    public var stamp: String { MeetingTimeline.stamp(ms: ms) }
}

public struct CitedText: Codable, Sendable, Equatable {
    public var text: String
    public var cites: [Citation]

    public init(_ text: String, cites: [Citation] = []) {
        self.text = text
        self.cites = cites
    }
}

public struct SummaryTopic: Codable, Sendable, Equatable {
    public var title: String
    public var bullets: [CitedText]

    public init(title: String, bullets: [CitedText]) {
        self.title = title
        self.bullets = bullets
    }
}

/// An action item as a model proposed it, before the checks (SPEC 14.12).
public struct ActionCandidate: Codable, Sendable, Equatable {
    public var task: String
    public var owner: String?
    /// As said ("within a week"), never a computed date.
    public var due: String?
    public var cite: Citation?
    public var quote: String?

    public init(task: String, owner: String? = nil, due: String? = nil, cite: Citation? = nil, quote: String? = nil) {
        self.task = task
        self.owner = owner
        self.due = due
        self.cite = cite
        self.quote = quote
    }
}

/// A part's map output (`part` and `group` artifacts).
public struct PartSummary: Codable, Sendable, Equatable {
    public var topics: [SummaryTopic]
    public var decisions: [CitedText]
    public var actions: [ActionCandidate]
    public var questions: [CitedText]

    public init(topics: [SummaryTopic] = [], decisions: [CitedText] = [], actions: [ActionCandidate] = [],
                questions: [CitedText] = []) {
        self.topics = topics
        self.decisions = decisions
        self.actions = actions
        self.questions = questions
    }
}

/// The final summary (`summary` artifact), rendered to Markdown locally.
public struct MeetingSummaryDoc: Codable, Sendable, Equatable {
    public var tldr: String
    public var topics: [SummaryTopic]
    public var decisions: [CitedText]
    public var actionItems: [ActionCandidate]
    public var openQuestions: [CitedText]

    public init(tldr: String, topics: [SummaryTopic] = [], decisions: [CitedText] = [],
                actionItems: [ActionCandidate] = [], openQuestions: [CitedText] = []) {
        self.tldr = tldr
        self.topics = topics
        self.decisions = decisions
        self.actionItems = actionItems
        self.openQuestions = openQuestions
    }
}

/// One `enhancement` artifact per note line (SPEC 14.11): `lineID` and `lineHash` say which text it extends.
public struct NoteEnhancement: Codable, Sendable, Equatable {
    public var lineID: String
    public var lineHash: String
    /// Empty when the transcript does not support the line.
    public var addition: String
    public var cites: [Citation]

    public init(lineID: String, lineHash: String, addition: String, cites: [Citation]) {
        self.lineID = lineID
        self.lineHash = lineHash
        self.addition = addition
        self.cites = cites
    }
}

/// How far a stopped meeting's enhanced notes got (`MeetingStore.enhanceStatuses`): what
/// `MeetingAppFinish.meetingsToEnhance` compares to find a pass that failed after the summary was written.
public struct MeetingEnhanceStatus: Sendable, Equatable {
    public var meetingID: MeetingID
    public var state: MeetingState
    public var notes: MeetingNotes
    /// The line hash each current enhancement extends, by line ID ("L3"; topics the notes do not mention are
    /// "U1", "U2").
    public var enhanced: [String: String]
    /// The meeting's enhancement work keys still stored ("<meeting>/enhance/U1-1f2e3d4c"): calls that failed or wait
    /// for the network, a key or the budget.
    public var jobKeys: [String]

    public init(meetingID: MeetingID, state: MeetingState, notes: MeetingNotes, enhanced: [String: String] = [:],
                jobKeys: [String] = []) {
        self.meetingID = meetingID
        self.state = state
        self.notes = notes
        self.enhanced = enhanced
        self.jobKeys = jobKeys
    }
}

/// One row of `action_items`, after the checks and the merge.
public struct ActionItem: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var meetingID: MeetingID
    /// Normalized task plus owner: a regeneration merges on it, keeping checkmarks and edits.
    public var taskKey: String
    public var text: String
    public var owner: String?
    public var due: String?
    public var done: Bool
    public var citeMs: Int?
    public var quote: String?
    /// The quote was found near the cited time; false shows an "unverified" chip.
    public var verified: Bool
    /// Added or edited by the user.
    public var manual: Bool
    /// Missing from the latest summary; kept, shown faded.
    public var stale: Bool

    public init(id: UUID = UUID(), meetingID: MeetingID, taskKey: String, text: String, owner: String? = nil,
                due: String? = nil, done: Bool = false, citeMs: Int? = nil, quote: String? = nil, verified: Bool,
                manual: Bool = false, stale: Bool = false) {
        self.id = id
        self.meetingID = meetingID
        self.taskKey = taskKey
        self.text = text
        self.owner = owner
        self.due = due
        self.done = done
        self.citeMs = citeMs
        self.quote = quote
        self.verified = verified
        self.manual = manual
        self.stale = stale
    }
}

/// One row of `asks`: a question about a meeting and its checked answer (SPEC 14.13).
public struct AskRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    /// Nil for asks across meetings (later).
    public var meetingID: MeetingID?
    public var question: String
    /// The skill's slash name ("email") when the ask ran a skill.
    public var skill: String?
    /// Markdown; nil while the answer is pending or after a failure.
    public var answer: String?
    /// Citations that passed the checks.
    public var citations: [Citation]
    /// The model said the meeting covers the question.
    public var enough: Bool
    /// False when citations were given but none passed: "Sources could not be checked".
    public var sourcesChecked: Bool
    public var model: String?
    public var tokens: Int?
    public var createdAt: Date

    public init(id: UUID = UUID(), meetingID: MeetingID?, question: String, skill: String? = nil, answer: String? = nil,
                citations: [Citation] = [], enough: Bool = true, sourcesChecked: Bool = true, model: String? = nil,
                tokens: Int? = nil, createdAt: Date) {
        self.id = id
        self.meetingID = meetingID
        self.question = question
        self.skill = skill
        self.answer = answer
        self.citations = citations
        self.enough = enough
        self.sourcesChecked = sourcesChecked
        self.model = model
        self.tokens = tokens
        self.createdAt = createdAt
    }
}

/// A search result across meetings (`MeetingSearch`): the matching text and where it is.
public struct MeetingSearchHit: Sendable, Equatable, Identifiable {
    public enum Source: String, Sendable, Codable { case title, notes, summary, transcript }

    public var meetingID: MeetingID
    public var source: Source
    /// The line's time for transcript hits.
    public var ms: Int?
    /// About 160 characters around the match.
    public var snippet: String
    /// Ranges of `snippet` that matched, for bold text.
    public var matches: [Range<String.Index>]
    /// `bm25()`; lower is better.
    public var rank: Double

    public init(meetingID: MeetingID, source: Source, ms: Int? = nil, snippet: String,
                matches: [Range<String.Index>] = [], rank: Double) {
        self.meetingID = meetingID
        self.source = source
        self.ms = ms
        self.snippet = snippet
        self.matches = matches
        self.rank = rank
    }

    public var id: String { "\(meetingID.uuidString)-\(source.rawValue)-\(ms ?? -1)-\(snippet.hashValue)" }
}

// MARK: - Groq budgets and LLM work

/// Rolling Whisper use of one model (`QuotaTracker.whisperUsage`), billed seconds at 10 s or more per request.
public struct WhisperUsage: Sendable, Equatable {
    public var model: WhisperModel
    public var billedSecondsLastHour: Double
    public var requestsLastHour: Int
    public var requestsLastMinute: Int
    public var billedSecondsToday: Double
    public var requestsToday: Int
    public var cooldownUntil: Date?
    /// Groq's last response headers include other clients using this organization's model allowance.
    public var snapshot: RateLimitSnapshot?
    /// Concurrent uploads reserved by the transcriber, absent from both completed calls and the last headers.
    var requestsInFlight = 0

    public init(model: WhisperModel, billedSecondsLastHour: Double = 0, requestsLastHour: Int = 0,
                requestsLastMinute: Int = 0, billedSecondsToday: Double = 0, requestsToday: Int = 0,
                cooldownUntil: Date? = nil, snapshot: RateLimitSnapshot? = nil) {
        self.model = model
        self.billedSecondsLastHour = billedSecondsLastHour
        self.requestsLastHour = requestsLastHour
        self.requestsLastMinute = requestsLastMinute
        self.billedSecondsToday = billedSecondsToday
        self.requestsToday = requestsToday
        self.cooldownUntil = cooldownUntil
        self.snapshot = snapshot
    }
}

/// One chat model's use on Groq's day and in the last 60 s (`QuotaTracker.chatUsage`).
public struct ChatModelUsage: Sendable, Equatable {
    public var model: String
    public var requestsToday: Int
    public var tokensToday: Int
    public var requestsLastMinute: Int
    public var tokensLastMinute: Int
    /// The newest rate-limit headers for the model.
    public var snapshot: RateLimitSnapshot?
    public var cooldownUntil: Date?

    public init(model: String, requestsToday: Int = 0, tokensToday: Int = 0, requestsLastMinute: Int = 0,
                tokensLastMinute: Int = 0, snapshot: RateLimitSnapshot? = nil, cooldownUntil: Date? = nil) {
        self.model = model
        self.requestsToday = requestsToday
        self.tokensToday = tokensToday
        self.requestsLastMinute = requestsLastMinute
        self.tokensLastMinute = tokensLastMinute
        self.snapshot = snapshot
        self.cooldownUntil = cooldownUntil
    }
}

/// Where a chunk goes now (`WhisperBudget.route`, SPEC 14.10).
public enum WhisperRoute: Sendable, Equatable {
    case groq(WhisperModel)
    /// On-device transcription of the trimmed audio for either track.
    case local
    case wait(until: Date)
}

/// Work order of the LLM scheduler: foreground work first, a running call is never cancelled.
public enum LLMPriority: Int, Codable, Sendable, Comparable, CaseIterable {
    case title = 0
    case partMap = 1
    case enhance = 2
    case finalSummary = 3
    /// Ask, a skill, What did I miss?
    case foreground = 4

    public static func < (lhs: LLMPriority, rhs: LLMPriority) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// One chat call through the scheduler.
public struct LLMCall: Sendable {
    /// Stable work key, for example "<meeting>/part/3" or "<meeting>/summary": attempts and backoff persist under it.
    public var key: String
    public var meetingID: MeetingID?
    public var priority: LLMPriority
    /// gpt-oss only: meetings never use the dictation cleanup model.
    public var request: ChatRequest
    /// `PromptBuilder.estimateTokens` of system plus user.
    public var estimatedInputTokens: Int

    public init(key: String, meetingID: MeetingID?, priority: LLMPriority, request: ChatRequest,
                estimatedInputTokens: Int) {
        self.key = key
        self.meetingID = meetingID
        self.priority = priority
        self.request = request
        self.estimatedInputTokens = estimatedInputTokens
    }

    /// What the call can use of the model's minute: input plus the completion cap.
    public var estimatedTotalTokens: Int { estimatedInputTokens + request.maxCompletionTokens }
}

public enum LLMJobStatus: String, Codable, Sendable { case pending, running, done, failed }

/// One row of `llm_jobs`: durable attempts and backoff of one work key.
public struct LLMJobRecord: Codable, Sendable, Equatable {
    public var key: String
    public var meetingID: MeetingID?
    /// The work kind, for logs and recovery ("part", "group", "summary", "enhance", "title", "ask", "skill").
    public var kind: String
    public var priority: LLMPriority
    public var model: String
    public var status: LLMJobStatus
    public var notBefore: Date?
    public var attempts: Int
    public var createdAt: Date

    public init(key: String, meetingID: MeetingID?, kind: String, priority: LLMPriority, model: String,
                status: LLMJobStatus = .pending, notBefore: Date? = nil, attempts: Int = 0, createdAt: Date) {
        self.key = key
        self.meetingID = meetingID
        self.kind = kind
        self.priority = priority
        self.model = model
        self.status = status
        self.notBefore = notBefore
        self.attempts = attempts
        self.createdAt = createdAt
    }
}

public enum LLMSchedulerError: Error, Sendable, Equatable {
    /// Background meeting work stops at 85% of the model's daily tokens; foreground work may use the rest.
    case dailyBudget(model: String)
    /// The call can never fit one minute (input plus completion over 7,200 tokens).
    case tooLarge(tokens: Int)
    /// Meetings never call the dictation cleanup model.
    case modelNotAllowed(String)
}

// MARK: - Audio levels and processes

/// Meter levels of both tracks, 0 to 1 (`MeetingLevelScale`), about 15 updates a second while recording.
public struct TrackLevels: Sendable, Equatable {
    public var me: Float
    public var them: Float

    public init(me: Float = 0, them: Float = 0) {
        self.me = me
        self.them = them
    }

    public static let silent = TrackLevels()

    public subscript(track: Track) -> Float {
        get { track == .me ? me : them }
        set { if track == .me { me = newValue } else { them = newValue } }
    }
}

/// dBFS to a meter level: -60 dBFS and below is 0, -10 dBFS and above is 1, linear in between.
public enum MeetingLevelScale {
    public static let floorDBFS: Float = -60
    public static let ceilingDBFS: Float = -10

    public static func level(dBFS: Float) -> Float {
        min(1, max(0, (dBFS - floorDBFS) / (ceilingDBFS - floorDBFS)))
    }
}

/// One process the HAL lists (`kAudioHardwarePropertyProcessObjectList`), read with no permission.
public struct AudioProcessInfo: Sendable, Equatable, Hashable {
    public var pid: Int32
    /// `kAudioProcessPropertyBundleID`; helpers report their own ("com.google.Chrome.helper").
    public var bundleID: String?
    /// The app the process works for, when it differs from the process's own bundle ID: the outermost .app the
    /// process runs from (helpers inside Chrome.app), else the app of its responsible process (WebKit's GPU and
    /// content services run outside any app, for Safari, a Safari web app or any app with a web view). Nil when
    /// unknown.
    public var enclosingAppBundleID: String?
    /// The process name, for daemons ("avconferenced", "callservicesd").
    public var processName: String?
    public var isRunningInput: Bool
    public var isRunningOutput: Bool

    public init(pid: Int32, bundleID: String?, enclosingAppBundleID: String? = nil, processName: String? = nil,
                isRunningInput: Bool, isRunningOutput: Bool) {
        self.pid = pid
        self.bundleID = bundleID
        self.enclosingAppBundleID = enclosingAppBundleID
        self.processName = processName
        self.isRunningInput = isRunningInput
        self.isRunningOutput = isRunningOutput
    }
}

/// The HAL process list at one moment (`CallMonitor`), Yapnip's own process already removed.
public struct AudioProcessSnapshot: Sendable, Equatable {
    public var at: Date
    public var processes: [AudioProcessInfo]

    public init(at: Date, processes: [AudioProcessInfo]) {
        self.at = at
        self.processes = processes
    }
}

/// What the Accessibility probe read from one browser or Safari web app (`CallProbe`). Call detection uses it on
/// the Mac only: it is never stored, logged or sent.
public struct BrowserPageInfo: Sendable, Equatable {
    public var bundleID: String
    /// `AXURL` of the web area in the focused window, when Accessibility exposes it.
    public var url: String?
    /// The focused window's title (its front tab); nil when no window is focused. Weak call signs count only here
    /// and in `url`.
    public var focusedTitle: String?
    /// Every other title the browser shows: its other windows and the tabs in each window's tab strip.
    public var otherTitles: [String]
    /// URLs of other windows' active pages when the frontmost web app is in a separate browser process.
    public var otherURLs: [String]
    public var readAt: Date

    public init(bundleID: String, url: String?, focusedTitle: String?, otherTitles: [String] = [],
                otherURLs: [String] = [], readAt: Date) {
        self.bundleID = bundleID
        self.url = url
        self.focusedTitle = focusedTitle
        self.otherTitles = otherTitles
        self.otherURLs = otherURLs
        self.readAt = readAt
    }
}
