import Foundation
import Synchronization

// The seams of the Notetaker (SPEC 14): what the transcriber, the LLM scheduler and the engines need from the
// store, the clock, the audio files and the prompts. `MeetingStore` implements the store protocols; tests use
// in-memory fakes and `ManualMeetingClock`.

// MARK: - Store

/// The chunk queue and the transcript rows, for `MeetingTranscriber` and `EchoDedupe`.
/// Every method throws the store's error on a SQLite failure; callers log the failure and retry later.
/// Rows that belong to a meeting (chunks, lines, marks) are written only while the meeting has a row; otherwise
/// the write throws `MeetingStoreError.notFound` and saves nothing, so nothing of a deleted meeting comes back.
/// Updates of a meeting that is gone (`updateChunk`, `setPendingSeconds`) do nothing.
public protocol TranscriptStore: Sendable {
    /// Queues a chunk, once per chunk ID: a second insert with a known ID is ignored, so a replay never undoes
    /// progress. Throws `MeetingStoreError.notFound` when the meeting has no row.
    func insertChunk(_ chunk: ChunkJob) async throws
    /// Saves every field of `chunk` (status, attempts, retry time, failure, model, prompt). A chunk with no row is
    /// skipped.
    func updateChunk(_ chunk: ChunkJob) async throws
    /// The meeting's chunks, both tracks, ordered by start sample.
    func chunks(meetingID: MeetingID) async throws -> [ChunkJob]
    /// Chunks of every meeting still `pending` or `sending` (a crash or quit left them), oldest meeting first, then
    /// by start sample. `sending` means the request never finished: send it again.
    func unfinishedChunks() async throws -> [ChunkJob]
    /// Saves `chunk` (status `done` or `local`) and inserts its segments, full-text index included, in one
    /// transaction. Returns the segments with their row IDs. A segment without a speaker takes the name its track
    /// was renamed to: the speaker of the newest line on that track, nil when it was never renamed. Throws
    /// `MeetingStoreError.notFound`, saving nothing, when the meeting has no row.
    func completeChunk(_ chunk: ChunkJob, segments: [TranscriptSegment]) async throws -> [TranscriptSegment]
    /// The meeting's segments by start time; hidden ones only when asked.
    func segments(meetingID: MeetingID, includeHidden: Bool) async throws -> [TranscriptSegment]
    /// The newest visible segments of one track that start before `beforeMs`, oldest first (the Whisper prompt's
    /// tail of the previous chunk).
    func recentSegments(meetingID: MeetingID, track: Track, beforeMs: Int, limit: Int) async throws
        -> [TranscriptSegment]
    /// Hides or shows lines without bumping the meeting's revision (echo and hallucination checks).
    func setHidden(_ hidden: SegmentHidden?, segmentIDs: [Int64]) async throws
    /// Adds a mark or replaces one in place: marks are keyed by meeting, kind, track and `startMs`, and a mark with
    /// a stored key replaces that mark's `endMs` and `label`. So a span is saved open (`endMs` nil) when it starts
    /// and again, closed, when it ends; one a crash left open runs to the end of what is read
    /// (`MeetingMark.sampleRange(openEnd:)`). Throws `MeetingStoreError.notFound` when the meeting has no row.
    func addMark(_ mark: MeetingMark) async throws
    func marks(meetingID: MeetingID) async throws -> [MeetingMark]
    /// "Transcribing, 12 min left" reads this. A meeting with no row is skipped.
    func setPendingSeconds(_ seconds: Double, meetingID: MeetingID) async throws
}

