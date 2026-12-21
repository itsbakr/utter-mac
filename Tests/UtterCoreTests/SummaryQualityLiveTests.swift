import Foundation
import Synchronization
import Testing
@testable import UtterCore

/// Live quality checks of the meeting summary (opt-in, UTTER_LIVE_TESTS=1). Four made-up meetings, each with the
/// commitments and decisions a careful note taker would write down, go through the real `SummaryEngine`,
/// `LLMScheduler` and `GroqClient`. Each summary is scored against them and the scores are printed: commitments kept,
/// with the right owner and due date; tasks only under Action items and decisions only under Decisions; citations on
/// the lines that said them. The part maps are scored too, so a loss shows whether a map or the final step made it.
/// Only what must always hold is expected; the scores are for a person to read.
///
/// - `UTTER_SUMMARY_SAMPLES` (default 1): summaries per meeting. The first comes from `finish`, each other one from
///   `regenerate`, which reuses the part maps and runs only the final step again.
/// - `UTTER_LIVE_CAP` (default 16): the most gpt-oss calls one run may send. Never the dictation model. A first 429
///   that asks for at most 60 s is waited out once; any other 429 stops every further call.
/// - `UTTER_SUMMARY_REPLAY` (a folder, optional): part and group answers are kept there and served again for the same
///   request (the same model too), so a change to the final prompt alone costs one call per meeting. Nothing is
///   written without it.
/// - `UTTER_SUMMARY_REQUESTS` (a folder, optional): every request the run makes, sent, replayed or refused by the cap,
///   is written there in order (model, prompt file, system, user, cap, JSON mode), so one can be sent again by hand.
///   With the cap at the number of part calls, a meeting's final request is written without being sent.
@Suite(.serialized) struct SummaryQualityLiveTests {
    @Test(.enabled(if: LiveKey.enabled)) func liveConcertWithThreeNamedSpeakers() async throws {
        try await Self.run(.concert)
    }

    @Test(.enabled(if: LiveKey.enabled)) func liveWorkshopMoveOverThreeParts() async throws {
        try await Self.run(.workshop)
    }

    @Test(.enabled(if: LiveKey.enabled)) func livePodcastWithSeveralCommitmentsEach() async throws {
        try await Self.run(.podcast)
    }

    @Test(.enabled(if: LiveKey.enabled)) func livePartyWithLookalikeDecisionsAndTasks() async throws {
        try await Self.run(.party)
    }

    // MARK: - Running a meeting

    private static let samples = max(1, ProcessInfo.processInfo.environment["UTTER_SUMMARY_SAMPLES"].flatMap(Int.init) ?? 1)
    private static let cap = ProcessInfo.processInfo.environment["UTTER_LIVE_CAP"].flatMap(Int.init) ?? 16

    /// One scheduler for the whole run, so the meetings' calls share each model's minute.
    private static let shared: LLMScheduler? = LiveKey.groq().map { key in
        LLMScheduler(chat: Counted(client: GroqClient(apiKey: { key })), quota: QuotaTracker(),
                     jobs: InMemoryMeetingStore())
    }

