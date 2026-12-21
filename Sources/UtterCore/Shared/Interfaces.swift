import Foundation

/// Groq Whisper. Implemented by `GroqClient`; tests use stubs.
public protocol TranscriptionService: Sendable {
    /// Throws `GroqError`.
    func transcribe(_ request: TranscriptionRequest) async throws -> TranscriptionResponse
}

/// Groq chat completions. Implemented by `GroqClient`; tests use stubs.
public protocol ChatService: Sendable {
    /// Throws `GroqError`.
    func complete(_ request: ChatRequest) async throws -> ChatResponse
}

/// Chat completions for dictation (cleanup and Command Mode). The Notetaker asks for `ChatService` instead.
public protocol CleanupService: ChatService {}

/// Microphone capture. Implemented by `AudioCapture` (UtterApp/Audio).
/// Every method may be called from any thread and returns quickly; engine work runs on the recorder's own queue.
public protocol AudioRecorder: AnyObject, Sendable {
    /// Single consumer: the coordinator.
    var events: AsyncStream<RecorderEvent> { get }
    /// True once the current take has a voiced run of at least 0.25 s. Read on the event tap thread.
    var hasVoicedAudio: Bool { get }
    /// Seconds recorded in the current take.
    var currentDuration: TimeInterval { get }
    /// Build the engine graph at launch without starting the mic.
    func prepare()
    /// Key-down: start the engine if needed and begin a take, appending raw PCM to `pcmURL`.
    func begin(take: TakeID, pcmURL: URL)
    /// Stop the take and return it; stops the engine.
    func finish() async throws -> RecordedTake
    /// Cancel the take. Returns the take (PCM kept on disk) when `keepAudio`, else deletes it and returns nil.
    func abort(keepAudio: Bool) async -> RecordedTake?
    /// Tap: drop the take's audio but keep the engine running for the double-tap window.
    func discardKeepingEngine()
    func stopEngine()
}

/// A gesture and the source event's timestamp in host nanoseconds, when it came from the event tap.
public struct HotkeyAction: Sendable {
    public let action: GestureAction
    public let eventNanos: UInt64?

    public init(_ action: GestureAction, eventNanos: UInt64? = nil) {
        self.action = action
        self.eventNanos = eventNanos
    }
}

/// The event tap. Implemented by `EventTapMonitor` (UtterApp/Hotkey).
public protocol HotkeyEvents: AnyObject, Sendable {
    /// Single consumer: the coordinator.
    var actions: AsyncStream<HotkeyAction> { get }
    func start(config: GestureConfig) -> HotkeyStatus
    func update(config: GestureConfig)
    func stop()
    /// Thread-safe; used for `.pipelineBusy`, `.externalStop` and `.externalCancel`.
    func send(_ input: GestureInput)
    func setVoicedProbe(_ probe: @escaping @Sendable () -> Bool)
    /// Count of physical key-downs and clicks seen since launch (never their content).
    func activityCount() -> Int
}

public enum HotkeyStatus: Sendable, Equatable {
    case running
    case needsAccessibility
    case needsInputMonitoring
    case failed(String)
}

/// Frontmost app, AX focus and caret context. Implemented by `AXContextProvider` (UtterApp/Insertion).
public protocol ContextProvider: Sendable {
    /// Called at key-down; must finish within about 30 ms for the style (AX timeouts 0.25 s per call).
    func capture(takeID: TakeID, mode: DictationMode, settings: Settings) async -> DictationContext
    /// Command Mode fallback after key-up: Cmd+C with pasteboard snapshot and restore, up to 250 ms.
    func readSelectionWithCopy() async -> String?
}

/// Text insertion. Implemented by `PasteInserter` (UtterApp/Insertion).
@MainActor
public protocol Inserter: AnyObject {
    func insert(_ request: InsertionRequest) async -> InsertionOutcome
    /// Copy without restoring the previous clipboard (copy last, no-field fallback).
    func copy(_ text: String) async
}