/// The meeting row, notes, generated text and asks, for `SummaryEngine`, `NoteEnhancer` and `AskEngine`.
/// Artifacts, action items and asks that name a meeting are written only while the meeting has a row; otherwise
/// the write throws `MeetingStoreError.notFound`. `setTitle` and `setState` skip a meeting with no row.
public protocol NotesStore: Sendable {
    func meeting(_ id: MeetingID) async throws -> MeetingRecord?
    func chunks(meetingID: MeetingID) async throws -> [ChunkJob]
    func segments(meetingID: MeetingID, includeHidden: Bool) async throws -> [TranscriptSegment]
    func marks(meetingID: MeetingID) async throws -> [MeetingMark]
    func notes(meetingID: MeetingID) async throws -> MeetingNotes?
    /// Current artifacts (not superseded) of the meeting, of one kind or all, oldest first.
    func artifacts(meetingID: MeetingID, kind: ArtifactKind?) async throws -> [Artifact]
    /// Inserts `artifact` and marks the current artifact with the same kind, part index and line ID superseded.
    /// Callers never pass an automatic replacement for an `edited` artifact: they flag the summary outdated instead.
    /// Throws `MeetingStoreError.notFound` when the meeting has no row.
    func saveArtifact(_ artifact: Artifact) async throws
    func actionItems(meetingID: MeetingID) async throws -> [ActionItem]
    /// Replaces the meeting's action items; the merge (checkmarks, edits, stale items) is the caller's. Throws
    /// `MeetingStoreError.notFound` when the meeting has no row.
    func replaceActionItems(_ items: [ActionItem], meetingID: MeetingID) async throws
    /// Sets the title unless the user named the meeting and `source` is not `.user`. A meeting with no row is
    /// skipped.
    func setTitle(_ title: String, source: MeetingTitleSource, meetingID: MeetingID) async throws
    /// A meeting with no row is skipped.
    func setState(_ state: MeetingState, meetingID: MeetingID) async throws
    /// BM25 matches of `query` among the meeting's visible segments (porter stemming), best first.
    func searchSegments(meetingID: MeetingID, query: String, limit: Int) async throws -> [SegmentHit]
    /// Inserts or replaces the ask by ID (a pending question first, then its answer). Throws
    /// `MeetingStoreError.notFound` when the ask names a meeting with no row; an ask across meetings names none.
    func saveAsk(_ ask: AskRecord) async throws
    func asks(meetingID: MeetingID) async throws -> [AskRecord]
}

/// Durable attempts and backoff of LLM work keys, for `LLMScheduler`.
public protocol LLMJobStore: Sendable {
    /// Inserts or replaces by key.
    func saveJob(_ job: LLMJobRecord) async throws
    /// Updates an existing job by key. A removed job stays removed.
    func updateJob(_ job: LLMJobRecord) async throws
    func job(key: String) async throws -> LLMJobRecord?
    /// Jobs still `pending` or `running` (a quit interrupted them), oldest first.
    func pendingJobs() async throws -> [LLMJobRecord]
    func deleteJob(key: String) async throws
}

/// Everything the meeting pipeline reads and writes. `MeetingStore` conforms.
public typealias MeetingStoring = TranscriptStore & NotesStore & LLMJobStore

// MARK: - LLM scheduling

/// Sends chat calls within each model's minute budget (SPEC 14.14). `LLMScheduler` conforms; engine tests pass
/// a direct stand-in.
public protocol LLMScheduling: Sendable {
    /// Waits until the model's rolling minute has room for `call.estimatedTotalTokens` (foreground calls first),
    /// sends, records usage and rate limits in `QuotaTracker`, and returns the answer. A 429 waits for its
    /// retry-after and tries again; `finish_reason == "length"` is the caller's to handle.
    /// Throws `GroqError`, `LLMSchedulerError` or `CancellationError`.
    func perform(_ call: LLMCall) async throws -> ChatResponse
    /// `perform(_:)`, telling `onWait` when the call has to wait (the time it should be able to start, again
    /// whenever that moves) and nil once it is sent after a wait, so progress can say "Waiting for Groq".
    func perform(_ call: LLMCall, onWait: @escaping @Sendable (Date?) -> Void) async throws -> ChatResponse
}