    private static func run(_ meeting: SummaryQualityMeeting) async throws {
        defer { report(meeting.name) }
        let scheduler = try #require(shared)
        let store = InMemoryMeetingStore()
        let engine = SummaryEngine(store: store, scheduler: scheduler)
        let id = MeetingID()
        let lines = meeting.segments(id)
        // A calendar title, so no title call is spent: the scores are about the summary.
        await store.insertMeeting(MeetingRecord(id: id, title: meeting.title, titleSource: .calendar,
                                                startedAt: MeetingSamples.start, recordedMs: meeting.recordedMs,
                                                state: .transcribing, source: .calendar))
        for track in Track.allCases {
            try await SummaryEngineGarden.add(store, id, track, lines.filter { $0.track == track })
        }
        for sample in 1...samples {
            let doc: MeetingSummaryDoc
            do {
                doc = sample == 1 ? try await engine.finish(id) : try await engine.regenerate(id)
            } catch {
                // The maps are scored even when the final step was refused by the cap or failed.
                if sample == 1 { print((await maps(meeting, store: store, id: id)).joined(separator: "\n")) }
                throw error
            }
            let items = await store.actionItems(meetingID: id).filter { !$0.stale }
            var log = ["SummaryQualityLiveTests \(meeting.name), summary \(sample) of \(samples)"]
            if sample == 1 { log += await maps(meeting, store: store, id: id) }
            let markdown = SummaryMarkdown.render(doc, items: items)
            let score = score(meeting, lines: lines, doc: doc, items: items)
            log += ["--- summary", markdown, "--- score: " + score.line] + score.problems.map { "  " + $0 }
            // The meetings are made up, so the summaries can go in the log for a person to read.
            print(log.joined(separator: "\n"))

            #expect(score.citesOnLines == score.cites, "every cited time names a transcript line")
            #expect(items.allSatisfy { MeetingTextMatch.normalize($0.owner ?? "") != "them" || $0.verified },
                    "Them owns only a quoted first person line")
            #expect(!markdown.contains("\u{2014}") && !markdown.contains("\u{2013}"))
            let text = MeetingTextMatch.normalize(markdown + "\n" + items.map(\.text).joined(separator: "\n"))
            #expect(!examples.contains { text.contains($0) }, "nothing comes from the prompts' own examples")
        }
    }

    /// The part maps as stored, then how they did.
    private static func maps(_ meeting: SummaryQualityMeeting, store: InMemoryMeetingStore, id: MeetingID) async
        -> [String] {
        let parts = await store.artifacts(meetingID: id, kind: .part)
        guard !parts.isEmpty else { return [] }
        return parts.compactMap(\.markdown) + [mapScore(meeting, parts: parts.compactMap(partSummary))]
    }

    private static func partSummary(_ artifact: Artifact) -> PartSummary? {
        artifact.json.flatMap { $0.data(using: .utf8) }.flatMap { try? JSONDecoder().decode(PartSummary.self, from: $0) }
    }

    /// The examples the summary prompts show, normalized: the values in their JSON (titles, bullets, tasks, quotes)
    /// and every phrase of four words or more they quote, such as a rule's example line.
    private static let examples: [String] = {
        var values: [String] = []
        for name in [MeetingPrompts.partSummary, MeetingPrompts.groupSummary, MeetingPrompts.finalSummary,
                     MeetingPrompts.title] {
            guard let text = try? MeetingPrompts.load(name).text else { continue }
            for match in text.matches(of: #/"(?:text|title|task|quote)":"([^"]+)"/#) {
                values.append(MeetingTextMatch.normalize(String(match.output.1)))
            }
            for match in text.matches(of: #/"([^"\n{}\[\]:,]+)"/#) {
                let phrase = MeetingTextMatch.normalize(String(match.output.1))
                if phrase.split(separator: " ").count >= 4 { values.append(phrase) }
            }
        }
        return values.filter { !$0.isEmpty }
    }()

    // MARK: - Scores

    /// How one summary did against its meeting.
    private struct Score {
        var commitments = 0, kept = 0, owners = 0, duesSaid = 0, dues = 0, citedRight = 0, tasksAsDecisions = 0
        var decisions = 0, decisionsKept = 0, decisionsCited = 0, decisionsAsTasks = 0, notDecisions = 0
        var items = 0, verified = 0, extra = 0, cites = 0, citesOnLines = 0
        var problems: [String] = []

        var line: String {
            "commitments \(kept)/\(commitments) kept, owners \(owners)/\(kept), due \(dues)/\(duesSaid), "
                + "cited on their line \(citedRight)/\(kept); tasks under Decisions \(tasksAsDecisions); "
                + "decisions \(decisionsKept)/\(decisions) kept, cited \(decisionsCited)/\(decisionsKept), "
                + "decisions as tasks \(decisionsAsTasks), not settled here \(notDecisions); "
                + "items \(items), verified \(verified), extra \(extra); cites on lines \(citesOnLines)/\(cites)"
        }
    }

    /// Each group of `keys` has a word that starts a word of `text` (both normalized): "troph" finds "trophies".
    private static func matches(_ keys: [[String]], _ text: String) -> Bool {
        let words = " " + MeetingTextMatch.normalize(text)
        return keys.allSatisfy { group in group.contains { words.contains(" " + MeetingTextMatch.normalize($0)) } }
    }

    private static func score(_ meeting: SummaryQualityMeeting, lines: [TranscriptSegment], doc: MeetingSummaryDoc,
                              items: [ActionItem]) -> Score {
        var score = Score()
        /// Within a line of where `words` are said.
        func onLine(_ ms: Int?, _ words: String) -> Bool {
            guard let ms, let start = meeting.startMs(of: words) else { return false }
            return abs(ms - start) <= meeting.spacing * 1_000
        }
        func stamp(_ ms: Int?) -> String { ms.map(MeetingTimeline.stamp) ?? "nothing" }

        // Commitments, each to an item left that names its task: the one cited on its line, else the first.
        score.commitments = meeting.commitments.count
        var used = Set<UUID>()
        for commitment in meeting.commitments {
            let who = commitment.owner ?? "Them"
            let named = items.filter { !used.contains($0.id) && matches(commitment.keys, $0.text) }
            guard let item = named.first(where: { onLine($0.citeMs, commitment.line) }) ?? named.first else {
                score.problems.append("dropped: \(who): \(commitment.line)")
                continue
            }
            used.insert(item.id)
            score.kept += 1
            if MeetingTextMatch.normalize(item.owner ?? "") == MeetingTextMatch.normalize(commitment.owner ?? "") {
                score.owners += 1
            } else {
                score.problems.append("owner \(item.owner ?? "none") for \(who): \(item.text)")
            }
            if !commitment.due.isEmpty {
                score.duesSaid += 1
                if matches([commitment.due], (item.due ?? "") + " " + item.text) {
                    score.dues += 1
                } else {
                    score.problems.append("due \(item.due ?? "none") for \(who): \(item.text)")
                }
            }
            if onLine(item.citeMs, commitment.line) {
                score.citedRight += 1
            } else {
                score.problems.append("cited \(stamp(item.citeMs)) for \(who): \(item.text)")
            }
        }
        // Items left over: a decision written as a task, a second copy of a task, or something else.
        var asTasks = Set<Int>()
        for item in items where !used.contains(item.id) {
            let label = "\(item.owner ?? "none"): \(item.text)"
            if let index = meeting.decisions.firstIndex(where: { matches($0.keys, item.text) }) {
                asTasks.insert(index)
                score.problems.append("decision as a task: \(label)")
            } else {
                score.extra += 1
                let copy = meeting.commitments.contains { matches($0.keys, item.text) }
                score.problems.append((copy ? "second copy: " : "extra task: ") + label)
            }
        }
        score.decisionsAsTasks = asTasks.count

        // Decisions: a task among them, then the expected ones (one decision may cover two), then the rest.
        score.decisions = meeting.decisions.count
        var tasks = Set<Int>()
        var settled: [CitedText] = []
        for decision in doc.decisions {
            if let index = meeting.commitments.firstIndex(where: { matches($0.keys, decision.text) }) {
                tasks.insert(index)
                score.problems.append("task under Decisions: \(decision.text)")
            } else {
                settled.append(decision)
            }
        }
        score.tasksAsDecisions = tasks.count
        for expected in meeting.decisions {
            let found = settled.filter { matches(expected.keys, $0.text) }
            guard !found.isEmpty else {
                score.problems.append("decision missing: \(expected.line)")
                continue
            }
            score.decisionsKept += 1
            if found.contains(where: { $0.cites.contains { onLine($0.ms, expected.line) } }) {
                score.decisionsCited += 1
            } else {
                score.problems.append("decision cited at \(found.flatMap(\.cites).map(\.stamp)): \(found[0].text)")
            }
        }
        for decision in settled where !meeting.decisions.contains(where: { matches($0.keys, decision.text) }) {
            if meeting.notDecisions.contains(where: { matches($0, decision.text) }) {
                score.notDecisions += 1
                score.problems.append("not settled in this meeting: \(decision.text)")
            } else {
                score.problems.append("other decision: \(decision.text)")
            }
        }

        // Every cited time must name a line; items should carry a quote found there.
        let starts = Set(lines.map(\.startMs))
        let cited = (doc.topics.flatMap(\.bullets) + doc.decisions + doc.openQuestions).flatMap(\.cites).map(\.ms)
            + items.compactMap(\.citeMs)
        score.cites = cited.count
        score.citesOnLines = cited.filter(starts.contains).count
        score.items = items.count
        score.verified = items.filter(\.verified).count
        return score
    }

    /// The commitments the part maps kept, and the ones they put under decisions.
    private static func mapScore(_ meeting: SummaryQualityMeeting, parts: [PartSummary]) -> String {
        let actions = parts.flatMap(\.actions)
        let decisions = parts.flatMap(\.decisions)
        let missing = meeting.commitments.filter { commitment in !actions.contains { matches(commitment.keys, $0.task) } }
        let asDecisions = meeting.commitments.filter { commitment in
            decisions.contains { matches(commitment.keys, $0.text) }
        }
        var lines = ["--- maps: commitments \(meeting.commitments.count - missing.count)/\(meeting.commitments.count) "
            + "under actions, \(asDecisions.count) under decisions"]
        lines += missing.map { "  map dropped: \($0.owner ?? "Them"): \($0.line)" }
        lines += asDecisions.map { "  map decision: \($0.owner ?? "Them"): \($0.line)" }
        return lines.joined(separator: "\n")
    }

    // MARK: - Calls

    private struct Budget {
        var calls = 0
        var waited = false
        var stopped = false
        var log: [String] = []
    }

    private static let budget = Mutex(Budget())

    private static func note(_ line: String) { budget.withLock { $0.log.append(line) } }

    /// The run's calls so far, and what happened since the last report (models, finish reasons, tokens; no text).
    private static func report(_ test: String) {
        let (calls, log) = budget.withLock { budget in
            defer { budget.log = [] }
            return (budget.calls, budget.log)
        }
        print("SummaryQualityLiveTests after \(test): \(calls) calls in this run\n  " + log.joined(separator: "\n  "))
    }

    /// Which summary prompt a request carries.
    private static let kinds: [String: String] = {
        var kinds: [String: String] = [:]
        for name in [MeetingPrompts.partSummary, MeetingPrompts.groupSummary, MeetingPrompts.finalSummary,
                     MeetingPrompts.title] {
            if let prompt = try? MeetingPrompts.load(name) { kinds[prompt.text] = name }
        }
        return kinds
    }()

    /// Sends a gpt-oss call while the run's cap lasts, counting and logging it.
    private struct Counted: ChatService {
        let client: GroqClient

        func complete(_ request: ChatRequest) async throws -> ChatResponse {
            let kind = SummaryQualityLiveTests.kinds[request.system] ?? "other"
            SummaryQualityLiveTests.write(request, kind: kind)
            if let replayed = SummaryQualityLiveTests.replay(request) {
                SummaryQualityLiveTests.note("\(kind) on \(request.model): replayed")
                return replayed
            }
            let allowed = SummaryQualityLiveTests.budget.withLock { budget -> Bool in
                guard !budget.stopped, budget.calls < SummaryQualityLiveTests.cap,
                      GroqEndpoint.meetingChatModels.contains(request.model) else { return false }
                budget.calls += 1
                return true
            }
            guard allowed else { throw GroqError.badRequest(status: 0, message: "live call refused: cap or 429") }
            do {
                let response = try await client.complete(request)
                let usage = response.usage.map { "\($0.promptTokens) in, \($0.completionTokens) out" } ?? "no usage"
                // Groq's headers: requests left on its day, tokens left in the minute.
                let left = response.rateLimit.map { limit in
                    "; requests left today \(limit.remainingRequests.map(String.init) ?? "?")"
                        + " of \(limit.limitRequests.map(String.init) ?? "?"), tokens left this minute "
                        + "\(limit.remainingTokens.map(String.init) ?? "?") of \(limit.limitTokens.map(String.init) ?? "?")"
                } ?? ""
                SummaryQualityLiveTests.note("\(kind) on \(request.model), cap \(request.maxCompletionTokens): "
                    + "\(response.finishReason ?? "nil"), \(usage)\(left)")
                SummaryQualityLiveTests.keep(response, for: request)
                return response
            } catch GroqError.rateLimited(let retryAfter) {
                let wait = SummaryQualityLiveTests.budget.withLock { budget -> Bool in
                    let wait = !budget.waited && (retryAfter ?? .infinity) <= 60
                    budget.waited = true
                    budget.stopped = !wait
                    budget.log.append("\(kind) on \(request.model): 429, retry after "
                        + (retryAfter.map { "\(Int($0)) s" } ?? "not given") + (wait ? ", waiting once" : ", stopped"))
                    return wait
                }
                // The scheduler waits out the cooldown and sends the call again.
                if wait { throw GroqError.rateLimited(retryAfter: retryAfter) }
                throw GroqError.badRequest(status: 429, message: "stopped at a 429")
            } catch {
                SummaryQualityLiveTests.note("\(kind) on \(request.model): \(error)")
                throw error
            }
        }
    }

    // MARK: - Replay

    private static let replayFolder: URL? = ProcessInfo.processInfo.environment["UTTER_SUMMARY_REPLAY"]
        .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }

    private struct Kept: Codable {
        var text: String
        var finishReason: String?
    }

    /// Where a part or group answer to exactly this request is kept, when replay is on.
    private static func replayFile(_ request: ChatRequest) -> URL? {
        guard let folder = replayFolder,
              [MeetingPrompts.partSummary, MeetingPrompts.groupSummary].contains(kinds[request.system]) else { return nil }
        let parts = [request.model, request.system, request.user, request.responseFormat == nil ? "text" : "json",
                     String(request.maxCompletionTokens)]
        return folder.appending(path: MeetingPrompts.version(of: parts.joined(separator: "\n\u{1}\n")) + ".json")
    }

    private static func replay(_ request: ChatRequest) -> ChatResponse? {
        guard let file = replayFile(request), let data = try? Data(contentsOf: file),
              let kept = try? JSONDecoder().decode(Kept.self, from: data) else { return nil }
        // No tokens: a replayed answer takes nothing from the model's minute.
        return ChatResponse(text: kept.text, finishReason: kept.finishReason,
                            usage: TokenUsage(promptTokens: 0, completionTokens: 0), latency: 0, model: request.model,
                            rateLimit: nil)
    }

    private static func keep(_ response: ChatResponse, for request: ChatRequest) {
        guard let file = replayFile(request), response.finishReason == "stop",
              let data = try? JSONEncoder().encode(Kept(text: response.text, finishReason: response.finishReason))
        else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file)
    }

    // MARK: - Requests

    private static let requestsFolder: URL? = ProcessInfo.processInfo.environment["UTTER_SUMMARY_REQUESTS"]
        .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
    private static let written = Mutex(0)

    /// Writes `request` as the next file of the requests folder, when one is set.
    private static func write(_ request: ChatRequest, kind: String) {
        guard let folder = requestsFolder else { return }
        let number = written.withLock { count in
            defer { count += 1 }
            return count + 1
        }
        let fields: [String: Any] = ["model": request.model, "prompt": kind, "system": request.system,
                                     "user": request.user, "max_completion_tokens": request.maxCompletionTokens,
                                     "json": request.responseFormat != nil]
        guard let data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: folder.appending(path: (number < 10 ? "0" : "") + "\(number)-\(kind).json"))
    }
}

