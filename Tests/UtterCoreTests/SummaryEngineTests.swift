import Foundation
import Synchronization
import Testing
@testable import UtterCore

/// Values a test collects from concurrent work.
final class SummaryEngineLog<Element: Sendable>: Sendable {
    private let items = Mutex<[Element]>([])

    func append(_ item: Element) { items.withLock { $0.append(item) } }
    var all: [Element] { items.withLock { $0 } }
}

/// A counter a scripted answer reads and moves on.
final class SummaryEngineCounter: Sendable {
    private let count = Mutex(0)

    /// The count before this call.
    func next() -> Int {
        count.withLock { count in
            defer { count += 1 }
            return count
        }
    }
}

/// A scheduler other than `LLMScheduler`: every call waits until `until` and is then answered by the fake model.
final class SummaryEngineWaitingScheduler: LLMScheduling {
    let until: Date

    init(until: Date) { self.until = until }

    func perform(_ call: LLMCall) async throws -> ChatResponse { SummaryEngineFakeModel.response(call.request) }

    func perform(_ call: LLMCall, onWait: @escaping @Sendable (Date?) -> Void) async throws -> ChatResponse {
        onWait(until)
        onWait(nil)
        return try await perform(call)
    }
}

/// A synthetic community garden meeting: Them and You take turns every 10 s, each line 8 s long. Made-up people,
/// places and plans only.
enum SummaryEngineGarden {
    static let them = [
        "The tomatoes should go in after the last frost, so the second week of April looks right.",
        "The water tap by the gate is still leaking and nobody from the council has looked at it.",
        "I'll ask the council about the water tap before our next meeting.",
        "The kids from the school would like to plant sunflowers along the back fence.",
        "Who keeps the spare key to the shed now that the old treasurer moved away?",
        "The compost bins are full again, so a second bin before summer would help a lot.",
    ]
    static let me = [
        "We could put the herb boxes near the shed where they catch the morning sun.",
        "I'll order the seed trays from the garden shop by Friday.",
        "We agreed to open the garden to the neighbours on the twelfth of April.",
        "The watering rota should cover the two weeks in August when most people travel.",
        "Let me draw a map of the beds so everyone knows where things go.",
        "A small sign by the gate would tell people when the garden is open.",
    ]

    /// Line `k`: Them on even lines, You on odd ones, at `k` times 10 s.
    static func line(_ id: MeetingID, _ k: Int, them speaker: String? = nil) -> TranscriptSegment {
        let track: Track = k.isMultiple(of: 2) ? .them : .me
        let bank = track == .them ? them : me
        var line = MeetingSamples.segment(id, track, k * 10_000, k * 10_000 + 8_000, bank[(k / 2) % bank.count])
        if track == .them { line.speaker = speaker }
        return line
    }

    static func chunk(_ id: MeetingID, _ track: Track, _ startMs: Int, _ endMs: Int,
                      _ status: ChunkStatus = .done) -> ChunkJob {
        let start = MeetingTimeline.sample(fromMs: startMs)
        let end = MeetingTimeline.sample(fromMs: endMs)
        return ChunkJob(meetingID: id, track: track, startSample: start, endSample: end,
                        trimMap: .whole(start: start, count: end - start), voicedMs: endMs - startMs, status: status)
    }

    /// Saves `minutes` of talk, one chunk per track and minute. A chunk of a `pending` track has no lines yet.
    @discardableResult
    static func record(_ store: InMemoryMeetingStore, _ id: MeetingID, minutes: Range<Int>, them speaker: String? = nil,
                       pending: Set<Track> = []) async throws -> [ChunkJob] {
        var made: [ChunkJob] = []
        for minute in minutes {
            let lines = (minute * 6..<(minute + 1) * 6).map { line(id, $0, them: speaker) }
            for track in Track.allCases {
                let settled = !pending.contains(track)
                let job = chunk(id, track, minute * 60_000, (minute + 1) * 60_000, settled ? .done : .pending)
                try await store.insertChunk(job)
                if settled { _ = try await store.completeChunk(job, segments: lines.filter { $0.track == track }) }
                made.append(job)
            }
        }
        return made
    }

    /// Settles a pending chunk with its lines.
    static func settle(_ store: InMemoryMeetingStore, _ job: ChunkJob, them speaker: String? = nil) async throws {
        var done = job
        done.status = .done
        let lines = (job.startMs / 10_000..<job.endMs / 10_000).map { line(job.meetingID, $0, them: speaker) }
        _ = try await store.completeChunk(done, segments: lines.filter { $0.track == job.track })
    }

    /// Saves `lines` of one track as one settled chunk.
    static func add(_ store: InMemoryMeetingStore, _ id: MeetingID, _ track: Track, _ lines: [TranscriptSegment]) async throws {
        let job = chunk(id, track, lines.map(\.startMs).min() ?? 0, (lines.map(\.endMs).max() ?? 0) + 1_000)
        try await store.insertChunk(job)
        _ = try await store.completeChunk(job, segments: lines)
    }
}

/// A scripted gpt-oss for the summary tests: reads the meeting data out of each request the way a model would and
/// answers in the shape its prompt asks for, citing the lines it saw.
enum SummaryEngineFakeModel {
    enum Kind: Sendable, Hashable { case part, group, summary, title }

    static let tldr = "Ana and You planned the spring opening of the community garden."

    static let kinds: [String: Kind] = {
        let names: [(String, Kind)] = [(MeetingPrompts.partSummary, .part), (MeetingPrompts.groupSummary, .group),
                                       (MeetingPrompts.finalSummary, .summary), (MeetingPrompts.title, .title)]
        var kinds: [String: Kind] = [:]
        for (name, kind) in names {
            if let prompt = try? MeetingPrompts.load(name) { kinds[prompt.text] = kind }
        }
        return kinds
    }()

    static func kind(_ request: ChatRequest) -> Kind? { kinds[request.system] }

    static func response(_ request: ChatRequest, bullets: Int = 4, realUsage: Bool = false) -> ChatResponse {
        reply(request, answer(request, bullets: bullets), realUsage: realUsage)
    }

    /// An answer with `text`; usage as Groq would count it, or a token amount when the test does not care.
    static func reply(_ request: ChatRequest, _ text: String, finish: String = "stop",
                      realUsage: Bool = false) -> ChatResponse {
        let usage = realUsage
            ? TokenUsage(promptTokens: LLMSchedulerStubChat.inputTokens(request),
                         completionTokens: PromptBuilder.estimateTokens(text))
            : TokenUsage(promptTokens: 10, completionTokens: 10)
        return ChatResponse(text: text, finishReason: finish, usage: usage, latency: 0.2, model: request.model,
                            rateLimit: nil)
    }

    static func answer(_ request: ChatRequest, bullets: Int) -> String {
        // JSON mode off asks for Markdown, unless it is the retry after Groq refused JSON mode.
        let markdown = request.responseFormat == nil
            && !request.user.contains("Answer again with only the JSON object the instructions describe.")
        let user = request.user
        switch kind(request) {
        case .title?:
            return markdown ? "Title: Spring garden plans." : json(["title": "\"Spring garden plans.\""])
        case .part?:
            let notes = notes(lines: lines(fenced("transcript", in: user)), bullets: bullets)
            return markdown ? self.markdown(notes) : json(notes.object)
        case .group?:
            let notes = notes(parts: fenced("parts", in: user), keep: 2)
            return markdown ? self.markdown(notes) : json(notes.object)
        case .summary?:
            let transcript = fenced("transcript", in: user)
            let notes = transcript.isEmpty ? notes(parts: fenced("parts", in: user), keep: 2)
                : notes(lines: lines(transcript), bullets: bullets)
            if markdown { return "**TL;DR** \(tldr)\n\n" + self.markdown(notes) }
            return json(["tldr": tldr, "topics": notes.topics, "decisions": notes.decisions,
                         "action_items": notes.actions, "open_questions": notes.questions])
        case nil:
            return "{}"
        }
    }

    struct Notes {
        var topics: [[String: Any]] = []
        var decisions: [[String: Any]] = []
        var actions: [[String: Any]] = []
        var questions: [[String: Any]] = []

        var object: [String: Any] {
            ["topics": topics, "decisions": decisions, "actions": actions, "questions": questions]
        }
    }

    struct Line {
        var stamp: String
        var label: String
        var text: String
    }

    /// The text between `<tag>` and `</tag>`; empty when the request has no such block.
    static func fenced(_ tag: String, in text: String) -> String {
        guard let open = text.range(of: "<\(tag)>\n"),
              let close = text.range(of: "\n</\(tag)>", range: open.upperBound..<text.endIndex) else { return "" }
        return String(text[open.upperBound..<close.lowerBound])
    }

    /// "[12:31] Them: text" lines.
    static func lines(_ block: String) -> [Line] {
        block.components(separatedBy: "\n").compactMap { row in
            guard row.hasPrefix("["), let close = row.firstIndex(of: "]") else { return nil }
            let stamp = String(row[row.index(after: row.startIndex)..<close])
            let rest = row[row.index(after: close)...].trimmingCharacters(in: .whitespaces)
            guard let colon = rest.range(of: ": ") else { return nil }
            return Line(stamp: stamp, label: String(rest[..<colon.lowerBound]), text: String(rest[colon.upperBound...]))
        }
    }

    /// One topic of `bullets` lines spread over the part (at most 20 words each, as the prompt asks), and every
    /// commitment, decision and question once.
    static func notes(lines: [Line], bullets: Int) -> Notes {
        var notes = Notes()
        guard let first = lines.first else { return notes }
        let step = max(1, lines.count / max(1, bullets))
        let picked = stride(from: 0, to: lines.count, by: step).prefix(bullets).map { lines[$0] }
        notes.topics = [["title": "Talk from \(first.stamp)",
                         "bullets": picked.map { ["text": clip($0.text), "cites": [$0.stamp]] }]]
        var seen = Set<String>()
        for line in lines where seen.insert(line.text).inserted {
            if line.text.hasPrefix("I'll ") || line.text.hasPrefix("Let me ") {
                notes.actions.append(["task": task(line.text), "owner": line.label, "cite": line.stamp, "quote": line.text])
            } else if line.text.hasPrefix("We agreed") {
                notes.decisions.append(["text": line.text, "cites": [line.stamp]])
            } else if line.text.hasSuffix("?") {
                notes.questions.append(["text": line.text, "cites": [line.stamp]])
            }
        }
        return notes
    }

