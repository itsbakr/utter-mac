import Foundation

/// What the pill and menu show. Owned by the coordinator on the main actor.
public enum DictationPhase: Sendable, Equatable {
    case idle
    /// Trigger down, minimum hold not reached. Nothing is visible.
    case armed(DictationMode)
    /// Push-to-talk, hold confirmed.
    case listening(DictationMode)
    /// Hands-free.
    case locked(DictationMode)
    case transcribing(DictationMode)
    case cleaning(DictationMode)
    case inserting
    /// Includes errors. Returns to idle after `notice.duration` unless another take starts.
    case notice(Notice)

    public var isRecording: Bool {
        switch self {
        case .armed, .listening, .locked: true
        default: false
        }
    }

    public var isProcessing: Bool {
        switch self {
        case .transcribing, .cleaning, .inserting: true
        default: false
        }
    }
}

public enum PipelineStage: String, Sendable {
    case transcribing, cleaning, inserting
}
