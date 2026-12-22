import Foundation

/// What the meeting window and the pill tell about You while a meeting records (SPEC 14.7).
public enum MeetingMicProblem: Sendable, Equatable {
    /// Microphone access is off: You are not recorded.
    case notAllowed
    /// The meeting mic has not run for 10 s: no input device, or one that keeps failing to start.
    case notRunning
    /// The mic has delivered nothing but exact zeros for 60 s while Yapnip's mute is off: a mute switch on the device,
    /// an input level at zero, or a device that sends nothing.
    case silent
}

/// Watches the meeting mic about once a second while recording (never while paused): a problem once microphone
/// access is off, once the mic has not run for 10 s, or once it has delivered only exact zeros for 60 s while not
/// muted. Times are host nanoseconds on one monotonic clock.
public struct MeetingMicWatch: Sendable, Equatable {
    public static let notRunningAfterNanos: UInt64 = 10_000_000_000
    public static let silentAfterNanos: UInt64 = 60_000_000_000

    public private(set) var problem: MeetingMicProblem?
    /// Since when the mic has delivered only exact zeros while it should be heard; nil while it is not running,
    /// muted or paused.
    public private(set) var quietSince: UInt64?
    private var stoppedSince: UInt64?

    public init() {}

    /// A sample other than exact zero arrived at `now`.
    public mutating func heard(at now: UInt64) {
        if quietSince != nil { quietSince = now }
    }

    /// Paused: no problem, and nothing counts until the next `observe` starts afresh.
    public mutating func pause() {
        problem = nil
        quietSince = nil
        stoppedSince = nil
    }

    /// The mic now: whether access is granted, whether it runs, whether Yapnip's mute is on. Returns whether
    /// `problem` changed.
    @discardableResult
    public mutating func observe(allowed: Bool, running: Bool, muted: Bool, at now: UInt64) -> Bool {
        let before = problem
        if !allowed {
            stoppedSince = nil
            quietSince = nil
            problem = .notAllowed
        } else if !running {
            quietSince = nil
            let since = stoppedSince ?? now
            stoppedSince = since
            problem = Self.lasted(since, now, Self.notRunningAfterNanos) ? .notRunning : nil
        } else {
            stoppedSince = nil
            if muted {
                quietSince = nil
                problem = nil
            } else {
                let since = quietSince ?? now
                quietSince = since
                problem = Self.lasted(since, now, Self.silentAfterNanos) ? .silent : nil
            }
        }
        return problem != before
    }

    private static func lasted(_ since: UInt64, _ now: UInt64, _ limit: UInt64) -> Bool {
        now >= since && now - since >= limit
    }
}