    /// Reads part or group summaries as `SummaryEngine.render` writes them: one topic per block with `keep` bullets,
    /// and every decision, action and question once.
    static func notes(parts block: String, keep: Int) -> Notes {
        var notes = Notes()
        var section = ""
        var seen = Set<String>()
        for row in block.components(separatedBy: "\n") {
            if row.hasPrefix("## ") {
                let name = row.dropFirst(3).components(separatedBy: " (").first ?? ""
                notes.topics.append(["title": name, "bullets": [[String: Any]]()])
                section = "topic"
            } else if row.hasPrefix("Topic: ") {
                section = "topic"
            } else if ["Decisions:", "Actions:", "Questions:"].contains(row) {
                section = row
            } else if row.hasPrefix("- ") {
                let item = String(row.dropFirst(2))
                if section == "topic", var topic = notes.topics.popLast() {
                    var bullets = topic["bullets"] as? [[String: Any]] ?? []
                    if bullets.count < keep { bullets.append(cited(item)) }
                    topic["bullets"] = bullets
                    notes.topics.append(topic)
                    continue
                }
                let key = section + chips(item).text
                guard seen.insert(key).inserted else { continue }
                switch section {
                case "Decisions:": notes.decisions.append(cited(item))
                case "Questions:": notes.questions.append(cited(item))
                case "Actions:": notes.actions.append(action(item))
                default: break
                }
            }
        }
        return notes
    }

    static func clip(_ text: String, words: Int = 20) -> String {
        text.split(separator: " ").prefix(words).joined(separator: " ")
    }

    static func task(_ text: String) -> String {
        var task = text
        for prefix in ["I'll ", "Let me "] where task.hasPrefix(prefix) { task.removeFirst(prefix.count) }
        while task.hasSuffix(".") { task.removeLast() }
        return task
    }

    /// The text before its " [mm:ss]" chips, and the chips.
    static func chips(_ text: String) -> (text: String, stamps: [String]) {
        var body = text
        var stamps: [String] = []
        while body.hasSuffix("]"), let open = body.lastIndex(of: "[") {
            stamps.insert(String(body[body.index(after: open)..<body.index(before: body.endIndex)]), at: 0)
            body = String(body[..<open]).trimmingCharacters(in: .whitespaces)
        }
        return (body, stamps)
    }

    static func cited(_ item: String) -> [String: Any] {
        let (text, stamps) = chips(item)
        return ["text": text, "cites": stamps]
    }

    /// "Owner: task (due: X) [mm:ss] \"quote\"" back into an action.
    static func action(_ item: String) -> [String: Any] {
        var body = item
        var action: [String: Any] = [:]
        if body.hasSuffix("\""), let open = body.dropLast().lastIndex(of: "\"") {
            action["quote"] = String(body[body.index(after: open)..<body.index(before: body.endIndex)])
            body = String(body[..<open]).trimmingCharacters(in: .whitespaces)
        }
        let (text, stamps) = chips(body)
        body = text
        if let stamp = stamps.first { action["cite"] = stamp }
        if let colon = body.range(of: ": ") {
            action["owner"] = String(body[..<colon.lowerBound])
            body = String(body[colon.upperBound...])
        }
        if body.hasSuffix(")"), let due = body.range(of: " (due: ") {
            action["due"] = String(body[due.upperBound..<body.index(before: body.endIndex)])
            body = String(body[..<due.lowerBound])
        }
        action["task"] = body
        return action
    }

    static func markdown(_ notes: Notes) -> String {
        func item(_ cited: [String: Any]) -> String {
            (cited["text"] as? String ?? "") + (cited["cites"] as? [String] ?? []).map { " [\($0)]" }.joined()
        }
        var rows: [String] = []
        for topic in notes.topics {
            rows.append("### " + (topic["title"] as? String ?? "Talk"))
            rows += (topic["bullets"] as? [[String: Any]] ?? []).map { "- " + item($0) }
        }
        if !notes.decisions.isEmpty { rows += ["### Decisions"] + notes.decisions.map { "- " + item($0) } }
        if !notes.actions.isEmpty {
            rows.append("### Action items")
            for action in notes.actions {
                var row = "- [ ] "
                if let owner = action["owner"] as? String { row += "**\(owner):** " }
                row += action["task"] as? String ?? ""
                if let cite = action["cite"] as? String { row += " [\(cite)]" }
                if let quote = action["quote"] as? String { row += " \"\(quote)\"" }
                rows.append(row)
            }
        }
        if !notes.questions.isEmpty { rows += ["### Open questions"] + notes.questions.map { "- " + item($0) } }
        return rows.joined(separator: "\n")
    }

    static func json(_ object: [String: Any]) -> String {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }
}

/// A summary engine over the in-memory store and a real `LLMScheduler` whose Groq is `SummaryEngineFakeModel`.
/// Every request is logged with the work key it ran under.
struct SummaryEngineHarness: Sendable {
    typealias Override = @Sendable (ChatRequest, Int) async throws -> ChatResponse?

    let id: MeetingID
    let clock: ManualMeetingClock
    let store: InMemoryMeetingStore
    let quota: QuotaTracker
    let chat: LLMSchedulerStubChat
    let scheduler: LLMScheduler
    let engine: SummaryEngine
    /// Work keys of the requests, in order, without the meeting ID ("part/0", "summary").
    let keys: SummaryEngineLog<String>

    /// `override` answers a request first; nil leaves it to the fake model.
    init(store: InMemoryMeetingStore = InMemoryMeetingStore(), id: MeetingID = MeetingID(), bullets: Int = 4,
         realUsage: Bool = false, override: Override? = nil) {
        let clock = ManualMeetingClock()
        let keys = SummaryEngineLog<String>()
        let quota = QuotaTracker()
        let chat = LLMSchedulerStubChat(clock: clock) { request, index in
            let running = await store.pendingJobs().filter { $0.status == .running }.map(\.key)
            keys.append((running.last ?? "?").replacingOccurrences(of: id.uuidString + "/", with: ""))
            if let override, let response = try await override(request, index) { return response }
            return SummaryEngineFakeModel.response(request, bullets: bullets, realUsage: realUsage)
        }
        let scheduler = LLMScheduler(chat: chat, quota: quota, jobs: store, clock: clock)
        self.id = id
        self.clock = clock
        self.store = store
        self.quota = quota
        self.chat = chat
        self.keys = keys
        self.scheduler = scheduler
        engine = SummaryEngine(store: store, scheduler: scheduler, clock: clock)
    }

    func meeting(minutes: Int, state: MeetingState = .transcribing, title: String = "Meeting on 8 Dec at 9:00",
                 source: MeetingTitleSource = .auto, attendees: [String] = []) async {
        await store.insertMeeting(MeetingRecord(id: id, title: title, titleSource: source, startedAt: MeetingSamples.start,
                                                recordedMs: minutes * 60_000, state: state, source: .menu,
                                                attendees: attendees))
    }

    func update(_ change: (inout MeetingRecord) -> Void) async {
        guard var meeting = await store.meetings[id] else { return }
        change(&meeting)
        await store.insertMeeting(meeting)
    }

    func requests(_ kind: SummaryEngineFakeModel.Kind) -> [ChatRequest] {
        chat.sent.map(\.request).filter { SummaryEngineFakeModel.kind($0) == kind }
    }

    /// Runs `work`, moving the clock to the scheduler's next start whenever no call is in flight and its timer is set.
    /// Gives up after 2,000,000 turns in a row with no call sent and no clock move: the work is stuck.
    func drive<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let task = Task { try await work() }
        let done = SummaryEngineLog<Bool>()
        Task {
            _ = try? await task.value
            done.append(true)
        }
        var idle = 0
        var seen = (sent: chat.sent.count, now: clock.now())
        while done.all.isEmpty, idle < 2_000_000 {
            idle += 1
            let state = await scheduler.state()
            if state.running.isEmpty, let until = state.waitingUntil, clock.sleeperCount > 0 {
                clock.advance(by: max(0, until.timeIntervalSince(clock.now())))
            }
            let now = (sent: chat.sent.count, now: clock.now())
            if now != seen {
                seen = now
                idle = 0
            }
            await Task.yield()
        }
        try #require(!done.all.isEmpty)
        return try await task.value
    }

    /// Collects this meeting's progress until the returned task is cancelled.
    func watch() -> (stages: SummaryEngineLog<SummaryStage>, task: Task<Void, Never>) {
        let stages = SummaryEngineLog<SummaryStage>()
        let stream = engine.progress
        let id = id
        let task = Task {
            for await (meeting, stage) in stream where meeting == id { stages.append(stage) }
        }
        return (stages, task)
    }
}

@Suite struct SummaryEngineTests {
    static func eventually(_ condition: () async -> Bool) async -> Bool {
        for _ in 0..<20_000 {
            if await condition() { return true }
            await Task.yield()
        }
        return await condition()
    }

    // MARK: - Parts

    private static func lines(_ id: MeetingID, count: Int, every: Int = 10, words: Int = 12,
                              speakers: (Int) -> Track) -> [TranscriptSegment] {
        (0..<count).map { k in
            let text = Array(repeating: "seed", count: words).joined(separator: " ")
            return MeetingSamples.segment(id, speakers(k), k * every * 1_000, k * every * 1_000 + 8_000, text)
        }
    }

    @Test func partsEndAtTenMinutesOnATurn() {
        let id = MeetingID()
        let lines = (0..<150).map { SummaryEngineGarden.line(id, $0) }
        let parts = SummaryParts.cut(lines)
        #expect(parts == [0..<60, 60..<120, 120..<150])
        for (part, next) in zip(parts, parts.dropFirst()) {
            #expect(lines[part.upperBound - 1].track != lines[next.lowerBound].track)
            #expect((lines[part].map(\.endMs).max() ?? 0) - lines[part.lowerBound].startMs <= 600_000)
        }
    }

    @Test func partsEndAtTheTokenBudget() {
        let id = MeetingID()
        // Lines of about 110 tokens each, one every 10 s: 3,500 tokens come long before 10 minutes.
        let lines = Self.lines(id, count: 80, words: 70) { $0.isMultiple(of: 2) ? .them : .me }
        let parts = SummaryParts.cut(lines)
        #expect(parts.count > 2)
        #expect(parts.flatMap { Array($0) } == Array(lines.indices))
        for part in parts {
            #expect(lines[part].reduce(0) { $0 + SummaryParts.lineTokens($1) } <= 3_500)
        }
        for (part, next) in zip(parts, parts.dropFirst()) {
            #expect(lines[part.upperBound - 1].track != lines[next.lowerBound].track)
        }
    }

    @Test func aLongTurnIsCutAtTheLastChangeWhenThatKeepsHalf() throws {
        let id = MeetingID()
        let cost = try #require(Self.lines(id, count: 1) { _ in .me }.first.map(SummaryParts.lineTokens))
        // You, You, Them, Them, Them: the budget holds three lines, so the part ends where Them began.
        let keep = Self.lines(id, count: 5) { $0 < 2 ? .me : .them }
        #expect(SummaryParts.cut(keep, maxTokens: cost * 3) == [0..<2, 2..<5])
        // You, Them x 4: ending at the change keeps less than half, so the long turn is cut between its lines.
        let long = Self.lines(id, count: 5) { $0 < 1 ? .me : .them }
        #expect(SummaryParts.cut(long, maxTokens: cost * 3) == [0..<3, 3..<5])
        // The next line is someone else's: the part ends right there.
        let turn = Self.lines(id, count: 4) { $0 < 3 ? .me : .them }
        #expect(SummaryParts.cut(turn, maxTokens: cost * 3) == [0..<3, 3..<4])
    }

