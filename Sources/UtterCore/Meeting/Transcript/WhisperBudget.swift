import Foundation

/// Where a meeting chunk goes now, within Groq's per-model Whisper limits less a reserve kept for dictation
/// (SPEC 14.10, NOTETAKER.md 3.4). Dictation never asks the budget: it keeps its own path and its 429 fallback, and
/// the reserve is what keeps both working while a meeting transcribes. Usage counts dictation and meetings together.
public struct WhisperBudget: Sendable, Equatable {
    /// What meetings leave for dictation on each model.
    public struct Reserve: Sendable, Equatable {
        /// Turbo is dictation's model: its rolling hour and its day keep this much.
        public var turboHourSeconds: Double
        public var turboDaySeconds: Double
        /// v3 is dictation's fallback after a turbo 429.
        public var v3HourSeconds: Double
        /// Requests a minute left on each model.
        public var requestsPerMinute: Int
        /// Requests a day left on each model.
        public var requestsPerDay: Int

        public init(turboHourSeconds: Double = 450, turboDaySeconds: Double = 1_440, v3HourSeconds: Double = 225,
                    requestsPerMinute: Int = 2, requestsPerDay: Int = 15) {
            self.turboHourSeconds = turboHourSeconds
            self.turboDaySeconds = turboDaySeconds
            self.v3HourSeconds = v3HourSeconds
            self.requestsPerMinute = requestsPerMinute
            self.requestsPerDay = requestsPerDay
        }

        /// Keep part of the allowance free for dictation, capped at the old absolute reserves on larger plans.
        /// Rounding down leaves room for a meeting request even on a very small custom plan.
        public init(limits: QuotaLimits) {
            let hour = Double(max(0, limits.whisperAudioSecondsPerHour))
            let day = Double(max(0, limits.whisperAudioSecondsPerDay))
            self.init(turboHourSeconds: min(1_800, hour / 4), turboDaySeconds: min(6_000, day / 5),
                      v3HourSeconds: min(900, hour / 8),
                      requestsPerMinute: min(4, max(0, limits.whisperRequestsPerMinute) / 5),
                      requestsPerDay: Self.dailyRequests(limits.whisperRequestsPerDay))
        }

        fileprivate static func dailyRequests(_ limit: Int) -> Int {
            min(2_000, max(0, limit)) * 15 / 100
        }
    }

    /// Why a model cannot take a chunk now, and until when. The rolling hour's time assumes its use was spread
    /// evenly (`WhisperUsage` holds totals); `QuotaTracker.whisperHourFrees` gives the exact time.
    public enum Block: Sendable, Equatable {
        /// A 429 cooldown (`QuotaTracker.recordRateLimited`).
        case cooldown(until: Date)
        /// Groq's day, audio seconds or requests: until the next midnight UTC, when `QuotaTracker` starts a new day.
        case daily(until: Date)
        case hourlyAudio(until: Date)
        case requestsPerMinute(until: Date)

        public var until: Date {
            switch self {
            case .cooldown(let until), .daily(let until), .hourlyAudio(let until), .requestsPerMinute(let until): until
            }
        }
    }

    public var limits: QuotaLimits
    private var customReserve: Reserve?
    public var reserve: Reserve {
        get { customReserve ?? Reserve(limits: limits) }
        set { customReserve = newValue }
    }

    public init(limits: QuotaLimits = .freePlan, reserve: Reserve? = nil) {
        self.limits = limits
        customReserve = reserve
    }

    /// Balance the two models while keeping the track's preference when their usage is close. If both models
    /// are blocked, use an available local fallback or wait for the first model to recover. The transcriber
    /// handles the local-first setting before asking for a Groq route. Groq bills at least 10 s per upload.
    public func route(track: Track, billedSeconds: Double, preferred: WhisperModel,
                      usage: [WhisperModel: WhisperUsage], localAvailable: Bool, now: Date) -> WhisperRoute {
        let first = usage[preferred] ?? WhisperUsage(model: preferred)
        let second = usage[preferred.other] ?? WhisperUsage(model: preferred.other)
        let primary = block(model: preferred, billedSeconds: billedSeconds, usage: first, now: now)
        let alternate = block(model: preferred.other, billedSeconds: billedSeconds, usage: second, now: now)
        if let primary, let alternate {
            return localAvailable ? .local : .wait(until: min(primary.until, alternate.until))
        }
        if primary != nil { return .groq(preferred.other) }
        // Avoid exhausting one model on a long monologue. Keep the user's preferred model when usage
        // is comparable, switching only when its tightest allowance is at least 20 percentage points fuller.
        // Allow one rounding step at the boundary, e.g. 30% versus 10%.
        if alternate == nil, load(first, now: now) >= (load(second, now: now) + 0.20).nextDown {
            return .groq(preferred.other)
        }
        return .groq(preferred)
    }