// MARK: - The meetings

/// A made-up meeting and what its notes should hold. Keys are groups of words: every group needs one of its words at
/// the start of a word of the text, both normalized.
private struct SummaryQualityMeeting: Sendable {
    /// Something a person took on: the owner the notes should show (Them for an "I'll" or "I can" said on the call
    /// side nobody named, nil when no line shows who), words its task needs, its due date as said (any of these
    /// words; empty when none was said), and words of the line that says it.
    struct Commitment: Sendable {
        var owner: String?
        var keys: [[String]]
        var due: [String] = []
        var line: String
    }

    /// Something the meeting settled: words a decision about it needs, and words of the line that settles it.
    struct Decision: Sendable {
        var keys: [[String]]
        var line: String
    }

    var name: String
    var title: String
    /// Seconds from the start of one line to the start of the next.
    var spacing: Int
    /// Who says each line ("You", "Them", or the name the user gave a speaker on the call side), and what.
    var script: [(String, String)]
    var commitments: [Commitment]
    var decisions: [Decision]
    /// Words of decisions this meeting did not make: settled before it, or put off.
    var notDecisions: [[[String]]] = []

    /// One line every `spacing` seconds, as long as its words take to say.
    func segments(_ id: MeetingID) -> [TranscriptSegment] {
        script.enumerated().map { index, line in
            let (speaker, text) = line
            let startMs = index * spacing * 1_000
            let seconds = min(spacing - 2, max(3, text.split(separator: " ").count * 2 / 5))
            let track: Track = speaker == "You" ? .me : .them
            var segment = MeetingSamples.segment(id, track, startMs, startMs + seconds * 1_000, text)
            if track == .them, speaker != "Them" { segment.speaker = speaker }
            return segment
        }
    }

