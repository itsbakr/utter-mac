import Foundation
import Synchronization
import Testing
@testable import UtterCore

/// Live Groq checks of the summary prompts (opt-in, UTTER_LIVE_TESTS=1) on a synthetic 12 minute call that plans a
/// bike repair day: two part maps (on gpt-oss-120b while it has room, else gpt-oss-20b), a reduce on gpt-oss-120b, a
/// title on gpt-oss-20b and one JSON-mode check, at most 10 calls in all. Never the dictation model; the first 429
/// stops every further call.
@Suite(.serialized) struct SummaryLiveTests {
    /// The suite's calls, shared by both tests: how many, and each one's model, finish reason and token counts.
    private static let budget = Mutex((calls: 0, stopped: false, log: [String]()))
    private static let cap = 10

    /// Sends a gpt-oss call while the budget lasts, counting it; refuses everything after a 429.
    private struct Counted: ChatService {
        let client: GroqClient

        func complete(_ request: ChatRequest) async throws -> ChatResponse {
            let allowed = SummaryLiveTests.budget.withLock { budget -> Bool in
                guard !budget.stopped, budget.calls < SummaryLiveTests.cap,
                      GroqEndpoint.meetingChatModels.contains(request.model) else { return false }
                budget.calls += 1
                return true
            }
            guard allowed else { throw GroqError.badRequest(status: 0, message: "live call refused: budget or 429") }
            do {
                let response = try await client.complete(request)
                let usage = response.usage.map { "\($0.promptTokens) in, \($0.completionTokens) out" } ?? "no usage"
                SummaryLiveTests.budget.withLock {
                    $0.log.append("\(request.model) cap \(request.maxCompletionTokens): \(response.finishReason ?? "nil"), \(usage)")
                }
                return response
            } catch GroqError.rateLimited {
                SummaryLiveTests.budget.withLock {
                    $0.stopped = true
                    $0.log.append("\(request.model): 429, stopped")
                }
                throw GroqError.badRequest(status: 429, message: "stopped at the first 429")
            } catch {
                SummaryLiveTests.budget.withLock { $0.log.append("\(request.model): \(error)") }
                throw error
            }
        }
    }

    /// The calls so far, for the test log (no text of any prompt or answer).
    private static func report(_ test: String) {
        let (calls, log) = budget.withLock { ($0.calls, $0.log) }
        print("SummaryLiveTests after \(test): \(calls) calls\n  " + log.joined(separator: "\n  "))
    }

    /// Made-up people and plans: You and Ana, who chairs the volunteers. Nothing here is in the prompts' examples.
    static let script = [
        "Hi, thanks for joining. Shall we plan the bike repair day at the community centre?",
        "Yes, let's settle the date first, then the hall, the tools and the posters.",
        "Most volunteers can do Saturday the twenty fourth of May.",
        "That works for me. Ten until three, like last year?",
        "Ten until three is fine. So we agree on the twenty fourth, ten until three.",
        "Good. I'll book the main hall at the community centre by Friday.",
        "Thanks. The hall costs forty pounds for the day, right?",
        "Forty five now, they raised it in January.",
        "Still fine for the budget. Next, tools. Our track pump is broken.",
        "We also need tyre levers and a few spare inner tubes.",
        "I'll ask the bike shop on Mill Road for spare tubes this week.",
        "Great. They gave us a discount last time.",
        "If they cannot help, we buy a new pump online.",
        "Let's decide on the pump once we hear from the shop.",
        "Okay. Posters next. Who can design one?",
        "Ben is good with posters, I'll ask him tomorrow.",
        "Perfect. We should put them up two weeks before.",
        "The library and the school gate are the best spots.",
        "Agreed. What about safety checks for children's bikes?",
        "We need someone trained for brakes. Maybe the cycling club.",
        "I can email the cycling club about a volunteer mechanic.",
        "Please do. Ask if they can bring a repair stand too.",
        "Will do. How many bikes can we handle in a day?",
        "With four volunteers, maybe thirty bikes.",
        "Then people should book a slot online.",
        "Let me set up a simple booking form tonight.",
        "Lovely. Do we have insurance for the day?",
        "I'm not sure the centre's insurance covers repairs.",
        "We need to check that before we advertise.",
        "Let's keep that as an open question for now.",
        "Fine. I will draft the volunteer rota once the club replies.",
        "Sounds good. Anything else for today?",
        "Only that we meet again on the twelfth of May.",
        "Great, I'll send the notes to everyone tonight.",
        "Thanks, talk soon.",
        "Bye for now.",
    ]

