import Foundation
import Synchronization
import UtterCore

/// One take from key-down to its history row. Owned by `DictationCoordinator` on the main actor.
@MainActor
final class LiveTake {
    let id: TakeID
    var mode: DictationMode
    let locked: Bool
    /// Settings and dictionary as they were at key-down; the take never sees later edits.
    let settings: Settings
    let lexicon: Lexicon
    let session: TranscriptionSession
    /// Cleans finished sentences while recording (SPEC 5.11); nil when the setting or cleanup is off.
    let progressive: ProgressiveCleanup?
    var record: HistoryRecord
    /// armed, listening or locked while recording; transcribing, cleaning or inserting after the stop.
    var phase: DictationPhase

    var contextTask: Task<DictationContext, Never>?
    /// The latest context from `contextTask`.
    var context: DictationContext?
    var micRequested = false
    var micStarted = false
    var confirmed = false
    var startSoundPending = false
    /// Password field or denylisted app: the take is dropped without a Cancelled notice.
    var blocked: NoticeKind?
    var micFailure: String?
    var keyUpUptime: TimeInterval = 0
    var chunksSubmitted = 0
    /// Chunk uploads in arrival order, so `finish(tail:)` never overtakes a late `submit`.
    var submitChain: Task<Void, Never>?
    var task: Task<Void, Never>?
    var cancelledByUser = false

    init(id: TakeID, mode: DictationMode, locked: Bool, settings: Settings, lexicon: Lexicon,
         session: TranscriptionSession, progressive: ProgressiveCleanup? = nil) {
        self.id = id
        self.mode = mode
        self.locked = locked
        self.settings = settings
        self.lexicon = lexicon
        self.session = session
        self.progressive = progressive
        record = HistoryRecord(id: id, status: .recording, mode: mode, style: .general)
        phase = locked ? .locked(mode) : .armed(mode)
    }

    var config: PipelineConfig { settings.pipelineConfig }

    func apply(_ context: DictationContext) {
        record.appBundleID = context.target.bundleID
        record.appName = context.target.name
        record.domain = context.target.domain
        record.style = context.style
    }
}

/// The value the `{clipboard}` snippet variable reads, captured at key-down on the main actor.
final class ClipboardSnapshot: Sendable {
    private let value = Mutex<String?>(nil)
    func set(_ text: String?) { value.withLock { $0 = text } }
    func get() -> String? { value.withLock { $0 } }
}