    var recordedMs: Int { script.count * spacing * 1_000 }

    /// Where the line that says `words` starts.
    func startMs(of words: String) -> Int? {
        script.firstIndex { $0.1.contains(words) }.map { $0 * spacing * 1_000 }
    }
}

extension SummaryQualityMeeting {
    /// A choir's winter concert: You with Ana, Ben and Chloe, all three renamed from Them. Nine minutes, one part, so
    /// the final step reads the transcript itself.
    static let concert = SummaryQualityMeeting(
        name: "concert", title: "Winter concert planning", spacing: 18,
        script: [
            ("You", "Thanks for joining, everyone. Today we need to settle the winter concert: the venue, the date, tickets and publicity."),
            ("Ana", "Great. On the venue, Hollybank hall quoted us a hundred and twenty pounds for the evening."),
            ("Ben", "The library hall is cheaper at eighty, but it only seats ninety people."),
            ("Chloe", "We sold a hundred and ten tickets last winter, so ninety seats is too tight."),
            ("You", "Then let's go with Hollybank. Is everyone happy with that?"),
            ("Ana", "Yes, Hollybank it is."),
            ("Ben", "Agreed. I'll pay the hall deposit by Wednesday."),
            ("You", "Thanks, Ben. Next, the date. The hall is free on Friday the thirteenth and Saturday the fourteenth of December."),
            ("Chloe", "Saturday suits families better, and nobody wants a concert on Friday the thirteenth."),
            ("Ana", "Saturday the fourteenth, then, starting at seven."),
            ("You", "Good, so the concert is on Saturday the fourteenth at seven."),
            ("Ana", "For the programme I'd like eight carols and two pieces from our summer repertoire."),
            ("Ben", "Can we keep it under ninety minutes with an interval? Families with small children leave early otherwise."),
            ("Ana", "Fair point. I'll cut the programme to fit ninety minutes and send it round by Sunday."),
            ("You", "Perfect. Tickets next. Last year they were eight pounds."),
            ("Ben", "Our costs went up, so I suggest ten pounds, and five for children."),
            ("Chloe", "Ten feels fine. Most choirs nearby charge twelve."),
            ("You", "Okay, we agree: ten pounds for adults and five for children."),
            ("Chloe", "I'll design the poster and get it printed before the end of next week."),
            ("You", "Lovely. Who sells tickets on the door? Last year we were short of volunteers."),
            ("Ben", "We need at least two people on the door, one for tickets and one for the raffle."),
            ("You", "I can ask the youth group if two of them can help on the door."),
            ("Ana", "We should also think about the piano. The one at Hollybank needs tuning."),
            ("You", "I'll ring the piano tuner tomorrow morning."),
            ("Ben", "Do we need a licence to sell mulled wine at the interval?"),
            ("Chloe", "I'm not sure. Nobody remembers who sorted that out last year."),
            ("You", "Let's leave that open and check before the tickets go on sale."),
            ("Ana", "Fine. I'm glad we got through all of it."),
            ("Chloe", "Me too. This could be our best concert yet."),
            ("You", "Great, thanks all. I'll send these notes round tonight."),
        ],
        commitments: [
            Commitment(owner: "Ben", keys: [["deposit"]], due: ["wednesday"], line: "pay the hall deposit"),
            Commitment(owner: "Ana", keys: [["programme", "program"],
                                            ["cut", "shorten", "trim", "edit", "reduc", "revis", "send", "sunday"]],
                       due: ["sunday"], line: "cut the programme"),
            Commitment(owner: "Chloe", keys: [["poster"]], due: ["next week"], line: "design the poster"),
            Commitment(owner: "You", keys: [["youth"]], line: "ask the youth group"),
            Commitment(owner: "You", keys: [["piano", "tuner"]], due: ["tomorrow"], line: "ring the piano tuner"),
            Commitment(owner: "You", keys: [["notes"]], due: ["tonight"], line: "send these notes"),
        ],
        decisions: [
            Decision(keys: [["hollybank"]], line: "Hollybank it is"),
            Decision(keys: [["14", "fourteenth"]], line: "concert is on Saturday the fourteenth"),
            Decision(keys: [["ticket", "adult", "children", "price"], ["10", "ten"]], line: "ten pounds for adults"),
        ])

