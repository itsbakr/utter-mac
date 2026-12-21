import Foundation

/// A meeting recorder's life (SPEC 14.7): idle until it starts, then recording or paused, then stopped for good.
public enum MeetingCapturePhase: Sendable, Equatable {
    case idle, recording, paused, stopped

    /// Recording or paused: the meeting is not over.
    public var isLive: Bool { self == .recording || self == .paused }

    /// The phase a start leads to. Throws `notIdle` unless idle, so a second start, or one after the stop, never
    /// passes for a recording that runs.
    public func started() throws(MeetingCaptureStartError) -> MeetingCapturePhase {
        guard self == .idle else { throw .notIdle }
        return .recording
    }
}

public enum MeetingCaptureStartError: Error, Sendable, Equatable {
    /// The recorder already started or stopped: nothing new records.
    case notIdle
}

/// Keeps the Mac awake and out of App Nap while a meeting records (SPEC 14.7): one `ProcessInfo` activity,
/// `.userInitiated` (which also holds off idle system sleep), begun once and ended exactly once, by `end()` or when
/// the hold goes away, whichever way the recording ends. The display still sleeps, and closing the lid still sleeps
/// the Mac. Confined to its owner.
public final class MeetingRecordingActivity {
    public static let reason = "Recording meeting notes"

    private var token: (any NSObjectProtocol)?
    private let endActivity: (any NSObjectProtocol) -> Void

    public init(reason: String = MeetingRecordingActivity.reason,
                begin: (String) -> any NSObjectProtocol = {
                    ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: $0)
                },
                end: @escaping (any NSObjectProtocol) -> Void = { ProcessInfo.processInfo.endActivity($0) }) {
        token = begin(reason)
        endActivity = end
    }

    deinit { end() }

    public var isHeld: Bool { token != nil }

    /// Ends the activity; later calls do nothing.
    public func end() {
        guard let held = token else { return }
        token = nil
        endActivity(held)
    }
}