    private func load(_ usage: WhisperUsage, now: Date) -> Double {
        let day = usage.requestBudget(limits: limits, at: now, inFlight: usage.requestsInFlight)
        return max(usage.billedSecondsLastHour / max(1, meetingHourSeconds(usage.model)),
                   usage.billedSecondsToday / max(1, meetingDaySeconds(usage.model)),
                   Double(day.limit - day.remaining) / Double(max(1, day.limit)))
    }

    /// Nil when `model` can take a chunk billed `billedSeconds` now and leave dictation its reserve. A cooldown is
    /// checked first, then the day, the rolling hour and the minute.
    public func block(model: WhisperModel, billedSeconds: Double, usage: WhisperUsage, now: Date) -> Block? {
        let billed = Self.billed(billedSeconds)
        if let until = usage.cooldownUntil, until > now { return .cooldown(until: until) }
        if usage.billedSecondsToday + billed > meetingDaySeconds(model) {
            return .daily(until: Self.nextDay(after: now))
        }
        let requests = usage.requestBudget(limits: limits, at: now, inFlight: usage.requestsInFlight)
        let kept = customReserve?.requestsPerDay ?? Reserve.dailyRequests(requests.limit)
        if requests.remaining <= kept {
            let midnight = Self.nextDay(after: now)
            // A refill at Groq cannot replenish a locally exhausted daily allowance.
            guard let next = requests.nextRefill, let server = requests.serverRemaining,
                  limits.whisperRequestsPerDay - requests.used - usage.requestsInFlight > kept else {
                return .daily(until: midnight)
            }
            let deficit = kept + usage.requestsInFlight - server
            let available = next.addingTimeInterval(Double(deficit) * (requests.refillInterval ?? 0))
            return .daily(until: min(midnight, available))
        }
        let hour = meetingHourSeconds(model)
        if usage.billedSecondsLastHour + billed > hour {
            let excess = usage.billedSecondsLastHour + billed - hour
            let wait = usage.billedSecondsLastHour > 0 ? 3_600 * excess / usage.billedSecondsLastHour : 3_600
            return .hourlyAudio(until: now.addingTimeInterval(min(3_600, max(60, wait))))
        }
        let minute = limits.whisperRequestsPerMinute - reserve.requestsPerMinute
        if usage.requestsLastMinute + 1 > minute {
            let excess = Double(usage.requestsLastMinute + 1 - max(0, minute))
            let wait = 60 * excess / Double(max(1, usage.requestsLastMinute))
            return .requestsPerMinute(until: now.addingTimeInterval(min(60, max(1, wait))))
        }
        return nil
    }

    /// Billed seconds of `model`'s rolling hour that meetings may fill: Groq's limit less dictation's reserve.
    public func meetingHourSeconds(_ model: WhisperModel) -> Double {
        Double(limits.whisperAudioSecondsPerHour) - (model == .turbo ? reserve.turboHourSeconds : reserve.v3HourSeconds)
    }

    /// Billed seconds of `model`'s day that meetings may fill.
    public func meetingDaySeconds(_ model: WhisperModel) -> Double {
        Double(limits.whisperAudioSecondsPerDay) - (model == .turbo ? reserve.turboDaySeconds : 0)
    }

    /// What Groq bills for an upload of `seconds`: at least 10 s.
    public static func billed(_ seconds: Double) -> Double {
        max(GroqEndpoint.whisperBilledMinimumSeconds, seconds.isFinite ? seconds : 0)
    }

    /// Groq's next day, as `QuotaTracker` counts days (UTC).
    private static func nextDay(after now: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now.addingTimeInterval(86_400)
    }
}
