import Foundation
import Synchronization
import Testing
@testable import UtterCore

/// A scripted Groq chat for the scheduler and summary tests: records every request with the clock's time and its
/// estimate (input plus cap), and answers through `reply`.
final class LLMSchedulerStubChat: ChatService, Sendable {
    struct Sent: Sendable {
        var request: ChatRequest
        var at: Date
        /// What the call counts in its model's minute: estimated input plus `max_completion_tokens`.
        var estimate: Int
        /// The usage its answer reported; nil until it came, or when the call failed.
        var used: Int?
        /// The work key, for requests made by `LLMSchedulerTests.call` (it travels as the system text).
        var key: String { request.system }
    }

    typealias Reply = @Sendable (ChatRequest, Int) async throws -> ChatResponse

    private let clock: any MeetingClock
    private let reply: Reply
    private let log = Mutex<[Sent]>([])

    init(clock: any MeetingClock,
         reply: @escaping Reply = { request, _ in LLMSchedulerStubChat.answer(request, text: "{}") }) {
        self.clock = clock
        self.reply = reply
    }

    var sent: [Sent] { log.withLock { $0 } }

    func complete(_ request: ChatRequest) async throws -> ChatResponse {
        let entry = Sent(request: request, at: clock.now(),
                         estimate: Self.inputTokens(request) + request.maxCompletionTokens)
        let index = log.withLock { log in
            log.append(entry)
            return log.count - 1
        }
        let response = try await reply(request, index)
        log.withLock { $0[index].used = response.usage?.totalTokens }
        return response
    }

    /// The input the scheduler counted: the number in `user` for the scheduler tests' calls, else the estimate of
    /// system plus user, as the summary engine counts it.
    static func inputTokens(_ request: ChatRequest) -> Int {
        Int(request.user) ?? PromptBuilder.estimateTokens(request.system) + PromptBuilder.estimateTokens(request.user)
    }

    /// An answer whose usage is the whole estimate, the most a call can count.
    static func answer(_ request: ChatRequest, text: String, finishReason: String = "stop", usage: TokenUsage? = nil,
                       rateLimit: RateLimitSnapshot? = nil) -> ChatResponse {
        ChatResponse(text: text, finishReason: finishReason,
                     usage: usage ?? TokenUsage(promptTokens: inputTokens(request),
                                                completionTokens: request.maxCompletionTokens),
                     latency: 0.1, model: request.model, rateLimit: rateLimit)
    }
}

/// A switch a scripted answer waits on.
final class LLMSchedulerGate: Sendable {
    private let state = Mutex<(open: Bool, waiting: [CheckedContinuation<Void, Never>])>((false, []))

    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resume = state.withLock { state -> Bool in
                if state.open { return true }
                state.waiting.append(continuation)
                return false
            }
            if resume { continuation.resume() }
        }
    }

    func open() {
        let waiting = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.open = true
            defer { state.waiting = [] }
            return state.waiting
        }
        for continuation in waiting { continuation.resume() }
    }

    var waiters: Int { state.withLock { $0.waiting.count } }
}

/// Keys a scheduler reported waiting for, through `perform(_:onWait:)`.
final class LLMSchedulerWaitLog: Sendable {
    private let entries = Mutex<[(key: String, until: Date?)]>([])

    func record(_ key: String) -> @Sendable (Date?) -> Void {
        { until in self.entries.withLock { $0.append((key, until)) } }
    }

    func waited(_ key: String) -> Bool { entries.withLock { $0.contains { $0.key == key && $0.until != nil } } }
    func last(_ key: String) -> Date?? { entries.withLock { $0.last { $0.key == key }.map(\.until) } }
}

@Suite struct LLMSchedulerTests {
    static let small = GroqEndpoint.meetingSmallModel
    static let large = GroqEndpoint.meetingLargeModel

    /// A call that counts `input` estimated tokens plus `completion`; the key travels as the system text so the
    /// scripted chat can tell calls apart.
    static func call(_ key: String, model: String = small, priority: LLMPriority = .partMap, input: Int,
                     completion: Int = 1_000) -> LLMCall {
        LLMCall(key: key, meetingID: nil, priority: priority,
                request: .meeting(model: model, system: key, user: String(input), maxCompletionTokens: completion,
                                  timeout: 30),
                estimatedInputTokens: input)
    }

    private struct Setup {
        let clock: ManualMeetingClock
        let store: InMemoryMeetingStore
        let quota: QuotaTracker
        let chat: LLMSchedulerStubChat
        let scheduler: LLMScheduler