    /// Ana on the call side (renamed), You on the microphone, a line every 20 s.
    static func lines(_ id: MeetingID) -> [TranscriptSegment] {
        script.enumerated().map { index, text in
            let track: Track = index.isMultiple(of: 2) ? .them : .me
            var line = MeetingSamples.segment(id, track, index * 20_000, index * 20_000 + 15_000, text)
            if track == .them { line.speaker = "Ana" }
            return line
        }
    }

    @Test(.enabled(if: LiveKey.enabled)) func liveSummaryOfASyntheticMeeting() async throws {
        defer { Self.report("the summary") }
        let key = try #require(LiveKey.groq())
        let store = InMemoryMeetingStore()
        let quota = QuotaTracker()
        let scheduler = LLMScheduler(chat: Counted(client: GroqClient(apiKey: { key })), quota: quota, jobs: store)
        let engine = SummaryEngine(store: store, scheduler: scheduler)
        let id = MeetingID()
        await store.insertMeeting(MeetingRecord(id: id, title: "Meeting on 8 Dec at 9:00", startedAt: MeetingSamples.start,
                                                recordedMs: 12 * 60_000, state: .transcribing, source: .menu))
        let lines = Self.lines(id)
        for track in Track.allCases {
            try await SummaryEngineGarden.add(store, id, track, lines.filter { $0.track == track })
        }

        let doc = try await engine.finish(id)
        #expect(!doc.tldr.isEmpty && !doc.topics.isEmpty)
        let starts = Set(lines.map(\.startMs))
        let cites = doc.topics.flatMap(\.bullets).flatMap(\.cites) + doc.decisions.flatMap(\.cites)
        #expect(!cites.isEmpty && cites.allSatisfy { starts.contains($0.ms) })
        let markdown = try #require(await store.artifacts(meetingID: id, kind: .summary).last?.markdown)
        #expect(!markdown.contains("\u{2014}") && !markdown.contains("\u{2013}"))
        // Nothing comes from the prompts' own examples.
        #expect(!markdown.lowercased().contains("seed tray") && !markdown.lowercased().contains("spring planting"))

        let items = await store.actionItems(meetingID: id)
        #expect(items.count >= 2)
        #expect(items.contains { $0.verified })
        // An owner, Them included, needs a quote said near its time.
        #expect(items.allSatisfy { $0.owner == nil || $0.verified })
        let hall = items.first { $0.text.lowercased().contains("hall") }
        #expect(hall != nil)
        if let hall, hall.verified { #expect(hall.owner == "You") }

        let meeting = try #require(await store.meetings[id])
        #expect(meeting.titleSource == .auto && meeting.state == .ready)
        #expect(!meeting.title.isEmpty && meeting.title.count <= 60 && meeting.title != "Meeting on 8 Dec at 9:00")
        #expect(await store.artifacts(meetingID: id, kind: .part).count == 2)
        let small = await quota.chatUsage(model: GroqEndpoint.meetingSmallModel, at: Date())
        let large = await quota.chatUsage(model: GroqEndpoint.meetingLargeModel, at: Date())
        #expect(small.requestsToday >= 1 && large.requestsToday >= 1 && small.requestsToday + large.requestsToday >= 4)
        // The meeting is made up, so the result can go in the log for a person to read.
        print("SummaryLiveTests title: \(meeting.title)\n" + SummaryMarkdown.render(doc, items: items))
    }

    @Test(.enabled(if: LiveKey.enabled)) func liveJSONModeAnswersOneObjectWithoutReasoning() async throws {
        defer { Self.report("the JSON-mode check") }
        let key = try #require(LiveKey.groq())
        let prompt = try MeetingPrompts.load(MeetingPrompts.partSummary)
        let lines = Self.lines(MeetingID()).prefix(8).map(MeetingTranscriptText.line).joined(separator: "\n")
        let user = MeetingPromptText.wrap("meeting", "Part: 0:00 to 2:35") + "\n\n"
            + MeetingPromptText.wrap("transcript", lines)
        let response = try await Counted(client: GroqClient(apiKey: { key })).complete(.meeting(
            model: GroqEndpoint.meetingLargeModel, system: prompt.text, user: user,
            maxCompletionTokens: SummaryEngine.partCompletionTokens, timeout: 40))
        #expect(response.finishReason == "stop")
        #expect(response.text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{"))
        let data = try #require(MeetingLLMOutput.jsonObject(response.text))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["topics"] is [Any] && object["actions"] is [Any])
        #expect((response.usage?.promptTokens ?? 0) > 0)
    }
}
