import Foundation

/// Remaining calls on one model, bounded by both Yapnip's daily allowance and Groq's organization-wide bucket.
/// The local count resets at midnight UTC. Groq refills gradually, even across midnight.
public struct RequestBudget: Sendable, Equatable {
    public let limit: Int
    public let used: Int
    public let remaining: Int
    public let serverRemaining: Int?
    public let nextRefill: Date?
    public let refillInterval: TimeInterval?

    public init(limit configured: Int, used: Int, snapshot: RateLimitSnapshot? = nil, at now: Date = Date(),
                inFlight: Int = 0) {
        self.used = max(0, used)
        let configured = max(0, configured)
        let local = max(0, configured - self.used)
        let pending = max(0, inFlight)
        let fresh = snapshot.flatMap { now.timeIntervalSince($0.receivedAt) < 86_400 ? $0 : nil }
        let capacity = fresh?.limitRequests.flatMap { $0 >= 0 ? $0 : nil }
        limit = min(configured, capacity ?? configured)
        guard let snapshot = fresh, let available = snapshot.remainingRequests, available >= 0 else {
            remaining = max(0, max(0, limit - self.used) - pending)
            serverRemaining = nil
            nextRefill = nil
            refillInterval = nil
            return
        }

        let elapsed = max(0, now.timeIntervalSince(snapshot.receivedAt))
        // The reset header gives the time to a *full* bucket. The first request can be available much sooner.
        if let reset = snapshot.resetRequests, reset > elapsed, reset.isFinite,
           let capacity, available < capacity {
            let interval = reset / Double(capacity - available)
            let restored = min(capacity - available, Int(exactly: (elapsed / interval).rounded(.down)) ?? 0)
            let current = available + restored
            serverRemaining = current
            remaining = max(0, min(local, current) - pending)
            refillInterval = interval
            nextRefill = current < min(local, capacity)
                ? snapshot.receivedAt.addingTimeInterval(Double(restored + 1) * interval) : nil
        } else {
            // An incomplete response has no reliable refill rate. Use it only for the next minute.
            let validity = min(60, snapshot.resetRequests ?? 60)
            let current = elapsed < validity ? min(available, capacity ?? available) : nil
            serverRemaining = current
            remaining = max(0, min(local, current ?? limit) - pending)
            refillInterval = nil
            nextRefill = (current ?? limit) < min(local, limit)
                ? snapshot.receivedAt.addingTimeInterval(validity) : nil
        }
    }
}

extension WhisperUsage {
    public func requestBudget(limits: QuotaLimits, at now: Date = Date(), inFlight: Int = 0) -> RequestBudget {
        RequestBudget(limit: limits.whisperRequestsPerDay, used: requestsToday, snapshot: snapshot, at: now,
                      inFlight: inFlight)
    }
}

extension ChatModelUsage {
    public func requestBudget(limits: QuotaLimits, at now: Date = Date(), inFlight: Int = 0) -> RequestBudget {
        RequestBudget(limit: limits.chatRequestsPerDay, used: requestsToday, snapshot: snapshot, at: now,
                      inFlight: inFlight)
    }
}
