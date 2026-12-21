import Foundation

/// What the Hub's Groq card and the meeting window show of the scheduler: the work keys being sent now and, while
/// calls wait for a model's minute or a cooldown, when the next one can start.
public struct LLMSchedulerState: Sendable, Equatable {
    public var running: [String]
    public var waitingUntil: Date?

    public init(running: [String] = [], waitingUntil: Date? = nil) {
        self.running = running
        self.waitingUntil = waitingUntil
    }
}

/// Sends the Notetaker's chat calls within Groq's free plan (SPEC 14.14).
///
/// - Each model has a rolling 60 s window of the tokens its calls may use: a call counts its estimate
///   (`LLMCall.estimatedTotalTokens`) from the moment it is sent and its real `usage` once the answer is in. A call
///   starts only when the window has room for its estimate under 7,200 tokens (90% of the minute's 8,000) and under
///   the minute's requests, and when Groq's newest rate-limit headers for the model (under 60 s old, the bucket
///   refilling at its reset pace) agree.
/// - Waiting calls start in `LLMPriority` order, foreground first and oldest first within a priority; a call that
///   does not fit holds back the lower ones on its model, so a big call is never starved by small ones. Nothing ever
///   cancels or delays a call already sent.
/// - A 429 puts the model in a cooldown (`QuotaTracker.recordRateLimited`) and the call waits for its retry-after,
///   then tries again. A timeout, server or transport error tries again after a backoff (5 s, then 15 s), then
///   throws. Attempts and the next allowed time persist in `llm_jobs` under the call's key, so a relaunched app keeps
///   the backoff; a call that succeeds deletes its row, and a row deleted while its call runs (its meeting was
///   deleted) is never written back.
/// - `finish_reason == "length"` tries once more with a higher cap when the model's minute has room for it now and
///   no more urgent call waits; otherwise the cut-off answer is returned for the caller to handle.
/// - Background work (every priority but `.foreground`) stops at `backgroundDailyShare` of a model's daily tokens and
///   requests with `LLMSchedulerError.dailyBudget`; foreground work may use the rest of the day.
/// - Part maps and group merges (`.partMap`) asked of the large model run there only while it has room, one at a
///   time: with the call, at most `largeMapDailyShare` of its daily tokens and requests used, its minute free for
///   the call now and nothing waiting on it. Otherwise they go to the small model, which keeps the rest of the large
///   model's day for the summary, the notes and Ask, and spares the map a wait.
/// - Only `GroqEndpoint.meetingChatModels`: anything else, the dictation cleanup model included, is refused.
/// - `update(limits:)` takes the plan's limits from Settings while calls wait or run.
public actor LLMScheduler: LLMScheduling {
    /// A foreground call (Ask) gives up on a 429 that asks for a longer wait, so the answer card can say why.
    static let foregroundLongestWait: TimeInterval = 60
    /// Background work waits out cooldowns up to this long, then throws; the app tries again later.
    static let backgroundLongestWait: TimeInterval = 900
    /// 429s one call waits out before it gives up.
    static let rateLimitRetries = 5
    /// Extra tries after a timeout, server or transport error, for one call.
    static let transientRetries = 2
    /// The rolling window Groq's per-minute limits use.
    static let windowSeconds: TimeInterval = 60

    private struct Waiter {
        let id: UUID
        let order: Int
        let key: String
        let model: String
        let priority: LLMPriority
        let tokens: Int
        let continuation: CheckedContinuation<UUID, any Error>
        let onWait: @Sendable (Date?) -> Void
        var reported: Date?
    }

    /// A sent call in a model's window: its estimate until the answer brings the real usage.
    private struct Entry {
        let id: UUID
        let at: Date
        var tokens: Int
    }

    private struct Active {
        let id: UUID
        let key: String
        let model: String
        let tokens: Int
    }

    /// A model's use on Groq's day (UTC), from `QuotaTracker` plus answers not recorded there yet.
    private struct DayUse {
        var day: String
        var tokens: Int
        var requests: Int
    }

    private let chat: any ChatService
    private let quota: QuotaTracker
    private let jobs: any LLMJobStore
    private let clock: any MeetingClock
    private var limits: QuotaLimits
    private let backgroundDailyShare: Double
    private let largeMapDailyShare: Double
    /// Maps sent to the large model and not done yet.
    private var largeMaps = 0
    private let changesContinuation: AsyncStream<LLMSchedulerState>.Continuation

    /// Every change of `state()`, newest kept when the reader falls behind.
    public nonisolated let changes: AsyncStream<LLMSchedulerState>

    private var waiters: [Waiter] = []
    private var windows: [String: [Entry]] = [:]
    private var active: [Active] = []
    private var days: [String: DayUse] = [:]
    private var cooldowns: [String: Date] = [:]
    private var snapshots: [String: RateLimitSnapshot] = [:]
    private var timer: Task<Void, Never>?
    private var timerDeadline: Date?
    private var order = 0
    private var published = LLMSchedulerState()

    public init(chat: any ChatService, quota: QuotaTracker, jobs: any LLMJobStore,
                clock: any MeetingClock = SystemMeetingClock(), limits: QuotaLimits = .freePlan,
                backgroundDailyShare: Double = 0.85, largeMapDailyShare: Double = 0.5) {
        self.chat = chat
        self.quota = quota
        self.jobs = jobs
        self.clock = clock
        self.limits = limits
        self.backgroundDailyShare = min(1, max(0, backgroundDailyShare))
        self.largeMapDailyShare = min(self.backgroundDailyShare, max(0, largeMapDailyShare))
        let (stream, continuation) = AsyncStream.makeStream(of: LLMSchedulerState.self, bufferingPolicy: .bufferingNewest(8))
        changes = stream
        changesContinuation = continuation
    }

    deinit {
        timer?.cancel()
        changesContinuation.finish()
    }

    /// The most a call may count in one model's minute: 7,200, or 90% of a lower per-minute limit.
    var callCeiling: Int { min(GroqEndpoint.meetingCallTokenCeiling, limits.chatTokensPerMinute * 9 / 10) }

    public func state() -> LLMSchedulerState { currentState(clock.now()) }

    /// New per-minute and daily limits (Settings): waiting calls are measured against them at once; calls already
    /// sent keep what they counted.
    public func update(limits: QuotaLimits) {
        guard limits != self.limits else { return }
        self.limits = limits
        pump()
    }

    public func perform(_ call: LLMCall) async throws -> ChatResponse {
        try await perform(call, onWait: { _ in })
    }

    /// `perform`, telling `onWait` when the call has to wait (the time it should be able to start, again whenever
    /// that moves) and nil once it is sent, so progress can say "Waiting for Groq".
    public func perform(_ call: LLMCall, onWait: @escaping @Sendable (Date?) -> Void) async throws -> ChatResponse {
        guard GroqEndpoint.meetingChatModels.contains(call.request.model) else {
            throw LLMSchedulerError.modelNotAllowed(call.request.model)
        }
        guard call.estimatedInputTokens <= GroqEndpoint.meetingInputTokenCeiling, call.estimatedTotalTokens <= callCeiling
        else { throw LLMSchedulerError.tooLarge(tokens: call.estimatedTotalTokens) }
        try Task.checkCancellation()
        let call = await routed(call)
        let model = call.request.model
        let largeMap = call.priority == .partMap && model == GroqEndpoint.meetingLargeModel
        defer { if largeMap { largeMaps -= 1 } }
        await refresh(model)
        let now = clock.now()
        if let failure = dailyFailure(model: model, priority: call.priority, tokens: call.estimatedTotalTokens, now: now) {
            throw failure
        }
        if let cooldown = cooldowns[model], cooldown.timeIntervalSince(now) > longestWait(call.priority) {
            throw GroqError.rateLimited(retryAfter: cooldown.timeIntervalSince(now))
        }
        var job = await openJob(call)
        do {
            return try await run(call, job: &job, onWait: onWait)
        } catch {
            job.status = Self.keepsJobPending(error) ? .pending : .failed
            await save(job)
            throw error
        }
    }

    // MARK: - One call

    private func run(_ call: LLMCall, job: inout LLMJobRecord,
                     onWait: @escaping @Sendable (Date?) -> Void) async throws -> ChatResponse {
        let model = call.request.model
        var request = call.request
        var rateLimited = 0
        var failures = 0
        var lengthRetried = false
        var reserved: UUID?
        var waited = false
        // A backoff an earlier attempt left, in this scheduler or before a relaunch.
        if let notBefore = job.notBefore, notBefore > clock.now() {
            onWait(notBefore)
            waited = true
            try await clock.sleep(until: notBefore)
        }
        while true {
            let id: UUID
            if let reservation = reserved {
                id = reservation
                reserved = nil
            } else {
                let admission = try await admit(key: call.key, model: model, priority: call.priority,
                                                tokens: call.estimatedInputTokens + request.maxCompletionTokens,
                                                onWait: onWait)
                id = admission.id
                waited = waited || admission.waited
            }
            if waited {
                onWait(nil)
                waited = false
            }
            job.status = .running
            job.notBefore = nil
            await save(job)
            let response: ChatResponse
            do {
                response = try await chat.complete(request)
            } catch {
                let now = clock.now()
                let groq = error as? GroqError
                switch groq {
                case .rateLimited(let retryAfter)?:
                    // Releasing the slot immediately runs the queue. Put the model on cooldown first.
                    let until = now.addingTimeInterval(max(1, retryAfter ?? QuotaTracker.defaultCooldown))
                    if until > (cooldowns[model] ?? .distantPast) { cooldowns[model] = until }
                    end(id, model: model, usedTokens: nil, keep: false)
                    await quota.recordRateLimited(model: model, retryAfter: retryAfter, at: now)
                    rateLimited += 1
                    job.notBefore = until
                    if rateLimited > Self.rateLimitRetries || until.timeIntervalSince(now) > longestWait(call.priority) {
                        throw error
                    }
                    job.status = .pending
                    await save(job)
                    pump()
                    continue
                case .timeout?, .server?, .transport?:
                    end(id, model: model, usedTokens: nil, keep: true)
                    failures += 1
                    job.attempts += 1
                    let until = now.addingTimeInterval(Self.backoff(attempts: job.attempts,
                                                                    foreground: call.priority == .foreground))
                    job.notBefore = until
                    if failures > Self.transientRetries { throw error }
                    job.status = .pending
                    await save(job)
                    onWait(until)
                    waited = true
                    try await clock.sleep(until: until)
                    continue
                default:
                    end(id, model: model, usedTokens: nil, keep: Self.countsTokens(groq))
                    throw error
                }
            }
            await finished(id, model: model, response: response)
            if response.finishReason == "length", !lengthRetried,
               let cap = longerCap(request, input: call.estimatedInputTokens),
               let reservation = reserveNow(key: call.key, model: model, priority: call.priority,
                                            tokens: call.estimatedInputTokens + cap) {
                lengthRetried = true
                request.maxCompletionTokens = cap
                reserved = reservation
                continue
            }
            try? await jobs.deleteJob(key: call.key)
            return response
        }
    }

    /// Queues the call and returns once its model's minute has room for `tokens` and no more urgent call waits on
    /// the model. `waited` says whether it had to wait.
    private func admit(key: String, model: String, priority: LLMPriority, tokens: Int,
                       onWait: @escaping @Sendable (Date?) -> Void) async throws -> (id: UUID, waited: Bool) {
        let id = UUID()
        order += 1
        let place = order
        var waited = false
        let granted = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UUID, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                waiters.append(Waiter(id: id, order: place, key: key, model: model, priority: priority, tokens: tokens,
                                      continuation: continuation, onWait: onWait))
                pump()
                waited = waiters.contains { $0.id == id }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
        return (granted, waited)
    }

    private func cancelWaiter(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = waiters.remove(at: index)
        waiter.continuation.resume(throwing: CancellationError())
        pump()
    }

    /// Starts the length retry at once when it fits and nothing more urgent waits on the model; nil otherwise.
    private func reserveNow(key: String, model: String, priority: LLMPriority, tokens: Int) -> UUID? {
        let now = clock.now()
        prune(now)
        guard !waiters.contains(where: { $0.model == model && $0.priority > priority }),
              dailyFailure(model: model, priority: priority, tokens: tokens, now: now) == nil,
              startTime(model: model, tokens: tokens, now: now) == nil else { return nil }
        let id = UUID()
        start(id: id, key: key, model: model, tokens: tokens, now: now)
        publish(now)
        return id
    }

    /// A cap for the length retry: twice the old one (at least 500 more), within the call ceiling.
    private func longerCap(_ request: ChatRequest, input: Int) -> Int? {
        let cap = min(callCeiling - input, max(request.maxCompletionTokens * 2, request.maxCompletionTokens + 500))
        return cap > request.maxCompletionTokens ? cap : nil
    }

    // MARK: - Admission

    /// Starts every waiting call that fits, in priority order, fails background calls past the daily share, reports
    /// waits and sets the timer for the next start.
    private func pump() {
        let now = clock.now()
        prune(now)
        let queue = waiters.sorted { $0.priority != $1.priority ? $0.priority > $1.priority : $0.order < $1.order }
        var blocked = Set<String>()
        for waiter in queue {
            if waiter.tokens > callCeiling {
                waiters.removeAll { $0.id == waiter.id }
                waiter.continuation.resume(throwing: LLMSchedulerError.tooLarge(tokens: waiter.tokens))
                continue
            }
            if let failure = dailyFailure(model: waiter.model, priority: waiter.priority, tokens: waiter.tokens, now: now) {
                waiters.removeAll { $0.id == waiter.id }
                waiter.continuation.resume(throwing: failure)
                continue
            }
            guard !blocked.contains(waiter.model) else { continue }
            if startTime(model: waiter.model, tokens: waiter.tokens, now: now) == nil {
                waiters.removeAll { $0.id == waiter.id }
                start(id: waiter.id, key: waiter.key, model: waiter.model, tokens: waiter.tokens, now: now)
                waiter.continuation.resume(returning: waiter.id)
            } else {
                blocked.insert(waiter.model)
            }
        }
        for index in waiters.indices {
            let estimate = headStart(model: waiters[index].model, now: now) ?? now
            if waiters[index].reported != estimate {
                waiters[index].reported = estimate
                waiters[index].onWait(estimate)
            }
        }
        schedule(now)
        publish(now)
    }

    private func start(id: UUID, key: String, model: String, tokens: Int, now: Date) {
        windows[model, default: []].append(Entry(id: id, at: now, tokens: tokens))
        active.append(Active(id: id, key: key, model: model, tokens: tokens))
    }

    /// A call is over: its window entry takes the real usage (or leaves, when Groq counted nothing).
    private func end(_ id: UUID, model: String, usedTokens: Int?, keep: Bool) {
        active.removeAll { $0.id == id }
        if !keep {
            windows[model]?.removeAll { $0.id == id }
        } else if let usedTokens, let index = windows[model]?.firstIndex(where: { $0.id == id }) {
            windows[model]?[index].tokens = usedTokens
        }
        pump()
    }

    private func finished(_ id: UUID, model: String, response: ChatResponse) async {
        let now = clock.now()
        if let snapshot = response.rateLimit, snapshot.receivedAt >= (snapshots[model]?.receivedAt ?? .distantPast) {
            snapshots[model] = snapshot
        }
        let day = QuotaTracker.dayKey(now)
        var use = days[model].flatMap { $0.day == day ? $0 : nil } ?? DayUse(day: day, tokens: 0, requests: 0)
        use.tokens += response.usage?.totalTokens ?? 0
        use.requests += 1
        days[model] = use
        end(id, model: model, usedTokens: response.usage?.totalTokens, keep: true)
        await quota.recordChat(model: model, usage: response.usage, rateLimit: response.rateLimit, at: now)
    }

    /// When a call of `tokens` can start on `model`: nil for now, else the earliest time its window, the newest
    /// headers and any cooldown allow.
    private func startTime(model: String, tokens: Int, now: Date) -> Date? {
        var earliest = now
        if let cooldown = cooldowns[model], cooldown > earliest { earliest = cooldown }
        let entries = (windows[model] ?? []).sorted { $0.at < $1.at }
        var used = entries.reduce(0) { $0 + $1.tokens }
        if used + tokens > callCeiling {
            for entry in entries {
                used -= entry.tokens
                if used + tokens <= callCeiling {
                    earliest = max(earliest, entry.at.addingTimeInterval(Self.windowSeconds))
                    break
                }
            }
        }
        let extra = entries.count + 1 - max(1, limits.chatRequestsPerMinute)
        if extra > 0 { earliest = max(earliest, entries[extra - 1].at.addingTimeInterval(Self.windowSeconds)) }
        if let refill = headerTime(model: model, tokens: tokens, now: now) { earliest = max(earliest, refill) }
        return earliest > now ? earliest : nil
    }

    /// When Groq's own bucket, as the newest headers left it and refilling at their reset pace, holds `tokens` plus
    /// what was sent since and a tenth of the limit to spare. Nil when it does now, or when the headers are stale or
    /// cannot tell (the window decides then).
    private func headerTime(model: String, tokens: Int, now: Date) -> Date? {
        guard let snapshot = snapshots[model], let remaining = snapshot.remainingTokens,
              now.timeIntervalSince(snapshot.receivedAt) < Self.windowSeconds else { return nil }
        let limit = snapshot.limitTokens ?? limits.chatTokensPerMinute
        let sentSince = (windows[model] ?? []).filter { $0.at > snapshot.receivedAt }.reduce(0) { $0 + $1.tokens }
        let needed = tokens + sentSince + limit / 10
        guard needed <= limit, remaining < limit else { return nil }
        let reset = max(1, snapshot.resetTokens ?? Self.windowSeconds)
        let elapsed = max(0, now.timeIntervalSince(snapshot.receivedAt))
        let available = Double(remaining) + Double(limit - remaining) * min(1, elapsed / reset)
        if available >= Double(needed) { return nil }
        let fraction = Double(needed - remaining) / Double(limit - remaining)
        return snapshot.receivedAt.addingTimeInterval(fraction * reset)
    }

    /// The start time of the first waiting call on `model`.
    private func headStart(model: String, now: Date) -> Date? {
        let head = waiters.filter { $0.model == model }
            .min { $0.priority != $1.priority ? $0.priority > $1.priority : $0.order < $1.order }
        return head.flatMap { startTime(model: model, tokens: $0.tokens, now: now) }
    }

    /// A map or merge for the large model, on the small one when the large one has no room for it now. Counted in
    /// `largeMaps` when it stays, so maps sent together never all crowd onto the large model.
    private func routed(_ call: LLMCall) async -> LLMCall {
        let large = GroqEndpoint.meetingLargeModel
        guard call.priority == .partMap, call.request.model == large else { return call }
        await refresh(large)
        let now = clock.now()
        prune(now)
        let tokens = call.estimatedTotalTokens
        if largeMaps == 0, !waiters.contains(where: { $0.model == large }),
           dailyFailure(model: large, share: largeMapDailyShare, tokens: tokens, now: now) == nil,
           startTime(model: large, tokens: tokens, now: now) == nil {
            largeMaps += 1
            return call
        }
        var small = call
        small.request.model = GroqEndpoint.meetingSmallModel
        return small
    }

    /// Background calls stop at the daily share; foreground calls at the whole day.
    private func dailyFailure(model: String, priority: LLMPriority, tokens: Int, now: Date) -> LLMSchedulerError? {
        dailyFailure(model: model, share: priority == .foreground ? 1 : backgroundDailyShare, tokens: tokens, now: now)
    }

    /// `.dailyBudget` when `tokens` more (and one more request) would take the model's day past `share`.
    private func dailyFailure(model: String, share: Double, tokens: Int, now: Date) -> LLMSchedulerError? {
        let day = QuotaTracker.dayKey(now)
        let use = days[model].flatMap { $0.day == day ? $0 : nil } ?? DayUse(day: day, tokens: 0, requests: 0)
        let flying = active.filter { $0.model == model }
        let tokensAfter = use.tokens + flying.reduce(0) { $0 + $1.tokens } + tokens
        let requests = RequestBudget(limit: limits.chatRequestsPerDay, used: use.requests,
                                     snapshot: snapshots[model], at: now, inFlight: flying.count)
        if Double(tokensAfter) > share * Double(limits.chatTokensPerDay)
            || requests.remaining == 0 || Double(requests.limit - requests.remaining + 1) > share * Double(requests.limit) {
            return .dailyBudget(model: model)
        }
        return nil
    }

    private func longestWait(_ priority: LLMPriority) -> TimeInterval {
        priority == .foreground ? Self.foregroundLongestWait : Self.backgroundLongestWait
    }

    /// The day's use, cooldown and headers `QuotaTracker` knows, which other callers may have changed.
    private func refresh(_ model: String) async {
        let now = clock.now()
        let usage = await quota.chatUsage(model: model, at: now)
        days[model] = DayUse(day: QuotaTracker.dayKey(now), tokens: usage.tokensToday, requests: usage.requestsToday)
        if let until = usage.cooldownUntil, until > (cooldowns[model] ?? .distantPast) { cooldowns[model] = until }
        if let snapshot = usage.snapshot, snapshot.receivedAt >= (snapshots[model]?.receivedAt ?? .distantPast) {
            snapshots[model] = snapshot
        }
    }

    private func prune(_ now: Date) {
        let cutoff = now.addingTimeInterval(-Self.windowSeconds)
        for model in windows.keys { windows[model]?.removeAll { $0.at <= cutoff } }
        for (model, until) in cooldowns where until <= now { cooldowns[model] = nil }
    }

    // MARK: - Timer and state

    private func schedule(_ now: Date) {
        guard let next = nextStart(now) else {
            timer?.cancel()
            timer = nil
            timerDeadline = nil
            return
        }
        if timer != nil, timerDeadline == next { return }
        timer?.cancel()
        timerDeadline = next
        let clock = self.clock
        timer = Task { [weak self] in
            do { try await clock.sleep(until: next) } catch { return }
            await self?.timerFired(next)
        }
    }

    private func timerFired(_ deadline: Date) {
        if timerDeadline == deadline {
            timer = nil
            timerDeadline = nil
        }
        pump()
    }

    private func nextStart(_ now: Date) -> Date? {
        Set(waiters.map(\.model)).compactMap { headStart(model: $0, now: now) }.min()
    }

    private func currentState(_ now: Date) -> LLMSchedulerState {
        LLMSchedulerState(running: active.map(\.key), waitingUntil: nextStart(now))
    }

    private func publish(_ now: Date) {
        let state = currentState(now)
        guard state != published else { return }
        published = state
        changesContinuation.yield(state)
    }

    // MARK: - Jobs

    private func openJob(_ call: LLMCall) async -> LLMJobRecord {
        let stored = try? await jobs.job(key: call.key)
        var job = stored ?? LLMJobRecord(key: call.key, meetingID: call.meetingID, kind: Self.kind(of: call.key),
                                         priority: call.priority, model: call.request.model, createdAt: clock.now())
        job.meetingID = call.meetingID
        job.priority = call.priority
        job.model = call.request.model
        job.status = .pending
        try? await jobs.saveJob(job)
        return job
    }

    /// Writes the call's progress to its row. The bookkeeping row never fails a call: a store error leaves the backoff
    /// in memory only. A row that is gone stays gone: deleting a meeting deletes its work keys, and a call that was
    /// running then must not leave one behind.
    private func save(_ job: LLMJobRecord) async {
        try? await jobs.updateJob(job)
    }

    /// "part" for "<meeting>/part/3"; "chat" for a key without a kind.
    static func kind(of key: String) -> String {
        let parts = key.split(separator: "/")
        return parts.count >= 2 ? String(parts[1]) : "chat"
    }

    /// 5 s, 15 s, 45 s ... up to 5 minutes for background work; 2 s, 6 s, then 10 s for foreground work.
    static func backoff(attempts: Int, foreground: Bool) -> TimeInterval {
        let step: Double = foreground ? 2 : 5
        let longest: Double = foreground ? 10 : 300
        return min(longest, step * pow(3, Double(max(0, attempts - 1))))
    }

    /// Whether Groq may have counted the call's tokens: not for a 429 or a request that never left the Mac.
    private static func countsTokens(_ error: GroqError?) -> Bool {
        switch error {
        case .rateLimited?, .offline?, .missingKey?, .unauthorized?: false
        default: true
        }
    }

    /// Errors that say nothing about the call itself (the network, the key, a quit, the day's budget) leave its job
    /// pending for the app to resume; the rest mark it failed.
    private static func keepsJobPending(_ error: any Error) -> Bool {
        if error is CancellationError || error is LLMSchedulerError { return true }
        switch error as? GroqError {
        case .offline?, .missingKey?, .unauthorized?, .cancelled?, .rateLimited?: return true
        default: return false
        }
    }
}
