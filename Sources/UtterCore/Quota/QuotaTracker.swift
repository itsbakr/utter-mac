// Cooldown tiers (memory under an hour, persisted above) follow FreeFlow Sources/LLMCooldownManager.swift (MIT).
import Foundation

/// Free-plan ledger, rate-limit headers, cooldowns, lean mode, TPM gate and notice throttling (SPEC 9.7).
public actor QuotaTracker {
    struct ModelDay: Codable, Equatable {
        var requests = 0
        var audioSeconds = 0.0
        var tokens = 0
    }

    struct Ledger: Codable, Equatable {
        var version = 1
        var day: String
        var takes = 0
        var models: [String: ModelDay] = [:]
        var snapshots: [String: RateLimitSnapshot] = [:]
        /// Only cooldowns longer than an hour are persisted.
        var cooldowns: [String: Date] = [:]
        /// Whisper requests of the last hour per model, kept across days and relaunches for the meeting budget's
        /// rolling windows (SPEC 14.10). Optional, so files written before it decode; older versions ignore it.
        var whisperHour: [String: [WhisperUse]]? = nil
    }

    /// One Whisper request in the rolling hour: when it was recorded and the seconds Groq billed.
    struct WhisperUse: Codable, Equatable {
        var at: Date
        var seconds: Double
    }

    private struct Event {
        let at: Date
        let tokens: Int
    }

    /// Cooldown after a 429 that said nothing about when to come back.
    static let defaultCooldown: TimeInterval = 30
    static let persistedCooldownThreshold: TimeInterval = 3_600
    /// Quiet period between fallback notices that are not tied to a cooldown.
    static let noticeInterval: TimeInterval = 600
    static let writeInterval: TimeInterval = 10
    /// Groq's Whisper audio limit is per hour; the window is treated as rolling (NOTETAKER.md 3.1).
    static let whisperWindow: TimeInterval = 3_600

    private var limits: QuotaLimits
    private let fileURL: URL?
    private var ledger: Ledger
    private var cooldowns: [String: Date] = [:]
    private var recentChat: [String: [Event]] = [:]
    private var notifiedCooldown: [String: Date] = [:]
    private var lastNotice: [String: Date] = [:]
    private var lastWrite: Date?
    private var writeScheduled = false

    /// `fileURL` persists the day ledger and cooldowns over 1 hour; nil keeps everything in memory (tests, CLI).
    public init(limits: QuotaLimits = .freePlan, fileURL: URL? = nil) {
        self.limits = limits
        self.fileURL = fileURL
        let today = Self.dayKey(Date())
        var ledger = Ledger(day: today)
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let stored = try? Self.decoder.decode(Ledger.self, from: data) {
            ledger = stored
            if stored.day != today {
                ledger = Ledger(day: today, snapshots: stored.snapshots, cooldowns: stored.cooldowns,
                                whisperHour: Self.lastHour(stored.whisperHour, at: Date()))
            }
        }
        self.ledger = ledger
        self.cooldowns = ledger.cooldowns
    }

    public func update(limits: QuotaLimits) { self.limits = limits }

    public func recordTake(at now: Date = Date()) {
        roll(now)
        ledger.takes += 1
        persist(now)
    }

    /// Groq bills every Whisper request as at least 10 s of audio.
    public func recordWhisper(model: WhisperModel, audioSeconds: Double, rateLimit: RateLimitSnapshot?,
                              at now: Date = Date()) {
        roll(now)
        let billed = max(GroqEndpoint.whisperBilledMinimumSeconds, audioSeconds)
        ledger.models[model.rawValue, default: ModelDay()].requests += 1
        ledger.models[model.rawValue, default: ModelDay()].audioSeconds += billed
        var hour = Self.lastHour(ledger.whisperHour, at: now) ?? [:]
        hour[model.rawValue, default: []].append(WhisperUse(at: now, seconds: billed))
        ledger.whisperHour = hour
        recordSnapshot(rateLimit, for: model.rawValue)
        persist(now)
    }

    /// One Whisper model's use by dictation and meetings together (Groq's limits are per model): billed seconds and
    /// requests in the rolling hour, the last minute and Groq's day, and its 429 cooldown. `WhisperBudget` routes
    /// meeting chunks on it (SPEC 14.10).
    public func whisperUsage(model: WhisperModel, at now: Date = Date()) -> WhisperUsage {
        roll(now)
        let today = ledger.models[model.rawValue] ?? ModelDay()
        let hour = (ledger.whisperHour?[model.rawValue] ?? []).filter { now.timeIntervalSince($0.at) < Self.whisperWindow }
        let minute = hour.filter { now.timeIntervalSince($0.at) < 60 }
        let cooldown = cooldowns[model.rawValue].flatMap { $0 > now ? $0 : nil }
        return WhisperUsage(model: model, billedSecondsLastHour: hour.reduce(0) { $0 + $1.seconds },
                            requestsLastHour: hour.count, requestsLastMinute: minute.count,
                            billedSecondsToday: today.audioSeconds, requestsToday: today.requests,
                            cooldownUntil: cooldown, snapshot: ledger.snapshots[model.rawValue])
    }

    /// When `model`'s rolling hour will hold at most `seconds` billed seconds if nothing more is sent; `now` when it
    /// already does. A meeting waiting for the hourly limit shows it ("transcribed by about 3:40 PM", SPEC 14.10).
    public func whisperHourFrees(model: WhisperModel, toSeconds seconds: Double, at now: Date = Date()) -> Date {
        let hour = (ledger.whisperHour?[model.rawValue] ?? [])
            .filter { now.timeIntervalSince($0.at) < Self.whisperWindow }
            .sorted { $0.at < $1.at }
        let tolerance = 0.000_001
        var remaining = hour.reduce(0) { $0 + $1.seconds }
        guard remaining > seconds + tolerance else { return now }
        for use in hour {
            remaining -= use.seconds
            if remaining <= seconds + tolerance { return use.at.addingTimeInterval(Self.whisperWindow) }
        }
        return now.addingTimeInterval(Self.whisperWindow)
    }

    public func recordChat(model: String, usage: TokenUsage?, rateLimit: RateLimitSnapshot?, at now: Date = Date()) {
        roll(now)
        let tokens = usage?.totalTokens ?? 0
        ledger.models[model, default: ModelDay()].requests += 1
        ledger.models[model, default: ModelDay()].tokens += tokens
        recentChat[model, default: []].append(Event(at: now, tokens: tokens))
        recordSnapshot(rateLimit, for: model)
        persist(now)
    }

    private func recordSnapshot(_ snapshot: RateLimitSnapshot?, for model: String) {
        guard let snapshot, snapshot.receivedAt >= (ledger.snapshots[model]?.receivedAt ?? .distantPast) else { return }
        ledger.snapshots[model] = snapshot
    }

    public func recordRateLimited(model: String, retryAfter: TimeInterval?, at now: Date = Date()) {
        let wait = max(1, retryAfter ?? Self.defaultCooldown)
        let until = now.addingTimeInterval(wait)
        if let current = cooldowns[model], current > until { return }
        cooldowns[model] = until
        if wait >= Self.persistedCooldownThreshold {
            ledger.cooldowns[model] = until
            persist(now, force: true)
        }
    }

    public func cooldownRemaining(model: String, at now: Date = Date()) -> TimeInterval? {
        guard let until = cooldowns[model] else { return nil }
        let remaining = until.timeIntervalSince(now)
        if remaining > 0 { return remaining }
        cooldowns[model] = nil
        if ledger.cooldowns.removeValue(forKey: model) != nil { persist(now) }
        return nil
    }

    /// Cooldown and quota checks before a cleanup call (SPEC 5.7).
    public func chatGate(model: String, estimatedTokens: Int, at now: Date = Date()) -> ChatGate {
        roll(now)
        if cooldownRemaining(model: model, at: now) != nil { return .skip(.cooldown) }
        let today = ledger.models[model] ?? ModelDay()
        let requests = chatRequestBudget(model, at: now)
        if requests.remaining == 0 || today.tokens >= limits.chatTokensPerDay {
            return .skip(.cooldown)
        }
        let minute = recentChat[model, default: []].filter { now.timeIntervalSince($0.at) < 60 }
        recentChat[model] = minute
        if minute.count >= limits.chatRequestsPerMinute { return .skip(.cooldown) }

        let snapshot = ledger.snapshots[model]
        if let snapshot, now.timeIntervalSince(snapshot.receivedAt) < 60, let remaining = snapshot.remainingTokens {
            if remaining < estimatedTokens, (snapshot.tokensResetRemaining(at: now) ?? 60) > 2 {
                return .skip(.tokensPerMinute)
            }
        } else if minute.reduce(0, { $0 + $1.tokens }) + estimatedTokens > limits.chatTokensPerMinute {
            return .skip(.tokensPerMinute)
        }
        return isLean(tokens: today.tokens, requests: requests) ? .allowLean : .allow
    }

    /// One chat model's use on Groq's day and in the last 60 s, with its newest rate-limit headers and cooldown. The
    /// meeting LLM scheduler and the Hub's Groq card read it (SPEC 14.14).
    public func chatUsage(model: String, at now: Date = Date()) -> ChatModelUsage {
        roll(now)
        let today = ledger.models[model] ?? ModelDay()
        let minute = recentChat[model, default: []].filter { now.timeIntervalSince($0.at) < 60 }
        recentChat[model] = minute
        let cooldown = cooldowns[model].flatMap { $0 > now ? $0 : nil }
        return ChatModelUsage(model: model, requestsToday: today.requests, tokensToday: today.tokens,
                              requestsLastMinute: minute.count, tokensLastMinute: minute.reduce(0) { $0 + $1.tokens },
                              snapshot: ledger.snapshots[model], cooldownUntil: cooldown)
    }

    /// True once per cooldown period per model, so notices stay quiet.
    /// Outside a cooldown it is true at most once every 10 minutes per model.
    public func shouldNotify(model: String, at now: Date = Date()) -> Bool {
        if cooldownRemaining(model: model, at: now) != nil, let until = cooldowns[model] {
            guard notifiedCooldown[model] != until else { return false }
            notifiedCooldown[model] = until
            lastNotice[model] = now
            return true
        }
        if let last = lastNotice[model], now.timeIntervalSince(last) < Self.noticeInterval { return false }
        lastNotice[model] = now
        return true
    }

    /// Dictation's day: every Whisper model (meetings share them), and the chat models other than the meeting
    /// models, whose own budget the Notetaker shows (`chatUsage`).
    public func summary(at now: Date = Date()) -> QuotaSummary {
        roll(now)
        let whisper = Dictionary(uniqueKeysWithValues: WhisperModel.allCases.map { ($0, whisperUsage(model: $0, at: now)) })
        let meeting = Set(GroqEndpoint.meetingChatModels)
        let chatModels = ledger.models.filter { key, _ in WhisperModel(rawValue: key) == nil && !meeting.contains(key) }
        let cleanup = Set(chatModels.keys).union([GroqEndpoint.cleanupModel])
        var budgets: [String: RequestBudget] = [:]
        for (model, usage) in whisper { budgets[model.rawValue] = usage.requestBudget(limits: limits, at: now) }
        for model in cleanup.union(meeting) { budgets[model] = chatRequestBudget(model, at: now) }
        let lean = cleanup.contains { model in
            guard let requests = budgets[model] else { return false }
            return isLean(tokens: chatModels[model]?.tokens ?? 0, requests: requests)
        }
        let active = cooldowns.filter { $0.value > now && !meeting.contains($0.key) }
        return QuotaSummary(takesToday: ledger.takes,
                            whisperRequestsToday: whisper.values.reduce(0) { $0 + $1.requestsToday },
                            whisperAudioSecondsToday: whisper.values.reduce(0) { $0 + $1.billedSecondsToday },
                            chatRequestsToday: chatModels.values.reduce(0) { $0 + $1.requests },
                            chatTokensToday: chatModels.values.reduce(0) { $0 + $1.tokens },
                            leanMode: lean, cooldowns: active, requestBudgets: budgets, whisperUsage: whisper)
    }

    /// Writes the ledger now (call at quit).
    public func flush() {
        guard let fileURL else { return }
        write(to: fileURL, now: Date())
    }

    // MARK: - Internals

    private func chatRequestBudget(_ model: String, at now: Date) -> RequestBudget {
        RequestBudget(limit: limits.chatRequestsPerDay, used: ledger.models[model]?.requests ?? 0,
                      snapshot: ledger.snapshots[model], at: now)
    }

    private func isLean(tokens: Int, requests: RequestBudget) -> Bool {
        Double(tokens) >= limits.leanAtTokenShare * Double(limits.chatTokensPerDay)
            || requests.remaining < limits.leanBelowRequests
    }

    private func roll(_ now: Date) {
        let today = Self.dayKey(now)
        guard ledger.day != today else { return }
        // The rolling hour spans midnight, so it survives the new day.
        ledger = Ledger(day: today, snapshots: ledger.snapshots, cooldowns: ledger.cooldowns,
                        whisperHour: Self.lastHour(ledger.whisperHour, at: now))
    }

    /// The Whisper requests still inside the rolling hour; nil when none are.
    private static func lastHour(_ uses: [String: [WhisperUse]]?, at now: Date) -> [String: [WhisperUse]]? {
        let kept = (uses ?? [:]).compactMapValues { list -> [WhisperUse]? in
            let recent = list.filter { now.timeIntervalSince($0.at) < whisperWindow }
            return recent.isEmpty ? nil : recent
        }
        return kept.isEmpty ? nil : kept
    }

    /// At most one write every 10 s; a later change schedules the next write.
    private func persist(_ now: Date, force: Bool = false) {
        guard let fileURL else { return }
        if force || lastWrite.map({ now.timeIntervalSince($0) >= Self.writeInterval }) ?? true {
            write(to: fileURL, now: now)
            return
        }
        guard !writeScheduled else { return }
        writeScheduled = true
        let delay = Self.writeInterval
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            await self?.flush()
        }
    }

    private func write(to url: URL, now: Date) {
        writeScheduled = false
        lastWrite = now
        guard let data = try? Self.encoder.encode(ledger) else { return }
        try? AppPaths.writeProtected(data, to: url)
    }

    static func dayKey(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
