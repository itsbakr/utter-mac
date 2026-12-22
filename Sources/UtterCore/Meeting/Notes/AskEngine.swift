import Foundation

/// Why an ask cannot start; nothing is saved. Once it starts, failures of the call itself (`GroqError`,
/// `LLMSchedulerError`, `CancellationError`) pass through after the pending ask is saved.
public enum AskError: Error, Sendable, Equatable {
    /// No question and no skill.
    case emptyQuestion
    /// The meeting has no transcript lines yet.
    case noTranscript
}

/// Ask anything about one meeting, the "/" skills and the live chips (NOTETAKER.md 4.4 and 4.5, SPEC 14.13).
///
/// What goes in: a short meeting (transcript at most 3,500 tokens) sends its whole transcript; a longer one sends
/// its part summaries (at most 1,500 tokens) and excerpts (at most 3,000 tokens): BM25 hits on the question's
/// content words, each widened by 30 s, merged and kept in time order, with the last 5 minutes first when a live
/// question has a recency word ("just", "missed"). Plain questions add My thoughts. Every piece is fenced with
/// `MeetingPromptText`, and every call stays within 6,000 input and 7,200 total tokens at foreground priority.
///
/// What comes back is checked: a citation stays only when its time is a line that was sent and its quote is on
/// that line or a neighbour (`MeetingTextMatch.supports`); citations given with none passing set `sourcesChecked`
/// false; `enough` false says the meeting did not cover the question.
///
/// A meeting deleted meanwhile: an ask throws `AskError.noTranscript` before it starts (its lines are gone) and
/// `MeetingStoreError.notFound` once its pending ask or its answer cannot be saved; nothing is kept for it.
public actor AskEngine {
    // Budgets in estimated tokens (NOTETAKER.md 4.4 and 4.6).
    static let wholeTranscriptTokens = 3_500
    static let mapTokens = 1_500
    static let excerptTokens = 3_000
    static let notesTokens = 600
    static let summaryTokens = 2_000
    static let questionTokens = 400
    /// What did I miss? reads at most this much of the last 5 minutes, newest lines kept.
    static let missTokens = 2_500
    /// Suggest questions on a long meeting: the part summaries plus this much of the last 5 minutes.
    static let suggestRecentTokens = 2_000
    /// gpt-oss-120b answers; its reasoning counts as completion.
    static let largeCompletionTokens = 1_200
    /// gpt-oss-20b answers (What did I miss?, Suggest questions).
    static let smallCompletionTokens = 800
    /// Fences and line breaks between the blocks, on top of the estimates.
    static let slackTokens = 80
    static let widenMs = 30_000
    static let recentMs = 300_000
    static let timeout: TimeInterval = 30
    static let maxCitations = 8
    static let maxSuggestions = 5

    /// The skills the engine runs, by slash name; the "/" menu shows the same list.
    public nonisolated let skills: [MeetingSkill]

    private let store: any NotesStore
    private let scheduler: any LLMScheduling
    private let clock: any MeetingClock
    private var prompt: MeetingPrompt?

    public init(store: any NotesStore, scheduler: any LLMScheduling, clock: any MeetingClock = SystemMeetingClock(),
                skills: [MeetingSkill] = MeetingSkills.builtIns()) {
        self.store = store
        self.scheduler = scheduler
        self.clock = clock
        self.skills = skills
    }

    /// Saves the pending ask at once (answer nil), then the checked answer; throws after saving the pending row.
    /// `skill` is a slash name ("email" or "/email"); with one, `question` may be empty or add details, and a slash
    /// name the engine does not know is ignored. `live`: the meeting is still recording. `AskError` is thrown
    /// before anything is saved.
    public func ask(_ question: String, skill: String? = nil, meetingID: MeetingID, live: Bool) async throws -> AskRecord {
        let typed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let chosen = skill.flatMap { self.skill(named: $0) }
        guard !typed.isEmpty || chosen != nil else { throw AskError.emptyQuestion }
        return try await answer(Mode(chosen), typed: typed, meetingID: meetingID, live: live)
    }

    /// The last 5 minutes of the transcript in brief, on gpt-oss-20b (the What did I miss? skill), saved as an ask.
    public func whatDidIMiss(_ meetingID: MeetingID) async throws -> AskRecord {
        let skill = try required(MeetingSkills.whatDidIMissSlash)
        return try await answer(.missed(skill), typed: "", meetingID: meetingID, live: nil)
    }

    /// Up to five questions worth asking about the meeting so far (the Suggest questions skill). Nothing is saved;
    /// an answer with no questions, or one saying the meeting gives nothing to ask about, gives an empty list.
    public func suggestQuestions(_ meetingID: MeetingID) async throws -> [String] {
        let mode = Mode.suggest(try required(MeetingSkills.suggestQuestionsSlash))
        let base = try basePrompt()
        let material = try await material(meetingID)
        let plan = try await plan(mode, typed: "", material: material, live: material.meeting?.state.isLive ?? false,
                                  base: base, key: Self.key(meetingID, mode, UUID()), meetingID: meetingID)
        let outcome = try await run(plan)
        return outcome.enough ? Self.questions(in: outcome.answer) : []
    }

    // MARK: - Modes

    private enum Mode {
        case question
        case skill(MeetingSkill)
        case missed(MeetingSkill)
        case suggest(MeetingSkill)

        init(_ skill: MeetingSkill?) {
            guard let skill else {
                self = .question
                return
            }
            switch skill.slash {
            case MeetingSkills.whatDidIMissSlash: self = .missed(skill)
            case MeetingSkills.suggestQuestionsSlash: self = .suggest(skill)
            default: self = .skill(skill)
            }
        }

        var skill: MeetingSkill? {
            switch self {
            case .question: nil
            case .skill(let skill), .missed(let skill), .suggest(let skill): skill
            }
        }

        var model: String { skill?.model ?? GroqEndpoint.meetingLargeModel }
    }

    /// "<meeting>/ask/<id>", or "<meeting>/miss/<id>" for What did I miss?
    private static func key(_ meetingID: MeetingID, _ mode: Mode, _ id: UUID) -> String {
        if case .missed = mode { return "\(meetingID.uuidString)/miss/\(id.uuidString)" }
        return "\(meetingID.uuidString)/ask/\(id.uuidString)"
    }

    private nonisolated func skill(named slash: String) -> MeetingSkill? {
        var name = slash.trimmingCharacters(in: .whitespaces).lowercased()
        if name.hasPrefix("/") { name.removeFirst() }
        return skills.first { $0.slash == name }
    }

    private func required(_ slash: String) throws -> MeetingSkill {
        guard let skill = skill(named: slash) else { throw PromptLibraryError.missing("meeting/skills: \(slash)") }
        return skill
    }

    private func basePrompt() throws -> MeetingPrompt {
        if let prompt { return prompt }
        let loaded = try MeetingPrompts.load(MeetingPrompts.ask)
        prompt = loaded
        return loaded
    }

    // MARK: - Asking

    private struct Material {
        var meeting: MeetingRecord?
        var lines: [AskEngineContext.Line]
    }

    /// The meeting and its visible transcript; `noTranscript` when there is none.
    private func material(_ meetingID: MeetingID) async throws -> Material {
        let lines = AskEngineContext.lines(try await store.segments(meetingID: meetingID, includeHidden: false))
        guard !lines.isEmpty else { throw AskError.noTranscript }
        return Material(meeting: try await store.meeting(meetingID), lines: lines)
    }

    private func answer(_ mode: Mode, typed: String, meetingID: MeetingID, live: Bool?) async throws -> AskRecord {
        let base = try basePrompt()
        let material = try await material(meetingID)
        let live = live ?? material.meeting?.state.isLive ?? false
        let pending = AskRecord(meetingID: meetingID, question: typed.isEmpty ? (mode.skill?.name ?? "") : typed,
                                skill: mode.skill?.slash, model: mode.model, createdAt: clock.now())
        try await store.saveAsk(pending)

        let plan = try await plan(mode, typed: typed, material: material, live: live, base: base,
                                  key: Self.key(meetingID, mode, pending.id), meetingID: meetingID)
        let outcome = try await run(plan)
        var answered = pending
        answered.answer = outcome.answer
        answered.citations = outcome.citations
        answered.enough = outcome.enough
        answered.sourcesChecked = outcome.sourcesChecked
        answered.model = outcome.model
        answered.tokens = outcome.tokens
        try await store.saveAsk(answered)
        return answered
    }

    // MARK: - Prompts

    private struct Plan {
        var meetingID: MeetingID
        var key: String
        var model: String
        var system: String
        var user: String
        var completion: Int
        /// The transcript lines in the prompt: citations may name only these.
        var sent: [AskEngineContext.Line]
    }

    /// The user message's blocks, in the order it lists them.
    private struct Blocks {
        var meeting = ""
        var summary: String?
        var parts: String?
        /// The transcript lines sent, in time order, and the tag of the block that holds them.
        var sent: [AskEngineContext.Line] = []
        var linesTag = "transcript"
        var notes: String?
        var question: String?

        var lines: String? {
            sent.isEmpty ? nil : MeetingPromptText.wrap(linesTag, AskEngineContext.render(sent))
        }

        var user: String {
            [meeting, summary, parts, lines, notes, question].compactMap { $0 }.joined(separator: "\n")
        }

        static func fence(_ tag: String, _ text: String?) -> String? {
            guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return MeetingPromptText.wrap(tag, text)
        }
    }

    private func plan(_ mode: Mode, typed: String, material: Material, live: Bool, base: MeetingPrompt, key: String,
                      meetingID: MeetingID) async throws -> Plan {
        let estimate = PromptBuilder.estimateTokens
        let lines = material.lines
        var system = base.text
        if let skill = mode.skill { system += "\n\nTask: \(skill.name)\n\n\(skill.body)" }

        var blocks = Blocks()
        blocks.question = Blocks.fence("question", AskEngineContext.cut(typed, tokens: Self.questionTokens))
        let widestHeader = AskEngineContext.header(material.meeting, lines: lines, live: live, view: .excerpts)
        var room = GroqEndpoint.meetingInputTokenCeiling - estimate(system) - estimate(widestHeader)
            - estimate(blocks.question ?? "") - Self.slackTokens
        var view = AskEngineContext.View.whole

        switch mode {
        case .question:
            view = try await transcript(into: &blocks, room: &room, meetingID: meetingID, lines: lines,
                                        words: AskEngineContext.contentWords(typed),
                                        recency: live && AskEngineContext.isRecency(typed), excerptsOnly: false,
                                        reserve: Self.notesTokens)
            blocks.notes = try await notes(meetingID, budget: min(Self.notesTokens, room))
        case .skill(let skill):
            let words = AskEngineContext.contentWords(typed) + skill.search
            let recency = live && AskEngineContext.isRecency(typed)
            switch skill.input {
            case .summary, .summaryAndNotes:
                let reserve = skill.input == .summaryAndNotes ? Self.notesTokens : 0
                let artifacts = try await store.artifacts(meetingID: meetingID, kind: .summary)
                let budget = min(Self.summaryTokens, room - reserve)
                if let summary = Blocks.fence("summary", AskEngineContext.summary(artifacts, budget: budget)) {
                    blocks.summary = summary
                    room -= estimate(summary)
                    view = .summary
                } else {
                    // No summary yet (a live meeting): the transcript stands in for it.
                    view = try await transcript(into: &blocks, room: &room, meetingID: meetingID, lines: lines,
                                                words: words, recency: recency, excerptsOnly: false, reserve: reserve)
                }
                if skill.input == .summaryAndNotes {
                    blocks.notes = try await notes(meetingID, budget: min(Self.notesTokens, room))
                }
            case .transcript, .excerpts:
                view = try await transcript(into: &blocks, room: &room, meetingID: meetingID, lines: lines,
                                            words: words, recency: recency, excerptsOnly: skill.input == .excerpts,
                                            reserve: 0)
            }
        case .missed:
            let recent = AskEngineContext.recent(lines, ms: Self.recentMs)
            blocks.sent = AskEngineContext.newest(recent.isEmpty ? lines : recent, budget: min(Self.missTokens, room))
            view = .recent(fromMs: blocks.sent.first?.startMs ?? 0, toMs: blocks.sent.map(\.endMs).max() ?? 0)
        case .suggest:
            if AskEngineContext.tokens(lines) <= min(Self.wholeTranscriptTokens, room) {
                blocks.sent = lines
            } else {
                let artifacts = try await store.artifacts(meetingID: meetingID, kind: nil)
                blocks.parts = Blocks.fence("parts", AskEngineContext.map(
                    artifacts, budget: min(Self.mapTokens, room - Self.suggestRecentTokens)))
                room -= estimate(blocks.parts ?? "")
                blocks.sent = AskEngineContext.newest(AskEngineContext.recent(lines, ms: Self.recentMs),
                                                      budget: min(Self.suggestRecentTokens, room))
                blocks.linesTag = "excerpts"
                view = .recent(fromMs: blocks.sent.first?.startMs ?? 0, toMs: blocks.sent.map(\.endMs).max() ?? 0)
            }
        }

        blocks.meeting = MeetingPromptText.wrap("meeting", AskEngineContext.header(material.meeting, lines: lines,
                                                                                    live: live, view: view))
        Self.fit(&blocks, system: system)
        let user = blocks.user
        let cap = mode.model == GroqEndpoint.meetingSmallModel ? Self.smallCompletionTokens : Self.largeCompletionTokens
        let input = estimate(system) + estimate(user)
        return Plan(meetingID: meetingID, key: key, model: mode.model, system: system, user: user,
                    completion: min(cap, GroqEndpoint.meetingCallTokenCeiling - input), sent: blocks.sent)
    }

    /// The whole transcript when it is short (and the skill does not ask for excerpts only), else the part
    /// summaries and excerpts. Takes its tokens from `room` and leaves `reserve` for the notes after it.
    private func transcript(into blocks: inout Blocks, room: inout Int, meetingID: MeetingID,
                            lines: [AskEngineContext.Line], words: [String], recency: Bool, excerptsOnly: Bool,
                            reserve: Int) async throws -> AskEngineContext.View {
        let estimate = PromptBuilder.estimateTokens
        if !excerptsOnly, AskEngineContext.tokens(lines) <= min(Self.wholeTranscriptTokens, room) {
            blocks.sent = lines
            room -= estimate(blocks.lines ?? "")
            return .whole
        }
        if !excerptsOnly {
            let artifacts = try await store.artifacts(meetingID: meetingID, kind: nil)
            let budget = min(Self.mapTokens, room - Self.excerptTokens - reserve)
            blocks.parts = Blocks.fence("parts", AskEngineContext.map(artifacts, budget: budget))
            room -= estimate(blocks.parts ?? "")
        }
        let hits = try await AskEngineContext.search(store, meetingID: meetingID, words: words, lines: lines)
        // Recency words put the last 5 minutes first; with no hit at all, the latest lines are the best guess.
        let first = recency || hits.isEmpty ? AskEngineContext.recent(lines, ms: Self.recentMs).map(\.index) : []
        let chosen = AskEngineContext.excerpts(lines, hits: hits, first: first, widenMs: Self.widenMs,
                                               budget: min(Self.excerptTokens, room - reserve))
        blocks.sent = chosen.map { lines[$0] }
        blocks.linesTag = "excerpts"
        room -= estimate(blocks.lines ?? "")
        return .excerpts
    }

    /// My thoughts within `budget`, fenced; nil when there are none.
    private func notes(_ meetingID: MeetingID, budget: Int) async throws -> String? {
        guard budget > 20, let notes = try await store.notes(meetingID: meetingID) else { return nil }
        return Blocks.fence("notes", AskEngineContext.notes(notes.body, budget: budget - 8))
    }

    /// The budgets keep the input under the ceiling; this holds it there whatever the title or the task: the notes
    /// go first, then the part summaries, then the summary, then the oldest transcript lines.
    private static func fit(_ blocks: inout Blocks, system: String) {
        let estimate = PromptBuilder.estimateTokens
        while estimate(system) + estimate(blocks.user) > GroqEndpoint.meetingInputTokenCeiling {
            if blocks.notes != nil {
                blocks.notes = nil
            } else if blocks.parts != nil {
                blocks.parts = nil
            } else if blocks.summary != nil {
                blocks.summary = nil
            } else if !blocks.sent.isEmpty {
                blocks.sent.removeFirst(max(1, blocks.sent.count / 4))
            } else {
                return
            }
        }
    }

    // MARK: - Calling and checking

    private struct Outcome {
        var answer: String
        var citations: [Citation]
        var enough: Bool
        var sourcesChecked: Bool
        var model: String = ""
        var tokens: Int?
    }

    /// One call; at most one more when the answer was cut off (a larger cap, when the call still fits) or was not
    /// the JSON asked for (JSON mode off, a reminder appended). A plain-text second answer is kept with its sources
    /// unchecked.
    private func run(_ plan: Plan) async throws -> Outcome {
        var request = ChatRequest.meeting(model: plan.model, system: plan.system, user: plan.user,
                                          maxCompletionTokens: plan.completion, timeout: Self.timeout)
        var retried = false
        var tokens: Int?
        while true {
            let response: ChatResponse
            do {
                response = try await scheduler.perform(LLMCall(
                    key: plan.key, meetingID: plan.meetingID, priority: .foreground, request: request,
                    estimatedInputTokens: PromptBuilder.estimateTokens(request.system)
                        + PromptBuilder.estimateTokens(request.user)))
            } catch let error as GroqError where !retried && AskEngineContext.isJSONFailure(error) {
                retried = true
                request = Self.withoutJSON(request, user: plan.user)
                continue
            }
            if let usage = response.usage { tokens = (tokens ?? 0) + usage.totalTokens }
            let cutOff = response.finishReason == "length"

            if let wire = AskWire.parse(response.text), var outcome = Self.outcome(wire, sent: plan.sent) {
                outcome.model = response.model
                outcome.tokens = tokens
                return outcome
            }
            if !retried {
                retried = true
                if cutOff, let larger = AskEngineContext.largerCap(request) {
                    request.maxCompletionTokens = larger
                } else {
                    request = Self.withoutJSON(request, user: plan.user)
                }
                continue
            }
            let text = AskEngineContext.tidy(AskEngineContext.plainText(response.text))
            guard request.responseFormat == nil, !cutOff, !text.isEmpty, !text.hasPrefix("{") else {
                throw GroqError.decoding
            }
            return Outcome(answer: text, citations: [], enough: true, sourcesChecked: false, model: response.model,
                           tokens: tokens)
        }
    }

    /// JSON mode off, with a reminder: Groq refuses a JSON-mode answer it cannot validate.
    private static func withoutJSON(_ request: ChatRequest, user: String) -> ChatRequest {
        var retry = request
        retry.responseFormat = nil
        retry.user = user + "\n\n" + AskEngineContext.jsonReminder
        return retry
    }

    /// The answer with its citations checked against the sent lines; nil when it is empty yet claims to be covered.
    private static func outcome(_ wire: AskWire, sent: [AskEngineContext.Line]) -> Outcome? {
        let enough = wire.enough ?? true
        var answer = AskEngineContext.tidy(wire.answer ?? "")
        if answer.isEmpty {
            guard !enough else { return nil }
            answer = AskEngineContext.notCovered
        }
        let checked = AskEngineContext.check(wire.citations, sent: sent)
        return Outcome(answer: answer, citations: Array(checked.prefix(maxCitations)), enough: enough,
                       sourcesChecked: wire.citations.isEmpty || !checked.isEmpty)
    }

    /// The questions of a Suggest questions answer: its list items (or lines), each once, at most five. When some
    /// end in a question mark, only those: a sentence around the list ("Here are a few to try.") is not one.
    static func questions(in answer: String) -> [String] {
        var seen = Set<String>()
        var lines: [String] = []
        for raw in answer.split(whereSeparator: \.isNewline) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if let marker = AskEngineContext.listMarker.firstMatch(line), let range = Range(marker.range, in: line) {
                line.removeSubrange(range)
            }
            line = line.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\"*_")))
            guard !line.hasSuffix(":"), line.count <= 200, MeetingTextMatch.words(line).count >= 3,
                  seen.insert(MeetingTextMatch.normalize(line)).inserted else { continue }
            lines.append(line)
        }
        let asked = lines.filter { $0.hasSuffix("?") }
        return Array((asked.isEmpty ? lines : asked).prefix(maxSuggestions))
    }
}

