import SwiftUI
import UtterCore
import UtterUI

/// Settings: binds `SettingsStore`, `AppModel` and the Scratchpad shortcut to the Settings page. Every control
/// writes the stored settings, which save on change; the pane is the Hub's, so deep links (Settings > Models,
/// Settings > Permissions) land on it. Permissions refresh every second while that pane shows, and System Audio
/// Recording every 1.5 s while Notetaker does.
struct SettingsScreen: View {
    let context: HubContext
    @State private var model = SettingsScreenModel()

    var body: some View {
        @Bindable var hub = context.hub
        @Bindable var store = context.settings
        SettingsPage(pane: $hub.settingsPane, settings: $store.settings, data: model.data(context),
                     actions: model.actions(context),
                     search: HubPageSearch(text: hub.searchText(for: .settings), prompt: "Search settings"))
            .task(id: context.hub.refreshToken) { await model.reload(context) }
            .task(id: hub.settingsPane) {
                switch hub.settingsPane {
                case .permissions: await model.pollPermissions(context)
                case .notetaker: await model.pollNotetaker(context)
                case .general: context.actions.refreshInputDevices()
                default: break
                }
            }
            .onChange(of: hub.settingsPane) { model.stopRecording() }
            .onDisappear { model.stopRecording() }
    }
}
