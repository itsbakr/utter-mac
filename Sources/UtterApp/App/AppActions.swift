import Foundation
import UtterCore

/// Everything the UI can ask the app to do. Implemented by `DictationCoordinator`.
@MainActor
protocol AppActions: AnyObject {
    func stopFromPill()
    func cancelFromPill()
    func undoCancel(_ id: TakeID)
    func pasteLast()
    func copyLast()
    /// "Use raw text for last take": the light text in place of the last cleaned insertion (SPEC 7.7).
    /// `activityAtOpen` is `activityCount()` taken when the menu holding the item opened; nil for the bar's chip.
    func undoCleanup(activityAtOpen: Int?)
    /// Physical key-downs and clicks seen since launch, so a menu can note the count when it opens.
    func activityCount() -> Int
    /// Lists the microphones again, for Settings > Microphone (SPEC 5.12).
    func refreshInputDevices()
    /// Reads the local day's takes and words again for the menu (SPEC 9.10), after history changed outside a take.
    func refreshToday()
    func retry(_ id: TakeID, model: WhisperModel?, style: AppStyle?)
    func insertAtCaret(_ id: TakeID)
    func setPaused(_ paused: Bool)
    func hidePill(for interval: TimeInterval)
    func addSelectionToDictionary()
    func saveGroqKey(_ key: String) -> Bool
    func deleteGroqKey()
    func testGroqKey(_ key: String?) async -> Bool
    func importDevKeyFromEnv() -> Bool
    func requestPermissions()
    /// Start notes from a menu or the Hub (SPEC 14.1): the one start path, consent card included.
    func startNotes()
    func stopNotes()
    /// The live meeting's window, else the Hub's Notetaker page.
    func openNotes()
    func setNotesPaused(_ paused: Bool)
    func setNotesMicMuted(_ muted: Bool)
}