    @Test func aRenameSplitsATrackIntoTurns() {
        let id = MeetingID()
        var lines = Self.lines(id, count: 6) { _ in .them }
        for index in 3..<6 { lines[index].speaker = "Ben" }
        let cost = SummaryParts.lineTokens(lines[0])
        #expect(SummaryParts.cut(lines, maxTokens: cost * 4) == [0..<3, 3..<6])
    }

    @Test func hiddenLinesCountForNothingAndStayInTheirPart() {
        let id = MeetingID()
        var lines = Self.lines(id, count: 6) { $0 < 3 ? .me : .them }
        lines[1].hidden = .echo
        lines[2].hidden = .deleted
        let cost = SummaryParts.lineTokens(lines[0])
        #expect(SummaryParts.lineTokens(lines[1]) == 0)
        // Only one visible line of You before Them: the hidden ones ride along without using the budget.
        #expect(SummaryParts.cut(lines, maxTokens: cost * 2) == [0..<3, 3..<5, 5..<6])
        #expect(SummaryParts.cut([], maxTokens: 10).isEmpty)
    }

    @Test func aLineTooBigOnItsOwnIsAPart() {
        let id = MeetingID()
        var lines = Self.lines(id, count: 3) { $0 == 1 ? .them : .me }
        lines[1].text = Array(repeating: "compost", count: 2_000).joined(separator: " ")
        #expect(SummaryParts.lineTokens(lines[1]) > 3_500)
        #expect(SummaryParts.cut(lines) == [0..<1, 1..<2, 2..<3])
    }

    // MARK: - Markdown

    private static let sampleDoc = MeetingSummaryDoc(
        tldr: "Ana and You agreed to open the garden in April.",
        topics: [SummaryTopic(title: "Spring planting", bullets: [
            CitedText("Tomatoes go in after the last frost",
                      cites: [Citation(ms: 252_000), Citation(ms: 252_000), Citation(ms: 3_725_000)]),
        ])],
        decisions: [CitedText("Open the garden on 12 April", cites: [Citation(ms: 570_000)])],
        openQuestions: [CitedText("Who keeps the shed key?", cites: [Citation(ms: 902_000)])])

    private static func sampleItems(_ id: MeetingID) -> [ActionItem] {
        [
            ActionItem(meetingID: id, taskKey: "a", text: "ask the council about the water tap", owner: "Ana", done: true,
                       citeMs: 845_000, verified: true),
            ActionItem(meetingID: id, taskKey: "b", text: "order the seed trays", owner: "You", due: "by Friday",
                       citeMs: 751_000, verified: true),
            ActionItem(meetingID: id, taskKey: "c", text: "fix the gate", verified: false),
            ActionItem(meetingID: id, taskKey: "d", text: "paint the shed", owner: "Ben", verified: true, stale: true),
            ActionItem(meetingID: id, taskKey: "e", text: "bring gloves", owner: "Ana", verified: true),
        ]
    }

