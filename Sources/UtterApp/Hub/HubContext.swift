import AppKit
import UtterCore
import UtterUI

/// The services the Hub's screens read and act through. Screens bind these to the value-driven UtterUI pages;
/// the pages never see a store.
@MainActor
final class HubContext {
    let model: AppModel
    let actions: AppActions
    let settings: SettingsStore
    let history: HistoryStore
    let lexicon: LexiconStore
    let scratchpad: ScratchpadStore
    let frontmost: FrontmostAppTracker
    /// Navigation state, kept while Yapnip runs so a reopened Hub returns to the last page.
    let hub: HubModel
    /// Hands focus back to the app that was in front before Yapnip, then inserts the take there.
    let insertAtCaret: (TakeID) -> Void

    /// The Notetaker (SPEC 14.16): the meeting being recorded, the backlogs and the setup rows.
    var meeting: MeetingModel { model.meeting }
    /// The meeting store, the engines and the Notetaker's actions; nil before launch made them.
    var meetings: MeetingCoordinator? { MeetingCoordinator.shared }

    init(model: AppModel, actions: AppActions, settings: SettingsStore, history: HistoryStore, lexicon: LexiconStore,
         scratchpad: ScratchpadStore = ScratchpadStore(), frontmost: FrontmostAppTracker, hub: HubModel = HubModel(),
         insertAtCaret: @escaping (TakeID) -> Void) {
        self.model = model
        self.actions = actions
        self.settings = settings
        self.history = history
        self.lexicon = lexicon
        self.scratchpad = scratchpad
        self.frontmost = frontmost
        self.hub = hub
        self.insertAtCaret = insertAtCaret
    }

    /// Copies a take's final text (else what was said) to the clipboard.
    func copyTake(_ id: TakeID) {
        let history = history
        Task {
            guard let record = await history.record(id: id),
                  let text = record.finalText ?? record.rulesText ?? record.rawText, !text.isEmpty else {
                NSSound.beep()
                return
            }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }

    /// "Sam" from the account's full name; nil when it is empty.
    var firstName: String? {
        NSFullUserName().split(separator: " ").first.map(String.init)
    }

    /// The trigger keycap: the Option glyph with its side.
    var triggerSide: String? {
        switch settings.settings.triggerSide {
        case .right: "right"
        case .left: "left"
        case .either: nil
        }
    }
}