extension LLMScheduling {
    /// For a scheduler that does not report waits: sends through `perform(_:)` and never calls `onWait`.
    public func perform(_ call: LLMCall, onWait: @escaping @Sendable (Date?) -> Void) async throws -> ChatResponse {
        try await perform(call)
    }
}

// MARK: - Clock

/// Time for the meeting pipeline, so tests can drive waits, retries and rolling windows.
public protocol MeetingClock: Sendable {
    func now() -> Date
    /// Returns at `deadline` (at once when it passed); throws `CancellationError` when the task is cancelled.
    func sleep(until deadline: Date) async throws
}

public struct SystemMeetingClock: MeetingClock {
    public init() {}

    public func now() -> Date { Date() }

    public func sleep(until deadline: Date) async throws {
        let delay = deadline.timeIntervalSinceNow
        guard delay > 0 else { return }
        try await Task.sleep(for: .seconds(delay))
    }
}

/// A clock that moves only when told. `advance(by:)` wakes every sleeper whose deadline passed, earliest first.
public final class ManualMeetingClock: MeetingClock, Sendable {
    private struct Sleeper {
        let deadline: Date
        let continuation: CheckedContinuation<Void, any Error>
    }

    private struct State {
        var now: Date
        var sleepers: [UUID: Sleeper] = [:]
    }

    private let state: Mutex<State>

    public init(start: Date = Date(timeIntervalSince1970: 1_796_000_000)) {
        state = Mutex(State(now: start))
    }

    public func now() -> Date { state.withLock { $0.now } }

    /// Tasks sleeping now; tests wait for the code under test to reach a sleep before advancing.
    public var sleeperCount: Int { state.withLock { $0.sleepers.count } }

    public func sleep(until deadline: Date) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let immediate: Result<Void, any Error>? = state.withLock { state in
                    if Task.isCancelled { return .failure(CancellationError()) }
                    if deadline <= state.now { return .success(()) }
                    state.sleepers[id] = Sleeper(deadline: deadline, continuation: continuation)
                    return nil
                }
                if let immediate { continuation.resume(with: immediate) }
            }
        } onCancel: {
            let sleeper = state.withLock { $0.sleepers.removeValue(forKey: id) }
            sleeper?.continuation.resume(throwing: CancellationError())
        }
    }

    public func advance(by seconds: TimeInterval) {
        let woken = state.withLock { state -> [CheckedContinuation<Void, any Error>] in
            state.now = state.now.addingTimeInterval(seconds)
            let due = state.sleepers.filter { $0.value.deadline <= state.now }.sorted { $0.value.deadline < $1.value.deadline }
            for (id, _) in due { state.sleepers[id] = nil }
            return due.map(\.value.continuation)
        }
        for continuation in woken { continuation.resume() }
    }

    /// Yields until at least `count` tasks sleep, at most about `limit` yields; returns whether they do.
    @discardableResult
    public func waitForSleepers(_ count: Int = 1, limit: Int = 10_000) async -> Bool {
        for _ in 0..<limit {
            if sleeperCount >= count { return true }
            await Task.yield()
        }
        return sleeperCount >= count
    }
}

// MARK: - On-device speech (v1.1)

/// On-device transcription for either meeting track, provided by UtterApp's AppleSpeechTranscriber.
public protocol LocalTranscriber: Sendable {
    func isAvailable() async -> Bool
    /// Transcribes one chunk's upload audio (16 kHz mono). Segment times are seconds from the audio's start, the
    /// same trimmed time Whisper's segments use.
    func transcribe(_ audio: PCMAudio) async throws -> [WhisperSegment]
}

// MARK: - Audio files

/// Reads a meeting track's raw PCM: Int16 little endian, 16 kHz mono, sample `i` at meeting time `i / 16` ms,
/// appended in 100 ms batches by the recorder. A file shorter than a range reads as far as it goes.
public struct MeetingPCMReader: Sendable {
    public let files: MeetingFiles

    public init(files: MeetingFiles) {
        self.files = files
    }

