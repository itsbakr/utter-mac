import AppKit
import SwiftUI
import UtterCore
import UtterUI

/// Styles: binds the style rules in `SettingsStore` and the all-time style counts from `HistoryStore` to the
/// Styles page. Rules are written straight to the settings, which save on change; the next take uses them.
struct StylesScreen: View {
    let context: HubContext
    @State private var counts: [AppStyle: Int] = [:]
    @State private var installed: Set<String> = []

    var body: some View {
        @Bindable var store = context.settings
        StylesPage(settings: $store.settings, data: data(store.settings),
                   search: HubPageSearch(text: context.hub.searchText(for: .styles), prompt: "Search apps and sites"))
            .task(id: context.hub.refreshToken) {
                counts = await context.history.stats(since: .distantPast).styleCounts
                installed = Self.installedApps(context.settings.settings)
            }
            .onChange(of: store.settings.styleOverrides) { installed = Self.installedApps(store.settings) }
            .onChange(of: store.settings.insertionOverrides) { installed = Self.installedApps(store.settings) }
    }

    private func data(_ settings: UtterCore.Settings) -> StylesPageData {
        let ruleApps = settings.styleOverrides.filter { $0.match == .bundleID }.map(\.value) + settings.insertionOverrides.keys
        var names: [String: String] = [:]
        for id in ruleApps { names[id] = AppNames.name(for: id) }
        return StylesPageData(styleCounts: counts, installed: installed, appNames: names,
                              lastApp: context.frontmost.last.map { LastApp(bundleID: $0.bundleID, name: $0.name) },
                              browserBundleID: Self.defaultBrowser)
    }

    /// The catalog's apps and the rules' apps that Launch Services can find.
    private static func installedApps(_ settings: UtterCore.Settings) -> Set<String> {
        let ids = StyleCatalog.known.filter { $0.kind == .app }.map(\.value)
            + settings.styleOverrides.filter { $0.match == .bundleID }.map(\.value) + settings.insertionOverrides.keys
        return Set(ids.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil })
    }

    private static var defaultBrowser: String? {
        guard let url = URL(string: "https://example.com"),
              let app = NSWorkspace.shared.urlForApplication(toOpen: url) else { return nil }
        return Bundle(url: app)?.bundleIdentifier
    }
}
