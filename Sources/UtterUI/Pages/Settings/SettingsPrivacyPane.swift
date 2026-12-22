import SwiftUI
import UtterCore

/// Settings > Privacy (DESIGN 10.13): what Yapnip keeps and for how long, the apps it never dictates into, what
/// leaves the Mac, and deleting history and notes.
struct SettingsPrivacyPane: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubViewport) private var viewport
    @Binding var settings: UtterCore.Settings
    let data: SettingsPageData
    let actions: SettingsActions
    @State private var confirm: Deletion?
    @State private var addingBundleID = false

    private enum Deletion: Identifiable {
        case history, notes
        var id: Self { self }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(spacing: 18) {
                keeps
                NeverDictateCard(data: data, isDefaultList: settings.denylistBundleIDs == UtterCore.Settings.defaultDenylist,
                                 actions: actions, addingBundleID: $addingBundleID)
            }
            .frame(maxWidth: .infinity)

            VStack(spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    SectionHeader("What leaves your Mac")
                    DataFlowCard(onDataControls: actions.openGroqDataControls)
                }
                delete
            }
            .frame(width: viewport.isNarrow ? 340 : 400)
        }
        .confirmationDialog(confirmTitle, isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
                            titleVisibility: .visible) {
            switch confirm {
            case .history:
                Button("Delete all history", role: .destructive) { actions.deleteAllHistory() }
            case .notes:
                Button("Delete all notes", role: .destructive) { actions.deleteAllNotes() }
            case nil:
                EmptyView()
            }
        } message: {
            Text("This cannot be undone.")
        }
        .sheet(isPresented: $addingBundleID) {
            BundleIDSheet(onAdd: { actions.addDenylistApp($0); addingBundleID = false }, onCancel: { addingBundleID = false })
                .hubTheme()
        }
    }

    private var confirmTitle: String {
        switch confirm {
        case .history: "Delete every take, its text and its audio?"
        case .notes: "Delete every Scratchpad note?"
        case nil: ""
        }
    }

    private var keeps: some View {
        SettingsFormCard("What \(AppIdentity.name) keeps", footer: "Counts and timings stay when text goes, so Insights keep working.") {
            SettingsRow("waveform", tile: .blue, title: "Audio of each take",
                        detail: "For replay and Retry. Failed takes keep it a day at least") {
                HubPopUp("Audio of each take", selection: $settings.audioRetention,
                         options: AudioRetention.allCases.map { ($0, SettingsText.audioRetention($0)) }, width: 124)
            }
            SettingsRow("text.alignleft", tile: .violet, title: "Text of each take", detail: "What you said and the cleaned text",
                        divider: data.suggestSpellings != nil) {
                HubPopUp("Text of each take", selection: $settings.textRetention,
                         options: TextRetention.allCases.map { ($0, SettingsText.textRetention($0)) }, width: 124)
            }
            if let suggest = data.suggestSpellings {
                SettingsRow("sparkles", tile: .mint, title: "Suggest spellings from my history",
                            detail: "Reads saved takes on this Mac only", divider: false) {
                    HubSwitch("Suggest spellings from my history", isOn: Binding(get: { suggest }, set: actions.setSuggestSpellings))
                }
            }
        }
    }

    private var delete: some View {
        SettingsFormCard("Delete", footer: data.deleteMessage.map { "\($0). Your dictionary and snippets always stay." }
                            ?? "Your dictionary and snippets always stay.") {
            SettingsRow("clock.fill", tile: .blue, title: "Delete all history",
                        detail: data.takeCount == 0 ? "No takes saved" : "\(HubFormat.takes(data.takeCount)) and their audio") {
                Button("Delete…") { confirm = .history }
                    .buttonStyle(.hub(.danger, compact: true))
                    .disabled(data.takeCount == 0)
                    .accessibilityLabel("Delete all history, \(HubFormat.takes(data.takeCount))")
            }
            SettingsRow("square.and.pencil", tile: .teal, title: "Delete all notes",
                        detail: data.noteCount == 0 ? "No notes saved"
                            : HubFormat.count(data.noteCount, "Scratchpad note", "Scratchpad notes"), divider: false) {
                Button("Delete…") { confirm = .notes }
                    .buttonStyle(.hub(.danger, compact: true))
                    .disabled(data.noteCount == 0)
                    .accessibilityLabel("Delete all notes, \(HubFormat.count(data.noteCount, "note", "notes"))")
            }
        }
    }
}

/// The apps Yapnip never records or reads context in: installed ones with their icons, a line for the password
/// managers not installed, Add app and Restore.
private struct NeverDictateCard: View {
    @Environment(\.hubPalette) private var p
    let data: SettingsPageData
    let isDefaultList: Bool
    let actions: SettingsActions
    @Binding var addingBundleID: Bool

    var body: some View {
        let shown = data.denylist.filter { $0.isInstalled || !$0.isBuiltIn }
        let notInstalled = data.denylist.filter { !$0.isInstalled && $0.isBuiltIn }.count
        SettingsFormCard("Never dictate into", footer: "Password fields are always off, in every app.") {
            ForEach(shown) { app in row(app) }
            HStack(spacing: 8) {
                Text(caption(notInstalled: notInstalled, shown: shown.count))
                    .font(HubFont.subheadline).foregroundStyle(p.text3)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if !isDefaultList {
                    Button("Restore", action: actions.restoreDenylist).buttonStyle(.hub(.bordered, compact: true))
                        .help("Put back the built-in list")
                }
                Menu {
                    if let last = data.lastApp, !data.denylist.contains(where: { $0.bundleID == last.bundleID }) {
                        Button("Add \(last.name)") { actions.addDenylistApp(last.bundleID) }
                    }
                    Button("Add by bundle ID…") { addingBundleID = true }
                } label: {
                    HubButtonLabel("Add app", symbol: "plus")
                }
                .menuStyle(.button)
                .buttonStyle(.hub(.bordered, compact: true))
                .menuIndicator(.hidden)
                .fixedSize()
            }
            .padding(.vertical, 12)
        }
    }

