import SwiftUI
import UtterCore

/// Settings (DESIGN 10.5, 10.12 to 10.14): the pane strip (General, Shortcuts, Models, Notetaker, Privacy, Permissions) over
/// the selected pane. Typing in the toolbar search lists the matching settings across panes; a result opens its
/// pane.
///
/// Value driven: the stored settings come in as a binding and every write goes straight to it; the rest comes in
/// `data`, and anything with a side effect (the login item, the Keychain, deleting, permissions) goes out
/// through `actions`.
public struct SettingsPage: View {
    @Binding var pane: HubSettingsPane
    @Binding var settings: UtterCore.Settings
    let data: SettingsPageData
    let actions: SettingsActions
    let search: HubPageSearch?

    public init(pane: Binding<HubSettingsPane>, settings: Binding<UtterCore.Settings>, data: SettingsPageData,
                actions: SettingsActions = SettingsActions(), search: HubPageSearch? = nil) {
        _pane = pane
        _settings = settings
        self.data = data
        self.actions = actions
        self.search = search
    }

    private var query: String { search?.text.wrappedValue.trimmingCharacters(in: .whitespaces) ?? "" }

    public var body: some View {
        VStack(spacing: 16) {
            if query.isEmpty {
                SettingsPaneStrip(pane: $pane, attention: attention)
                paneContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                SettingsSearchResults(query: query, showsSuggest: data.suggestSpellings != nil) { entry in
                    search?.text.wrappedValue = ""
                    pane = entry.pane
                }
            }
        }
        .hubPage("Settings", subtitle: query.isEmpty ? SettingsText.subtitle(pane) : "Results for \u{201C}\(query)\u{201D}",
                 search: search)
    }

    /// Panes with something to fix: a missing permission, no usable Groq key.
    private var attention: Set<HubSettingsPane> {
        var out: Set<HubSettingsPane> = []
        if !data.permissions.missing.isEmpty || !data.permissions.hotkeyRunning { out.insert(.permissions) }
        if !data.groqKey.hasKey || data.groqKey.keychainDenied { out.insert(.models) }
        return out
    }

    @ViewBuilder private var paneContent: some View {
        switch pane {
        case .general: SettingsGeneralPane(settings: $settings, data: data, actions: actions)
        case .shortcuts: SettingsShortcutsPane(settings: $settings, data: data, actions: actions)
        case .models: SettingsModelsPane(settings: $settings, data: data, actions: actions)
        case .notetaker: SettingsNotetakerPane(settings: $settings, data: data, actions: actions)
        case .privacy: SettingsPrivacyPane(settings: $settings, data: data, actions: actions)
        case .permissions: SettingsPermissionsPane(data: data.permissions, now: data.now, actions: actions)
        }
    }
}

/// Settings that match the search, grouped by pane; a click opens the pane.
private struct SettingsSearchResults: View {
    @Environment(\.hubPalette) private var p
    let query: String
    let showsSuggest: Bool
    let open: (SettingsSearchEntry) -> Void

    var body: some View {
        let matches = SettingsSearchEntry.all.filter { $0.matches(query) && (showsSuggest || $0.title != "Suggest spellings from my history") }
        if matches.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 22, weight: .semibold)).foregroundStyle(p.text3)
                Text("No settings match \u{201C}\(query)\u{201D}").font(HubFont.title3).foregroundStyle(p.text)
                Text("Try a word such as microphone, shortcut, key or history.").font(HubFont.callout).foregroundStyle(p.text2)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 48)
            .background(CardBackground(radius: HubRadius.card))
        } else {
            VStack(alignment: .leading, spacing: 18) {
                ForEach(HubSettingsPane.allCases) { pane in
                    let rows = matches.filter { $0.pane == pane }
                    if !rows.isEmpty {
                        SettingsFormCard(pane.title) {
                            ForEach(Array(rows.enumerated()), id: \.element.id) { index, entry in
                                Button { open(entry) } label: {
                                    SettingsRow(entry.symbol, tile: entry.tile, title: entry.title, detail: "In \(pane.title)",
                                                divider: index < rows.count - 1) {
                                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold))
                                            .foregroundStyle(p.text3)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("\(entry.title), in \(pane.title)")
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }
}