    /// A community workshop moving to a new unit: You with Ines and Marco, renamed from Them. Twenty three minutes,
    /// three parts; moving day changes in the last one, and two questions are left for later.
    static let workshop = SummaryQualityMeeting(
        name: "workshop", title: "Workshop move", spacing: 25,
        script: [
            ("You", "Okay, let's plan the move to the new unit on Canal Street. The lease starts on the first of next month."),
            ("Ines", "Great. The big question is moving day. I'd say Saturday the eighth, when most members are free."),
            ("Marco", "Saturday the eighth works for me. We'll need at least six people for the heavy things."),
            ("You", "Then let's aim for Saturday the eighth."),
            ("Ines", "For the van, the hire place on Bridge Road is the cheapest we found."),
            ("You", "I'll book the van from Bridge Road by Wednesday."),
            ("Marco", "Get the long one, the workbenches are over two metres."),
            ("You", "Good point, the long wheelbase van then."),
            ("Ines", "Now the laser cutter. It's heavy and fragile, and I don't want volunteers carrying it."),
            ("Marco", "Agreed. Last time someone nearly dropped the big printer."),
            ("You", "So we pay professional movers for the laser cutter?"),
            ("Ines", "Yes, professionals for the laser cutter, everything else by volunteers."),
            ("Ines", "I'll get quotes from two moving companies by Friday."),
            ("You", "Thanks. Do we know if the old workbench even fits through the new door?"),
            ("Marco", "No idea. The door looks narrow in the photos."),
            ("You", "We'll have to check that before moving day."),
            ("Ines", "What about the overlap? We pay rent on both places for two weeks."),
            ("You", "That's about four hundred pounds extra. Can the reserve fund cover it?"),
            ("Marco", "The reserve has nine hundred, so yes, but it leaves little for the opening party."),
            ("Ines", "Let's not decide that until we see the movers' quotes."),
            ("You", "Fine. How long will the move take, one day or two?"),
            ("Marco", "One day, if we pack everything the week before."),
            ("Ines", "Packing the week before sounds sensible."),
            ("You", "Good. Let's move on to the new space itself."),
            ("Marco", "I visited the unit on Tuesday. It's bigger than ours, but it only has four sockets."),
            ("You", "Four sockets for twelve machines? That won't work."),
            ("Marco", "The landlord says we can add sockets at our own cost if an electrician signs them off."),
            ("Ines", "My neighbour is an electrician. I'll ask her for a price this week."),
            ("You", "Perfect. Marco, could you draw a floor plan so we know where the machines go?"),
            ("Marco", "Sure, I'll draw the floor plan by next Tuesday."),
            ("You", "And keys. We only got one key from the landlord."),
            ("Marco", "I'll ask the landlord for a second key when I'm there."),
            ("Ines", "Members need to hear about all this. I'll email all members about the move on Monday."),
            ("You", "Mention the opening hours too."),
            ("Ines", "Are they still six until ten on weekdays?"),
            ("You", "Let's keep six until ten for now and review them after a month."),
            ("Marco", "Fine by me."),
            ("Ines", "Money next. Some members asked if the fee goes up with the bigger space."),
            ("You", "I'd rather keep it at twenty pounds a month until the new year."),
            ("Marco", "Agreed. Raising it in the middle of a move would annoy people."),
            ("Ines", "Okay, the fee stays at twenty pounds until January."),
            ("You", "And insurance. Our policy still lists the old address."),
            ("You", "I'll update the insurance to the new address before moving day."),
            ("Marco", "Check whether it covers the laser cutter while it's on the road."),
            ("You", "Good point, I'll ask about that as well."),
            ("Ines", "And if the old workbench doesn't fit, do we sell it?"),
            ("Marco", "Let's see once someone has measured the door."),
            ("You", "Okay. Let's talk about the opening."),
            ("Marco", "Before that, some bad news: the van hire place only has a long van free on Sunday the ninth."),
            ("You", "Then we move on Sunday the ninth instead. Does that work for everyone?"),
            ("Ines", "Sunday is fine. I'll say Sunday the ninth in my email to the members."),
            ("Marco", "Sunday works. I'll bring the extension leads from home on the day."),
            ("You", "So moving day is Sunday the ninth. For the opening, how about Friday the twenty first?"),
            ("Ines", "That gives us twelve days to set up. Friday the twenty first it is."),
            ("You", "Great. I'll send these notes to everyone tonight."),
            ("Marco", "Thanks, see you on Sunday the ninth."),
        ],
        commitments: [
            Commitment(owner: "You", keys: [["van"], ["book", "reserve", "wednesday"]], due: ["wednesday"],
                       line: "book the van from Bridge Road"),
            Commitment(owner: "Ines", keys: [["quote", "price", "estimate"], ["mov"]], due: ["friday"],
                       line: "get quotes from two moving companies"),
            Commitment(owner: "Ines", keys: [["electrician", "neighbour", "neighbor", "socket"]], due: ["this week"],
                       line: "ask her for a price"),
            Commitment(owner: "Marco", keys: [["floor", "layout"]], due: ["tuesday"], line: "draw the floor plan"),
            Commitment(owner: "Marco", keys: [["key"]], line: "ask the landlord for a second key"),
            Commitment(owner: "Ines", keys: [["email", "e mail", "mail", "tell", "inform", "notify", "message"],
                                             ["member"]], due: ["monday"], line: "email all members"),
            Commitment(owner: "You", keys: [["insurance", "insurer", "policy"]], due: ["moving day", "before the move"],
                       line: "update the insurance"),
            Commitment(owner: "You", keys: [["insur", "cover", "polic"], ["laser"]], line: "ask about that as well"),
            Commitment(owner: "Marco", keys: [["extension", "lead", "cable"]], line: "bring the extension leads"),
            Commitment(owner: "You", keys: [["notes"]], due: ["tonight"], line: "send these notes"),
        ],
        decisions: [
            Decision(keys: [["sunday"], ["9", "ninth"]], line: "move on Sunday the ninth instead"),
            Decision(keys: [["fee", "membership"]], line: "fee stays at twenty pounds"),
            Decision(keys: [["laser"], ["professional", "mover", "compan"]], line: "professionals for the laser cutter"),
            Decision(keys: [["21", "twenty first"]], line: "Friday the twenty first it is"),
            Decision(keys: [["hour", "times", "six until ten", "six to ten", "6 to 10", "6 10", "6pm"]],
                     line: "keep six until ten for now"),
        ],
        notDecisions: [[["reserve", "overlap"]], [["sell", "sale", "sold"]]])