// MARK: - Model answers

/// `{"answer": "...", "citations": [{"t": "12:31", "quote": "..."}], "enough": true}`, read leniently: a time may
/// come as a number of seconds or inside other text, `enough` as a string.
private struct AskWire: Decodable {
    var answer: String?
    var citations: [(stamp: String, quote: String)]
    var enough: Bool?

    private enum Key: String, CodingKey { case answer, citations, enough }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        answer = try? container.decode(String.self, forKey: .answer)
        let cites = (try? container.decode([AskEngineContext.LooseCite].self, forKey: .citations)) ?? []
        citations = cites.compactMap { cite in cite.stamp.map { ($0, cite.quote ?? "") } }
        enough = (try? container.decode(AskEngineContext.LooseBool.self, forKey: .enough))?.value
    }

    static func parse(_ content: String) -> AskWire? {
        guard let data = MeetingLLMOutput.jsonObject(content) else { return nil }
        return try? JSONDecoder().decode(AskWire.self, from: data)
    }
}

// MARK: - Shared context tools

/// What `AskEngine` and `NoteEnhancer` share: transcript lines as prompts show them, excerpt windows under token
/// budgets, BM25 search, the meeting header, the part summaries, citation checks and the tidying of answers.
enum AskEngineContext {
    /// A visible transcript line.
    struct Line: Sendable, Equatable {
        /// Position in the meeting's visible transcript, in time order: neighbours differ by one.
        var index: Int
        var segment: TranscriptSegment
        /// "[12:31] Ana: text", as `MeetingTranscriptText` writes it.
        var text: String
        /// The line's estimate plus one for its line break.
        var tokens: Int