        init(limits: QuotaLimits = .freePlan, reply: LLMSchedulerStubChat.Reply? = nil) {
            let clock = ManualMeetingClock()
            let store = InMemoryMeetingStore()
            let quota = QuotaTracker()
            let chat = reply.map { LLMSchedulerStubChat(clock: clock, reply: $0) } ?? LLMSchedulerStubChat(clock: clock)
            self.clock = clock
            self.store = store
            self.quota = quota
            self.chat = chat
            scheduler = LLMScheduler(chat: chat, quota: quota, jobs: store, clock: clock, limits: limits)
        }

        var start: Date { MeetingSamples.start }
    }

    /// Lets queued work run up to its next wait.
    private static func settle() async {
        for _ in 0..<200 { await Task.yield() }
    }

    /// Yields until `condition` holds, at most about 10,000 times.
    private static func eventually(_ condition: () async -> Bool) async -> Bool {
        for _ in 0..<10_000 {
            if await condition() { return true }
            await Task.yield()
        }
        return await condition()
    }

    // MARK: - Refusals

    @Test func refusesQwenAndAnyOtherModel() async throws {
        let setup = Setup()
        for model in [GroqEndpoint.cleanupModel, "llama-3.3-70b-versatile"] {
            await #expect(throws: LLMSchedulerError.modelNotAllowed(model)) {
                try await setup.scheduler.perform(Self.call("m/part/0", model: model, input: 500))
            }
        }
        #expect(setup.chat.sent.isEmpty)
        #expect(await setup.store.jobRows.isEmpty)
    }

    @Test func refusesCallsThatCanNeverFitAMinute() async throws {
        let setup = Setup()
        await #expect(throws: LLMSchedulerError.tooLarge(tokens: 6_301)) {
            try await setup.scheduler.perform(Self.call("m/summary", input: 6_001, completion: 300))
        }
        await #expect(throws: LLMSchedulerError.tooLarge(tokens: 7_201)) {
            try await setup.scheduler.perform(Self.call("m/summary", input: 5_401, completion: 1_800))
        }
        _ = try await setup.scheduler.perform(Self.call("m/summary", input: 5_400, completion: 1_800))
        #expect(setup.chat.sent.count == 1)
    }

    // MARK: - The rolling minute

    @Test func sendsAtOnceRecordsUsageAndForgetsTheJob() async throws {
        let setup = Setup()
        let response = try await setup.scheduler.perform(Self.call("m/part/0", input: 3_000))
        #expect(response.text == "{}")
        let usage = await setup.quota.chatUsage(model: Self.small, at: setup.clock.now())
        #expect(usage.requestsToday == 1 && usage.tokensToday == 4_000 && usage.tokensLastMinute == 4_000)
        #expect(await setup.store.jobRows.isEmpty)
        #expect(await setup.scheduler.state() == LLMSchedulerState())
    }

    @Test func waitsForTheRollingMinute() async throws {
        let setup = Setup()
        _ = try await setup.scheduler.perform(Self.call("m/part/0", input: 4_000))
        let second = Task { try await setup.scheduler.perform(Self.call("m/part/1", input: 4_000)) }
        #expect(await setup.clock.waitForSleepers(1))
        #expect(setup.chat.sent.count == 1)
        #expect(await setup.scheduler.state().waitingUntil == setup.start.addingTimeInterval(60))
        // The other model has its own minute.
        _ = try await setup.scheduler.perform(Self.call("m/summary", model: Self.large, input: 4_000))
        #expect(setup.chat.sent.count == 2)
        setup.clock.advance(by: 59)
        await Self.settle()
        #expect(setup.chat.sent.count == 2)
        setup.clock.advance(by: 1)
        _ = try await second.value
        #expect(setup.chat.sent.map(\.key) == ["m/part/0", "m/summary", "m/part/1"])
        #expect(setup.chat.sent[2].at == setup.start.addingTimeInterval(60))
    }

    @Test func newLimitsRejectAQueuedCallThatCanNoLongerFit() async throws {
        let setup = Setup()
        _ = try await setup.scheduler.perform(Self.call("sent", input: 4_000))
        let queued = Task { try await setup.scheduler.perform(Self.call("queued", input: 4_000)) }
        defer { queued.cancel() }
        try #require(await Self.eventually { await setup.scheduler.state().waitingUntil != nil })

        var limits = QuotaLimits.freePlan
        limits.chatTokensPerMinute = 3_000
        await setup.scheduler.update(limits: limits)

        await #expect(throws: LLMSchedulerError.tooLarge(tokens: 5_000)) { try await queued.value }
        #expect(setup.chat.sent.map(\.key) == ["sent"])
    }

    @Test func aJobDeletedDuringAFailedCallStaysDeleted() async throws {
        let gate = LLMSchedulerGate()
        let setup = Setup { _, _ in
            await gate.wait()
            throw GroqError.offline
        }
        defer { gate.open() }
        let call = Task { try await setup.scheduler.perform(Self.call("removed", input: 500)) }
        try #require(await Self.eventually { gate.waiters == 1 })
        #expect(await setup.store.job(key: "removed")?.status == .running)
        await setup.store.deleteJob(key: "removed")
        gate.open()

        await #expect(throws: GroqError.offline) { try await call.value }
        #expect(await setup.store.job(key: "removed") == nil)
    }

    @Test func realUsageFreesTheRestOfTheMinute() async throws {
        let setup = Setup { request, _ in
            LLMSchedulerStubChat.answer(request, text: "{}", usage: TokenUsage(promptTokens: 800, completionTokens: 200))
        }
        _ = try await setup.scheduler.perform(Self.call("m/part/0", input: 5_000))
        // 1,000 used plus 6,000 estimated fits under 7,200 at once.
        _ = try await setup.scheduler.perform(Self.call("m/part/1", input: 5_000))
        #expect(setup.chat.sent.count == 2)
        #expect(setup.clock.sleeperCount == 0)
    }

    @Test func freshRateLimitHeadersHoldCallsBack() async throws {
        let setup = Setup { request, index in
            // Groq says 2,000 of 8,000 tokens are left, refilling in 48 s.
            let snapshot = RateLimitSnapshot(limitTokens: 8_000, remainingTokens: 2_000, resetTokens: 48,
                                             receivedAt: MeetingSamples.start)
            return LLMSchedulerStubChat.answer(request, text: "{}",
                                               usage: TokenUsage(promptTokens: 800, completionTokens: 200),
                                               rateLimit: index == 0 ? snapshot : nil)
        }
        _ = try await setup.scheduler.perform(Self.call("m/part/0", input: 1_000))
        // 4,200 more plus a tenth of the limit needs 5,000 in the bucket: halfway to full, 24 s.
        let second = Task { try await setup.scheduler.perform(Self.call("m/part/1", input: 3_200)) }
        #expect(await setup.clock.waitForSleepers(1))
        #expect(await setup.scheduler.state().waitingUntil == setup.start.addingTimeInterval(24))
        setup.clock.advance(by: 23)
        await Self.settle()
        #expect(setup.chat.sent.count == 1)
        setup.clock.advance(by: 1)
        _ = try await second.value
        #expect(setup.chat.sent.count == 2)
    }

    @Test func keepsUnderTheRequestsOfAMinute() async throws {
        var limits = QuotaLimits()
        limits.chatRequestsPerMinute = 2
        let setup = Setup(limits: limits)
        _ = try await setup.scheduler.perform(Self.call("m/title/a", input: 100, completion: 100))
        setup.clock.advance(by: 10)
        _ = try await setup.scheduler.perform(Self.call("m/title/b", input: 100, completion: 100))
        let third = Task { try await setup.scheduler.perform(Self.call("m/title/c", input: 100, completion: 100)) }
        #expect(await setup.clock.waitForSleepers(1))
        #expect(await setup.scheduler.state().waitingUntil == setup.start.addingTimeInterval(60))
        setup.clock.advance(by: 50)
        _ = try await third.value
        #expect(setup.chat.sent.count == 3)
    }

    // MARK: - Priority

    @Test func foregroundGoesFirstAndHoldsBackLowerWork() async throws {
        let setup = Setup()
        let waits = LLMSchedulerWaitLog()
        _ = try await setup.scheduler.perform(Self.call("m/part/0", input: 6_000))
        let background = Task {
            try await setup.scheduler.perform(Self.call("m/part/1", input: 4_000), onWait: waits.record("m/part/1"))
        }
        #expect(await Self.eventually { waits.waited("m/part/1") })
        let foreground = Task {
            try await setup.scheduler.perform(Self.call("m/ask/1", priority: .foreground, input: 4_000),
                                              onWait: waits.record("m/ask/1"))
        }
        #expect(await Self.eventually { waits.waited("m/ask/1") })
        setup.clock.advance(by: 60)
        _ = try await foreground.value
        // The foreground call took the minute; the part map, queued first, waits for the next one.
        #expect(setup.chat.sent.map(\.key) == ["m/part/0", "m/ask/1"])
        #expect(await setup.clock.waitForSleepers(1))
        setup.clock.advance(by: 60)
        _ = try await background.value
        #expect(setup.chat.sent.map(\.key) == ["m/part/0", "m/ask/1", "m/part/1"])
        #expect(waits.last("m/part/1") == .some(nil))
    }

    @Test func aRunningCallIsNeverCancelled() async throws {
        let gate = LLMSchedulerGate()
        let cancelled = Mutex<Bool?>(nil)
        let setup = Setup { request, _ in
            if request.system == "m/part/0" {
                await gate.wait()
                cancelled.withLock { $0 = Task.isCancelled }
            }
            return LLMSchedulerStubChat.answer(request, text: request.system)
        }
        let background = Task { try await setup.scheduler.perform(Self.call("m/part/0", input: 2_000)) }
        #expect(await Self.eventually { gate.waiters == 1 })
        #expect(await setup.scheduler.state().running == ["m/part/0"])
        let answer = try await setup.scheduler.perform(Self.call("m/ask/1", priority: .foreground, input: 2_000))
        #expect(answer.text == "m/ask/1")
        #expect(await setup.scheduler.state().running == ["m/part/0"])
        gate.open()
        #expect(try await background.value.text == "m/part/0")
        #expect(cancelled.withLock { $0 } == false)
        #expect(await setup.scheduler.state().running.isEmpty)
    }

    @Test func cancellingAWaitingCallLetsTheNextStart() async throws {
        let setup = Setup()
        let waits = LLMSchedulerWaitLog()
        _ = try await setup.scheduler.perform(Self.call("m/part/0", input: 4_000))
        let ask = Task {
            try await setup.scheduler.perform(Self.call("m/ask/1", priority: .foreground, input: 4_000),
                                              onWait: waits.record("m/ask/1"))
        }
        #expect(await Self.eventually { waits.waited("m/ask/1") })
        // A small title call would fit, but the waiting foreground call comes first.
        let title = Task {
            try await setup.scheduler.perform(Self.call("m/title", priority: .title, input: 500, completion: 300),
                                              onWait: waits.record("m/title"))
        }
        #expect(await Self.eventually { waits.waited("m/title") })
        #expect(setup.chat.sent.count == 1)
        ask.cancel()
        await #expect(throws: CancellationError.self) { try await ask.value }
        _ = try await title.value
        #expect(setup.chat.sent.map(\.key) == ["m/part/0", "m/title"])
        #expect(await setup.store.jobRows["m/ask/1"]?.status == .pending)
    }

    // MARK: - Errors and durable jobs

    @Test func a429AlsoPausesTheNextQueuedCall() async throws {
        let gate = LLMSchedulerGate()
        let setup = Setup { request, index in
            if index == 0 {
                await gate.wait()
                throw GroqError.rateLimited(retryAfter: 20)
            }
            return LLMSchedulerStubChat.answer(request, text: "ok",
                                               usage: TokenUsage(promptTokens: 100, completionTokens: 20))
        }
        let first = Task { try await setup.scheduler.perform(Self.call("m/part/0", input: 5_000)) }
        #expect(await Self.eventually { gate.waiters == 1 })
        let second = Task {
            try await setup.scheduler.perform(Self.call("m/ask/1", priority: .foreground, input: 1_000))
        }
        #expect(await setup.clock.waitForSleepers(1))
        gate.open()
        let deadline = setup.start.addingTimeInterval(20)
        #expect(await Self.eventually { await setup.scheduler.state().waitingUntil == deadline })
        #expect(setup.chat.sent.count == 1)
        setup.clock.advance(by: 20)
        _ = try await first.value
        _ = try await second.value
        #expect(setup.chat.sent.map(\.at) == [setup.start, deadline, deadline])
    }

    @Test func rateLimitWaitsForRetryAfterThenTriesAgain() async throws {
        let setup = Setup { request, index in
            if index == 0 { throw GroqError.rateLimited(retryAfter: 20) }
            return LLMSchedulerStubChat.answer(request, text: "ok")
        }
        let task = Task { try await setup.scheduler.perform(Self.call("m/part/0", input: 1_000)) }
        #expect(await setup.clock.waitForSleepers(1))
        #expect(setup.chat.sent.count == 1)
        #expect(await setup.quota.cooldownRemaining(model: Self.small, at: setup.clock.now()) == 20)
        #expect(await setup.scheduler.state().waitingUntil == setup.start.addingTimeInterval(20))
        let job = await setup.store.jobRows["m/part/0"]
        #expect(job?.status == .pending && job?.notBefore == setup.start.addingTimeInterval(20) && job?.kind == "part")
        setup.clock.advance(by: 19)
        await Self.settle()
        #expect(setup.chat.sent.count == 1)
        setup.clock.advance(by: 1)
        #expect(try await task.value.text == "ok")
        #expect(setup.chat.sent.count == 2)
        #expect(await setup.store.jobRows.isEmpty)
    }

    @Test func aForegroundCallGivesUpOnALongRateLimit() async throws {
        let setup = Setup { _, _ in throw GroqError.rateLimited(retryAfter: 600) }
        await #expect(throws: GroqError.rateLimited(retryAfter: 600)) {
            try await setup.scheduler.perform(Self.call("m/ask/1", priority: .foreground, input: 1_000))
        }
        // The cooldown also turns the next foreground call away at once.
        await #expect(throws: GroqError.self) {
            try await setup.scheduler.perform(Self.call("m/ask/2", priority: .foreground, input: 1_000))
        }
        #expect(setup.chat.sent.count == 1)
        #expect(await setup.store.jobRows["m/ask/1"]?.status == .pending)
    }

    @Test func backgroundStopsAtTheDailyShareForegroundContinues() async throws {
        let setup = Setup()
        await setup.quota.recordChat(model: Self.small, usage: TokenUsage(promptTokens: 168_000, completionTokens: 0),
                                     rateLimit: nil, at: setup.clock.now())
        // 168,000 plus 3,000 is over 85% of 200,000.
        await #expect(throws: LLMSchedulerError.dailyBudget(model: Self.small)) {
            try await setup.scheduler.perform(Self.call("m/part/0", input: 2_000))
        }
        _ = try await setup.scheduler.perform(Self.call("m/ask/1", priority: .foreground, input: 2_000))
        await #expect(throws: LLMSchedulerError.dailyBudget(model: Self.small)) {
            try await setup.scheduler.perform(Self.call("m/title", priority: .title, input: 400, completion: 300))
        }
        // The other model's day is its own.
        _ = try await setup.scheduler.perform(Self.call("m/summary", model: Self.large, priority: .finalSummary,
                                                        input: 2_000))
        #expect(setup.chat.sent.map(\.key) == ["m/ask/1", "m/summary"])
        // Foreground work stops only at the whole day.
        await setup.quota.recordChat(model: Self.small, usage: TokenUsage(promptTokens: 28_000, completionTokens: 0),
                                     rateLimit: nil, at: setup.clock.now())
        await #expect(throws: LLMSchedulerError.dailyBudget(model: Self.small)) {
            try await setup.scheduler.perform(Self.call("m/ask/2", priority: .foreground, input: 1_000))
        }
    }

    @Test func depletedOrganizationBudgetLeavesTheLastCallsForAsk() async throws {
        let setup = Setup()
        let low = RateLimitSnapshot(limitRequests: 100, remainingRequests: 15, resetRequests: 85 * 864,
                                    receivedAt: setup.clock.now())
        await setup.quota.recordChat(model: Self.small, usage: nil, rateLimit: low, at: setup.clock.now())
        await #expect(throws: LLMSchedulerError.dailyBudget(model: Self.small)) {
            try await setup.scheduler.perform(Self.call("m/title", priority: .title, input: 400))
        }
        _ = try await setup.scheduler.perform(Self.call("m/ask/1", priority: .foreground, input: 500))
        #expect(setup.chat.sent.map(\.key) == ["m/ask/1"])
    }

    @Test func lastOrganizationRequestIsReservedWhileSendingAndCountedAfterTheReply() async throws {
        let gate = LLMSchedulerGate()
        let setup = Setup { request, index in
            if index == 0 { await gate.wait() }
            let spent = RateLimitSnapshot(limitRequests: 100, remainingRequests: 0, resetRequests: 86_400,
                                          receivedAt: MeetingSamples.start)
            return LLMSchedulerStubChat.answer(request, text: "ok", rateLimit: spent)
        }
        let last = RateLimitSnapshot(limitRequests: 100, remainingRequests: 1, resetRequests: 99 * 864,
                                     receivedAt: setup.start)
        await setup.quota.recordChat(model: Self.small, usage: nil, rateLimit: last, at: setup.start)
        let first = Task {
            try await setup.scheduler.perform(Self.call("m/ask/1", priority: .foreground, input: 500))
        }
        #expect(await Self.eventually { gate.waiters == 1 })
        await #expect(throws: LLMSchedulerError.dailyBudget(model: Self.small)) {
            try await setup.scheduler.perform(Self.call("m/ask/2", priority: .foreground, input: 500))
        }
        gate.open()
        _ = try await first.value
        await #expect(throws: LLMSchedulerError.dailyBudget(model: Self.small)) {
            try await setup.scheduler.perform(Self.call("m/ask/3", priority: .foreground, input: 500))
        }
        #expect(setup.chat.sent.map(\.key) == ["m/ask/1"])
    }

    @Test func aWaitingBackgroundCallStopsWhenTheDayRunsOut() async throws {
        let setup = Setup()
        await setup.quota.recordChat(model: Self.small, usage: TokenUsage(promptTokens: 161_500, completionTokens: 0),
                                     rateLimit: nil, at: setup.clock.now())
        _ = try await setup.scheduler.perform(Self.call("m/ask/1", priority: .foreground, input: 5_000))
        // 169,500 with the part map fits 85% of the day, so it waits for the minute.
        let waits = LLMSchedulerWaitLog()
        let background = Task {
            try await setup.scheduler.perform(Self.call("m/part/0", input: 1_000), onWait: waits.record("m/part/0"))
        }
        #expect(await Self.eventually { waits.waited("m/part/0") })
        // A small question fits the minute and goes first; with it the part map no longer fits the day's share.
        _ = try await setup.scheduler.perform(Self.call("m/ask/2", priority: .foreground, input: 500, completion: 500))
        await #expect(throws: LLMSchedulerError.dailyBudget(model: Self.small)) { try await background.value }
        #expect(setup.chat.sent.map(\.key) == ["m/ask/1", "m/ask/2"])
        #expect(await setup.store.jobRows["m/part/0"]?.status == .pending)
    }

    @Test func transientErrorsBackOffAndAttemptsSurviveANewScheduler() async throws {
        let setup = Setup { _, _ in throw GroqError.server(status: 503) }
        let first = Task { try await setup.scheduler.perform(Self.call("m/summary", input: 1_000)) }
        #expect(await setup.clock.waitForSleepers(1))
        #expect(setup.chat.sent.count == 1)
        setup.clock.advance(by: 5)
        #expect(await Self.eventually { setup.chat.sent.count == 2 })
        #expect(await setup.clock.waitForSleepers(1))
        setup.clock.advance(by: 15)
        await #expect(throws: GroqError.server(status: 503)) { try await first.value }
        #expect(setup.chat.sent.count == 3)
        let failed = try #require(await setup.store.jobRows["m/summary"])
        #expect(failed.status == .failed && failed.attempts == 3)
        #expect(failed.notBefore == setup.clock.now().addingTimeInterval(45))

        // A relaunch: a new scheduler over the same jobs keeps the backoff.
        let chat = LLMSchedulerStubChat(clock: setup.clock)
        let relaunched = LLMScheduler(chat: chat, quota: setup.quota, jobs: setup.store, clock: setup.clock)
        let second = Task { try await relaunched.perform(Self.call("m/summary", input: 1_000)) }
        #expect(await setup.clock.waitForSleepers(1))
        #expect(chat.sent.isEmpty)
        #expect(await setup.store.jobRows["m/summary"]?.attempts == 3)
        setup.clock.advance(by: 45)
        _ = try await second.value
        #expect(chat.sent.count == 1)
        #expect(await setup.store.jobRows.isEmpty)
    }

    @Test func offlineFailsAtOnceAndKeepsTheJobPending() async throws {
        let setup = Setup { _, _ in throw GroqError.offline }
        await #expect(throws: GroqError.offline) {
            try await setup.scheduler.perform(Self.call("m/part/2", input: 1_000))
        }
        let job = await setup.store.jobRows["m/part/2"]
        #expect(job?.status == .pending && job?.attempts == 0)
        // Nothing was sent, so nothing counts in the minute.
        _ = try? await setup.scheduler.perform(Self.call("m/part/3", input: 6_000))
        #expect(setup.clock.sleeperCount == 0)
    }

    // MARK: - Cut-off answers

    @Test func lengthTriesOnceMoreWithAHigherCapWhenTheMinuteAllows() async throws {
        let setup = Setup { request, index in
            LLMSchedulerStubChat.answer(request, text: "{", finishReason: index == 0 ? "length" : "stop")
        }
        let response = try await setup.scheduler.perform(Self.call("m/part/0", input: 2_000))
        #expect(response.finishReason == "stop")
        #expect(setup.chat.sent.map(\.request.maxCompletionTokens) == [1_000, 2_000])
    }

    @Test func lengthIsLeftToTheCallerWhenTheMinuteIsFull() async throws {
        let setup = Setup { request, _ in LLMSchedulerStubChat.answer(request, text: "{", finishReason: "length") }
        let response = try await setup.scheduler.perform(Self.call("m/part/0", input: 4_000))
        #expect(response.finishReason == "length")
        #expect(setup.chat.sent.count == 1)
        // Only once: a second cut-off answer is returned as it is.
        setup.clock.advance(by: 60)
        let again = try await setup.scheduler.perform(Self.call("m/part/1", input: 1_000))
        #expect(again.finishReason == "length")
        #expect(setup.chat.sent.map(\.request.maxCompletionTokens) == [1_000, 1_000, 2_000])
    }

    // MARK: - State

    @Test func changesShowRunningAndWaiting() async throws {
        let gate = LLMSchedulerGate()
        let setup = Setup { request, _ in
            if request.system == "m/part/0" { await gate.wait() }
            return LLMSchedulerStubChat.answer(request, text: "{}")
        }
        var changes = setup.scheduler.changes.makeAsyncIterator()
        let minute = setup.start.addingTimeInterval(60)
        let first = Task { try await setup.scheduler.perform(Self.call("m/part/0", input: 4_000)) }
        let sending = await changes.next()
        #expect(sending == LLMSchedulerState(running: ["m/part/0"]))
        let second = Task { try await setup.scheduler.perform(Self.call("m/part/1", input: 4_000)) }
        let queued = await changes.next()
        #expect(queued == LLMSchedulerState(running: ["m/part/0"], waitingUntil: minute))
        gate.open()
        _ = try await first.value
        let waiting = await changes.next()
        #expect(waiting == LLMSchedulerState(running: [], waitingUntil: minute))
        setup.clock.advance(by: 60)
        _ = try await second.value
        let next = await changes.next()
        #expect(next == LLMSchedulerState(running: ["m/part/1"]))
        let idle = await changes.next()
        #expect(idle == LLMSchedulerState())
    }

    // MARK: - Maps on the large model

    @Test func mapsAskedOfTheLargeModelRunThereWhileItsMinuteHasRoom() async throws {
        let setup = Setup()
        _ = try await setup.scheduler.perform(Self.call("m/part/0", model: Self.large, input: 3_000))
        // Its minute holds 4,000 of 7,200: the next map would wait, so it goes to the small model at once.
        _ = try await setup.scheduler.perform(Self.call("m/part/1", model: Self.large, input: 3_000))
        #expect(setup.chat.sent.map(\.request.model) == [Self.large, Self.small])
        #expect(setup.clock.sleeperCount == 0)
        #expect(await setup.quota.chatUsage(model: Self.small, at: setup.clock.now()).requestsToday == 1)
        // A minute later it has room again; the summary is never moved.
        setup.clock.advance(by: 60)
        _ = try await setup.scheduler.perform(Self.call("m/group/0", model: Self.large, input: 3_000))
        _ = try await setup.scheduler.perform(Self.call("m/summary", model: Self.large, priority: .finalSummary,
                                                        input: 2_000))
        #expect(setup.chat.sent.map(\.request.model) == [Self.large, Self.small, Self.large, Self.large])
    }

    @Test func mapsGoToTheSmallModelOnceTheLargeOneHasUsedHalfItsDay() async throws {
        let setup = Setup()
        await setup.quota.recordChat(model: Self.large, usage: TokenUsage(promptTokens: 96_000, completionTokens: 0),
                                     rateLimit: nil, at: setup.clock.now())
        // 96,000 plus 4,000 is half of 200,000: still room.
        _ = try await setup.scheduler.perform(Self.call("m/part/0", model: Self.large, input: 3_000))
        setup.clock.advance(by: 60)
        // 100,000 plus 4,000 is past half: the map goes to the small model; the summary and notes keep the large one.
        _ = try await setup.scheduler.perform(Self.call("m/part/1", model: Self.large, input: 3_000))
        _ = try await setup.scheduler.perform(Self.call("m/summary", model: Self.large, priority: .finalSummary,
                                                        input: 3_000))
        _ = try await setup.scheduler.perform(Self.call("m/enhance/0", model: Self.large, priority: .enhance,
                                                        input: 1_000))
        #expect(setup.chat.sent.map(\.request.model) == [Self.large, Self.small, Self.large, Self.large])
    }

    @Test func aMapGoesToTheSmallModelWhileWorkWaitsForTheLargeOne() async throws {
        let setup = Setup()
        _ = try await setup.scheduler.perform(Self.call("m/summary", model: Self.large, priority: .finalSummary,
                                                        input: 5_000))
        // 6,000 of the large model's minute is used and Ask waits for room: a map that would fit still goes to the
        // small model, neither ahead of Ask nor behind it.
        let ask = Task {
            try await setup.scheduler.perform(Self.call("m/ask/1", model: Self.large, priority: .foreground, input: 2_000))
        }
        #expect(await setup.clock.waitForSleepers(1))
        _ = try await setup.scheduler.perform(Self.call("m/part/0", model: Self.large, input: 500, completion: 500))
        #expect(setup.chat.sent.map(\.request.model) == [Self.large, Self.small])
        setup.clock.advance(by: 60)
        _ = try await ask.value
        #expect(setup.chat.sent.map(\.key) == ["m/summary", "m/part/0", "m/ask/1"])
    }

    // MARK: - A long meeting's load

    @Test func aTwoHourMeetingsCallsNeverOverfillAMinute() async throws {
        let setup = Setup()
        var calls: [LLMCall] = []
        // Maps and merges are asked of the large model, as the summary engine asks them.
        for part in 0..<12 {
            calls.append(Self.call("m/part/\(part)", model: Self.large, input: 3_500 + part * 37,
                                   completion: SummaryEngine.partCompletionTokens))
        }
        for (group, input) in [4_100, 3_900].enumerated() {
            calls.append(Self.call("m/group/\(group)", model: Self.large, input: input,
                                   completion: SummaryEngine.groupCompletionTokens))
        }
        calls.append(Self.call("m/title", priority: .title, input: 450, completion: 300))
        calls.append(Self.call("m/summary", model: Self.large, priority: .finalSummary, input: 5_300, completion: 1_800))
        for batch in 0..<7 {
            calls.append(Self.call("m/enhance/\(batch)", model: Self.large, priority: .enhance, input: 2_000,
                                   completion: 800))
        }
        for ask in 0..<3 {
            calls.append(Self.call("m/ask/\(ask)", model: Self.large, priority: .foreground, input: 5_250, completion: 900))
        }
        let tasks = calls.map { call in Task { try await setup.scheduler.perform(call) } }
        let done = LLMSchedulerTests.Counter()
        for task in tasks {
            Task {
                _ = try? await task.value
                done.add()
            }
        }
        // Every call has gone or queued before the clock moves.
        #expect(await Self.eventually {
            let waiting = await setup.store.jobRows.values.filter { $0.status == .pending }.count
            return waiting + setup.chat.sent.count == calls.count
        })
        // Moves the clock to the next start whenever nothing is in flight and the scheduler's timer is set; gives up
        // after 200,000 turns in a row with no call sent and no clock move.
        var idle = 0
        var seen = (sent: setup.chat.sent.count, now: setup.clock.now())
        while done.value < tasks.count, idle < 200_000 {
            idle += 1
            let state = await setup.scheduler.state()
            if state.running.isEmpty, let until = state.waitingUntil, setup.clock.sleeperCount > 0 {
                setup.clock.advance(by: max(0, until.timeIntervalSince(setup.clock.now())))
            }
            let now = (sent: setup.chat.sent.count, now: setup.clock.now())
            if now != seen {
                seen = now
                idle = 0
            }
            await Task.yield()
        }
        try #require(done.value == tasks.count)
        for task in tasks { _ = try await task.value }
        let sent = setup.chat.sent
        #expect(sent.count == calls.count)
        for model in GroqEndpoint.meetingChatModels {
            let onModel = sent.filter { $0.request.model == model }
            for call in onModel {
                let minute = onModel.filter { $0.at <= call.at && $0.at > call.at.addingTimeInterval(-60) }
                #expect(minute.reduce(0) { $0 + $1.estimate } <= GroqEndpoint.meetingCallTokenCeiling)
            }
        }
        // Maps the large model had no room for take the small model one a minute, 14 minutes at most; no minute is
        // left idle while work waits.
        let span = sent.map(\.at).max().map { $0.timeIntervalSince(setup.start) } ?? 0
        #expect(span <= 13 * 60)
    }

    final class Counter: Sendable {
        private let count = Mutex(0)
        func add() { count.withLock { $0 += 1 } }
        var value: Int { count.withLock { $0 } }
    }
}