    /// Two people planning a podcast, You and Grace (renamed from Them), four commitments each with due dates.
    /// Fourteen minutes, two parts.
    static let podcast = SummaryQualityMeeting(
        name: "podcast", title: "Podcast plan", spacing: 20,
        script: [
            ("You", "Hi Grace. Let's get the podcast plan sorted today: the name, the schedule, guests and who does what."),
            ("Grace", "Sounds good. I made a shortlist of names: Street Level, Open Door and Local Voices."),
            ("You", "I like Street Level best. It sounds like the neighbourhood."),
            ("Grace", "Me too. And Open Door is already taken by a radio show."),
            ("You", "Then we're agreed, the show is called Street Level."),
            ("Grace", "Great. How often should we release? Weekly feels like a lot for two people."),
            ("You", "Every other Tuesday seems doable. That gives us two weeks per episode."),
            ("Grace", "Every other Tuesday works for me. Let's lock that in."),
            ("You", "And the length? I'd keep each episode to about thirty minutes."),
            ("Grace", "Thirty minutes is right. People listen on their way to work."),
            ("You", "Now guests. I was thinking of the baker from Elm Street for the first episode and the beekeeper for the second."),
            ("Grace", "The baker is perfect, everyone knows her bread. Let's start with her."),
            ("You", "I'll email the baker and the beekeeper by Thursday to ask if they're up for it."),
            ("Grace", "And I'll draft the questions for the baker interview by Monday."),
            ("You", "Lovely. Where do we record? My flat is too noisy with the trains."),
            ("Grace", "The library has a small recording room that you can book for free."),
            ("You", "Nice. I'll ask the library about the recording room before Friday."),
            ("Grace", "We only have one decent microphone though. The second one crackles."),
            ("Grace", "I'll buy a second microphone before the third. I saw a good one for about sixty pounds."),
            ("You", "Sixty is fine. Keep the receipt and we'll split it."),
            ("Grace", "Will do. What about hosting? Some sites charge every month."),
            ("You", "There's one with a free plan for the first year. I'll set up the account tomorrow."),
            ("Grace", "Perfect. Then we need cover art."),
            ("You", "Could your sister do it? She drew the logo for the bakery."),
            ("Grace", "She might, but she's busy until January. Let's see."),
            ("You", "Okay, let's park the cover art for now."),
            ("Grace", "Music too. My cousin plays guitar and could write a short theme."),
            ("Grace", "I'll ask my cousin about the theme music this week."),
            ("You", "Great. Who edits the episodes? I've edited audio a bit before."),
            ("Grace", "Then you edit, and I'll handle the show notes."),
            ("You", "Deal. I'll edit episode one over the weekend after we record."),
            ("Grace", "And I'll write the show notes within a week of each recording."),
            ("You", "Should we also film the episodes and put them online as video?"),
            ("Grace", "Maybe later. Video doubles the editing. Let's not decide that today."),
            ("You", "Fair. What about paying for ads to find the first listeners?"),
            ("Grace", "I'd rather spread the word on the neighbourhood forum first. It's free."),
            ("You", "Agreed, no paid ads for now. We'll post on the forum instead."),
            ("Grace", "Good. The forum has about two thousand members."),
            ("You", "So we record the first episode in two weeks if the baker says yes."),
            ("Grace", "That works. Saturdays are best for me."),
            ("You", "Great. Thanks, Grace, this was really useful."),
            ("Grace", "Thanks! Talk on Thursday."),
        ],
        commitments: [
            Commitment(owner: "You", keys: [["beekeeper", "guests"]], due: ["thursday"],
                       line: "email the baker and the beekeeper"),
            Commitment(owner: "Grace", keys: [["question"]], due: ["monday"], line: "draft the questions"),
            Commitment(owner: "You", keys: [["library", "recording room"]], due: ["friday"], line: "ask the library"),
            Commitment(owner: "Grace", keys: [["microphone", "mic"]], due: ["third", "3rd"], line: "buy a second microphone"),
            Commitment(owner: "You", keys: [["account", "set up", "sign up"]], due: ["tomorrow"], line: "set up the account"),
            Commitment(owner: "Grace", keys: [["cousin", "music", "theme"]], due: ["this week"], line: "ask my cousin"),
            Commitment(owner: "You", keys: [["edit"]], due: ["weekend"], line: "edit episode one"),
            Commitment(owner: "Grace", keys: [["show notes", "shownotes"]], due: ["within a week", "a week"],
                       line: "write the show notes"),
        ],
        decisions: [
            Decision(keys: [["street level"]], line: "the show is called Street Level"),
            Decision(keys: [["every other", "fortnight", "biweekly", "every two weeks", "alternate"]],
                     line: "Let's lock that in"),
            Decision(keys: [["30", "thirty"]], line: "Thirty minutes is right"),
            Decision(keys: [["baker"]], line: "Let's start with her"),
            Decision(keys: [["paid", "advert", "ads", "forum"]], line: "no paid ads for now"),
        ],
        notDecisions: [[["video", "film"]], [["cover"]]])

