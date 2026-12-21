import Foundation
import Observation
import UtterCore

/// Observable state shared by the coordinator (writer) and the UI (reader). Main actor only.
@MainActor
@Observable
final class AppModel {
    var phase: DictationPhase = .idle
    /// 0...1 input level for the pill bars, about 30 updates a second while recording.
    var level: Float = 0
    var recordingStartedAt: Date?
    var selectionLength: Int?
    var quota = QuotaSummary()
    /// Takes and words of the local calendar day (SPEC 9.10), refreshed after each take.
    var today = DayTotals(day: LocalDay.today())
    var hotkeyStatus: HotkeyStatus = .running
    var microphoneAuthorized = false
    var accessibilityTrusted = false
    var hasGroqKey = false
    /// The launch Keychain read was denied or failed: requests have no key until it is saved again.
    var keychainDenied = false
    var lastResultText: String?
    /// The take `lastResultText` came from, so Paste last still has its text when retention dropped it.
    var lastResultID: TakeID?
    /// Set while Secure Event Input is held by another app; shown in the menu.
    var secureInputHolder: String?
    /// The cleanup prompts failed to load: takes get the rules text only.
    var promptsMissing = false
    /// Every input device, the system default and the one takes record from (SPEC 5.12), kept current on hot-plug.
    var inputs = InputDeviceStatus()
    /// The take whose cleanup Undo cleanup can replace with the light text now (SPEC 7.7); nil when none can.
    var undoCleanupTakeID: TakeID?
    /// The Notetaker's state (SPEC 14.16): the meeting being recorded for the menu, the pill and the sidebar.
    let meeting = MeetingModel()

    /// The microphone takes record from, for the pill, the menus and the Hub sidebar.
    var inputDeviceName: String? { inputs.inUse?.name }
}
