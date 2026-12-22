import Observation
import SwiftUI
import UtterCore
import UtterUI

/// Counts the sidebar loads from the stores: takes today on the local day, dictionary and snippet sizes, notes.
@MainActor
@Observable
final class HubCounts {
    var historyToday = 0
    var dictionaryWords = 0
    /// Teach Yapnip suggestions waiting in Dictionary ("1 new · 147").
    var dictionarySuggestions = 0
    var snippets = 0
    var scratchpadNotes = 0

    func reload(_ context: HubContext) async {
        let lexicon = context.lexicon.snapshot
        dictionaryWords = lexicon.entries.count
        snippets = lexicon.snippets.count
        if let controller = ScratchpadController.shared {
            // The controller counts the shared store's notes; reading the files again would race its editors
            scratchpadNotes = controller.noteCount
        } else {
            // Reading the note files stays off the main actor
            let scratchpad = context.scratchpad
            scratchpadNotes = await Task.detached { scratchpad.load().count }.value
        }
        historyToday = await context.history.today().shownTakes
        let settings = context.settings.settings
        dictionarySuggestions = settings.textRetention == .none || !settings.suggestSpellingsEnabled ? 0
            : await TeachUtterSuggestions.load(history: context.history, lexicon: context.lexicon,
                                               learned: LearnedStore()).count
    }
}

/// The Hub window's root: the shell with the live sidebar, each page's screen, and reloads on `refreshToken`.
struct HubRootView: View {
    let context: HubContext
    @State private var counts = HubCounts()

    var body: some View {
        HubShell(model: context.hub, sidebar: sidebar, onProblem: { _ in }) { section in
            HubPages.page(section, context: context)
        }
        .environment(\.hubBrandIcon, NSApp.applicationIconImage)
        .task(id: context.hub.refreshToken) { await counts.reload(context) }
        // Notes made with the anywhere shortcut or the resting bar move the badge while the Hub is open
        .onChange(of: ScratchpadController.shared?.noteCount) { Task { await counts.reload(context) } }
    }

    /// Reads `AppModel` and the settings in `body`, so status and quota changes redraw the sidebar.
    private var sidebar: HubSidebarData {
        let model = context.model
        let settings = context.settings.settings
        let quota = HomeQuota(summary: model.quota, limits: settings.limits)
        return HubSidebarData(status: status(model, settings), historyToday: counts.historyToday,
                              dictionaryWords: counts.dictionaryWords, dictionarySuggestions: counts.dictionarySuggestions,
                              snippets: counts.snippets,
                              scratchpadNotes: counts.scratchpadNotes, triggerKey: "⌥", triggerSide: context.triggerSide,
                              microphoneName: model.inputDeviceName.map(MicrophoneChoices.shortName) ?? "System microphone",
                              groqShare: quota.tightestShare,
                              problem: problem(model),
                              meetingRecording: model.meeting.live != nil,
                              meetingsTranscribing: model.meeting.transcribingCount)
    }

    private func status(_ model: AppModel, _ settings: UtterCore.Settings) -> HubStatus {
        if settings.paused { return HubStatus(.paused, "Paused") }
        if !model.accessibilityTrusted { return HubStatus(.attention, "Needs Accessibility") }
        if !model.microphoneAuthorized { return HubStatus(.attention, "Needs the microphone") }
        if model.hotkeyStatus != .running { return HubStatus(.attention, "Trigger key is off") }
        if !model.hasGroqKey || model.keychainDenied { return HubStatus(.attention, "No Groq key") }
        if model.quota.cooldowns.values.contains(where: { $0 > Date() }) { return HubStatus(.attention, "Rate limited") }
        switch model.phase {
        case .listening, .locked: return HubStatus(.busy, "Listening")
        case .transcribing, .cleaning, .inserting: return HubStatus(.busy, "Working")
        default: return .ready
        }
    }

    private func problem(_ model: AppModel) -> HubProblem? {
        if !model.accessibilityTrusted || model.hotkeyStatus != .running {
            return HubProblem("\(AppIdentity.name) can't hear the trigger key", detail: "Open Permissions", route: .settings(.permissions))
        }
        if !model.microphoneAuthorized {
            return HubProblem("\(AppIdentity.name) can't use the microphone", detail: "Open Permissions", route: .settings(.permissions))
        }
        if !model.hasGroqKey || model.keychainDenied {
            return HubProblem("Add your Groq key to dictate", detail: "Open Models", route: .settings(.models))
        }
        return nil
    }
}

/// The screen of each page. Each screen lives in Hub/Screens/<Page>Screen.swift and binds the stores to its
/// UtterUI page.
@MainActor
enum HubPages {
    @ViewBuilder
    static func page(_ section: HubSection, context: HubContext) -> some View {
        switch section {
        case .home: HomeScreen(context: context)
        case .insights: InsightsScreen(context: context)
        case .history: HistoryScreen(context: context)
        case .notetaker: NotetakerScreen(context: context)
        case .dictionary: DictionaryScreen(context: context)
        case .snippets: SnippetsScreen(context: context)
        case .styles: StylesScreen(context: context)
        case .scratchpad: ScratchpadScreen(context: context)
        case .settings: SettingsScreen(context: context)
        }
    }
}