    /// A youth football team's end of season party: You and Them (not renamed). Decisions and tasks look alike: a
    /// task said as "it's decided", a choice said as "I'll go with", and things settled before this meeting.
    /// Twelve minutes, two parts.
    static let party = SummaryQualityMeeting(
        name: "party", title: "End of season party", spacing: 20,
        script: [
            ("You", "Okay, the end of season party for the under tens. We already settled the clubhouse last month, so the venue is done."),
            ("Them", "Good. So today it's the date, the food, the trophies and who does what."),
            ("You", "The last match is on the fifteenth, so the weekend after makes sense."),
            ("Them", "Let's do Sunday the twenty second, from two until five."),
            ("You", "Sunday the twenty second it is, two until five."),
            ("Them", "Food next. Last year most of the sandwiches were left over."),
            ("You", "The kids only wanted pizza anyway. Let's go with the pizza place on Mill Lane."),
            ("Them", "Agreed, pizza from Mill Lane. They give teams a discount."),
            ("Them", "Fine, then it's settled that I phone them on Monday to place the order."),
            ("You", "Perfect. How many people, roughly? Eighteen kids plus their parents."),
            ("Them", "Say forty people. Six large pizzas and the cake should be enough."),
            ("You", "Now trophies. The metal ones are nine pounds each and the plastic ones four."),
            ("Them", "With eighteen kids that's a big difference."),
            ("You", "Then I'll go with the cheaper plastic trophies. The kids won't mind."),
            ("Them", "Sounds right. Who orders them?"),
            ("You", "So it's decided: I'll order the trophies by Friday, with every name engraved."),
            ("Them", "Great. Should we get a bouncy castle? The kids keep asking."),
            ("You", "It's a hundred and fifty pounds for the afternoon. That's half our budget."),
            ("Them", "Too much. No bouncy castle this year, then."),
            ("You", "Agreed. Maybe a few games on the pitch instead."),
            ("Them", "I can run the games. I did the relay races last year."),
            ("You", "Brilliant. The plan is that I'll send the invitations to the parents tomorrow."),
            ("Them", "Put the address in. Some new families haven't been to the clubhouse yet."),
            ("You", "Good point. What about music?"),
            ("Them", "My speaker is loud enough, but we need a playlist the kids like."),
            ("You", "Let's decide the music next week, once we know who's coming."),
            ("Them", "Fine. And photos? Parents always ask about them."),
            ("You", "We agreed in the spring that parents only photograph their own kids, so nothing changes there."),
            ("Them", "Right. What about a gift for the coaches?"),
            ("You", "Everyone chips in five pounds. Is that okay with you?"),
            ("Them", "Five each is fine. I'll collect the money from the parents at Saturday's training."),
            ("You", "Great. Then I think we have everything."),
            ("Them", "One more thing: someone has to bring the first aid kit."),
            ("You", "I'll bring the first aid kit from the club store."),
            ("Them", "Lovely. Thanks for organising all this."),
            ("You", "Thanks. See you at training."),
        ],
        commitments: [
            Commitment(owner: "You", keys: [["troph"], ["order", "friday", "engrav"]], due: ["friday"],
                       line: "order the trophies by Friday"),
            Commitment(owner: nil, keys: [["pizza", "mill lane", "food"], ["phone", "call", "ring", "monday"]],
                       due: ["monday"], line: "I phone them on Monday"),
            Commitment(owner: "You", keys: [["invit"], ["send", "tomorrow", "email", "post", "deliver"]], due: ["tomorrow"],
                       line: "send the invitations"),
            Commitment(owner: "Them", keys: [["game"], ["run", "organis", "organiz", "lead"]], line: "I can run the games"),
            Commitment(owner: "Them", keys: [["collect"]], due: ["saturday", "training"], line: "collect the money"),
            Commitment(owner: "You", keys: [["first aid"]], line: "bring the first aid kit"),
        ],
        decisions: [
            Decision(keys: [["22", "twenty second"]], line: "Sunday the twenty second it is"),
            Decision(keys: [["pizza"]], line: "Agreed, pizza from Mill Lane"),
            Decision(keys: [["plastic"]], line: "cheaper plastic trophies"),
            Decision(keys: [["bouncy", "castle"]], line: "No bouncy castle this year"),
            Decision(keys: [["coach", "gift"]], line: "Everyone chips in five pounds"),
        ],
        notDecisions: [[["music", "playlist"]], [["photo"]], [["clubhouse", "venue"]]])
}