    private func caption(notInstalled: Int, shown: Int) -> String {
        if notInstalled > 0 {
            return HubFormat.count(notInstalled, "more password manager", "more password managers") + ", if you install them"
        }
        return shown == 0 ? "No apps yet" : "\(AppIdentity.name) never records or reads context in these apps"
    }

    private func row(_ app: DenylistApp) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                AppIconView(bundleID: app.bundleID, size: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text(app.name).font(HubFont.bodyMedium).foregroundStyle(p.text)
                    if !app.isInstalled {
                        Text(app.bundleID).font(HubFont.subheadline).foregroundStyle(p.text3)
                    }
                }
                Spacer()
                Text(app.isBuiltIn ? "Built in" : "Added").font(HubFont.subheadline).foregroundStyle(p.text3)
                Button { actions.removeDenylistApp(app.bundleID) } label: {
                    Image(systemName: "minus.circle").font(.system(size: 12, weight: .semibold)).foregroundStyle(p.text3)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Allow dictating into \(app.name)")
                .accessibilityLabel("Remove \(app.name)")
            }
            .padding(.vertical, 9)
            .accessibilityElement(children: .contain)
            Rectangle().fill(p.hairline).frame(height: 1).padding(.leading, 38)
        }
    }
}

/// A bundle ID typed by hand, for apps that are not running.
private struct BundleIDSheet: View {
    @Environment(\.hubPalette) private var p
    let onAdd: (String) -> Void
    let onCancel: () -> Void
    @State private var text = ""

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Never dictate into an app").font(HubFont.title3).foregroundStyle(p.text)
                Text("Type the app's bundle ID. \(AppIdentity.name) will not record or read context while it is in front.")
                    .font(HubFont.callout).foregroundStyle(p.text2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            TextField("Bundle ID", text: $text, prompt: Text("com.example.app"))
                .textFieldStyle(.roundedBorder)
                .onSubmit { if !trimmed.isEmpty { onAdd(trimmed) } }
            HStack {
                Spacer()
                Button("Cancel", action: onCancel).buttonStyle(.hubBordered).keyboardShortcut(.cancelAction)
                Button("Add") { onAdd(trimmed) }.buttonStyle(.hubProminent).keyboardShortcut(.defaultAction)
                    .disabled(trimmed.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 400)
        .background(HubCanvas())
    }
}

/// What goes to Groq and what never leaves (DESIGN 8.21): This Mac and Groq joined by a dashed line with two
/// packets, then three facts.
private struct DataFlowCard: View {
    @Environment(\.hubPalette) private var p
    let onDataControls: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 0) {
                endpoint(symbol: "laptopcomputer", tile: .slate, title: "This Mac")
                ZStack {
                    DashedLine().stroke(p.accent.opacity(0.45), style: StrokeStyle(lineWidth: 1.5, dash: [3, 4]))
                        .frame(height: 1)
                    HStack(spacing: 26) {
                        packet("waveform")
                        packet("text.alignleft")
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 8)
                endpoint(symbol: "bolt.fill", tile: .amber, title: "Groq")
            }
            .padding(.vertical, 6)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Audio and text go from this Mac to Groq")
            VStack(alignment: .leading, spacing: 8) {
                fact("arrow.up.right", p.accent, "Sent for each take",
                     "The audio to Whisper, then the words and up to 40 dictionary words to cleanup. "
                        + "Command Mode adds the selection.")
                fact("sparkles", p.peachText, "Sent when you click Polish", "That note's text, once")
                fact("person.2.wave.2.fill", p.accent, "Sent after you start meeting notes",
                     "Apple Speech can transcribe both sides locally. If it’s off, unavailable or fails, audio goes to Groq. Groq uses meeting details, transcript text and My thoughts for notes, summaries and answers.")
                fact("waveform.badge.magnifyingglass", p.goodText, "Call detection stays on this Mac",
                     "\(AppIdentity.name) checks apps and supported browser tabs for call activity. Recording starts when you choose to take notes.")
                fact("lock.fill", p.goodText, "Never sent",
                     "Dictation history, Insights, snippets, and the browser addresses and window titles read by call detection")
            }
            .padding(.top, 12)
            SettingsLink("Groq's data controls", action: onDataControls)
                .padding(.top, 10)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CardBackground(radius: HubRadius.card))
    }

    private func endpoint(symbol: String, tile: HubTile, title: String) -> some View {
        VStack(spacing: 5) {
            IconTile(symbol, tile: tile, size: 36, glyph: 16)
            Text(title).font(HubFont.subheadlineSemibold).foregroundStyle(p.text)
        }
        .frame(width: 70)
    }

    private func packet(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.system(size: 9, weight: .bold)).foregroundStyle(p.accentStrong)
            .frame(width: 24, height: 24)
            .background(Circle().fill(p.control).shadow(color: p.shadowNear, radius: 1, y: 1))
            .overlay(Circle().strokeBorder(p.hairline, lineWidth: 1))
    }

    private func fact(_ symbol: String, _ color: Color, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).font(.system(size: 10, weight: .bold)).foregroundStyle(color)
                .frame(width: 22, height: 22)
                .background(Circle().fill(color.opacity(0.12)))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(HubFont.calloutSemibold).foregroundStyle(p.text)
                Text(detail).font(HubFont.subheadline).foregroundStyle(p.text2).lineSpacing(1)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct DashedLine: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return path
    }
}