        var startMs: Int { segment.startMs }
        var endMs: Int { max(segment.endMs, segment.startMs) }
        /// The spoken words with their label, for quote checks.
        var spoken: String { segment.label + ": " + segment.text }
    }

    /// What the transcript block holds, for the meeting header.
    enum View {
        case whole, excerpts, summary
        case recent(fromMs: Int, toMs: Int)
    }

    static let jsonReminder = "Your last reply was not the JSON object described. Reply with that one JSON object only."
    static let notCovered = "This meeting doesn't cover that."

    // MARK: Lines

    /// Visible segments in prompt order (time, then You before Them), numbered.
    static func lines(_ segments: [TranscriptSegment]) -> [Line] {
        segments.filter { $0.hidden == nil && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { ($0.startMs, $0.track.rawValue, $0.id ?? 0) < ($1.startMs, $1.track.rawValue, $1.id ?? 0) }
            .enumerated()
            .map { index, segment in
                let text = MeetingTranscriptText.line(segment)
                return Line(index: index, segment: segment, text: text, tokens: PromptBuilder.estimateTokens(text) + 1)
            }
    }

    static func tokens(_ lines: [Line]) -> Int { lines.reduce(0) { $0 + $1.tokens } }

    /// One row per line in time order, with "..." where lines were skipped.
    static func render(_ lines: [Line]) -> String {
        var rows: [String] = []
        var previous: Int?
        for line in lines.sorted(by: { $0.index < $1.index }) where line.index != previous {
            if let previous, line.index > previous + 1 { rows.append("...") }
            rows.append(line.text)
            previous = line.index
        }
        return rows.joined(separator: "\n")
    }

    /// The lines that start in the last `ms` of the transcript (up to its last line's end), in time order.
    static func recent(_ lines: [Line], ms: Int) -> [Line] {
        guard let end = lines.map(\.endMs).max() else { return [] }
        return lines.filter { $0.startMs >= end - ms }
    }

    /// The newest of `lines` that fit `budget`, in time order.
    static func newest(_ lines: [Line], budget: Int) -> [Line] {
        var used = 0
        var kept: [Line] = []
        for line in lines.sorted(by: { $0.index > $1.index }) {
            guard used + line.tokens <= budget else { break }
            used += line.tokens
            kept.append(line)
        }
        return kept.reversed()
    }

    /// Indexes of the lines that overlap `from..<to` (meeting ms), in time order.
    static func window(_ lines: [Line], from: Int, to: Int) -> [Int] {
        lines.filter { $0.startMs < to && max($0.endMs, $0.startMs + 1) > from }.map(\.index)
    }

    /// `indexes` nearest to `ms` first. A line after `ms` counts as `laterWeight` times as far: a note follows
    /// what was just said.
    static func byDistance(_ indexes: [Int], in lines: [Line], to ms: Int, laterWeight: Double = 1) -> [Int] {
        func distance(_ line: Line) -> Double {
            if line.endMs <= ms { return Double(ms - line.endMs) }
            if line.startMs >= ms { return Double(line.startMs - ms) * laterWeight }
            return 0
        }
        return indexes.sorted { (distance(lines[$0]), $0) < (distance(lines[$1]), $1) }
    }

    /// The lines of `indexes` nearest to `ms` that fit `budget`, in time order.
    static func nearest(_ indexes: [Int], in lines: [Line], to ms: Int, budget: Int, laterWeight: Double = 1) -> [Int] {
        var used = 0
        var kept: [Int] = []
        for index in byDistance(indexes, in: lines, to: ms, laterWeight: laterWeight)
        where used + lines[index].tokens <= budget {
            used += lines[index].tokens
            kept.append(index)
        }
        return kept.sorted()
    }

    /// Excerpts for a question (NOTETAKER.md 4.4): `first` (newest first) goes in before any hit; then each hit in
    /// rank order with `widenMs` either side, nearest lines first, while `budget` lasts. A line goes in once, so
    /// overlapping windows merge; each run's "..." row counts too. Indexes in time order.
    static func excerpts(_ lines: [Line], hits: [Int], first: [Int], widenMs: Int, budget: Int) -> [Int] {
        var chosen = Set<Int>()
        var used = 0
        func take(_ index: Int) -> Bool {
            let cost = lines[index].tokens + (chosen.contains(index - 1) || chosen.contains(index + 1) ? 0 : 2)
            guard used + cost <= budget else { return false }
            chosen.insert(index)
            used += cost
            return true
        }
        for index in first.sorted(by: >) where !chosen.contains(index) {
            guard take(index) else { break }
        }
        for hit in hits {
            let line = lines[hit]
            let around = window(lines, from: line.startMs - widenMs, to: line.endMs + widenMs)
            for index in byDistance(around, in: lines, to: line.startMs) where !chosen.contains(index) {
                _ = take(index)
            }
        }
        return chosen.sorted()
    }

    // MARK: Search

    /// BM25 hits on `words` among the meeting's lines, best first, as line indexes. The words are searched together
    /// once and each on its own, and the ranks fused (reciprocal rank, the joint search counted twice), so the
    /// result does not depend on how the store combines the words of one query.
    static func search(_ store: any NotesStore, meetingID: MeetingID, words: [String], lines: [Line],
                       limit: Int = 12) async throws -> [Int] {
        var unique: [String] = []
        for word in words.flatMap({ $0.split(separator: "'").map(String.init) })
        where isSearchable(word) && !unique.contains(word) {
            unique.append(word)
        }
        unique = Array(unique.prefix(12))
        guard !unique.isEmpty else { return [] }
        var byID: [Int64: Int] = [:]
        var byTime: [String: Int] = [:]
        for line in lines {
            if let id = line.segment.id { byID[id] = line.index }
            byTime["\(line.startMs)-\(line.segment.track.rawValue)"] = line.index
        }
        var queries = [(unique.joined(separator: " "), 2.0)]
        if unique.count > 1 { queries += unique.map { ($0, 1.0) } }
        var score: [Int: Double] = [:]
        for (query, weight) in queries {
            let hits = try await store.searchSegments(meetingID: meetingID, query: query, limit: limit)
            for (rank, hit) in hits.enumerated() {
                guard let index = hit.segment.id.flatMap({ byID[$0] })
                    ?? byTime["\(hit.segment.startMs)-\(hit.segment.track.rawValue)"] else { continue }
                score[index, default: 0] += weight / Double(60 + rank)
            }
        }
        return score.sorted { ($0.value, -$0.key) > ($1.value, -$1.key) }.prefix(limit).map(\.key)
    }

    /// Words worth searching for: not function words, not words most questions have ("said", "meeting"), not
    /// recency words.
    static func contentWords(_ text: String) -> [String] {
        MeetingTextMatch.words(text).filter { word in
            isSearchable(word) && !CommonWords.isFunctionWord(word) && !questionWords.contains(word)
                && !recencyWords.contains(word)
        }
    }

    /// Two characters or more, or a number of any length, so "plot 7" and "room 4" are found by their number; a lone
    /// letter (the "s" of "Ana's") matches too much to help.
    static func isSearchable(_ word: String) -> Bool {
        word.count >= 2 || (!word.isEmpty && word.allSatisfy(\.isNumber))
    }

    static let questionWords: Set<String> = [
        "say", "said", "says", "tell", "told", "mention", "mentioned", "mentions", "talk", "talked", "talking",
        "discuss", "discussed", "discussing", "meeting", "call", "anyone", "someone", "something", "anything",
        "thing", "things", "please", "summarize", "summary", "explain", "give", "list", "like", "really", "much",
        "many", "get", "got", "going", "go", "want", "wanted", "think", "thought", "know", "knew", "did", "does",
        "what's", "who's", "where's", "how's", "ok", "okay", "they", "them", "we", "us", "you",
    ]

    static let recencyWords: Set<String> = [
        "just", "now", "last", "latest", "recent", "recently", "missed", "miss", "earlier", "ago", "moment",
    ]

    /// The question is about what was said lately ("what did they just say", "what did I miss").
    static func isRecency(_ text: String) -> Bool {
        MeetingTextMatch.words(text).contains { recencyWords.contains($0) }
    }

    // MARK: Material around the transcript

    /// The meeting block: title, length, people invited and what the transcript block holds.
    static func header(_ meeting: MeetingRecord?, lines: [Line], live: Bool, view: View) -> String {
        var rows: [String] = []
        if let title = meeting?.title.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            rows.append("Title: " + String(title.prefix(200)))
        }
        let length = max(meeting?.recordedMs ?? 0, lines.map(\.endMs).max() ?? 0)
        rows.append("Length: " + MeetingTimeline.stamp(ms: length) + (live ? ", still recording" : ""))
        let people = (meeting?.attendees ?? []).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if !people.isEmpty { rows.append("People invited: " + people.prefix(30).joined(separator: ", ")) }
        switch view {
        case .whole: rows.append("Transcript: the whole meeting.")
        case .excerpts: rows.append("Transcript: excerpts picked for the question; \"...\" marks skipped lines.")
        case .summary: rows.append("Transcript: not included; the summary stands for it.")
        case .recent(let from, let to):
            let (start, end) = (MeetingTimeline.stamp(ms: from), MeetingTimeline.stamp(ms: to))
            rows.append("Transcript: the last minutes, \(start) to \(end).")
        }
        return rows.joined(separator: "\n")
    }

