// The one-microphone flag (Them says under a tenth of the words) follows Yogurt's oneMic in
// app/src/main/notes/enhance.ts, commit e48167c434312f9f0eef9889229e63b1485107db, MIT licence.
import Foundation

/// A step of the summary's progress list (SPEC 14.12).
public enum SummaryStage: Sendable, Equatable {
    /// Waiting for the last chunks of the transcript.
    case finishingTranscript
    /// Part summaries done, reused ones included, out of all parts.
    case readingParts(done: Int, total: Int)
    case writingSummary
    case title
    /// A model's minute or a cooldown holds the next call until about then.
    case waitingForGroq(until: Date)
}

public enum SummaryError: Error, Sendable, Equatable {
    /// The meeting has no transcript lines, or is gone.
    case nothingToSummarize
    /// No answer could be read: JSON twice, then Markdown.
    case malformed
}

/// Writes a meeting's summary by map and reduce (SPEC 14.12).
///
/// - **Parts.** The visible transcript is cut into parts of 10 minutes or 3,500 tokens at turn boundaries
///   (`SummaryParts`). A part is final when every chunk up to its end is settled and both tracks have been chunked
///   past it (or recording went 200 s beyond it); the last part is final once the meeting stopped and every chunk
///   settled. Final parts keep their bounds (`inputThroughMs`), so later lines never move them.
/// - **Map.** Each part becomes a part summary, during the meeting as soon as it is final (`transcriptAdvanced`), on
///   gpt-oss-120b, which keeps commitments gpt-oss-20b drops; the scheduler sends it to gpt-oss-20b instead when the
///   large model has used half its day or its minute is busy. A part whose prompt and prompt version are unchanged
///   is never sent again: part and group prompts leave out the meeting's title and app, which only the final step
///   reads, so renaming the meeting maps nothing again. A renamed speaker does: the part's lines carry the name, and
///   who said what decides owners. `nextWake` says when time alone makes the next part final.
/// - **After Stop.** The final step on gpt-oss-120b follows the last maps at once and shares their model's minute
///   (7,200 tokens). A map there uses its input and about `largeMapAnswerTokens` once answered, and the final step
///   holds its input and its 1,800 token cap while it runs, so one short map fits beside it and two full ones do
///   not: maps and merges written for the final step ask gpt-oss-20b, whose minute is separate, once the 120b ones
///   would leave the final step waiting up to a minute behind them.
/// - **Groups.** When the part summaries come to more than 3,600 tokens, runs of them up to 3,600 tokens are merged
///   the same way (closed runs already during the meeting), again a level up if needed.
/// - **Reduce.** gpt-oss-120b writes the summary from the part or group summaries and My thoughts (at most 800
///   tokens: headings and first lines first). A meeting that is one part is summarized from its transcript.
/// - **Checks.** Cited times must be transcript lines; action items go through `ActionItemChecker` and merge with the
///   stored ones (checkmarks and edits kept, vanished items stale).
/// - **Title.** gpt-oss-20b names a meeting whose title is still automatic, at most 60 characters.
///
/// Every call is a `ChatRequest.meeting` through the scheduler, within 6,000 input and 7,200 total tokens. An answer
/// that is not the JSON asked for is asked again once with the problem named (with JSON mode off when Groq refused
/// to validate the first), then as plain Markdown. Artifacts
/// record the revision and transcript time they read, the model and the prompt version. An edited summary is never
/// replaced automatically; `regenerate`, the user's Update summary, replaces it only once the new one is written.
/// One edited before the transcript was complete stays partial (`isPartial`): parts keep being mapped for it, and
/// `finish` waits for the transcript as without it before it settles the meeting with it.
///
/// A meeting deleted meanwhile ends the work for it at its next store write or read: `finish` and `regenerate`
/// throw `MeetingStoreError.notFound` (the store's own "gone", which callers treat as quiet; `nothingToSummarize` is
/// a meeting with no lines), `transcriptAdvanced` stops quietly, `nextWake` is nil, and nothing is kept for it here.
public actor SummaryEngine {
    // Budgets (SPEC 14.14).
    /// gpt-oss-120b reasons for up to 800 tokens of these at low effort, then writes the JSON.
    static let partCompletionTokens = 2_000
    static let groupCompletionTokens = 1_600
    static let summaryCompletionTokens = 1_800
    static let titleCompletionTokens = 300
    /// Part summaries above this together are merged in groups of at most this many tokens.
    static let groupTokens = 3_600
    static let notesTokens = 800
    /// My thoughts never shrink below this to make room in the reduce.
    static let notesFloorTokens = 200
    static let groupLevels = 3
    /// A kept part this large (after renames) is cut afresh.
    static let frozenPartTokens = 4_500
    /// A part is final this long after its end even when one track made no chunk (it was silent): no chunk stays
    /// open longer than `MeetingChunkerConfig.longestOpenMs` past where its track's frames have reached the chunker,
    /// so by then the audio at the part's end is in a closed chunk; the rest is a margin for the recorder's
    /// hold-back and the queue.
    static let trackLagMs = MeetingChunkerConfig().longestOpenMs + 20_000
    static let pollSeconds: TimeInterval = 5
    static let titleCharacters = 60
    /// What a map or merge on gpt-oss-120b uses of its minute besides its input: 120b reasons at low effort too, and
    /// one part's answer took 1,349 tokens, 782 of them reasoning.
    static let largeMapAnswerTokens = 1_400
    /// A part summary not written yet, as the final step will read it (that answer's JSON was 567 tokens).
    static let partSummaryTokens = 450

    private let store: any NotesStore
    private let scheduler: any LLMScheduling
    private let clock: any MeetingClock
    private let loadPrompt: @Sendable (String) throws -> MeetingPrompt
    private let progressContinuation: AsyncStream<(MeetingID, SummaryStage)>.Continuation

    /// The steps of `finish` and `regenerate` as they happen (`transcriptAdvanced` works quietly).
    public nonisolated let progress: AsyncStream<(MeetingID, SummaryStage)>

    private var prompts: [String: MeetingPrompt] = [:]
    /// One pass at a time per meeting; the rest queue here.
    private var busy: Set<MeetingID> = []
    private var queued: [MeetingID: [CheckedContinuation<Void, Never>]] = [:]
    /// `transcriptAdvanced` came while a pass ran: the pass goes round again.
    private var rerun: Set<MeetingID> = []
    /// Sleeps of `finish` waiting for the transcript, cut short by `transcriptAdvanced`.
    private var pauses: [MeetingID: [UUID: Task<Void, Never>]] = [:]

    /// `prompts` reads a prompt file by name (`MeetingPrompts`); a tool may pass other prompt text.
    public init(store: any NotesStore, scheduler: any LLMScheduling, clock: any MeetingClock = SystemMeetingClock(),
                prompts: @escaping @Sendable (String) throws -> MeetingPrompt = { try MeetingPrompts.load($0) }) {
        self.store = store
        self.scheduler = scheduler
        self.clock = clock
        loadPrompt = prompts
        let (stream, continuation) = AsyncStream.makeStream(of: (MeetingID, SummaryStage).self,
                                                            bufferingPolicy: .bufferingNewest(64))
        progress = stream
        progressContinuation = continuation
    }

    deinit { progressContinuation.finish() }

    // MARK: - API

    /// Maps the parts that became final, and merges closed groups, while the meeting runs or its transcript
    /// finishes. Errors are left for `finish` to meet again.
    public func transcriptAdvanced(_ meetingID: MeetingID) async {
        for pause in (pauses[meetingID] ?? [:]).values { pause.cancel() }
        await advance(meetingID)
    }

    /// The summary once the transcript is complete: waits for the meeting to stop and every chunk to settle (mapping
    /// parts meanwhile), then writes it. A summary already written for the whole transcript, or edited, is returned
    /// as it is, and settles the meeting once its transcript is complete. `force` (Summarize now) writes one at once from the transcript so far, marked partial, and a later
    /// `finish` replaces it with the full one. The meeting goes `summarizing` and then `ready`, or `failed` when no
    /// answer could be read and there is no earlier summary; any other error (offline, no key, the day's budget)
    /// leaves it `summarizing` for the app to try again.
    public func finish(_ meetingID: MeetingID, force: Bool = false) async throws -> MeetingSummaryDoc {
        if !force { try await waitForTranscript(meetingID) }
        await acquire(meetingID)
        defer { release(meetingID) }
        return try await generate(meetingID, mode: force ? .forced : .finish)
    }

    /// Update summary: writes a new summary from the transcript and notes as they are now, reusing unchanged part
    /// and group summaries. The current summary, even an edited one, stays until the new one is saved.
    public func regenerate(_ meetingID: MeetingID) async throws -> MeetingSummaryDoc {
        await acquire(meetingID)
        defer { release(meetingID) }
        return try await generate(meetingID, mode: .regenerate)
    }

    /// The transcript or notes changed since the summary was written: the meeting's revision moved, or the
    /// transcript's lines differ (more lines after Summarize now, a retried chunk). False without a summary.
    public func outdated(_ meetingID: MeetingID) async throws -> Bool {
        guard let meeting = try await store.meeting(meetingID),
              let summary = try await store.artifacts(meetingID: meetingID, kind: .summary).last else { return false }
        if meeting.revision != summary.inputRevision { return true }
        guard let read = Self.string("input", in: summary) else { return false }
        let segments = try await store.segments(meetingID: meetingID, includeHidden: false)
        return read != Self.transcriptFingerprint(Self.promptLines(segments))
    }

    /// The summary was written, or edited from one written, before the transcript was complete (Summarize now during
    /// the call): it covers only part of the meeting.
    public static func isPartial(_ summary: Artifact) -> Bool { flag("partial", in: summary) }

    /// When time alone makes the next part final while the meeting records: the first part not final yet waits for a
    /// track that made no chunk past its end (silent, or held back by a dictation take) until the recording is
    /// `trackLagMs` past it. Nil when that part waits for a chunk being transcribed or is the part still growing, when
    /// the meeting is not recording (a pause stops its time), or when a summary of the whole transcript stands;
    /// never sooner than `pollSeconds` from now. The app calls `transcriptAdvanced` then, as on every saved line, and
    /// asks again after each call.
    public func nextWake(_ meetingID: MeetingID) async -> Date? {
        guard let meeting = try? await store.meeting(meetingID), meeting.state == .recording,
              let input = try? await load(meetingID), !input.lines.isEmpty else { return nil }
        if let summary = input.current(.summary).last, !Self.isPartial(summary) { return nil }
        let all = parts(input)
        guard all.count > 1, let next = all.first(where: { !isFinal($0, input) }),
              let at = finalAt(next, input) else { return nil }
        let wait = Double(at - Self.recorded(input)) / 1_000
        return clock.now().addingTimeInterval(max(Self.pollSeconds, wait))
    }

    // MARK: - Passes

    private enum Mode { case finish, forced, regenerate }

    private func advance(_ id: MeetingID) async {
        guard !busy.contains(id) else {
            rerun.insert(id)
            return
        }
        await acquire(id)
        defer { release(id) }
        repeat {
            rerun.remove(id)
            try? await mapReady(id)
        } while rerun.contains(id) && !Task.isCancelled
    }

    /// Maps final parts in order and merges closed groups of them, until the first part that is not final. A
    /// transcript that is one part waits: its summary reads the transcript itself. A summary written for the whole
    /// transcript stops the maps; a partial one, edited or not, does not.
    private func mapReady(_ id: MeetingID) async throws {
        guard let input = try await load(id), !input.lines.isEmpty else { return }
        if let summary = input.current(.summary).last, !Self.isPartial(summary) { return }
        let all = parts(input)
        guard all.count > 1 else { return }
        let cites = SummaryCiteIndex(input.lines)
        var items: [ReduceItem] = []
        for part in all {
            guard isFinal(part, input) else { break }
            let mapped = try await mapPart(part, input, final: true, cites: cites, stage: nil)
            items.append(mapped.item)
        }
        if Self.tokens(items) > Self.groupTokens {
            var room = Int.max
            _ = try await merge(items, level: 1, closedOnly: true, input: input, cites: cites, room: &room, stage: nil)
        }
    }

    private func waitForTranscript(_ id: MeetingID) async throws {
        var announced = false
        var seen: (count: Int, settled: Int)?
        while true {
            try Task.checkCancellation()
            guard let meeting = try await store.meeting(id) else { throw MeetingStoreError.notFound }
            if let summary = try await store.artifacts(meetingID: id, kind: .summary).last, !Self.isPartial(summary) {
                return
            }
            let chunks = try await store.chunks(meetingID: id)
            if !meeting.state.isLive, chunks.allSatisfy(\.status.isSettled) { return }
            if !announced {
                emit(id, .finishingTranscript)
                announced = true
            }
            let now = (count: chunks.count, settled: chunks.filter(\.status.isSettled).count)
            if seen.map({ $0 != now }) ?? true {
                seen = now
                await advance(id)
            }
            try await pause(id)
        }
    }

    /// Sleeps `pollSeconds` on the clock, or until `transcriptAdvanced` cuts it short.
    private func pause(_ id: MeetingID) async throws {
        let deadline = clock.now().addingTimeInterval(Self.pollSeconds)
        let clock = self.clock
        let token = UUID()
        let sleeper = Task { _ = try? await clock.sleep(until: deadline) }
        pauses[id, default: [:]][token] = sleeper
        await withTaskCancellationHandler {
            await sleeper.value
        } onCancel: {
            sleeper.cancel()
        }
        pauses[id]?[token] = nil
        if pauses[id]?.isEmpty == true { pauses[id] = nil }
        try Task.checkCancellation()
    }

    private func acquire(_ id: MeetingID) async {
        guard busy.contains(id) else {
            busy.insert(id)
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queued[id, default: []].append(continuation)
        }
    }

    private func release(_ id: MeetingID) {
        guard var waiting = queued[id], !waiting.isEmpty else {
            busy.remove(id)
            return
        }
        let next = waiting.removeFirst()
        queued[id] = waiting.isEmpty ? nil : waiting
        next.resume()
    }

    // MARK: - Summary

    private func generate(_ id: MeetingID, mode: Mode) async throws -> MeetingSummaryDoc {
        guard let input = try await load(id) else { throw MeetingStoreError.notFound }
        let current = input.current(.summary).last
        if mode != .regenerate, let current {
            let doc = Self.doc(from: current)
            if current.edited || !Self.isPartial(current) {
                // Kept as it is; with the transcript complete the meeting is done with it.
                if input.complete, [.transcribing, .interrupted, .summarizing].contains(input.meeting.state) {
                    try await store.setState(.ready, meetingID: id)
                }
                return doc
            }
            if mode == .forced, current.inputRevision == input.meeting.revision,
               Self.string("input", in: current) == Self.transcriptFingerprint(input.lines) { return doc }
        }
        // The meeting's state follows the summary only once its transcript is complete.
        let settles = input.complete
        guard !input.lines.isEmpty else {
            if settles, current == nil { try? await store.setState(.ready, meetingID: id) }
            throw SummaryError.nothingToSummarize
        }
        if settles { try await store.setState(.summarizing, meetingID: id) }
        do {
            let doc = try await write(input, mode: mode)
            if settles { try await store.setState(.ready, meetingID: id) }
            return doc
        } catch {
            if settles {
                if current != nil {
                    try? await store.setState(.ready, meetingID: id)
                } else if (error as? SummaryError) == .malformed {
                    try? await store.setState(.failed, meetingID: id)
                }
            }
            throw error
        }
    }

    private func write(_ input: Input, mode: Mode) async throws -> MeetingSummaryDoc {
        let id = input.meeting.id
        let cites = SummaryCiteIndex(input.lines)
        let prompt = try promptFile(MeetingPrompts.finalSummary)
        let system = PromptBuilder.estimateTokens(prompt.text)
        let limit = Self.inputLimit(completion: Self.summaryCompletionTokens)
        let allParts = parts(input)
        let header = Self.header(input.meeting, lines: input.lines, rows: Self.summaryRows(input))
        let rawNotes = input.notes?.body ?? ""
        var notesBudget = Self.notesTokens
        var notes = Self.cutNotes(rawNotes, budget: notesBudget)
        var tag = "parts"
        var body: [String] = []
        if allParts.count == 1 {
            let transcript = allParts[0].lines.map(MeetingTranscriptText.line).joined(separator: "\n")
            let user = Self.summaryUser(header: header, notes: notes, tag: "transcript", body: [transcript])
            if system + PromptBuilder.estimateTokens(user) <= limit {
                tag = "transcript"
                body = [transcript]
            }
        }
        if tag == "parts" {
            // The final step's hold on 120b's minute: its input (stored part summaries as they read, new ones
            // counted at `partSummaryTokens`) and its completion cap. Maps and merges may use the rest.
            let partPrompt = try promptFile(MeetingPrompts.partSummary)
            let stored = input.current(.part)
            let summaries = allParts.reduce(0) { total, part in
                let kept = reusable(stored, index: part.index, user: partUser(part, input), prompt: partPrompt)
                return total + (kept?.markdown.map(PromptBuilder.estimateTokens) ?? Self.partSummaryTokens)
            }
            let frame = PromptBuilder.estimateTokens(Self.summaryUser(header: header, notes: notes, tag: tag, body: []))
            let hold = min(limit, system + frame + summaries) + Self.summaryCompletionTokens
            body = try await reduceItems(allParts, input, cites: cites,
                                         room: GroqEndpoint.meetingCallTokenCeiling - hold).map(\.text)
        }
        var user = Self.summaryUser(header: header, notes: notes, tag: tag, body: body)
        while system + PromptBuilder.estimateTokens(user) > limit {
            if !notes.isEmpty, notesBudget > Self.notesFloorTokens {
                notesBudget -= 200
                notes = Self.cutNotes(rawNotes, budget: notesBudget)
            } else if !Self.trimLongest(&body) {
                break
            }
            user = Self.summaryUser(header: header, notes: notes, tag: tag, body: body)
        }
        emit(id, .writingSummary)
        let answer = try await ask(.summary, key: "\(id.uuidString)/summary", meetingID: id, priority: .finalSummary,
                                   model: GroqEndpoint.meetingLargeModel, prompt: prompt, user: user,
                                   completion: Self.summaryCompletionTokens, stage: .writingSummary,
                                   json: { Self.summary(json: $0, cites: cites) },
                                   markdown: { Self.summary(markdown: $0, cites: cites) })
        var doc = answer.value
        let checked = ActionItemChecker.check(doc.actionItems, segments: input.lines + input.echoes, meetingID: id)
        let stored = try await store.actionItems(meetingID: id)
        try await store.replaceActionItems(ActionItemChecker.merge(new: checked, old: stored), meetingID: id)
        doc.actionItems = checked.map(Self.candidate)
        let json = Self.encode(doc, extras: ["input": Self.transcriptFingerprint(input.lines), "partial": !input.complete])
        try await store.saveArtifact(Artifact(meetingID: id, kind: .summary, json: json,
                                              markdown: SummaryMarkdown.render(doc, items: []),
                                              inputRevision: input.meeting.revision,
                                              inputThroughMs: input.lines.map(\.endMs).max(), model: answer.response.model,
                                              promptVersion: prompt.version, tokens: answer.response.usage?.totalTokens,
                                              createdAt: clock.now()))
        // A title named from a partial summary is named again once the whole meeting is summarized.
        let titled = input.current(.title).last.map { !(Self.flag("partial", in: $0) && input.complete) } ?? false
        if input.meeting.titleSource == .auto, mode == .regenerate || !titled {
            emit(id, .title)
            // The summary stands without a title: a failed title keeps the automatic one.
            try? await writeTitle(doc, input)
        }
        return doc
    }

    /// Part summaries for the reduce, merged into group summaries while they are too long together. New maps and
    /// merges ask gpt-oss-120b while their use fits in `room`, what the final step leaves of 120b's minute, and
    /// gpt-oss-20b after that.
    private func reduceItems(_ parts: [Part], _ input: Input, cites: SummaryCiteIndex,
                             room: Int) async throws -> [ReduceItem] {
        let id = input.meeting.id
        let prompt = try promptFile(MeetingPrompts.partSummary)
        let system = PromptBuilder.estimateTokens(prompt.text)
        let artifacts = input.current(.part)
        let users = parts.map { partUser($0, input) }
        var done = zip(parts, users).filter { reusable(artifacts, index: $0.index, user: $1, prompt: prompt) != nil }
            .count
        emit(id, .readingParts(done: done, total: parts.count))
        var room = room
        var items: [ReduceItem] = []
        for (part, user) in zip(parts, users) {
            let use = system + PromptBuilder.estimateTokens(user) + Self.largeMapAnswerTokens
            let large = use <= room
            let mapped = try await mapPart(part, input, final: isFinal(part, input), cites: cites,
                                           model: large ? GroqEndpoint.meetingLargeModel : GroqEndpoint.meetingSmallModel,
                                           stage: .readingParts(done: done, total: parts.count))
            if mapped.sent {
                if large { room -= use }
                done += 1
                emit(id, .readingParts(done: done, total: parts.count))
            }
            items.append(mapped.item)
        }
        var level = 1
        while Self.tokens(items) > Self.groupTokens, level <= Self.groupLevels {
            let merged = try await merge(items, level: level, closedOnly: false, input: input, cites: cites,
                                         room: &room, stage: .readingParts(done: done, total: parts.count))
            if merged.count == items.count { break }
            items = merged
            level += 1
        }
        return items
    }

    private func writeTitle(_ doc: MeetingSummaryDoc, _ input: Input) async throws {
        let id = input.meeting.id
        let prompt = try promptFile(MeetingPrompts.title)
        let user = MeetingPromptText.wrap("summary", Self.titleInput(doc))
        let answer = try await ask(.title, key: "\(id.uuidString)/title", meetingID: id, priority: .title,
                                   model: GroqEndpoint.meetingSmallModel, prompt: prompt, user: user,
                                   completion: Self.titleCompletionTokens, stage: .title,
                                   json: { data in
                                       (try? JSONDecoder().decode(WireTitle.self, from: data))?.title.flatMap(Self.tidyTitle)
                                           .map { .clean($0) }
                                   },
                                   markdown: { Self.tidyTitle($0) })
        // The user or the calendar may have named the meeting meanwhile.
        guard let meeting = try await store.meeting(id), meeting.titleSource == .auto else { return }
        try await store.saveArtifact(Artifact(meetingID: id, kind: .title,
                                              json: Self.encode(["title": answer.value],
                                                                extras: ["partial": !input.complete]),
                                              markdown: answer.value, inputRevision: input.meeting.revision,
                                              inputThroughMs: input.lines.map(\.endMs).max(), model: answer.response.model,
                                              promptVersion: prompt.version, tokens: answer.response.usage?.totalTokens,
                                              createdAt: clock.now()))
        try await store.setTitle(answer.value, source: .auto, meetingID: id)
    }

    // MARK: - Parts and groups

    private struct Input {
        var meeting: MeetingRecord
        var chunks: [ChunkJob]
        /// Visible lines in prompt order.
        var lines: [TranscriptSegment]
        /// Lines hidden as echo: `ActionItemChecker` weighs a You line against the call side's copy of it.
        var echoes: [TranscriptSegment]
        var notes: MeetingNotes?
        var artifacts: [Artifact]
        var marks: [MeetingMark]

        /// The meeting stopped and every chunk settled: no more lines will come.
        var complete: Bool { !meeting.state.isLive && chunks.allSatisfy(\.status.isSettled) }

        func current(_ kind: ArtifactKind) -> [Artifact] { artifacts.filter { $0.kind == kind } }
    }

    private struct Part {
        var index: Int
        var lines: [TranscriptSegment]
        /// Where the next part starts (the last line's end for the last part).
        var throughMs: Int
        /// The last part, still growing while lines come.
        var tail: Bool
    }

    /// A part or group summary as the next step reads it.
    private struct ReduceItem {
        var text: String
        var startMs: Int
        var endMs: Int
    }

    private func load(_ id: MeetingID) async throws -> Input? {
        guard let meeting = try await store.meeting(id) else { return nil }
        let chunks = try await store.chunks(meetingID: id)
        let segments = try await store.segments(meetingID: id, includeHidden: true)
        let notes = try await store.notes(meetingID: id)
        let artifacts = try await store.artifacts(meetingID: id, kind: nil)
        let marks = try await store.marks(meetingID: id)
        return Input(meeting: meeting, chunks: chunks, lines: Self.promptLines(segments),
                     echoes: segments.filter { $0.hidden == .echo }, notes: notes, artifacts: artifacts, marks: marks)
    }

    /// Kept bounds of parts mapped when final, in order, then fresh cuts of the rest.
    private func parts(_ input: Input) -> [Part] {
        let lines = input.lines
        guard !lines.isEmpty else { return [] }
        var parts: [Part] = []
        var start = 0
        var lower = Int.min
        let kept = input.current(.part).filter { Self.flag("final", in: $0) }
            .sorted { ($0.partIndex ?? 0) < ($1.partIndex ?? 0) }
        for artifact in kept {
            guard artifact.partIndex == parts.count, let through = artifact.inputThroughMs, through > lower else { break }
            var end = start
            while end < lines.count, lines[end].startMs < through { end += 1 }
            let slice = Array(lines[start..<end])
            guard !slice.isEmpty,
                  slice.reduce(0, { $0 + SummaryParts.lineTokens($1) }) <= Self.frozenPartTokens else { break }
            parts.append(Part(index: parts.count, lines: slice, throughMs: through, tail: false))
            start = end
            lower = through
        }
        let rest = Array(lines[start...])
        let ranges = SummaryParts.cut(rest)
        for (offset, range) in ranges.enumerated() {
            let slice = Array(rest[range])
            let last = offset == ranges.count - 1
            let through = last ? (slice.map(\.endMs).max() ?? 0) : rest[ranges[offset + 1].lowerBound].startMs
            parts.append(Part(index: parts.count, lines: slice, throughMs: through, tail: last))
        }
        if ranges.isEmpty, !parts.isEmpty { parts[parts.count - 1].tail = true }
        return parts
    }

    /// Every chunk that starts before the part's end is settled, and each track has been chunked past the end (or
    /// its frames reached the chunker long enough after it that a silent track would have made a chunk; an open
    /// dictation take holds the mic's frames back). The last part waits for the stop.
    private func isFinal(_ part: Part, _ input: Input) -> Bool {
        if input.complete { return true }
        return finalAt(part, input).map { $0 <= Self.recorded(input) } ?? false
    }

    /// The recorded time from which `isFinal` holds for a part with the chunks as they are: at once when each track
    /// was chunked past its end, else when the frames of a track that was not reach `trackLagMs` past it. Nil for the
    /// last part, and while a chunk before its end is being transcribed.
    private func finalAt(_ part: Part, _ input: Input) -> Int? {
        guard !part.tail else { return nil }
        let end = part.throughMs
        guard input.chunks.allSatisfy({ $0.startMs >= end || $0.status.isSettled }) else { return nil }
        var at = Int.min
        for track in Track.allCases {
            let covered = input.chunks.filter { $0.track == track }.map(\.endMs).max() ?? Int.min
            guard covered < end else { continue }
            at = max(at, MeetingChunkerConfig.reachedAt(track, ms: end + Self.trackLagMs, marks: input.marks))
        }
        return at
    }

    /// How far the meeting is recorded: its recorded time, or its last chunk's end when that is further.
    private static func recorded(_ input: Input) -> Int {
        max(input.meeting.recordedMs, input.chunks.map(\.endMs).max() ?? 0)
    }

    private func partUser(_ part: Part, _ input: Input) -> String {
        let before = input.lines.prefix { $0.startMs < part.throughMs }
        let span = "Part: " + Self.span(part.lines.first?.startMs ?? 0, part.lines.map(\.endMs).max() ?? 0)
        let header = Self.partHeader(input.meeting, lines: Array(before), speakers: part.lines, rows: [span])
        var lines = part.lines.map(MeetingTranscriptText.line)
        var user = Self.partUser(header: header, lines: lines)
        let room = Self.inputLimit(completion: Self.partCompletionTokens)
            - PromptBuilder.estimateTokens((try? promptFile(MeetingPrompts.partSummary))?.text ?? "")
        // A part never comes near this; a cut at the end beats a call that cannot be sent.
        while PromptBuilder.estimateTokens(user) > room, lines.count > 1 {
            lines.removeLast()
            user = Self.partUser(header: header, lines: lines)
        }
        if PromptBuilder.estimateTokens(user) > room, let only = lines.first {
            // One line longer than a part (a runaway segment): its start is enough to summarize.
            let bytes = max(0, room - PromptBuilder.estimateTokens(Self.partUser(header: header, lines: [])) - 1) * 7 / 2
            var used = 0
            let start = only.prefix { character in
                used += character.utf8.count
                return used <= bytes
            }
            user = Self.partUser(header: header, lines: [String(start)])
        }
        return user
    }

    /// The part's summary: a stored one when its prompt is unchanged, else a new map asked of `model`.
    private func mapPart(_ part: Part, _ input: Input, final: Bool, cites: SummaryCiteIndex,
                         model: String = GroqEndpoint.meetingLargeModel,
                         stage: SummaryStage?) async throws -> (item: ReduceItem, sent: Bool) {
        let id = input.meeting.id
        let prompt = try promptFile(MeetingPrompts.partSummary)
        let user = partUser(part, input)
        let fingerprint = MeetingPrompts.version(of: user)
        let label = "Part \(part.index + 1) (" + Self.span(part.lines.first?.startMs ?? 0,
                                                            part.lines.map(\.endMs).max() ?? 0) + ")"
        let startMs = part.lines.first?.startMs ?? 0
        let endMs = part.lines.map(\.endMs).max() ?? 0
        if let stored = reusable(input.current(.part), index: part.index, user: user, prompt: prompt),
           let previous = Self.partSummary(stored) {
            let summary = Self.checkedQuestions(previous, prompt: prompt, lines: part.lines)
            if final, !Self.flag("final", in: stored) {
                var kept = stored
                kept.id = UUID()
                kept.json = Self.encode(summary, extras: ["input": fingerprint, "final": true])
                kept.markdown = Self.render(summary, label: label)
                kept.inputThroughMs = part.throughMs
                kept.createdAt = clock.now()
                try await store.saveArtifact(kept)
            }
            return (ReduceItem(text: Self.render(summary, label: label), startMs: startMs, endMs: endMs), false)
        }
        let answer = try await ask(.part, key: "\(id.uuidString)/part/\(part.index)", meetingID: id, priority: .partMap,
                                   model: model, prompt: prompt, user: user,
                                   completion: Self.partCompletionTokens, stage: stage,
                                   json: { Self.part(json: $0, cites: cites) },
                                   markdown: { Self.part(markdown: $0, cites: cites) })
        let summary = Self.checkedQuestions(answer.value, prompt: prompt, lines: part.lines)
        let text = Self.render(summary, label: label)
        try await store.saveArtifact(Artifact(meetingID: id, kind: .part, partIndex: part.index,
                                              json: Self.encode(summary, extras: ["input": fingerprint, "final": final]),
                                              markdown: text, inputRevision: input.meeting.revision,
                                              inputThroughMs: part.throughMs, model: answer.response.model,
                                              promptVersion: prompt.version, tokens: answer.response.usage?.totalTokens,
                                              createdAt: clock.now()))
        return (ReduceItem(text: text, startMs: startMs, endMs: endMs), true)
    }

    /// Merges runs of `items` up to `groupTokens` each into group summaries (a run of one stays as it is).
    /// `closedOnly` merges only runs that cannot grow (another item follows them), as during the meeting. A new merge
    /// asks gpt-oss-120b while its use fits in `room` (and takes it from there), else gpt-oss-20b.
    private func merge(_ items: [ReduceItem], level: Int, closedOnly: Bool, input: Input, cites: SummaryCiteIndex,
                       room: inout Int, stage: SummaryStage?) async throws -> [ReduceItem] {
        let id = input.meeting.id
        let prompt = try promptFile(MeetingPrompts.groupSummary)
        let runs = Self.pack(items.map { PromptBuilder.estimateTokens($0.text) + 1 }, limit: Self.groupTokens)
        var merged: [ReduceItem] = []
        for (number, run) in runs.enumerated() {
            let members = Array(items[run])
            let closed = run.upperBound < items.count
            if members.count == 1 || (closedOnly && !closed) {
                merged += members
                continue
            }
            let startMs = members.first?.startMs ?? 0
            let endMs = members.map(\.endMs).max() ?? 0
            let lines = input.lines.filter { $0.startMs >= startMs && $0.startMs < endMs }
            let header = Self.partHeader(input.meeting, lines: input.lines.filter { $0.startMs < endMs },
                                         speakers: lines,
                                         rows: ["Span: " + Self.span(startMs, endMs)])
            let user = MeetingPromptText.wrap("meeting", header) + "\n\n"
                + MeetingPromptText.wrap("parts", members.map(\.text).joined(separator: "\n\n"))
            let index = (level - 1) * 1_000 + number
            let label = "Group \(number + 1) (" + Self.span(startMs, endMs) + ")"
            let summary: PartSummary
            if let stored = reusable(input.current(.group), index: index, user: user, prompt: prompt),
               let reused = Self.partSummary(stored) {
                summary = Self.checkedQuestions(reused, prompt: prompt, lines: lines)
            } else {
                let use = PromptBuilder.estimateTokens(prompt.text) + PromptBuilder.estimateTokens(user)
                    + Self.largeMapAnswerTokens
                let large = use <= room
                if large { room -= use }
                let answer = try await ask(.group, key: "\(id.uuidString)/group/\(index)", meetingID: id,
                                           priority: .partMap,
                                           model: large ? GroqEndpoint.meetingLargeModel : GroqEndpoint.meetingSmallModel,
                                           prompt: prompt, user: user, completion: Self.groupCompletionTokens, stage: stage,
                                           json: { Self.part(json: $0, cites: cites) },
                                           markdown: { Self.part(markdown: $0, cites: cites) })
                summary = Self.checkedQuestions(answer.value, prompt: prompt, lines: lines)
                try await store.saveArtifact(Artifact(meetingID: id, kind: .group, partIndex: index,
                                                      json: Self.encode(summary, extras: [
                                                          "input": MeetingPrompts.version(of: user),
                                                          "final": closed || input.complete,
                                                      ]),
                                                      markdown: Self.render(summary, label: label),
                                                      inputRevision: input.meeting.revision, inputThroughMs: endMs,
                                                      model: answer.response.model, promptVersion: prompt.version,
                                                      tokens: answer.response.usage?.totalTokens, createdAt: clock.now()))
            }
            merged.append(ReduceItem(text: Self.render(summary, label: label), startMs: startMs, endMs: endMs))
        }
        return merged
    }

    private struct QuestionExamples: Decodable {
        struct Question: Decodable { let text: String }
        let questions: [Question]
    }

    /// A map can copy a question from the prompt's JSON example. Keep the question when its words were said in the
    /// part or group, including across transcript lines. Questions outside the example go through the usual checks.
    private static func checkedQuestions(_ summary: PartSummary, prompt: MeetingPrompt,
                                         lines: [TranscriptSegment]) -> PartSummary {
        guard !summary.questions.isEmpty, let data = MeetingLLMOutput.jsonObject(prompt.text),
              let example = try? JSONDecoder().decode(QuestionExamples.self, from: data) else { return summary }
        let examples = Set(example.questions.map { MeetingTextMatch.normalize($0.text) })
        guard !examples.isEmpty else { return summary }
        let transcript = " " + MeetingTextMatch.normalize(lines.map(\.text).joined(separator: " ")) + " "
        var checked = summary
        checked.questions.removeAll {
            let text = MeetingTextMatch.normalize($0.text)
            return examples.contains(text) && !transcript.contains(" \(text) ")
        }
        return checked
    }

    /// A stored part or group summary made from exactly this prompt, with the current prompt file, on either meeting
    /// model (the scheduler sends maps to the small one when the large one has no room).
    private func reusable(_ artifacts: [Artifact], index: Int, user: String, prompt: MeetingPrompt) -> Artifact? {
        let fingerprint = MeetingPrompts.version(of: user)
        return artifacts.last {
            $0.partIndex == index && $0.promptVersion == prompt.version
                && GroqEndpoint.meetingChatModels.contains($0.model) && Self.string("input", in: $0) == fingerprint
        }
    }

    /// Greedy runs of consecutive sizes, each at most `limit` (a bigger size is a run of its own).
    static func pack(_ sizes: [Int], limit: Int) -> [Range<Int>] {
        var runs: [Range<Int>] = []
        var start = 0
        var total = 0
        for (index, size) in sizes.enumerated() {
            if index > start, total + size > limit {
                runs.append(start..<index)
                start = index
                total = 0
            }
            total += size
        }
        if start < sizes.count { runs.append(start..<sizes.count) }
        return runs
    }

    // MARK: - Calls

    private enum CallKind { case part, group, summary, title }

    /// An answer read from JSON: as written, or repaired because a list held what does not belong in it
    /// (`WireRepair`).
    private enum Reading<Value> {
        case clean(Value)
        case repaired(Value)
    }

    /// One answer read from the model: JSON, then JSON again with the problem named, then plain Markdown. A repaired
    /// answer is asked for again too; when the second answer is no better, the newest repaired one is kept rather
    /// than asking for Markdown. When Groq refuses a JSON-mode answer it cannot validate, try to read and repair
    /// the generation from the 400 response. If another answer is needed, ask with JSON mode off.
    private func ask<Value>(_ kind: CallKind, key: String, meetingID: MeetingID, priority: LLMPriority, model: String,
                            prompt: MeetingPrompt, user: String, completion: Int, stage: SummaryStage?,
                            json: (Data) -> Reading<Value>?, markdown: (String) -> Value?) async throws
        -> (value: Value, response: ChatResponse) {
        var problem = Self.problemNotJSON
        var jsonMode = true
        var repaired: (value: Value, response: ChatResponse)?
        for attempt in 0..<2 {
            let text = attempt == 0 ? user : user + "\n\n" + Self.retryNote(problem)
            do {
                let response = try await send(key: key, meetingID: meetingID, priority: priority, model: model,
                                              prompt: prompt, user: text, completion: completion, json: jsonMode,
                                              stage: stage)
                let rejected = response.finishReason == ChatResponse.rejectedJSON
                if rejected { jsonMode = false }
                let data = Self.jsonObject(response.text)
                switch data.flatMap(json) {
                case .clean(let value)?:
                    return (value, response)
                case .repaired(let value)?:
                    repaired = (value, response)
                    problem = Self.problemNested
                case nil:
                    if rejected { problem = Self.problemRejected }
                    else if response.finishReason == "length" { problem = Self.problemCutOff }
                    else { problem = data == nil ? Self.problemNotJSON : Self.problemFields }
                }
            } catch GroqError.badRequest(_, let message) where jsonMode && message.localizedCaseInsensitiveContains("json") {
                problem = Self.problemRejected
                jsonMode = false
            }
        }
        if let repaired { return repaired }
        let response = try await send(key: key, meetingID: meetingID, priority: priority, model: model, prompt: prompt,
                                      user: user + "\n\n" + Self.markdownRequest(kind), completion: completion,
                                      json: false, stage: stage)
        guard let value = markdown(response.text) else { throw SummaryError.malformed }
        return (value, response)
    }

    /// The answer's JSON object (`MeetingLLMOutput.jsonObject`). Written compactly, gpt-oss now and then puts a stray
    /// quote before an object in a list (`},"{"title"`), which JSON mode either refuses or turns into an empty string
    /// between the objects; when the text does not parse, that quote is dropped and the text read again.
    static func jsonObject(_ text: String) -> Data? {
        if let data = MeetingLLMOutput.jsonObject(text) { return data }
        let mended = strayQuote.replace(text, with: "$1{")
        return mended == text ? nil : MeetingLLMOutput.jsonObject(mended)
    }

    /// A quote between a list's opening bracket or comma and the object that follows.
    private static let strayQuote = TextPattern(#"([\[,]\s*)"\{"#)

    private func send(key: String, meetingID: MeetingID, priority: LLMPriority, model: String, prompt: MeetingPrompt,
                      user: String, completion: Int, json: Bool, stage: SummaryStage?) async throws -> ChatResponse {
        var request = ChatRequest.meeting(model: model, system: prompt.text, user: user, maxCompletionTokens: completion,
                                          timeout: Self.timeout(completion: completion), json: json)
        request.recoverRejectedJSON = json
        let call = LLMCall(key: key, meetingID: meetingID, priority: priority, request: request,
                           estimatedInputTokens: PromptBuilder.estimateTokens(prompt.text)
                               + PromptBuilder.estimateTokens(user))
        guard let stage else { return try await scheduler.perform(call) }
        let progress = progressContinuation
        return try await scheduler.perform(call) { until in
            progress.yield((meetingID, until.map { SummaryStage.waitingForGroq(until: $0) } ?? stage))
        }
    }

    private func promptFile(_ name: String) throws -> MeetingPrompt {
        if let cached = prompts[name] { return cached }
        let loaded = try loadPrompt(name)
        prompts[name] = loaded
        return loaded
    }

    private func emit(_ id: MeetingID, _ stage: SummaryStage) { progressContinuation.yield((id, stage)) }

    /// Seconds a call may take: gpt-oss on Groq writes a few hundred tokens a second.
    private static func timeout(completion: Int) -> TimeInterval { 30 + Double(completion) / 30 }

    /// The input a call may send so that a follow-up (the problem note or the Markdown request) still fits.
    static func inputLimit(completion: Int) -> Int {
        min(GroqEndpoint.meetingInputTokenCeiling, GroqEndpoint.meetingCallTokenCeiling - completion) - followUpReserve
    }

    // MARK: - Follow-ups

    static let problemNotJSON = "it was not a JSON object"
    static let problemCutOff = "it was cut off before the JSON ended, so keep it shorter"
    static let problemRejected = "Groq could not read it as JSON"
    static let problemFields = "it did not have the fields the instructions name"
    static let problemNested = "a list held other sections or plain text where its objects belong"

    static func retryNote(_ problem: String) -> String {
        "Your last answer could not be used: \(problem). Answer again with only the JSON object the instructions describe."
    }

    private static let markdownLayout = """
        ### A topic
        - a bullet [mm:ss]
        ### Decisions
        - a decision [mm:ss]
        ### Action items
        - [ ] **Name or You:** a task (due as said) [mm:ss] "the quoted words"
        ### Open questions
        - a question [mm:ss]
        """

    private static func markdownRequest(_ kind: CallKind) -> String {
        switch kind {
        case .title:
            "Answer with only the title, as plain text on one line."
        case .summary:
            "Answer in Markdown instead of JSON, in this layout, leaving out what is empty or unknown:\n"
                + "**TL;DR** two or three sentences\n" + markdownLayout
        case .part, .group:
            "Answer in Markdown instead of JSON, in this layout, leaving out what is empty or unknown:\n" + markdownLayout
        }
    }

    /// Room every call keeps for the longest follow-up.
    static let followUpReserve: Int = {
        let notes = [problemNotJSON, problemCutOff, problemRejected, problemFields, problemNested]
            .map { "\n\n" + retryNote($0) }
        let requests = [CallKind.summary, .part, .title].map { "\n\n" + markdownRequest($0) }
        return (notes + requests).map(PromptBuilder.estimateTokens).max() ?? 0
    }()

    // MARK: - Prompt text

    private static func partUser(header: String, lines: [String]) -> String {
        MeetingPromptText.wrap("meeting", header) + "\n\n"
            + MeetingPromptText.wrap("transcript", lines.joined(separator: "\n"))
    }

    private static func summaryUser(header: String, notes: String, tag: String, body: [String]) -> String {
        var user = MeetingPromptText.wrap("meeting", header)
        if !notes.isEmpty { user += "\n\n" + MeetingPromptText.wrap("notes", notes) }
        return user + "\n\n" + MeetingPromptText.wrap(tag, body.joined(separator: "\n\n"))
    }

    /// What the final step knows about the meeting: the title when the user or the calendar gave it, the app, then
    /// what a part knows of all `lines`.
    private static func header(_ meeting: MeetingRecord, lines: [TranscriptSegment], rows: [String]) -> String {
        var header: [String] = []
        if meeting.titleSource != .auto {
            let title = clip(oneLine(meeting.title), characters: 120)
            if !title.isEmpty { header.append("Title: " + title) }
        }
        if let app = meeting.app.map({ clip(oneLine($0.name), characters: 40) }), !app.isEmpty {
            header.append("App: " + app)
        }
        return (header + [partHeader(meeting, lines: lines, speakers: lines, rows: rows)]).joined(separator: "\n")
    }

    /// What a part or group prompt knows: the people (attendees, and the renamed speakers of `speakers`, its own
    /// lines), the one-microphone flag over `lines`, then its own rows. No title or app, so renaming the meeting maps
    /// no part again.
    private static func partHeader(_ meeting: MeetingRecord, lines: [TranscriptSegment], speakers: [TranscriptSegment],
                                   rows: [String]) -> String {
        var header: [String] = []
        let names = people(meeting, speakers)
        if !names.isEmpty { header.append("People: " + names.joined(separator: ", ")) }
        if oneMicrophone(lines) { header.append("Room: one microphone") }
        return (header + rows).joined(separator: "\n")
    }

    private static func summaryRows(_ input: Input) -> [String] {
        let endMs = max(input.meeting.recordedMs, input.lines.map(\.endMs).max() ?? 0)
        var rows = ["Length: " + length(endMs)]
        if !input.complete {
            rows.append("Transcript: partial, up to " + MeetingTimeline.stamp(ms: input.lines.map(\.endMs).max() ?? 0))
        }
        return rows
    }

    /// Attendees and renamed speakers, each once, at most 12 names and 300 characters.
    private static func people(_ meeting: MeetingRecord, _ lines: [TranscriptSegment]) -> [String] {
        var names: [String] = []
        var seen = Set<String>()
        var characters = 0
        for name in meeting.attendees + lines.compactMap(\.speaker) {
            let clean = clip(oneLine(name), characters: 40)
            let key = clean.lowercased()
            guard !clean.isEmpty, !seen.contains(key), names.count < 12, characters + clean.count <= 300 else { continue }
            seen.insert(key)
            names.append(clean)
            characters += clean.count + 2
        }
        return names
    }

    /// Everyone may be in one room on one microphone: Them says under a tenth of the words (Yogurt's oneMic).
    private static func oneMicrophone(_ lines: [TranscriptSegment]) -> Bool {
        var me = 0
        var them = 0
        for line in lines {
            let count = MeetingTextMatch.words(line.text).count
            if line.track == .me { me += count } else { them += count }
        }
        return me > 0 && Double(them) < Double(me + them) * 0.1
    }

    private static func span(_ startMs: Int, _ endMs: Int) -> String {
        MeetingTimeline.stamp(ms: startMs) + " to " + MeetingTimeline.stamp(ms: endMs)
    }

    private static func length(_ ms: Int) -> String {
        let minutes = max(1, Int((Double(ms) / 60_000).rounded()))
        return minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h \(minutes % 60) min"
    }

    /// A part or group summary as the group and reduce prompts read it.
    static func render(_ summary: PartSummary, label: String) -> String {
        func chips(_ cites: [Citation]) -> String { cites.map { " [\($0.stamp)]" }.joined() }
        var lines = ["## " + label]
        for topic in summary.topics {
            lines.append("Topic: " + topic.title)
            lines += topic.bullets.map { "- " + $0.text + chips($0.cites) }
        }
        if !summary.decisions.isEmpty {
            lines.append("Decisions:")
            lines += summary.decisions.map { "- " + $0.text + chips($0.cites) }
        }
        if !summary.actions.isEmpty {
            lines.append("Actions:")
            for action in summary.actions {
                var line = "- " + (action.owner.map { $0 + ": " } ?? "") + action.task
                if let due = action.due { line += " (due: \(due))" }
                line += chips(action.cite.map { [$0] } ?? [])
                if let quote = action.quote { line += " \"\(quote)\"" }
                lines.append(line)
            }
        }
        if !summary.questions.isEmpty {
            lines.append("Questions:")
            lines += summary.questions.map { "- " + $0.text + chips($0.cites) }
        }
        return lines.joined(separator: "\n")
    }

    private static func titleInput(_ doc: MeetingSummaryDoc) -> String {
        let topics = doc.topics.prefix(8).map { clip(oneLine($0.title), characters: 80) }.filter { !$0.isEmpty }
        var text = "TL;DR: " + clip(oneLine(doc.tldr), characters: 700)
        if !topics.isEmpty { text += "\nTopics: " + topics.joined(separator: "; ") }
        return text
    }

    /// My thoughts within `budget` tokens: whole when they fit, else every heading and the first line under each,
    /// then the other lines in order while they fit.
    static func cutNotes(_ body: String, budget: Int) -> String {
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, budget > 0 else { return "" }
        if PromptBuilder.estimateTokens(text) <= budget { return text }
        let lines = text.components(separatedBy: "\n")
        let sizes = lines.map(\.utf8.count)
        func tokens(_ chosen: [Int]) -> Int {
            let bytes = chosen.reduce(0) { $0 + sizes[$1] } + max(0, chosen.count - 1)
            return (bytes * 2 + 6) / 7
        }
        var first: [Int] = []
        var wantFirst = true
        for (index, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            if trimmed.hasPrefix("#") {
                first.append(index)
                wantFirst = true
            } else if wantFirst {
                first.append(index)
                wantFirst = false
            }
        }
        while first.count > 1, tokens(first) > budget { first.removeLast() }
        if let only = first.first, first.count == 1, tokens(first) > budget {
            return clip(lines[only], characters: budget * 7 / 2 - 3) + "..."
        }
        var chosen = Set(first)
        for index in lines.indices where !chosen.contains(index) {
            guard !lines[index].trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            chosen.insert(index)
            if tokens(chosen.sorted()) > budget {
                chosen.remove(index)
                break
            }
        }
        return chosen.sorted().map { lines[$0] }.joined(separator: "\n")
    }

    /// Drops the last line of the longest item (its label stays); false when nothing is left to drop.
    private static func trimLongest(_ items: inout [String]) -> Bool {
        guard let index = items.indices.max(by: { items[$0].utf8.count < items[$1].utf8.count }) else { return false }
        var lines = items[index].components(separatedBy: "\n")
        guard lines.count > 1 else { return false }
        lines.removeLast()
        items[index] = lines.joined(separator: "\n")
        return true
    }

    private static func tokens(_ items: [ReduceItem]) -> Int {
        items.reduce(0) { $0 + PromptBuilder.estimateTokens($1.text) + 1 }
    }

    // MARK: - Reading answers

    private static func part(json data: Data, cites: SummaryCiteIndex) -> Reading<PartSummary>? {
        guard let read = WireNotes.read(data) else { return nil }
        let wire = read.notes
        let summary = PartSummary(topics: wire.topics.compactMap { topic($0, cites) },
                                  decisions: wire.decisions.compactMap { cited($0, cites) },
                                  actions: wire.actions.compactMap { action($0, cites) },
                                  questions: wire.questions.compactMap { cited($0, cites) })
        return read.repaired ? .repaired(summary) : .clean(summary)
    }

    /// A Markdown part summary needs at least one item: plain prose (a refusal, an apology) is not one.
    private static func part(markdown text: String, cites: SummaryCiteIndex) -> PartSummary? {
        guard let doc = SummaryMarkdown.parse(text) else { return nil }
        let clean = checked(doc, cites)
        let summary = PartSummary(topics: clean.topics.filter { !$0.bullets.isEmpty }, decisions: clean.decisions,
                                  actions: clean.actionItems, questions: clean.openQuestions)
        let empty = summary.topics.isEmpty && summary.decisions.isEmpty && summary.actions.isEmpty
            && summary.questions.isEmpty
        return empty ? nil : summary
    }

    private static func summary(json data: Data, cites: SummaryCiteIndex) -> Reading<MeetingSummaryDoc>? {
        guard let read = WireNotes.read(data) else { return nil }
        let wire = read.notes
        let doc = MeetingSummaryDoc(tldr: tidy(wire.tldr ?? ""), topics: wire.topics.compactMap { topic($0, cites) },
                                    decisions: wire.decisions.compactMap { cited($0, cites) },
                                    actionItems: wire.actions.compactMap { action($0, cites) },
                                    openQuestions: wire.questions.compactMap { cited($0, cites) })
        guard !doc.tldr.isEmpty || !doc.topics.isEmpty else { return nil }
        return read.repaired ? .repaired(doc) : .clean(doc)
    }

    /// A Markdown summary needs a topic, or a TL;DR it calls one: plain prose (a refusal, an apology) is not one.
    private static func summary(markdown text: String, cites: SummaryCiteIndex) -> MeetingSummaryDoc? {
        guard let doc = SummaryMarkdown.parse(text) else { return nil }
        let clean = checked(doc, cites)
        let marked = tldrMarker.contains(text) && !clean.tldr.isEmpty
        return clean.topics.contains(where: { !$0.bullets.isEmpty }) || marked ? clean : nil
    }

    private static let tldrMarker = TextPattern(#"\btl\s*;?\s*dr\b"#, .caseInsensitive)

    /// A parsed Markdown summary with its times checked and its text tidied.
    private static func checked(_ doc: MeetingSummaryDoc, _ cites: SummaryCiteIndex) -> MeetingSummaryDoc {
        func text(_ item: CitedText) -> CitedText? {
            cited(WireCited(text: item.text, cites: item.cites.map(\.stamp)), cites)
        }
        let topics = doc.topics.compactMap { topic -> SummaryTopic? in
            let bullets = topic.bullets.compactMap(text)
            let title = tidyHeading(topic.title)
            if bullets.isEmpty && title.isEmpty { return nil }
            return SummaryTopic(title: title.isEmpty ? "Other" : title, bullets: bullets)
        }
        let actions = doc.actionItems.compactMap { item in
            action(WireAction(task: item.task, owner: item.owner, due: item.due, cite: item.cite?.stamp, quote: item.quote),
                   cites)
        }
        return MeetingSummaryDoc(tldr: tidy(doc.tldr), topics: topics, decisions: doc.decisions.compactMap(text),
                                 actionItems: actions, openQuestions: doc.openQuestions.compactMap(text))
    }

    private static func topic(_ wire: WireTopic, _ cites: SummaryCiteIndex) -> SummaryTopic? {
        let bullets = wire.bullets.compactMap { cited($0, cites) }
        let title = tidyHeading(wire.title)
        guard !bullets.isEmpty || !title.isEmpty else { return nil }
        return SummaryTopic(title: title.isEmpty ? "Other" : title, bullets: bullets)
    }

    /// The text without inline times, and its times (given or inline) that point at transcript lines, at most 3.
    private static func cited(_ wire: WireCited, _ cites: SummaryCiteIndex) -> CitedText? {
        let inline = stampPattern.matches(wire.text)
            .compactMap { Range($0.range, in: wire.text).map { String(wire.text[$0]) } }
        let text = tidy(inlineStamps.replace(wire.text, with: ""))
        guard !text.isEmpty else { return nil }
        var times: [Int] = []
        for stamp in (wire.cites + inline).flatMap(stamps) {
            if let ms = cites.snap(stamp), !times.contains(ms) { times.append(ms) }
        }
        return CitedText(text, cites: times.prefix(3).map { Citation(ms: $0) })
    }

    private static func action(_ wire: WireAction, _ cites: SummaryCiteIndex) -> ActionCandidate? {
        let task = tidy(inlineStamps.replace(wire.task, with: ""))
        guard !task.isEmpty else { return nil }
        let cite = (wire.cite.map(stamps) ?? []).compactMap { cites.snap($0) }.first
        return ActionCandidate(task: task, owner: known(wire.owner), due: known(wire.due),
                               cite: cite.map { Citation(ms: $0) }, quote: known(wire.quote))
    }

    private static func candidate(_ item: ActionItem) -> ActionCandidate {
        ActionCandidate(task: item.text, owner: item.owner, due: item.due,
                        cite: item.citeMs.map { Citation(ms: $0, quote: item.quote) }, quote: item.quote)
    }

    /// A field a model filled with a stand-in for nothing ("null", "none", "N/A") is nothing.
    private static func known(_ value: String?) -> String? {
        guard let value else { return nil }
        let text = tidy(value).trimmingCharacters(in: CharacterSet(charactersIn: "\"'\u{201C}\u{201D}"))
        let blank: Set<String> = ["", "null", "none", "n a", "na", "unknown", "tbd", "not specified", "unassigned", "nobody"]
        return blank.contains(MeetingTextMatch.normalize(text)) ? nil : text
    }

    private static let stampPattern = TextPattern(#"\d{1,2}:\d{2}(?::\d{2})?"#)
    private static let inlineStamps = TextPattern(#"\s*[\[(]\s*\d{1,2}:\d{2}(?::\d{2})?(?:\s*[,;]\s*\d{1,2}:\d{2}(?::\d{2})?)*\s*[\])]"#)

    /// Every "mm:ss" or "h:mm:ss" in a cite string, in milliseconds.
    private static func stamps(_ text: String) -> [Int] {
        stampPattern.matches(text).compactMap { match in
            Range(match.range, in: text).flatMap { MeetingTimeline.ms(fromStamp: String(text[$0])) }
        }
    }

    // MARK: - Text

    /// One line, single spaces, no list marker, and no em or en dashes (Yapnip's writing never uses them): a long dash
    /// becomes a comma, and an en dash or any of the other hyphens models write (non-breaking, figure, minus) a plain
    /// hyphen.
    static func tidy(_ text: String) -> String {
        var line = text
        for dash in ["\u{2014}", "\u{2015}"] {
            line = line.replacingOccurrences(of: " \(dash) ", with: ", ").replacingOccurrences(of: dash, with: ", ")
        }
        for hyphen in ["\u{2013}", "\u{2010}", "\u{2011}", "\u{2012}", "\u{2212}"] {
            line = line.replacingOccurrences(of: hyphen, with: "-")
        }
        line = oneLine(line)
        for marker in ["- ", "* ", "\u{2022} "] where line.hasPrefix(marker) { line.removeFirst(marker.count) }
        return line.trimmingCharacters(in: .whitespaces)
    }

    private static func tidyHeading(_ text: String) -> String {
        tidy(text).trimmingCharacters(in: CharacterSet(charactersIn: "#*: ")).trimmingCharacters(in: .whitespaces)
    }

    /// A model's title as the list shows it: one line, no quotes, label or final period, at most 60 characters cut at
    /// a word.
    static func tidyTitle(_ raw: String) -> String? {
        let line = raw.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        var title = tidy(line)
        for prefix in ["Title:", "title:", "TITLE:"] where title.hasPrefix(prefix) {
            title = String(title.dropFirst(prefix.count))
        }
        title = title.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`*#\u{201C}\u{201D} ."))
        if title.count > titleCharacters {
            let cut = String(title.prefix(titleCharacters))
            let atWord = cut.lastIndex(of: " ").map { String(cut[..<$0]) } ?? cut
            title = atWord.trimmingCharacters(in: CharacterSet(charactersIn: " ,;:-"))
        }
        return title.isEmpty ? nil : title
    }

    private static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func clip(_ text: String, characters: Int) -> String {
        guard text.count > characters else { return text }
        let cut = String(text.prefix(max(0, characters)))
        return cut.lastIndex(of: " ").map { String(cut[..<$0]) } ?? cut
    }

    // MARK: - Stored JSON

    /// Visible lines in the order the prompts show them.
    private static func promptLines(_ segments: [TranscriptSegment]) -> [TranscriptSegment] {
        segments.filter { $0.hidden == nil }.sorted {
            ($0.startMs, $0.track.rawValue, $0.id ?? 0, $0.endMs) < ($1.startMs, $1.track.rawValue, $1.id ?? 0, $1.endMs)
        }
    }

    /// The hash of every visible line as the prompts show them, which the summary records as "input".
    static func transcriptFingerprint(_ lines: [TranscriptSegment]) -> String {
        MeetingPrompts.version(of: lines.map(MeetingTranscriptText.line).joined(separator: "\n"))
    }

    /// `value` as JSON with `extras` added beside its own keys: "input" (the hash of what was read), "final" (a part
    /// or group that will not change) and "partial" (a summary or title written before the transcript was complete).
    private static func encode<T: Encodable>(_ value: T, extras: [String: Any]) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value),
              var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        for (key, extra) in extras { object[key] = extra }
        guard let merged = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return nil }
        return String(data: merged, encoding: .utf8)
    }

    private static func object(_ artifact: Artifact) -> [String: Any] {
        guard let json = artifact.json, let data = json.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [:] }
        return object
    }

    static func flag(_ key: String, in artifact: Artifact) -> Bool { (object(artifact)[key] as? Bool) ?? false }
    static func string(_ key: String, in artifact: Artifact) -> String? { object(artifact)[key] as? String }

    private static func partSummary(_ artifact: Artifact) -> PartSummary? {
        guard let json = artifact.json, let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(PartSummary.self, from: data)
    }

    /// The summary an artifact holds: the user's Markdown when edited, else its JSON.
    private static func doc(from artifact: Artifact) -> MeetingSummaryDoc {
        let stored = artifact.json.flatMap { $0.data(using: .utf8) }
            .flatMap { try? JSONDecoder().decode(MeetingSummaryDoc.self, from: $0) }
        if artifact.edited, let markdown = artifact.markdown, let parsed = SummaryMarkdown.parse(markdown) { return parsed }
        if let stored { return stored }
        if let markdown = artifact.markdown, let parsed = SummaryMarkdown.parse(markdown) { return parsed }
        return MeetingSummaryDoc(tldr: artifact.markdown ?? "")
    }
}

// MARK: - Cited times

/// Snaps a cited time to the transcript line it names: a line shown at that second, else the nearest line start
/// within 3 s. Times that name no line are dropped.
private struct SummaryCiteIndex {
    private let bySecond: [Int: Int]
    private let starts: [Int]

    init(_ lines: [TranscriptSegment]) {
        var bySecond: [Int: Int] = [:]
        for line in lines where bySecond[line.startMs / 1_000] == nil { bySecond[line.startMs / 1_000] = line.startMs }
        self.bySecond = bySecond
        starts = lines.map(\.startMs).sorted()
    }

    func snap(_ ms: Int) -> Int? {
        if let exact = bySecond[ms / 1_000] { return exact }
        var low = 0
        var high = starts.count
        while low < high {
            let middle = (low + high) / 2
            if starts[middle] < ms { low = middle + 1 } else { high = middle }
        }
        let nearest = [low - 1, low].filter { starts.indices.contains($0) }.map { starts[$0] }
            .min { abs($0 - ms) < abs($1 - ms) }
        guard let nearest, abs(nearest - ms) <= 3_000 else { return nil }
        return nearest
    }
}

// MARK: - Model JSON

/// A JSON key under any of the spellings models use ("action_items", "actionItems").
private struct WireKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }

    init(_ string: String) { stringValue = string }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}

private extension KeyedDecodingContainer where K == WireKey {
    func first<T: Decodable>(_ type: T.Type, _ names: [String]) -> T? {
        for name in names {
            if let value = try? decodeIfPresent(T.self, forKey: WireKey(name)) { return value }
        }
        return nil
    }
}

/// A list whose unreadable entries are skipped; a single value reads as a list of one.
private struct WireList<Element: Decodable>: Decodable {
    var items: [Element] = []

    init(from decoder: any Decoder) throws {
        if var container = try? decoder.unkeyedContainer() {
            while !container.isAtEnd {
                if let item = try? container.decode(Element.self) {
                    items.append(item)
                } else if (try? container.decode(WireSkip.self)) == nil {
                    break
                }
            }
        } else if let single = try? decoder.singleValueContainer().decode(Element.self) {
            items = [single]
        }
    }
}

private struct WireSkip: Decodable {
    init(from decoder: any Decoder) throws {}
}

private struct WireCited: Decodable {
    var text: String
    var cites: [String]

    init(text: String, cites: [String]) {
        self.text = text
        self.cites = cites
    }

    init(from decoder: any Decoder) throws {
        if let text = try? decoder.singleValueContainer().decode(String.self) {
            self.text = text
            cites = []
            return
        }
        let container = try decoder.container(keyedBy: WireKey.self)
        text = container.first(String.self, ["text", "bullet", "point", "decision", "question", "item"]) ?? ""
        cites = container.first(WireList<String>.self, ["cites", "cite", "citations", "times", "stamps", "time"])?.items ?? []
    }
}

private struct WireTopic: Decodable {
    var title: String
    var bullets: [WireCited]

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: WireKey.self)
        title = container.first(String.self, ["title", "topic", "name", "heading"]) ?? ""
        bullets = container.first(WireList<WireCited>.self, ["bullets", "points", "items", "notes"])?.items ?? []
    }
}

private struct WireAction: Decodable {
    var task: String
    var owner: String?
    var due: String?
    var cite: String?
    var quote: String?

    init(task: String, owner: String?, due: String?, cite: String?, quote: String?) {
        self.task = task
        self.owner = owner
        self.due = due
        self.cite = cite
        self.quote = quote
    }

    init(from decoder: any Decoder) throws {
        if let text = try? decoder.singleValueContainer().decode(String.self) {
            task = text
            return
        }
        let container = try decoder.container(keyedBy: WireKey.self)
        task = container.first(String.self, ["task", "text", "action", "item", "title"]) ?? ""
        owner = container.first(String.self, ["owner", "assignee", "who"])
        due = container.first(String.self, ["due", "deadline", "when"])
        cite = container.first(WireList<String>.self, ["cite", "cites", "time", "stamp"])?.items.first
        quote = container.first(String.self, ["quote", "evidence"])
    }
}

/// A part, group or final summary as a model writes it.
private struct WireNotes: Decodable {
    var known = false
    var tldr: String?
    var topics: [WireTopic] = []
    var decisions: [WireCited] = []
    var actions: [WireAction] = []
    var questions: [WireCited] = []

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: WireKey.self)
        let keys = ["tldr", "tl_dr", "topics", "decisions", "actions", "action_items", "actionItems", "questions",
                    "open_questions", "openQuestions"]
        known = keys.contains { container.contains(WireKey($0)) }
        tldr = container.first(String.self, ["tldr", "tl_dr", "TLDR", "summary"])
        topics = container.first(WireList<WireTopic>.self, ["topics"])?.items ?? []
        decisions = container.first(WireList<WireCited>.self, ["decisions"])?.items ?? []
        actions = container.first(WireList<WireAction>.self, ["actions", "action_items", "actionItems"])?.items ?? []
        questions = container.first(WireList<WireCited>.self, ["questions", "open_questions", "openQuestions"])?.items ?? []
    }

    /// An answer with its sections back in place (`WireRepair`), and whether any had to be moved or dropped; nil
    /// when it is not an object with a known section.
    static func read(_ data: Data) -> (notes: WireNotes, repaired: Bool)? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let repair = WireRepair.repair(object)
        guard JSONSerialization.isValidJSONObject(repair.object),
              let clean = try? JSONSerialization.data(withJSONObject: repair.object),
              let notes = try? JSONDecoder().decode(WireNotes.self, from: clean), notes.known else { return nil }
        return (notes, repair.repaired)
    }
}

/// Puts back the sections JSON mode hid inside a list. A model that forgets to close a list goes on writing the
/// next sections into it, and JSON mode turns that into valid JSON, as in
/// `{"topics":[{...},"actions",":",[...],"decisions",":",[...]]}`: read leniently, the topics stay and the rest is
/// lost without a word. A list of a part, group or final answer has slipped when it holds a section's name (then
/// maybe a colon written as text, then the section's value), a list, or plain text where a topic belongs. The repair
/// moves each section it finds to its own key, after the entries already there, keeps the entries of a nested list
/// in place, and drops the rest; an answer that needed it is asked for again (SPEC 14.12).
private enum WireRepair {
    /// The sections, each under the spellings models use; the first is used when the answer has none of them.
    private static let sections: [(name: String, keys: [String])] = [
        ("tldr", ["tldr", "tl_dr", "TLDR"]),
        ("topics", ["topics"]),
        ("decisions", ["decisions"]),
        ("actions", ["actions", "action_items", "actionItems"]),
        ("questions", ["questions", "open_questions", "openQuestions"]),
    ]
    private static let bulletKeys = ["bullets", "points", "items", "notes"]

    static func repair(_ answer: [String: Any]) -> (object: [String: Any], repaired: Bool) {
        var object = answer
        var repaired = false
        var found: [(section: String, value: Any)] = []
        for section in sections where section.name != "tldr" {
            for key in section.keys {
                guard let list = object[key] as? [Any] else { continue }
                let sorted = sort(list, topics: section.name == "topics", found: &found)
                object[key] = sorted.kept
                repaired = repaired || sorted.slipped
            }
        }
        // A section found inside another may hold sections too: those are added to `found` as they come.
        var next = 0
        while next < found.count {
            let (name, value) = found[next]
            next += 1
            place(value, section: name, in: &object, found: &found)
        }
        return (object, repaired)
    }

    /// The entries of `list` that belong in it, and whether it held anything else; sections found in it go to
    /// `found`. `topics` lists need objects; the other lists also take plain text (a decision written as a string).
    private static func sort(_ list: [Any], topics: Bool, found: inout [(section: String, value: Any)])
        -> (kept: [Any], slipped: Bool) {
        var kept: [Any] = []
        var slipped = false
        var index = 0
        while index < list.count {
            let entry = list[index]
            index += 1
            if let text = entry as? String {
                if let name = section(named: text) {
                    slipped = true
                    while index < list.count, let colon = list[index] as? String, isPunctuation(colon) { index += 1 }
                    if index < list.count, (list[index] as? String).flatMap(section(named:)) == nil {
                        found.append((name, list[index]))
                        index += 1
                    }
                } else if topics, !isPunctuation(text) {
                    slipped = true
                } else if !isPunctuation(text) {
                    kept.append(text)
                }
            } else if let nested = entry as? [Any] {
                slipped = true
                kept += sort(nested, topics: topics, found: &found).kept
            } else if var item = entry as? [String: Any] {
                if topics {
                    for key in bulletKeys {
                        guard let bullets = item[key] as? [Any] else { continue }
                        let sorted = sort(bullets, topics: false, found: &found)
                        item[key] = sorted.kept
                        slipped = slipped || sorted.slipped
                    }
                }
                kept.append(item)
            }
        }
        return (kept, slipped)
    }

    /// Adds a found section's value to the answer: a TL;DR when there is none, else entries after the list's own.
    private static func place(_ value: Any, section name: String, in object: inout [String: Any],
                              found: inout [(section: String, value: Any)]) {
        guard let keys = sections.first(where: { $0.name == name })?.keys else { return }
        let key = keys.first { object[$0] != nil } ?? keys[0]
        if name == "tldr" {
            let current = (object[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if current.isEmpty, let text = value as? String { object[key] = text }
            return
        }
        let entries = (value as? [Any]) ?? [value]
        let sorted = sort(entries, topics: name == "topics", found: &found)
        object[key] = ((object[key] as? [Any]) ?? []) + sorted.kept
    }

    /// "actions", "Action items:" or "open_questions" names a section.
    private static func section(named text: String) -> String? {
        let letters = String(text.lowercased().unicodeScalars.filter { CharacterSet.letters.contains($0) })
        switch letters {
        case "tldr": return "tldr"
        case "topics": return "topics"
        case "decisions": return "decisions"
        case "actions", "actionitems": return "actions"
        case "questions", "openquestions": return "questions"
        default: return nil
        }
    }

    /// Text with no letter or digit, such as the ":" between a section's name and its value.
    private static func isPunctuation(_ text: String) -> Bool {
        !text.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) }
    }
}

private struct WireTitle: Decodable {
    var title: String?

    init(from decoder: any Decoder) throws {
        if let text = try? decoder.singleValueContainer().decode(String.self) {
            title = text
            return
        }
        title = try decoder.container(keyedBy: WireKey.self).first(String.self, ["title", "name"])
    }
}
