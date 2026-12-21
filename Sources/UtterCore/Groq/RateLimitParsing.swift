// `parseDuration` adapts FreeFlow Sources/LLMCooldownManager.swift `parseGroqDuration` (MIT).
import Foundation

extension RateLimitSnapshot {
    /// Parses x-ratelimit-* and retry-after (Go durations such as "29m31.2s", "7.66s", "120ms").
    public static func parse(headers: [AnyHashable: Any], now: Date = Date()) -> RateLimitSnapshot {
        var lowered: [String: String] = [:]
        for (key, value) in headers {
            guard let key = key as? String else { continue }
            lowered[key.lowercased()] = (value as? String) ?? "\(value)"
        }
        func int(_ name: String) -> Int? {
            lowered[name].flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        }
        func duration(_ name: String) -> TimeInterval? { lowered[name].flatMap(parseDuration) }
        return RateLimitSnapshot(limitRequests: int("x-ratelimit-limit-requests"),
                                 remainingRequests: int("x-ratelimit-remaining-requests"),
                                 resetRequests: duration("x-ratelimit-reset-requests"),
                                 limitTokens: int("x-ratelimit-limit-tokens"),
                                 remainingTokens: int("x-ratelimit-remaining-tokens"),
                                 resetTokens: duration("x-ratelimit-reset-tokens"),
                                 retryAfter: duration("retry-after"),
                                 receivedAt: now)
    }

    /// Bare seconds ("2", "7.66"), one suffixed unit ("7.66s", "120ms") or compound forms ("2m59.56s", "1h0m0s").
    /// nil for empty, unknown-unit, negative or non-finite input.
    public static func parseDuration(_ value: String) -> TimeInterval? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let seconds = Double(trimmed) { return seconds.isFinite && seconds >= 0 ? seconds : nil }
        var total: TimeInterval = 0
        var number = ""
        var matchedUnit = false
        var index = trimmed.startIndex
        while index < trimmed.endIndex {
            let c = trimmed[index]
            if c.isNumber || c == "." {
                number.append(c)
                index = trimmed.index(after: index)
                continue
            }
            guard let amount = Double(number) else { return nil }
            number = ""
            if trimmed[index...].hasPrefix("ms") {
                total += amount / 1_000
                index = trimmed.index(index, offsetBy: 2)
            } else if trimmed[index...].hasPrefix("µs") || trimmed[index...].hasPrefix("us") {
                total += amount / 1_000_000
                index = trimmed.index(index, offsetBy: 2)
            } else if c == "h" || c == "m" || c == "s" {
                total += amount * (c == "h" ? 3_600 : c == "m" ? 60 : 1)
                index = trimmed.index(after: index)
            } else {
                return nil
            }
            matchedUnit = true
        }
        guard number.isEmpty, matchedUnit, total.isFinite, total >= 0 else { return nil }
        return total
    }

    /// A reset describes a full bucket. Respect Groq's retry time for one call, or estimate the first refill.
    public var cooldownAfterRateLimit: TimeInterval? {
        if let retryAfter { return retryAfter }
        if remainingRequests == 0, let resetRequests, let limitRequests, limitRequests > 0 {
            return resetRequests / Double(limitRequests)
        }
        return remainingTokens == 0 ? resetTokens : nil
    }

    /// Time until the token bucket refills, measured from `now`.
    func tokensResetRemaining(at now: Date) -> TimeInterval? {
        resetTokens.map { receivedAt.addingTimeInterval($0).timeIntervalSince(now) }
    }
}