    /// Samples on disk for the track; 0 when the file is missing.
    public func sampleCount(_ id: MeetingID, _ track: Track) -> Int {
        let url = files.pcm(id, track)
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber else { return 0 }
        return size.intValue / 2
    }

    /// The samples of `range`, clamped to the file, with every `silenced` range set to zero (dictated spans are
    /// never uploaded). A missing file reads as empty; throws when the file exists but cannot be read.
    public func read(_ id: MeetingID, _ track: Track, range: Range<Int>, silenced: [Range<Int>] = []) throws -> [Int16] {
        let available = sampleCount(id, track)
        let lower = max(0, min(range.lowerBound, available))
        let upper = max(lower, min(range.upperBound, available))
        guard upper > lower else { return [] }
        let handle = try FileHandle(forReadingFrom: files.pcm(id, track))
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(lower * 2))
        let data = try handle.read(upToCount: (upper - lower) * 2) ?? Data()
        let count = data.count / 2
        var samples = [Int16](repeating: 0, count: count)
        samples.withUnsafeMutableBytes { buffer in
            _ = data.copyBytes(to: buffer, count: count * 2)
        }
        for index in samples.indices { samples[index] = Int16(littleEndian: samples[index]) }
        for silence in silenced {
            let from = max(silence.lowerBound, lower) - lower
            let to = min(silence.upperBound, lower + samples.count) - lower
            if to > from { samples.replaceSubrange(from..<to, with: repeatElement(0, count: to - from)) }
        }
        return samples
    }
}

// MARK: - Prompts

/// A meeting prompt file and its version (a hash of the text), which artifacts record.
public struct MeetingPrompt: Sendable, Equatable {
    public var name: String
    public var text: String
    public var version: String

    public init(name: String, text: String) {
        self.name = name
        self.text = text
        version = MeetingPrompts.version(of: text)
    }
}

/// Loads `Resources/Prompts/meeting/<name>.md` and the built-in skills in `meeting/skills/`. Yapnip's own prompts:
/// written for Yapnip, never copied from another project.
public enum MeetingPrompts {
    public static let partSummary = "part_summary"
    public static let groupSummary = "group_summary"
    public static let finalSummary = "final_summary"
    public static let title = "title"
    public static let enhanceNotes = "enhance_notes"
    public static let ask = "ask"

    /// The bundled prompt `name`; throws `PromptLibraryError.missing` when it is absent or blank.
    public static func load(_ name: String) throws -> MeetingPrompt {
        guard let root = Bundle.module.url(forResource: "Prompts", withExtension: nil) else {
            throw PromptLibraryError.missing("Prompts")
        }
        return try load(name, directory: root.appending(path: "meeting"))
    }

    /// The prompt `name` from a folder laid out like `Prompts/meeting` (yapnip-cli tries prompt revisions with it).
    public static func load(_ name: String, directory: URL) throws -> MeetingPrompt {
        let file = name.hasSuffix(".md") ? name : name + ".md"
        guard let text = try? String(contentsOf: directory.appending(path: file), encoding: .utf8) else {
            throw PromptLibraryError.missing("meeting/\(file)")
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw PromptLibraryError.missing("meeting/\(file)") }
        return MeetingPrompt(name: name, text: trimmed)
    }

    /// The built-in skill files, sorted by name; empty when none are bundled.
    public static func skillFiles() -> [URL] {
        guard let root = Bundle.module.url(forResource: "Prompts", withExtension: nil) else { return [] }
        return skillFiles(directory: root.appending(path: "meeting/skills"))
    }

    /// The `.md` files of a skills folder, sorted by name.
    public static func skillFiles(directory: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasSuffix(".md") && !$0.hasPrefix(".") }.sorted().map { directory.appending(path: $0) }
    }

    /// FNV-1a 64 of the UTF-8 text, as 16 hex digits: stable across launches and machines.
    public static func version(of text: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(format: "%016llx", hash)
    }
}