    @Test func rendersTheSummaryWithChipsAndActionItemsGroupedByOwner() {
        let markdown = SummaryMarkdown.render(Self.sampleDoc, items: Self.sampleItems(MeetingID()))
        #expect(markdown == """
            **TL;DR** Ana and You agreed to open the garden in April.

            ### Spring planting
            - Tomatoes go in after the last frost [4:12] [1:02:05]

            ### Decisions
            - Open the garden on 12 April [9:30]

            ### Action items
            - [ ] **You:** order the seed trays (by Friday) [12:31]
            - [x] **Ana:** ask the council about the water tap [14:05]
            - [ ] **Ana:** bring gloves
            - [ ] fix the gate

            ### Open questions
            - Who keeps the shed key? [15:02]
            """)
        // Without items the section is left out: the Summary tab shows the rows on their own.
        #expect(!SummaryMarkdown.render(Self.sampleDoc, items: []).contains("Action items"))
        #expect(SummaryMarkdown.render(MeetingSummaryDoc(tldr: ""), items: []).isEmpty)
    }

    @Test func aDueDateTheTaskAlreadySaysIsNotRepeated() {
        let id = MeetingID()
        let markdown = SummaryMarkdown.render(MeetingSummaryDoc(tldr: "Plans for the open day."), items: [
            ActionItem(meetingID: id, taskKey: "a", text: "Set up the booking form tonight", owner: "You",
                       due: "Tonight", citeMs: 500_000, verified: true),
            ActionItem(meetingID: id, taskKey: "b", text: "Book the hall", owner: "You", due: "by Friday",
                       citeMs: 100_000, verified: true),
        ])
        #expect(markdown.contains("- [ ] **You:** Set up the booking form tonight [8:20]\n"))
        #expect(markdown.hasSuffix("- [ ] **You:** Book the hall (by Friday) [1:40]"))
    }

    @Test func readsItsOwnMarkdownBack() throws {
        let markdown = SummaryMarkdown.render(Self.sampleDoc, items: Self.sampleItems(MeetingID()))
        let doc = try #require(SummaryMarkdown.parse(markdown))
        #expect(doc.tldr == Self.sampleDoc.tldr)
        #expect(doc.topics == [SummaryTopic(title: "Spring planting", bullets: [
            CitedText("Tomatoes go in after the last frost", cites: [Citation(ms: 252_000), Citation(ms: 3_725_000)]),
        ])])
        #expect(doc.decisions == Self.sampleDoc.decisions)
        #expect(doc.openQuestions == Self.sampleDoc.openQuestions)
        #expect(doc.actionItems == [
            ActionCandidate(task: "order the seed trays", owner: "You", due: "by Friday", cite: Citation(ms: 751_000)),
            ActionCandidate(task: "ask the council about the water tap", owner: "Ana", cite: Citation(ms: 845_000)),
            ActionCandidate(task: "bring gloves", owner: "Ana"),
            ActionCandidate(task: "fix the gate"),
        ])
    }

    @Test func readsTheLooserMarkdownModelsWrite() throws {
        let doc = try #require(SummaryMarkdown.parse("""
            Here is the summary.
            TL;DR: The group planned the garden opening.

            ## Topic: Planting
            * Tomatoes after the frost (4:12)
            1. Herb boxes by the shed [5:01, 5:40]

            Decisions:
            - Open on 12 April [9:30]

            **Next steps**
            - Ana: ask the council about the tap (due next week) [14:05] "I'll ask the council about the tap"
            - [ ] **You**: order trays

            Open questions:
            - Who keeps the shed key?
            """))
        #expect(doc.tldr == "The group planned the garden opening.")
        #expect(doc.topics == [SummaryTopic(title: "Planting", bullets: [
            CitedText("Tomatoes after the frost", cites: [Citation(ms: 252_000)]),
            CitedText("Herb boxes by the shed", cites: [Citation(ms: 301_000), Citation(ms: 340_000)]),
        ])])
        #expect(doc.decisions == [CitedText("Open on 12 April", cites: [Citation(ms: 570_000)])])
        #expect(doc.actionItems == [
            ActionCandidate(task: "ask the council about the tap", owner: "Ana", due: "next week",
                            cite: Citation(ms: 845_000), quote: "I'll ask the council about the tap"),
            ActionCandidate(task: "order trays", owner: "You"),
        ])
        #expect(doc.openQuestions == [CitedText("Who keeps the shed key?")])
        #expect(SummaryMarkdown.parse("") == nil)
        #expect(SummaryMarkdown.parse("```\n\n```") == nil)
    }

    @Test func readsTheSummaryTheEditorIsSeededWithBack() throws {
        let doc = MeetingSummaryDoc(
            tldr: "Ana and You agreed to open the garden in April.",
            topics: [SummaryTopic(title: "Spring planting", bullets: [
                CitedText("Tomatoes go in after the last frost", cites: [Citation(ms: 751_000), Citation(ms: 842_000)]),
                CitedText("Herb boxes go by the shed", cites: [Citation(ms: 301_000)]),
            ])],
            decisions: [CitedText("Open the garden on 12 April", cites: [Citation(ms: 570_000), Citation(ms: 3_725_000)])],
            openQuestions: [CitedText("Who keeps the shed key?", cites: [Citation(ms: 902_000)])])
        // Word for word what the meeting window seeds the summary editor with for `doc`
        // (MeetingWindowText.summaryMarkdown in UtterUI): headings at two levels, times in parentheses.
        let seeded = """
            ## TL;DR
            Ana and You agreed to open the garden in April.

            ## Topics
            ### Spring planting
            - Tomatoes go in after the last frost (12:31, 14:02)
            - Herb boxes go by the shed (5:01)

            ## Decisions
            - Open the garden on 12 April (9:30, 1:02:05)

            ## Open questions
            - Who keeps the shed key? (15:02)

            """
        #expect(try #require(SummaryMarkdown.parse(seeded)) == doc)

        // The user rewords a bullet and saves: its times stay citations, not text.
        let edited = try #require(SummaryMarkdown.parse(seeded.replacingOccurrences(
            of: "after the last frost (12:31, 14:02)", with: "once the frost is over (12:31; 14:02)")))
        #expect(edited.topics[0].bullets[0] == CitedText("Tomatoes go in once the frost is over",
                                                         cites: [Citation(ms: 751_000), Citation(ms: 842_000)]))
        #expect(edited.decisions == doc.decisions && edited.openQuestions == doc.openQuestions)
    }

    // MARK: - The summary

    @Test func aMeetingOfOnePartIsSummarizedFromItsTranscript() async throws {
        let harness = SummaryEngineHarness()
        await harness.meeting(minutes: 6)
        try await SummaryEngineGarden.record(harness.store, harness.id, minutes: 0..<6)
        let doc = try await harness.engine.finish(harness.id)

        #expect(harness.keys.all == ["summary", "title"])
        let request = try #require(harness.requests(.summary).first)
        #expect(request.model == GroqEndpoint.meetingLargeModel)
        #expect(request.maxCompletionTokens == 1_800 && request.responseFormat == .jsonObject)
        #expect(request.reasoningEffort == "low" && request.includeReasoning == false)
        #expect(request.user.contains("<transcript>\n[0:00] Them: The tomatoes should go in"))
        #expect(request.user.contains("Length: 6 min") && !request.user.contains("partial"))
        #expect(!request.user.contains("<parts>"))

        #expect(doc.tldr == SummaryEngineFakeModel.tldr)
        #expect(doc.topics.count == 1)
        #expect(doc.topics[0].bullets.allSatisfy { $0.cites.count == 1 && $0.cites[0].ms.isMultiple(of: 10_000) })
        let artifact = try #require(await harness.store.artifacts(meetingID: harness.id, kind: .summary).last)
        let version = try MeetingPrompts.load(MeetingPrompts.finalSummary).version
        #expect(artifact.model == GroqEndpoint.meetingLargeModel && artifact.promptVersion == version)
        #expect(artifact.inputRevision == 0 && artifact.inputThroughMs == 358_000)
        #expect(!SummaryEngine.flag("partial", in: artifact))
        #expect(SummaryEngine.string("input", in: artifact) != nil)
        let stored = try JSONDecoder().decode(MeetingSummaryDoc.self, from: Data((artifact.json ?? "").utf8))
        #expect(stored == doc)
        #expect(artifact.markdown == SummaryMarkdown.render(doc, items: []))

        let meeting = try #require(await harness.store.meetings[harness.id])
        #expect(meeting.state == .ready)
        #expect(meeting.title == "Spring garden plans" && meeting.titleSource == .auto)
    }

    @Test func actionItemsAreCheckedBeforeTheyAreSaved() async throws {
        let harness = SummaryEngineHarness()
        await harness.meeting(minutes: 6)
        try await SummaryEngineGarden.record(harness.store, harness.id, minutes: 0..<6)
        let doc = try await harness.engine.finish(harness.id)
        let items = await harness.store.actionItems(meetingID: harness.id)
        #expect(items.map(\.text) == [
            "order the seed trays from the garden shop by Friday",
            "ask the council about the water tap before our next meeting",
            "draw a map of the beds so everyone knows where things go",
        ])
        // First person on the You track: You; first person on the call side nobody named: Them.
        #expect(items.map(\.owner) == ["You", "Them", "You"])
        #expect(items.allSatisfy { $0.verified && $0.quote != nil && !$0.done && !$0.stale })
        #expect(items.map(\.citeMs) == [30_000, 40_000, 90_000])
        #expect(doc.actionItems.map(\.owner) == ["You", "Them", "You"])
    }

    @Test func mapsOnlyFinalPartsWhileTheMeetingRuns() async throws {
        let harness = SummaryEngineHarness()
        await harness.meeting(minutes: 25, state: .recording)
        try await SummaryEngineGarden.record(harness.store, harness.id, minutes: 0..<8)
        let late = try await SummaryEngineGarden.record(harness.store, harness.id, minutes: 8..<9, pending: [.me])
        try await SummaryEngineGarden.record(harness.store, harness.id, minutes: 9..<25)

        // A chunk in the first part is still being transcribed: nothing is final yet.
        await harness.engine.transcriptAdvanced(harness.id)
        #expect(harness.chat.sent.isEmpty)

        for job in late where job.status == .pending { try await SummaryEngineGarden.settle(harness.store, job) }
        await harness.engine.transcriptAdvanced(harness.id)
        #expect(harness.keys.all == ["part/0", "part/1"])
        let mapped = harness.requests(.part)
        #expect(mapped.allSatisfy {
            $0.model == GroqEndpoint.meetingLargeModel && $0.maxCompletionTokens == SummaryEngine.partCompletionTokens
        })
        #expect(mapped[0].user.contains("Part: 0:00 to 9:58") && mapped[1].user.contains("Part: 10:00 to 19:58"))
        var parts = await harness.store.artifacts(meetingID: harness.id, kind: .part)
        #expect(parts.map(\.partIndex) == [0, 1] && parts.map(\.inputThroughMs) == [600_000, 1_200_000])
        #expect(parts.allSatisfy { SummaryEngine.flag("final", in: $0) })

        // Ten more minutes make the third part final; the part still growing waits.
        try await SummaryEngineGarden.record(harness.store, harness.id, minutes: 25..<35)
        await harness.engine.transcriptAdvanced(harness.id)
        await harness.engine.transcriptAdvanced(harness.id)
        #expect(harness.keys.all == ["part/0", "part/1", "part/2"])

        await harness.update {
            $0.state = .transcribing
            $0.recordedMs = 35 * 60_000
        }
        _ = try await harness.engine.finish(harness.id)
        #expect(harness.keys.all == ["part/0", "part/1", "part/2", "part/3", "summary", "title"])
        parts = await harness.store.artifacts(meetingID: harness.id, kind: .part)
        #expect(parts.map(\.partIndex) == [0, 1, 2, 3])
        let reduce = try #require(harness.requests(.summary).first)
        #expect(reduce.user.contains("<parts>\n## Part 1 (0:00 to 9:58)"))
        #expect(reduce.user.contains("## Part 4 (30:00 to 34:58)") && !reduce.user.contains("<transcript>"))
    }

    @Test func mapsGoToTheSmallModelOnceTheLargeOneHasUsedHalfItsDay() async throws {
        let harness = SummaryEngineHarness()
        await harness.meeting(minutes: 20)
        try await SummaryEngineGarden.record(harness.store, harness.id, minutes: 0..<20)
        // The large model's day is past half the free plan's 200,000 tokens; the small model's is untouched.
        await harness.quota.recordChat(model: GroqEndpoint.meetingLargeModel,
                                       usage: TokenUsage(promptTokens: 90_000, completionTokens: 10_001),
                                       rateLimit: nil, at: harness.clock.now())
        _ = try await harness.engine.finish(harness.id)
        #expect(harness.keys.all == ["part/0", "part/1", "summary", "title"])
        #expect(harness.requests(.part).map(\.model) == [GroqEndpoint.meetingSmallModel, GroqEndpoint.meetingSmallModel])
        #expect(harness.requests(.summary).map(\.model) == [GroqEndpoint.meetingLargeModel])
        #expect(harness.requests(.title).map(\.model) == [GroqEndpoint.meetingSmallModel])
        // The maps are kept under the model that wrote them, and an update reuses them all the same.
        let parts = await harness.store.artifacts(meetingID: harness.id, kind: .part)
        #expect(parts.map(\.model) == [GroqEndpoint.meetingSmallModel, GroqEndpoint.meetingSmallModel])
        _ = try await harness.engine.regenerate(harness.id)
        #expect(harness.keys.all == ["part/0", "part/1", "summary", "title", "summary", "title"])
    }

    @Test func mapsKeepExampleQuestionsOnlyWhenSomeoneAskedThem() async throws {
        let example = "Who keeps the shed key?"
        let realQuestion = "Who can book the community hall?"
        let harness = SummaryEngineHarness { request, _ in
            guard SummaryEngineFakeModel.kind(request) == .part else { return nil }
            let output = SummaryEngineFakeModel.json(["questions": [["text": example], ["text": realQuestion]]])
            return SummaryEngineFakeModel.reply(request, output)
        }
        await harness.meeting(minutes: 12, title: "Volunteer plans", source: .user)
        try await SummaryEngineGarden.record(harness.store, harness.id, minutes: 0..<12)
        try await SummaryEngineGarden.add(harness.store, harness.id, .them, [
            MeetingSamples.segment(harness.id, .them, 700_000, 705_000, "Who keeps"),
            MeetingSamples.segment(harness.id, .them, 705_000, 708_000, "the shed key?"),
        ])
        await harness.quota.recordChat(model: GroqEndpoint.meetingLargeModel,
                                       usage: TokenUsage(promptTokens: 100_000, completionTokens: 1),
                                       rateLimit: nil, at: harness.clock.now())
        _ = try await harness.drive { try await harness.engine.finish(harness.id) }

        let artifacts = await harness.store.artifacts(meetingID: harness.id, kind: .part)
        let maps = try artifacts.map { artifact in
            let json = try #require(artifact.json)
            return try JSONDecoder().decode(PartSummary.self, from: Data(json.utf8))
        }
        #expect(artifacts.map(\.model) == [GroqEndpoint.meetingSmallModel, GroqEndpoint.meetingSmallModel])
        #expect(maps.map { $0.questions.map(\.text) } == [[realQuestion], [example, realQuestion]])

        // A map saved before the check is still reusable. Its example is filtered before the final step reads it.
        var older = try #require(artifacts.first)
        let raw = Data(try #require(older.json).utf8)
        var object = try #require(try JSONSerialization.jsonObject(with: raw) as? [String: Any])
        object["questions"] = [["text": example, "cites": [Any]()], ["text": realQuestion, "cites": [Any]()]]
        older.id = UUID()
        older.createdAt = harness.clock.now().addingTimeInterval(1)
        older.json = SummaryEngineFakeModel.json(object)
        try await harness.store.saveArtifact(older)
        _ = try await harness.drive { try await harness.engine.regenerate(harness.id) }

        #expect(harness.requests(.part).count == 2)
        let reduce = try #require(harness.requests(.summary).last)
        #expect(reduce.user.components(separatedBy: example).count == 2)
    }

    @Test func manyPartsAreMergedInGroupsBeforeTheReduce() async throws {
        let harness = SummaryEngineHarness(bullets: 20)
        await harness.meeting(minutes: 80)
        try await SummaryEngineGarden.record(harness.store, harness.id, minutes: 0..<80)
        _ = try await harness.drive { try await harness.engine.finish(harness.id) }

        let keys = harness.keys.all
        #expect(keys.filter { $0.hasPrefix("part/") } == (0..<8).map { "part/\($0)" })
        let groups = keys.filter { $0.hasPrefix("group/") }
        #expect(groups == ["group/0", "group/1"])
        #expect(keys.suffix(2) == ["summary", "title"])
        #expect(harness.requests(.part).contains { $0.model == GroqEndpoint.meetingSmallModel })
        #expect(harness.requests(.group).contains { $0.model == GroqEndpoint.meetingSmallModel })
        #expect(harness.requests(.summary).first?.model == GroqEndpoint.meetingLargeModel)
        for request in harness.requests(.group) {
            #expect(request.maxCompletionTokens == SummaryEngine.groupCompletionTokens)
            #expect(PromptBuilder.estimateTokens(SummaryEngineFakeModel.fenced("parts", in: request.user)) <= 3_600)
        }
        let reduce = try #require(harness.requests(.summary).first)
        #expect(reduce.user.contains("## Group 1 (0:00 to ") && reduce.user.contains("## Group 2 ("))
        #expect(!reduce.user.contains("## Part "))
        let saved = await harness.store.artifacts(meetingID: harness.id, kind: .group)
        #expect(saved.map(\.partIndex) == [0, 1])
        #expect(saved.allSatisfy { SummaryEngine.flag("final", in: $0) })
    }

    @Test func updateSummaryReusesUnchangedParts() async throws {
        let harness = SummaryEngineHarness()
        await harness.meeting(minutes: 30)
        try await SummaryEngineGarden.record(harness.store, harness.id, minutes: 0..<30)
        _ = try await harness.engine.finish(harness.id)
        #expect(harness.keys.all == ["part/0", "part/1", "part/2", "summary", "title"])

        _ = try await harness.engine.regenerate(harness.id)
        #expect(harness.keys.all.suffix(2) == ["summary", "title"])
        #expect(harness.keys.all.count == 7)
        #expect(await harness.store.artifacts(meetingID: harness.id, kind: .summary).count == 1)
        #expect(await harness.store.artifactRows.filter { $0.kind == .summary }.count == 2)

        // A deleted line bumps the revision: only its part is read again.
        let segments = await harness.store.segments(meetingID: harness.id, includeHidden: false)
        let line = try #require(segments.first { $0.startMs == 700_000 })
        await harness.store.setHidden(.deleted, segmentIDs: [line.id ?? -1])
        await harness.update { $0.revision = 1 }
        #expect(try await harness.engine.outdated(harness.id))
        _ = try await harness.engine.regenerate(harness.id)
        #expect(harness.keys.all.suffix(3) == ["part/1", "summary", "title"])
        #expect(try await harness.engine.outdated(harness.id) == false)
    }

    @Test func renamingTheMeetingKeepsPartMapsButRenamingASpeakerRefreshesThem() async throws {
        let harness = SummaryEngineHarness()
        await harness.meeting(minutes: 12, title: "Garden call", source: .user)
        try await SummaryEngineGarden.record(harness.store, harness.id, minutes: 0..<12)
        _ = try await harness.drive { try await harness.engine.finish(harness.id) }
        #expect(harness.requests(.part).count == 2)
        #expect(harness.requests(.part).contains { $0.model == GroqEndpoint.meetingLargeModel })

        await harness.update { $0.title = "Spring opening" }
        _ = try await harness.drive { try await harness.engine.regenerate(harness.id) }
        #expect(harness.requests(.part).count == 2)
        #expect(harness.requests(.summary).last?.user.contains("Title: Spring opening") == true)

        await harness.store.renameSpeaker("Ana", track: .them, meetingID: harness.id)
        _ = try await harness.drive { try await harness.engine.regenerate(harness.id) }
        #expect(harness.requests(.part).count == 4)
        #expect(harness.requests(.part).last?.user.contains("People: Ana") == true)
    }

    @Test func aCustomPromptIsSentAndItsVersionIsStored() async throws {
        let custom = MeetingPrompt(name: MeetingPrompts.finalSummary, text: "Write the meeting TL;DR as JSON.")
        let harness = SummaryEngineHarness { request, _ in
            guard request.system == custom.text else { return nil }
            return SummaryEngineFakeModel.reply(request, #"{"tldr":"From the custom prompt."}"#)
        }
        await harness.meeting(minutes: 3, title: "Garden call", source: .user)
        try await SummaryEngineGarden.record(harness.store, harness.id, minutes: 0..<3)
        let engine = SummaryEngine(store: harness.store, scheduler: harness.scheduler, clock: harness.clock) { name in
            if name == custom.name { return custom }
            return try MeetingPrompts.load(name)
        }

        let doc = try await engine.finish(harness.id)
        #expect(doc.tldr == "From the custom prompt.")
        #expect(harness.chat.sent.map(\.request.system) == [custom.text])
        #expect(await harness.store.artifacts(meetingID: harness.id, kind: .summary).last?.promptVersion == custom.version)
    }

    @Test func outdatedFollowsTheRevisionAndTheLines() async throws {
        let harness = SummaryEngineHarness()
        await harness.meeting(minutes: 6)
        try await SummaryEngineGarden.record(harness.store, harness.id, minutes: 0..<6)
        #expect(try await harness.engine.outdated(harness.id) == false)
        _ = try await harness.engine.finish(harness.id)
        #expect(try await harness.engine.outdated(harness.id) == false)
        await harness.update { $0.revision = 1 }
        #expect(try await harness.engine.outdated(harness.id))
        _ = try await harness.engine.regenerate(harness.id)
        #expect(try await harness.engine.outdated(harness.id) == false)
        // Hiding an echo keeps the revision, but the lines the summary read changed.
        let line = try #require(await harness.store.segmentRows.first { $0.track == .me })
        await harness.store.setHidden(.echo, segmentIDs: [line.id ?? -1])
        #expect(try await harness.engine.outdated(harness.id))
    }

    @Test func anEditedSummaryIsNeverReplacedAutomatically() async throws {
        let harness = SummaryEngineHarness()
        await harness.meeting(minutes: 6)
        try await SummaryEngineGarden.record(harness.store, harness.id, minutes: 0..<6)
        _ = try await harness.engine.finish(harness.id)
        var edited = try #require(await harness.store.artifacts(meetingID: harness.id, kind: .summary).last)
        edited.id = UUID()
        edited.edited = true
        edited.markdown = "**TL;DR** The garden opens in April.\n\n### Opening\n- Neighbours come on the twelfth [0:20]"
        edited.createdAt = harness.clock.now().addingTimeInterval(1)
        try await harness.store.saveArtifact(edited)
        await harness.update { $0.revision = 1 }
        let sent = harness.chat.sent.count

        let kept = try await harness.engine.finish(harness.id)
        #expect(kept.tldr == "The garden opens in April.")
        #expect(kept.topics == [SummaryTopic(title: "Opening", bullets: [
            CitedText("Neighbours come on the twelfth", cites: [Citation(ms: 20_000)]),
        ])])
        _ = try await harness.engine.finish(harness.id, force: true)
        await harness.engine.transcriptAdvanced(harness.id)
        #expect(harness.chat.sent.count == sent)
        #expect(try await harness.engine.outdated(harness.id))

        // Update summary writes a new one; the edited one stays in the history, superseded.
        let fresh = try await harness.engine.regenerate(harness.id)
        #expect(fresh.tldr == SummaryEngineFakeModel.tldr)
        let current = await harness.store.artifacts(meetingID: harness.id, kind: .summary)
        #expect(current.count == 1 && current[0].edited == false)
        #expect(await harness.store.artifactRows.contains { $0.id == edited.id && $0.superseded })
    }

    @Test func summarizeNowWritesAPartialSummaryThatFinishReplaces() async throws {
        let harness = SummaryEngineHarness()
        await harness.meeting(minutes: 6, state: .recording)
        try await SummaryEngineGarden.record(harness.store, harness.id, minutes: 0..<6)

        _ = try await harness.engine.finish(harness.id, force: true)
        #expect(harness.keys.all == ["summary", "title"])
        #expect(harness.requests(.summary)[0].user.contains("Transcript: partial, up to 5:58"))
        var summary = try #require(await harness.store.artifacts(meetingID: harness.id, kind: .summary).last)
        #expect(SummaryEngine.flag("partial", in: summary))
        #expect(await harness.store.meetings[harness.id]?.state == .recording)

        // More talk: Summarize now again reads it; with nothing new it returns the same summary.
        try await SummaryEngineGarden.record(harness.store, harness.id, minutes: 6..<8)
        _ = try await harness.engine.finish(harness.id, force: true)
        _ = try await harness.engine.finish(harness.id, force: true)
        #expect(harness.keys.all == ["summary", "title", "summary"])

        // The meeting ends: the full summary replaces the partial one, and the title is named again.
        await harness.update {
            $0.state = .transcribing
            $0.recordedMs = 8 * 60_000
        }
        _ = try await harness.engine.finish(harness.id)
        #expect(harness.keys.all == ["summary", "title", "summary", "summary", "title"])
        #expect(!harness.requests(.summary)[2].user.contains("partial"))
        summary = try #require(await harness.store.artifacts(meetingID: harness.id, kind: .summary).last)
        #expect(!SummaryEngine.flag("partial", in: summary))
        #expect(await harness.store.meetings[harness.id]?.state == .ready)
        let title = try #require(await harness.store.artifacts(meetingID: harness.id, kind: .title).last)
        #expect(!SummaryEngine.flag("partial", in: title))
    }

    @Test func anEditedPartialSummaryStillMapsAndSettlesTheMeeting() async throws {
        let harness = SummaryEngineHarness()
        await harness.meeting(minutes: 6, state: .recording)
        try await SummaryEngineGarden.record(harness.store, harness.id, minutes: 0..<6)
        _ = try await harness.engine.finish(harness.id, force: true)
        var edited = try #require(await harness.store.artifacts(meetingID: harness.id, kind: .summary).last)
        edited.id = UUID()
        edited.edited = true
        edited.markdown = "**TL;DR** The garden opens in April."
        edited.createdAt = harness.clock.now().addingTimeInterval(1)
        try await harness.store.saveArtifact(edited)

        try await SummaryEngineGarden.record(harness.store, harness.id, minutes: 6..<12)
        await harness.update { $0.recordedMs = 720_000 }
        await harness.engine.transcriptAdvanced(harness.id)
        #expect(harness.requests(.part).count == 1)

        await harness.update { $0.state = .transcribing }
        let pending = try await SummaryEngineGarden.record(harness.store, harness.id, minutes: 12..<13, pending: [.me])
        let (stages, watcher) = harness.watch()
        defer { watcher.cancel() }
        let finishing = Task { try await harness.engine.finish(harness.id) }
        defer { finishing.cancel() }
        try #require(await Self.eventually {
            stages.all.contains(.finishingTranscript) && harness.clock.sleeperCount > 0
        })
        #expect(await harness.store.meetings[harness.id]?.state == .transcribing)
        for job in pending where job.status == .pending { try await SummaryEngineGarden.settle(harness.store, job) }
        await harness.engine.transcriptAdvanced(harness.id)

        #expect(try await finishing.value.tldr == "The garden opens in April.")
        #expect(await harness.store.meetings[harness.id]?.state == .ready)
        let summary = try #require(await harness.store.artifacts(meetingID: harness.id, kind: .summary).last)
        #expect(summary.id == edited.id && SummaryEngine.isPartial(summary))
        #expect(harness.requests(.summary).count == 1)
    }

    @Test func timeAloneMakesACompletedPartReadyWhenOneTrackIsSilent() async throws {
        let harness = SummaryEngineHarness()
        await harness.meeting(minutes: 11, state: .recording)
        let lines = stride(from: 0, to: 66, by: 2).map { SummaryEngineGarden.line(harness.id, $0) }
        try await SummaryEngineGarden.add(harness.store, harness.id, .them, lines)
        let readyMs = 600_000 + SummaryEngine.trackLagMs
        let expected = harness.clock.now().addingTimeInterval(Double(readyMs - 660_000) / 1_000)
        #expect(await harness.engine.nextWake(harness.id) == expected)
        await harness.engine.transcriptAdvanced(harness.id)
        #expect(harness.requests(.part).isEmpty)

        await harness.update { $0.recordedMs = readyMs }
        await harness.engine.transcriptAdvanced(harness.id)
        #expect(harness.requests(.part).count == 1)
        #expect(await harness.engine.nextWake(harness.id) == nil)
    }

    @Test func finishWaitsForTheTranscript() async throws {
        let harness = SummaryEngineHarness()
        await harness.meeting(minutes: 6)
        try await SummaryEngineGarden.record(harness.store, harness.id, minutes: 0..<5)
        let pending = try await SummaryEngineGarden.record(harness.store, harness.id, minutes: 5..<6, pending: [.me])
        let (stages, watcher) = harness.watch()
        defer { watcher.cancel() }

        let finish = Task { try await harness.engine.finish(harness.id) }
        #expect(await Self.eventually { stages.all.contains(.finishingTranscript) && harness.clock.sleeperCount > 0 })
        harness.clock.advance(by: 5)
        #expect(await harness.clock.waitForSleepers(1))
        #expect(harness.chat.sent.isEmpty)
        #expect(await harness.store.meetings[harness.id]?.state == .transcribing)

        for job in pending where job.status == .pending { try await SummaryEngineGarden.settle(harness.store, job) }
        await harness.engine.transcriptAdvanced(harness.id)
        let doc = try await finish.value
        #expect(doc.tldr == SummaryEngineFakeModel.tldr)
        #expect(harness.keys.all == ["summary", "title"])
        #expect(await Self.eventually { stages.all.last == .title })
        #expect(stages.all == [.finishingTranscript, .writingSummary, .title])
    }

    @Test func nothingToSummarize() async throws {
        let harness = SummaryEngineHarness()
        await #expect(throws: MeetingStoreError.notFound) { try await harness.engine.finish(harness.id) }
        await harness.meeting(minutes: 1)
        await #expect(throws: SummaryError.nothingToSummarize) { try await harness.engine.finish(harness.id) }
        await #expect(throws: SummaryError.nothingToSummarize) { try await harness.engine.regenerate(harness.id) }
        #expect(await harness.store.meetings[harness.id]?.state == .ready)
        #expect(harness.chat.sent.isEmpty)
    }

    @Test func aMeetingDeletedWhileItsSummaryIsWrittenEndsQuietly() async throws {
        let store = InMemoryMeetingStore()
        let id = MeetingID()
        let harness = SummaryEngineHarness(store: store, id: id) { request, _ in
            if SummaryEngineFakeModel.kind(request) == .summary { await store.deleteMeeting(id) }
            return nil
        }
        await harness.meeting(minutes: 5)
        try await SummaryEngineGarden.record(store, id, minutes: 0..<5)
        await #expect(throws: MeetingStoreError.notFound) {
            try await harness.drive { try await harness.engine.finish(id) }
        }
        #expect(await store.meetings[id] == nil)
        #expect(await store.artifactRows.isEmpty)
        #expect(await store.jobRows.isEmpty)
        #expect(harness.requests(.summary).count == 1 && harness.requests(.title).isEmpty)

        // Nothing more is sent for it.
        await #expect(throws: MeetingStoreError.notFound) { try await harness.engine.finish(id) }
        await #expect(throws: MeetingStoreError.notFound) { try await harness.engine.regenerate(id) }
        await harness.engine.transcriptAdvanced(id)
        #expect(harness.chat.sent.count == 1)

        // Another meeting on the same engine is summarized as usual.
        let other = MeetingID()
        await store.insertMeeting(MeetingRecord(id: other, title: "Meeting on 9 Dec at 9:00", startedAt: MeetingSamples.start,
                                                recordedMs: 300_000, state: .transcribing, source: .menu))
        try await SummaryEngineGarden.record(store, other, minutes: 0..<5)
        let doc = try await harness.drive { try await harness.engine.finish(other) }
        #expect(doc.tldr == SummaryEngineFakeModel.tldr)
        #expect(await store.meetings[other]?.state == .ready)
    }

    // MARK: - Titles

    @Test(arguments: [MeetingTitleSource.user, .calendar])
    func aTitleTheUserOrTheCalendarGaveIsKept(source: MeetingTitleSource) async throws {
        let harness = SummaryEngineHarness()
        await harness.meeting(minutes: 6, title: "Garden committee", source: source)
        try await SummaryEngineGarden.record(harness.store, harness.id, minutes: 0..<6)
        _ = try await harness.engine.finish(harness.id)
        _ = try await harness.engine.regenerate(harness.id)
        #expect(harness.requests(.title).isEmpty)
        let meeting = try #require(await harness.store.meetings[harness.id])
        #expect(meeting.title == "Garden committee" && meeting.titleSource == source)
        #expect(harness.requests(.summary)[0].user.contains("<meeting>\nTitle: Garden committee\n"))
    }

    @Test func anAutomaticTitleIsNamedFromTheSummary() async throws {
        let harness = SummaryEngineHarness()
        await harness.meeting(minutes: 6)
        try await SummaryEngineGarden.record(harness.store, harness.id, minutes: 0..<6)
        _ = try await harness.engine.finish(harness.id)
        let request = try #require(harness.requests(.title).first)
        #expect(request.model == GroqEndpoint.meetingSmallModel && request.maxCompletionTokens == 300)
        #expect(request.user.hasPrefix("<summary>\nTL;DR: " + SummaryEngineFakeModel.tldr + "\nTopics: Talk from 0:00"))
        // An automatic title never reaches a prompt as the meeting's title.
        #expect(!harness.requests(.summary)[0].user.contains("Title:"))
        let title = try #require(await harness.store.artifacts(meetingID: harness.id, kind: .title).last)
        #expect(title.markdown == "Spring garden plans" && title.model == GroqEndpoint.meetingSmallModel)
        // Finishing again keeps it; Update summary names the meeting again.
        _ = try await harness.engine.finish(harness.id)
        #expect(harness.requests(.title).count == 1)
        _ = try await harness.engine.regenerate(harness.id)
        #expect(harness.requests(.title).count == 2)
    }

    @Test func aTitleTheUserTypesDuringTheTitleCallIsKept() async throws {
        let store = InMemoryMeetingStore()
        let id = MeetingID()
        let harness = SummaryEngineHarness(store: store, id: id) { request, _ in
            if SummaryEngineFakeModel.kind(request) == .title {
                await store.setTitle("Garden committee", source: .user, meetingID: id)
            }
            return nil
        }
        await harness.meeting(minutes: 6)
        try await SummaryEngineGarden.record(store, id, minutes: 0..<6)
        _ = try await harness.engine.finish(id)
        let meeting = try #require(await store.meetings[id])
        #expect(meeting.title == "Garden committee" && meeting.titleSource == .user)
        #expect(await store.artifactRows.filter { $0.kind == .title }.isEmpty)
    }

    @Test func dashesModelsWriteBecomePlainPunctuation() {
        #expect(SummaryEngine.tidy("Ana \u{2014} the chair \u{2015} agreed") == "Ana, the chair, agreed")
        #expect(SummaryEngine.tidy("- 10am\u{2011}3pm, 10\u{2013}12 May, a follow\u{2010}up\u{202F}call")
            == "10am-3pm, 10-12 May, a follow-up call")
    }

    @Test func titlesAreTidied() {
        #expect(SummaryEngine.tidyTitle("Title: \"Spring garden plans.\"") == "Spring garden plans")
        #expect(SummaryEngine.tidyTitle("\n  **Seed trays and the shed key**\nA second line") == "Seed trays and the shed key")
        #expect(SummaryEngine.tidyTitle("Watering rota \u{2014} August") == "Watering rota, August")
        #expect(SummaryEngine.tidyTitle("  \n ") == nil)
        let long = SummaryEngine.tidyTitle(
            "Planning the community garden opening, the watering rota and the new compost bins for summer")
        #expect(long == "Planning the community garden opening, the watering rota")
    }

    @Test func aLongModelTitleIsCutAtAWord() async throws {
        let harness = SummaryEngineHarness { request, _ in
            guard SummaryEngineFakeModel.kind(request) == .title else { return nil }
            return SummaryEngineFakeModel.reply(request, #"{"title":"Spring planting, the leaking water tap and who keeps the spare shed key"}"#)
        }
        await harness.meeting(minutes: 6)
        try await SummaryEngineGarden.record(harness.store, harness.id, minutes: 0..<6)
        _ = try await harness.engine.finish(harness.id)
        let title = try #require(await harness.store.meetings[harness.id]?.title)
        #expect(title == "Spring planting, the leaking water tap and who keeps the")
        #expect(title.count <= 60)
    }

    // MARK: - Reading answers

    @Test func malformedJSONIsAskedForAgainThenAsMarkdown() async throws {
        let attempts = SummaryEngineCounter()
        let harness = SummaryEngineHarness { request, _ in
            guard SummaryEngineFakeModel.kind(request) == .summary, request.responseFormat != nil else { return nil }
            switch attempts.next() {
            case 0: return SummaryEngineFakeModel.reply(request, "Sure, here is the summary you asked for.")
            default: return SummaryEngineFakeModel.reply(request, #"{"note":"done"}"#)
            }
        }
        await harness.meeting(minutes: 6)
        try await SummaryEngineGarden.record(harness.store, harness.id, minutes: 0..<6)
        let doc = try await harness.engine.finish(harness.id)

        let requests = harness.requests(.summary)
        #expect(requests.count == 3)
        #expect(requests[1].user.hasSuffix("\n\n" + SummaryEngine.retryNote(SummaryEngine.problemNotJSON)))
        #expect(requests[1].user.hasPrefix(requests[0].user))
        #expect(requests[2].responseFormat == nil)
        #expect(requests[2].user.hasPrefix(requests[0].user + "\n\nAnswer in Markdown instead of JSON"))
        #expect(harness.keys.all == ["summary", "summary", "summary", "title"])
        #expect(doc.tldr == SummaryEngineFakeModel.tldr)
        #expect(doc.topics.first?.bullets.isEmpty == false)
        #expect(doc.topics.first?.bullets.allSatisfy { !$0.cites.isEmpty } == true)
        #expect(doc.actionItems.count == 3)
        let artifact = try #require(await harness.store.artifacts(meetingID: harness.id, kind: .summary).last)
        #expect(artifact.markdown == SummaryMarkdown.render(doc, items: []))
    }

    @Test(arguments: [false, true])
    func groqRejectingJSONModeIsNamedInTheRetryWithJSONModeOff(includesGeneration: Bool) async throws {
        let attempts = SummaryEngineCounter()
        let harness = SummaryEngineHarness { request, _ in
            guard SummaryEngineFakeModel.kind(request) == .part, attempts.next() == 0 else { return nil }
            if includesGeneration {
                return ChatResponse(text: "Unreadable generation", finishReason: ChatResponse.rejectedJSON,
                                    usage: nil, latency: 0.2, model: request.model, rateLimit: nil)
            }
            throw GroqError.badRequest(status: 400, message: "Failed to generate JSON. Please adjust your prompt.")
        }
        await harness.meeting(minutes: 20)
        try await SummaryEngineGarden.record(harness.store, harness.id, minutes: 0..<20)
        // A refused answer still counts in its model's minute, so a later call may wait for it.
        _ = try await harness.drive { try await harness.engine.finish(harness.id) }
        let parts = harness.requests(.part)
        #expect(parts.count == 3)
        #expect(parts[1].user == parts[0].user + "\n\n" + SummaryEngine.retryNote(SummaryEngine.problemRejected))
        // Groq validates JSON mode itself: the second answer is asked for as text and its object read from it.
        #expect(parts.map { $0.responseFormat == nil } == [false, true, false])
        #expect(harness.keys.all == ["part/0", "part/0", "part/1", "summary", "title"])
        let stored = await harness.store.artifacts(meetingID: harness.id, kind: .part).compactMap(\.json)
            .compactMap { try? JSONDecoder().decode(PartSummary.self, from: Data($0.utf8)) }
        #expect(stored.count == 2 && stored.allSatisfy { !$0.topics.isEmpty && !$0.actions.isEmpty })
        #expect(await harness.store.jobRows.isEmpty)
    }

    @Test func aRepairableHTTP400GenerationSavesTheSummaryWithoutARetry() async throws {
        let (client, host) = URLProtocolStub.client()
        let generation = #"{"tldr":"The tap still leaks.","topics":[{"title":"Water tap","bullets":[{"text":"Still leaking"}]},"{"title":"Gate","bullets":[{"text":"Open on Friday"}]}]}"#
        let data = try JSONSerialization.data(withJSONObject: ["error": [
            "message": "Failed to generate JSON.", "code": "json_validate_failed", "failed_generation": generation,
        ]])
        host.enqueue(.json(400, String(decoding: data, as: UTF8.self)), .json(403, "{}"))
        let harness = SummaryEngineHarness()
        await harness.meeting(minutes: 3, title: "Garden call", source: .user)
        try await SummaryEngineGarden.record(harness.store, harness.id, minutes: 0..<3)
        let scheduler = LLMScheduler(chat: client, quota: harness.quota, jobs: harness.store, clock: harness.clock)
        let engine = SummaryEngine(store: harness.store, scheduler: scheduler, clock: harness.clock)

        let doc = try await engine.finish(harness.id)
        #expect(doc.tldr == "The tap still leaks.")
        #expect(doc.topics.map(\.title) == ["Water tap", "Gate"])
        #expect(host.captured.count == 1)
        #expect(await harness.store.meetings[harness.id]?.state == .ready)
    }

    @Test func aStrayQuoteBeforeEachObjectIsMended() async throws {
        // gpt-oss writing compact JSON as text, seen live: `},"{"title"` between the objects of a list.
        let compact = #"{"topics":[{"title":"A","bullets":[]},"{"title":"B","bullets":[]}],"#
            + #""actions":["{"task":"Order the seed trays"}]}"#
        let mended = try #require(SummaryEngine.jsonObject(compact))
        let object = try #require(try JSONSerialization.jsonObject(with: mended) as? [String: Any])
        #expect((object["topics"] as? [[String: Any]])?.map { $0["title"] as? String } == ["A", "B"])
        #expect((object["actions"] as? [[String: Any]])?.count == 1)
        #expect(SummaryEngine.jsonObject("No JSON here, \"{ just words") == nil)

        // Groq refuses the summary in JSON mode; the text answer has the stray quotes and is read all the same.
        let attempts = SummaryEngineCounter()
        let harness = SummaryEngineHarness { request, _ in
            guard SummaryEngineFakeModel.kind(request) == .summary else { return nil }
            if attempts.next() == 0 {
                throw GroqError.badRequest(status: 400, message: "Failed to generate JSON. Please adjust your prompt.")
            }
            let clean = SummaryEngineFakeModel.response(request).text
            return SummaryEngineFakeModel.reply(request, TextPattern(#"([\[,])\{"#).replace(clean, with: "$1\"{"))
        }
        await harness.meeting(minutes: 6)
        try await SummaryEngineGarden.record(harness.store, harness.id, minutes: 0..<6)
        let doc = try await harness.drive { try await harness.engine.finish(harness.id) }
        let requests = harness.requests(.summary)
        #expect(requests.count == 2 && requests[1].responseFormat == nil)
        #expect(doc.tldr == SummaryEngineFakeModel.tldr)
        #expect(!doc.topics.isEmpty && doc.topics.allSatisfy { !$0.bullets.isEmpty })
        #expect(doc.actionItems.count == 3)
    }

    /// A part answer seen live: valid JSON whose topics list goes on with the other sections, each name followed by
    /// a colon written as text and then its list.
    static let swallowedPart = """
        {"topics":[{"title":"Water tap","bullets":[{"text":"The tap by the gate still leaks","cites":["0:20"]}]},\
        "actions",":",[{"task":"Ask the council about the water tap","owner":null,"due":null,"cite":"0:40",\
        "quote":"I'll ask the council about the water tap before our next meeting"},{"task":"Order the seed trays",\
        "owner":"You","due":"by Friday","cite":"0:30","quote":"I'll order the seed trays from the garden shop by Friday"}],\
        "decisions",":",[{"text":"Open the garden to the neighbours on 12 April","cites":["0:50"]}],"questions",":",[]]}
        """

    @Test func sectionsInsideTheTopicsListAreAskedForAgainThenPutBack() async throws {
        let harness = SummaryEngineHarness { request, _ in
            guard SummaryEngineFakeModel.kind(request) == .part, request.user.contains("Part: 0:00 to ") else { return nil }
            return SummaryEngineFakeModel.reply(request, Self.swallowedPart)
        }
        await harness.meeting(minutes: 20)
        try await SummaryEngineGarden.record(harness.store, harness.id, minutes: 0..<20)
        _ = try await harness.engine.finish(harness.id)

        // Asked once more with the problem named; the second answer slipped the same way, so it is read as repaired.
        let parts = harness.requests(.part)
        #expect(harness.keys.all == ["part/0", "part/0", "part/1", "summary", "title"])
        #expect(parts[1].user == parts[0].user + "\n\n" + SummaryEngine.retryNote(SummaryEngine.problemNested))
        let stored = try #require(await harness.store.artifacts(meetingID: harness.id, kind: .part)
            .first { $0.partIndex == 0 })
        let part = try JSONDecoder().decode(PartSummary.self, from: Data((stored.json ?? "").utf8))
        #expect(part.topics == [SummaryTopic(title: "Water tap", bullets: [
            CitedText("The tap by the gate still leaks", cites: [Citation(ms: 20_000)]),
        ])])
        #expect(part.actions == [
            ActionCandidate(task: "Ask the council about the water tap", cite: Citation(ms: 40_000),
                            quote: "I'll ask the council about the water tap before our next meeting"),
            ActionCandidate(task: "Order the seed trays", owner: "You", due: "by Friday", cite: Citation(ms: 30_000),
                            quote: "I'll order the seed trays from the garden shop by Friday"),
        ])
        #expect(part.decisions == [CitedText("Open the garden to the neighbours on 12 April", cites: [Citation(ms: 50_000)])])
        #expect(part.questions.isEmpty)

        // The reduce reads them, and the action items keep both.
        let reduce = try #require(harness.requests(.summary).first?.user)
        #expect(reduce.contains("Decisions:\n- Open the garden to the neighbours on 12 April [0:50]\nActions:\n"
            + "- Ask the council about the water tap [0:40] "))
        let items = await harness.store.actionItems(meetingID: harness.id)
        #expect(items.contains { $0.text == "Ask the council about the water tap" && $0.owner == "Them" && $0.verified })
        #expect(items.contains { $0.text == "Order the seed trays" && $0.owner == "You" && $0.due == "by Friday" })
    }

    @Test func aRepairedSummaryGivesWayToACleanRetryAndIsKeptOverMarkdown() async throws {
        let swallowed = """
            {"tldr":"Plans for the garden.","topics":[{"title":"Plans","bullets":[{"text":"Trays","cites":["0:30"]}]},\
            "action_items",":",[{"task":"Order the seed trays","owner":"You","cite":"0:30",\
            "quote":"I'll order the seed trays from the garden shop by Friday"}],"decisions",":",\
            [{"text":"Open on the twelfth of April","cites":["0:50"]}],"open_questions",":",[]]}
            """
        // A clean second answer wins.
        let first = SummaryEngineCounter()
        let retried = SummaryEngineHarness { request, _ in
            guard SummaryEngineFakeModel.kind(request) == .summary, first.next() == 0 else { return nil }
            return SummaryEngineFakeModel.reply(request, swallowed)
        }
        await retried.meeting(minutes: 6)
        try await SummaryEngineGarden.record(retried.store, retried.id, minutes: 0..<6)
        let clean = try await retried.engine.finish(retried.id)
        let requests = retried.requests(.summary)
        #expect(requests.count == 2 && requests.allSatisfy { $0.responseFormat == .jsonObject })
        #expect(requests[1].user.hasSuffix(SummaryEngine.retryNote(SummaryEngine.problemNested)))
        #expect(clean.tldr == SummaryEngineFakeModel.tldr)

        // An unreadable second answer: the repaired first one is kept, with its sections back, and no Markdown asked.
        let harness = SummaryEngineHarness { request, _ in
            guard SummaryEngineFakeModel.kind(request) == .summary else { return nil }
            return SummaryEngineFakeModel.reply(request, request.user.contains(SummaryEngine.problemNested)
                ? "Sorry, here it is again." : swallowed)
        }
        await harness.meeting(minutes: 6)
        try await SummaryEngineGarden.record(harness.store, harness.id, minutes: 0..<6)
        let doc = try await harness.engine.finish(harness.id)
        #expect(harness.requests(.summary).count == 2)
        #expect(doc.tldr == "Plans for the garden.")
        #expect(doc.decisions == [CitedText("Open on the twelfth of April", cites: [Citation(ms: 50_000)])])
        #expect(doc.actionItems.map(\.task) == ["Order the seed trays"] && doc.actionItems.first?.owner == "You")
        #expect(await harness.store.actionItems(meetingID: harness.id).map(\.text) == ["Order the seed trays"])
    }

    @Test func unreadableAnswersFailTheMeeting() async throws {
        let harness = SummaryEngineHarness { request, _ in
            guard SummaryEngineFakeModel.kind(request) == .summary else { return nil }
            return SummaryEngineFakeModel.reply(request, request.responseFormat == nil
                ? "Sorry, I can't help with that." : "I am not able to answer in JSON.")
        }
        await harness.meeting(minutes: 6)
        try await SummaryEngineGarden.record(harness.store, harness.id, minutes: 0..<6)
        await #expect(throws: SummaryError.malformed) { try await harness.engine.finish(harness.id) }
        #expect(harness.requests(.summary).count == 3)
        #expect(harness.requests(.title).isEmpty)
        #expect(await harness.store.artifacts(meetingID: harness.id, kind: .summary).isEmpty)
        #expect(await harness.store.meetings[harness.id]?.state == .failed)
    }

    @Test func aFailedUpdateKeepsTheSummaryThatWasThere() async throws {
        let failing = SummaryEngineCounter()
        let harness = SummaryEngineHarness { request, _ in
            guard SummaryEngineFakeModel.kind(request) == .summary, failing.next() > 0 else { return nil }
            throw GroqError.offline
        }
        await harness.meeting(minutes: 6)
        try await SummaryEngineGarden.record(harness.store, harness.id, minutes: 0..<6)
        let first = try await harness.engine.finish(harness.id)
        await #expect(throws: GroqError.offline) { try await harness.engine.regenerate(harness.id) }
        #expect(await harness.store.artifacts(meetingID: harness.id, kind: .summary).count == 1)
        #expect(try await harness.engine.finish(harness.id) == first)
        #expect(await harness.store.meetings[harness.id]?.state == .ready)
        // Offline leaves the job for the app to pick up again.
        #expect(await harness.store.jobRows["\(harness.id.uuidString)/summary"]?.status == .pending)
    }

    @Test func aCutOffAnswerIsSentAgainWithMoreRoom() async throws {
        let cut = SummaryEngineCounter()
        let harness = SummaryEngineHarness { request, _ in
            guard SummaryEngineFakeModel.kind(request) == .summary, cut.next() < 2 else { return nil }
            return SummaryEngineFakeModel.reply(request, #"{"tldr":"Ana and You planned the spring"#, finish: "length")
        }
        await harness.meeting(minutes: 6)
        try await SummaryEngineGarden.record(harness.store, harness.id, minutes: 0..<6)
        let doc = try await harness.engine.finish(harness.id)
        let requests = harness.requests(.summary)
        // The scheduler tries once with twice the cap; still cut off, the engine asks for a shorter answer.
        #expect(requests.map(\.maxCompletionTokens) == [1_800, 3_600, 1_800])
        #expect(requests[1].user == requests[0].user)
        #expect(requests[2].user == requests[0].user + "\n\n" + SummaryEngine.retryNote(SummaryEngine.problemCutOff))
        #expect(doc.tldr == SummaryEngineFakeModel.tldr)
    }

    @Test func citedTimesMustNameTranscriptLines() async throws {
        let harness = SummaryEngineHarness { request, _ in
            guard SummaryEngineFakeModel.kind(request) == .summary else { return nil }
            return SummaryEngineFakeModel.reply(request, """
                {"tldr":"Plans for the garden.","topics":[{"title":"Plans","bullets":[
                {"text":"Seed trays by Friday [0:31]","cites":["0:10","59:59","0:21"]},
                {"text":"A bullet with an invented time","cites":["44:44"]}]}],
                "decisions":["Open on the twelfth of April"],"action_items":[],"open_questions":[]}
                """)
        }
        await harness.meeting(minutes: 6)
        try await SummaryEngineGarden.record(harness.store, harness.id, minutes: 0..<6)
        let doc = try await harness.engine.finish(harness.id)
        #expect(doc.topics == [SummaryTopic(title: "Plans", bullets: [
            CitedText("Seed trays by Friday", cites: [Citation(ms: 10_000), Citation(ms: 20_000), Citation(ms: 30_000)]),
            CitedText("A bullet with an invented time"),
        ])])
        #expect(doc.decisions == [CitedText("Open on the twelfth of April")])
    }

    // MARK: - Owners and the merge

    @Test func anUpdateKeepsCheckmarksAndMarksVanishedItemsStale() async throws {
        let reworded = SummaryEngineCounter()
        let harness = SummaryEngineHarness { request, _ in
            guard SummaryEngineFakeModel.kind(request) == .summary, reworded.next() > 0 else { return nil }
            return SummaryEngineFakeModel.reply(request, """
                {"tldr":"Plans for the garden.","topics":[{"title":"Plans","bullets":[{"text":"Trays","cites":["0:30"]}]}],
                "action_items":[
                {"task":"Order the seed trays from the garden shop by Friday.","owner":"You","cite":"0:30",
                 "quote":"I'll order the seed trays from the garden shop by Friday"},
                {"task":"ask the council about the water tap before the next meeting","owner":"Them","cite":"0:40",
                 "quote":"I'll ask the council about the water tap"}]}
                """)
        }
        await harness.meeting(minutes: 6)
        try await SummaryEngineGarden.record(harness.store, harness.id, minutes: 0..<6, them: "Ana")
        _ = try await harness.engine.finish(harness.id)
        var items = await harness.store.actionItems(meetingID: harness.id)
        // A first person line under the name the user gave the speaker: Ana owns it.
        #expect(items.map(\.owner) == ["You", "Ana", "You"])
        let trays = try #require(items.firstIndex { $0.text.hasPrefix("order the seed trays") })
        items[trays].done = true
        let mine = ActionItem(meetingID: harness.id, taskKey: ActionItemChecker.taskKey(task: "Bring gloves", owner: "You"),
                              text: "Bring gloves", owner: "You", verified: false, manual: true)
        try await harness.store.replaceActionItems(items + [mine], meetingID: harness.id)
        let before = Dictionary(uniqueKeysWithValues: items.map { ($0.text, $0.id) })

        _ = try await harness.engine.regenerate(harness.id)
        let after = await harness.store.actionItems(meetingID: harness.id)
        #expect(after.map(\.text) == [
            "Order the seed trays from the garden shop by Friday",
            "ask the council about the water tap before the next meeting",
            "draw a map of the beds so everyone knows where things go",
            "Bring gloves",
        ])
        #expect(after[0].id == before["order the seed trays from the garden shop by Friday"] && after[0].done)
        #expect(after[1].id == before["ask the council about the water tap before our next meeting"])
        #expect(after[1].owner == "Ana" && !after[1].done && !after[1].stale)
        #expect(after[2].stale && after[2].id == before["draw a map of the beds so everyone knows where things go"])
        #expect(after[3] == mine)
        let summary = try await harness.engine.finish(harness.id)
        let markdown = SummaryMarkdown.render(summary, items: after)
        #expect(markdown.contains("- [x] **You:** Order the seed trays from the garden shop by Friday [0:30]"))
        #expect(!markdown.contains("draw a map"))
    }

    // MARK: - Prompts

    @Test func aRoomOnOneMicrophoneIsSaid() async throws {
        let harness = SummaryEngineHarness()
        await harness.meeting(minutes: 3, attendees: ["Ana", "Ben"])
        let mine = (0..<12).map { k in
            MeetingSamples.segment(harness.id, .me, k * 10_000, k * 10_000 + 8_000, SummaryEngineGarden.me[k % 6])
        }
        try await SummaryEngineGarden.add(harness.store, harness.id, .me, mine)
        try await SummaryEngineGarden.add(harness.store, harness.id, .them,
                                          [MeetingSamples.segment(harness.id, .them, 125_000, 126_000, "Yes.")])
        _ = try await harness.engine.finish(harness.id)
        let user = try #require(harness.requests(.summary).first?.user)
        #expect(user.hasPrefix("<meeting>\nPeople: Ana, Ben\nRoom: one microphone\nLength: 3 min\n</meeting>"))
    }

    @Test func myThoughtsGoToTheReduceWithinTheirBudget() async throws {
        let harness = SummaryEngineHarness()
        await harness.meeting(minutes: 30)
        try await SummaryEngineGarden.record(harness.store, harness.id, minutes: 0..<30)
        var body = ["# Opening day", "- ask Ben about the wheelbarrow", "# Budget"]
        body += (0..<300).map { "- line \($0) about the compost bins and the watering rota" }
        try await harness.store.saveNotes(MeetingNotes(meetingID: harness.id, body: body.joined(separator: "\n"),
                                                       lineStamps: [], updatedAt: MeetingSamples.start))
        _ = try await harness.engine.finish(harness.id)
        let user = try #require(harness.requests(.summary).first?.user)
        let notes = SummaryEngineFakeModel.fenced("notes", in: user)
        #expect(notes.hasPrefix("# Opening day\n- ask Ben about the wheelbarrow\n# Budget\n- line 0 about"))
        #expect(PromptBuilder.estimateTokens(notes) <= 800)
        #expect(SummaryEngine.cutNotes("  short note  ", budget: 800) == "short note")
        #expect(SummaryEngine.cutNotes("", budget: 800).isEmpty)
    }

    // MARK: - With Groq's minute

    @Test func waitingForGroqShowsInTheProgress() async throws {
        let harness = SummaryEngineHarness(realUsage: true)
        await harness.meeting(minutes: 30)
        try await SummaryEngineGarden.record(harness.store, harness.id, minutes: 0..<30)
        // The large model has used half its day, so every map takes the small model's minute.
        await harness.quota.recordChat(model: GroqEndpoint.meetingLargeModel,
                                       usage: TokenUsage(promptTokens: 100_000, completionTokens: 0),
                                       rateLimit: nil, at: harness.clock.now())
        let (stages, watcher) = harness.watch()
        defer { watcher.cancel() }
        _ = try await harness.drive { try await harness.engine.finish(harness.id) }
        #expect(await Self.eventually { stages.all.last == .title })

        let seen = stages.all
        let wait = try #require(seen.firstIndex { if case .waitingForGroq = $0 { true } else { false } })
        #expect(seen[wait] == .waitingForGroq(until: MeetingSamples.start.addingTimeInterval(60)))
        #expect(seen[wait - 1] == .readingParts(done: 2, total: 3))
        #expect(seen[wait + 1] == .readingParts(done: 2, total: 3))
        #expect(seen.first == .readingParts(done: 0, total: 3))
        #expect(seen.suffix(3) == [.readingParts(done: 3, total: 3), .writingSummary, .title])
        let third = harness.chat.sent.filter { SummaryEngineFakeModel.kind($0.request) == .part }[2]
        #expect(third.at == MeetingSamples.start.addingTimeInterval(60))
    }

    @Test func waitsShowWithAnySchedulerThatReportsThem() async throws {
        let store = InMemoryMeetingStore()
        let id = MeetingID()
        let until = MeetingSamples.start.addingTimeInterval(42)
        let engine = SummaryEngine(store: store, scheduler: SummaryEngineWaitingScheduler(until: until),
                                   clock: ManualMeetingClock())
        await store.insertMeeting(MeetingRecord(id: id, title: "Meeting on 8 Dec at 9:00", startedAt: MeetingSamples.start,
                                                recordedMs: 300_000, state: .transcribing, source: .menu))
        try await SummaryEngineGarden.record(store, id, minutes: 0..<5)
        let stages = SummaryEngineLog<SummaryStage>()
        let stream = engine.progress
        let watcher = Task { for await (meeting, stage) in stream where meeting == id { stages.append(stage) } }
        defer { watcher.cancel() }
        let doc = try await engine.finish(id)
        #expect(doc.tldr == SummaryEngineFakeModel.tldr)
        #expect(await Self.eventually { stages.all.count == 6 })
        #expect(stages.all == [.writingSummary, .waitingForGroq(until: until), .writingSummary,
                               .title, .waitingForGroq(until: until), .title])
    }

    @Test func aTwoHourMeetingNeverOverfillsAMinute() async throws {
        let harness = SummaryEngineHarness(bullets: 12, realUsage: true)
        await harness.meeting(minutes: 0, state: .recording, attendees: ["Ana", "Ben", "Sam"])
        // The app reports progress every five minutes of meeting time.
        for step in 0..<24 {
            try await SummaryEngineGarden.record(harness.store, harness.id, minutes: step * 5..<(step + 1) * 5, them: "Ana")
            await harness.update { $0.recordedMs = (step + 1) * 300_000 }
            harness.clock.advance(by: 300)
            _ = try await harness.drive { await harness.engine.transcriptAdvanced(harness.id) }
        }
        let stopped = harness.clock.now()
        await harness.update { $0.state = .transcribing }
        _ = try await harness.drive { try await harness.engine.finish(harness.id) }

        let sent = harness.chat.sent
        #expect(sent.filter { $0.at < stopped && SummaryEngineFakeModel.kind($0.request) == .part }.count >= 10)
        #expect(sent.filter { SummaryEngineFakeModel.kind($0.request) == .group }.count >= 1)
        #expect(harness.requests(.summary).count == 1 && harness.requests(.title).count == 1)
        for (index, call) in sent.enumerated() {
            let input = LLMSchedulerStubChat.inputTokens(call.request)
            #expect(input <= GroqEndpoint.meetingInputTokenCeiling)
            #expect(call.estimate <= GroqEndpoint.meetingCallTokenCeiling)
            // The minute as the scheduler counts it: what earlier calls used, and this call's estimate.
            let minute = sent[..<index].filter {
                $0.request.model == call.request.model && $0.at > call.at.addingTimeInterval(-60)
            }
            #expect(minute.reduce(call.estimate) { $0 + ($1.used ?? $1.estimate) } <= GroqEndpoint.meetingCallTokenCeiling)
        }
        #expect(await harness.store.meetings[harness.id]?.state == .ready)
    }
}