    /// The meeting map: the part summaries (or the group summaries, when the parts do not fit) at the most detail
    /// that fits `budget`, else their topic titles cut to it. Nil when there are none.
    static func map(_ artifacts: [Artifact], budget: Int) -> String? {
        guard budget > 0 else { return nil }
        var fallback: String?
        for kind in [ArtifactKind.part, .group] {
            let parts = artifacts.filter { $0.kind == kind }.sorted { ($0.partIndex ?? 0) < ($1.partIndex ?? 0) }
                .compactMap { artifact -> (through: Int?, summary: PartSummary)? in
                    guard let json = artifact.json,
                          let part = try? JSONDecoder().decode(PartSummary.self, from: Data(json.utf8)) else { return nil }
                    return (artifact.inputThroughMs, part)
                }
            guard !parts.isEmpty else { continue }
            for detail in 0...2 {
                let text = parts.enumerated().map { number, part in
                    render(part.summary, number: number + 1, through: part.through, detail: detail)
                }.joined(separator: "\n")
                if PromptBuilder.estimateTokens(text) <= budget { return text }
                if detail == 2, fallback == nil { fallback = cutLines(text, tokens: budget) }
            }
        }
        return fallback.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Detail 0: topics with their bullets, decisions, to-dos and open questions; 1: one bullet per topic, no open
    /// questions; 2: topic titles only.
    private static func render(_ part: PartSummary, number: Int, through: Int?, detail: Int) -> String {
        var rows = ["Part \(number)" + (through.map { ", to " + MeetingTimeline.stamp(ms: $0) } ?? "") + ":"]
        for topic in part.topics {
            let bullets = detail == 0 ? topic.bullets.map(\.text) : detail == 1 ? topic.bullets.prefix(1).map(\.text) : []
            rows.append("- " + topic.title + (bullets.isEmpty ? "" : ": " + bullets.joined(separator: "; ")))
        }
        guard detail < 2 else { return rows.joined(separator: "\n") }
        if !part.decisions.isEmpty { rows.append("Decided: " + part.decisions.map(\.text).joined(separator: "; ")) }
        if !part.actions.isEmpty {
            rows.append("To do: " + part.actions.map { action in
                let who = [action.owner, action.due].compactMap { $0 }
                return action.task + (who.isEmpty ? "" : " (" + who.joined(separator: ", ") + ")")
            }.joined(separator: "; "))
        }
        if detail == 0, !part.questions.isEmpty {
            rows.append("Open: " + part.questions.map(\.text).joined(separator: "; "))
        }
        return rows.joined(separator: "\n")
    }

    /// The current summary as Markdown (the edited one when the user edited it), cut to `budget` at a line.
    static func summary(_ artifacts: [Artifact], budget: Int) -> String? {
        guard budget > 0, let artifact = artifacts.last(where: { $0.kind == .summary }) else { return nil }
        let markdown = artifact.markdown?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let text = !markdown.isEmpty ? markdown
            : artifact.json.flatMap { try? JSONDecoder().decode(MeetingSummaryDoc.self, from: Data($0.utf8)) }.map(render)
        guard let text, !text.isEmpty else { return nil }
        let cut = cutLines(text, tokens: budget)
        return cut.isEmpty ? nil : cut
    }

    private static func render(_ doc: MeetingSummaryDoc) -> String {
        var rows: [String] = []
        if !doc.tldr.isEmpty { rows.append("TL;DR: " + doc.tldr) }
        for topic in doc.topics {
            rows.append(topic.title + ":")
            rows += topic.bullets.map { "- " + $0.text }
        }
        func list(_ title: String, _ items: [String]) {
            guard !items.isEmpty else { return }
            rows.append(title + ":")
            rows += items.map { "- " + $0 }
        }
        list("Decisions", doc.decisions.map(\.text))
        list("Action items", doc.actionItems.map { item in
            (item.owner.map { $0 + ": " } ?? "") + item.task + (item.due.map { " (" + $0 + ")" } ?? "")
        })
        list("Open questions", doc.openQuestions.map(\.text))
        return rows.joined(separator: "\n")
    }

    /// My thoughts within `budget`: whole when it fits, else headings kept and other lines cut to their first twelve
    /// words, then cut at a line.
    static func notes(_ body: String, budget: Int) -> String? {
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard budget > 0, !text.isEmpty else { return nil }
        if PromptBuilder.estimateTokens(text) <= budget { return text }
        let short = NoteLineStamps.lines(text).map { line -> String in
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("#") { return line }
            let words = line.split(separator: " ", omittingEmptySubsequences: true)
            return words.count <= 12 ? line : words.prefix(12).joined(separator: " ")
        }.joined(separator: "\n")
        let cut = cutLines(short, tokens: budget)
        return cut.isEmpty ? nil : cut
    }

    /// The lines of `text` from the start that fit `tokens`.
    static func cutLines(_ text: String, tokens: Int) -> String {
        var used = 0
        var rows: [String] = []
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let cost = PromptBuilder.estimateTokens(String(line)) + 1
            guard used + cost <= tokens else { break }
            used += cost
            rows.append(String(line))
        }
        return rows.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `text` cut to `tokens` at a word.
    static func cut(_ text: String, tokens: Int) -> String {
        guard PromptBuilder.estimateTokens(text) > tokens else { return text }
        var kept = ""
        for word in text.split(separator: " ", omittingEmptySubsequences: false) {
            let next = kept.isEmpty ? String(word) : kept + " " + word
            guard PromptBuilder.estimateTokens(next) <= tokens else { break }
            kept = next
        }
        return kept
    }

    // MARK: Citations

    /// A cited time as written ("12:31", "[1:02:05]", "12:31 to 12:40"): its first stamp.
    static func stampMs(_ text: String) -> Int? {
        guard let match = stampPattern.firstMatch(text), let range = Range(match.range, in: text) else { return nil }
        return MeetingTimeline.ms(fromStamp: String(text[range]))
    }

    private static let stampPattern = TextPattern(#"\d{1,2}:\d{2}(?::\d{2})?"#)

    /// Citations kept: the time is a sent line (to the second) and the quote is on it, on a sent neighbour, or across
    /// the two. Each kept citation points at the line that holds the quote; one per time, in time order.
    static func check(_ cites: [(stamp: String, quote: String)], sent: [Line]) -> [Citation] {
        let byIndex = Dictionary(sent.map { ($0.index, $0) }, uniquingKeysWith: { first, _ in first })
        let bySecond = Dictionary(grouping: sent) { $0.startMs / 1_000 }
        var kept: [Int: Citation] = [:]
        for cite in cites {
            let quote = cite.quote.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let ms = stampMs(cite.stamp), !quote.isEmpty else { continue }
            for line in (bySecond[ms / 1_000] ?? []).sorted(by: { $0.index < $1.index }) {
                guard let holder = holder(of: quote, at: line, before: byIndex[line.index - 1],
                                          after: byIndex[line.index + 1]) else { continue }
                if kept[holder.startMs] == nil {
                    kept[holder.startMs] = Citation(ms: holder.startMs, quote: String(quote.prefix(300)))
                }
                break
            }
        }
        return kept.keys.sorted().compactMap { kept[$0] }
    }

    /// The line that says `quote`: the cited line, a neighbour, or (for a quote across two lines) the first.
    private static func holder(of quote: String, at line: Line, before: Line?, after: Line?) -> Line? {
        if MeetingTextMatch.supports(quote: quote, line: line.spoken) { return line }
        if let before, MeetingTextMatch.supports(quote: quote, line: before.spoken) { return before }
        if let after, MeetingTextMatch.supports(quote: quote, line: after.spoken) { return after }
        if let after, MeetingTextMatch.supports(quote: quote, line: line.spoken + " " + after.spoken) { return line }
        if let before, MeetingTextMatch.supports(quote: quote, line: before.spoken + " " + line.spoken) { return before }
        return nil
    }

    /// A time cite as models write it: "12:31", 751 (seconds) or {"t": "12:31", "quote": "..."}.
    struct LooseCite: Decodable {
        var stamp: String?
        var quote: String?

        private enum Key: String, CodingKey { case t, time, stamp, quote, text }

        init(from decoder: Decoder) throws {
            if let single = try? decoder.singleValueContainer() {
                if let text = try? single.decode(String.self) {
                    stamp = text
                    return
                }
                if let seconds = try? single.decode(Double.self), seconds >= 0, seconds < 360_000 {
                    stamp = MeetingTimeline.stamp(ms: Int(seconds * 1_000))
                    return
                }
            }
            let container = try decoder.container(keyedBy: Key.self)
            for key in [Key.t, .time, .stamp] {
                if let text = try? container.decode(String.self, forKey: key) {
                    stamp = text
                    break
                }
                if let seconds = try? container.decode(Double.self, forKey: key), seconds >= 0, seconds < 360_000 {
                    stamp = MeetingTimeline.stamp(ms: Int(seconds * 1_000))
                    break
                }
            }
            quote = (try? container.decode(String.self, forKey: .quote))
                ?? (try? container.decode(String.self, forKey: .text))
        }
    }

    /// true, "true", "yes" or 1.
    struct LooseBool: Decodable {
        var value: Bool?

        init(from decoder: Decoder) throws {
            let single = try decoder.singleValueContainer()
            if let bool = try? single.decode(Bool.self) {
                value = bool
            } else if let text = try? single.decode(String.self) {
                let word = text.trimmingCharacters(in: .whitespaces).lowercased()
                value = ["true", "yes"].contains(word) ? true : ["false", "no"].contains(word) ? false : nil
            } else if let number = try? single.decode(Int.self) {
                value = number != 0
            }
        }
    }

    // MARK: Answers

    /// Groq refuses a JSON-mode answer it cannot validate with an HTTP 400 that names JSON.
    static func isJSONFailure(_ error: GroqError) -> Bool {
        if case .badRequest(400, let message) = error { return message.lowercased().contains("json") }
        return false
    }

    /// Twice the cap for an answer that was cut off, when input plus cap still fits one call.
    static func largerCap(_ request: ChatRequest) -> Int? {
        let input = PromptBuilder.estimateTokens(request.system) + PromptBuilder.estimateTokens(request.user)
        let larger = min(2 * request.maxCompletionTokens, GroqEndpoint.meetingCallTokenCeiling - input)
        return larger > request.maxCompletionTokens ? larger : nil
    }

    /// A plain answer: thinking blocks and code fences dropped.
    static func plainText(_ content: String) -> String {
        var text = content
        while let open = text.range(of: "<think>", options: .caseInsensitive) {
            let close = text.range(of: "</think>", options: .caseInsensitive, range: open.upperBound..<text.endIndex)
            text.removeSubrange(open.lowerBound..<(close?.upperBound ?? text.endIndex))
        }
        return codeFence.replace(text, with: "")
    }

    /// Model text as Yapnip shows it: no em or en dashes (between digits a hyphen, at a line start a bullet, elsewhere
    /// a comma), no source markers, no spaces at line ends.
    static func tidy(_ text: String) -> String {
        var t = sourceMarker.replace(text, with: "")
        t = digitDash.replace(t, with: "$1-$2")
        t = bulletDash.replace(t, with: "$1- ")
        t = midDash.replace(t, with: ", ")
        t = trailingSpace.replace(t, with: "")
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static let listMarker = TextPattern(#"^(?:[-*\x{2022}]|\d{1,2}[.)])\s+"#)
    private static let codeFence = TextPattern(#"```[a-zA-Z]*"#)
    private static let sourceMarker = TextPattern(#"\x{3010}[^\x{3011}]*\x{3011}"#)
    private static let digitDash = TextPattern(#"(\d)[ \t]*[\x{2013}\x{2014}][ \t]*(\d)"#)
    private static let bulletDash = TextPattern(#"(?m)^([ \t]*)[\x{2013}\x{2014}][ \t]*"#)
    private static let midDash = TextPattern(#"[ \t]*[\x{2013}\x{2014}]+[ \t]*"#)
    private static let trailingSpace = TextPattern(#"(?m)[ \t]+$"#)
}
