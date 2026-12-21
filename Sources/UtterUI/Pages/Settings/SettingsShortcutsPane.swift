import SwiftUI
import UtterCore

/// Settings > Shortcuts (DESIGN 10.12): the trigger key and its timing, the chords that work in every app, the
/// Hub's own keys, and a field to try the trigger in.
struct SettingsShortcutsPane: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubViewport) private var viewport
    @Binding var settings: UtterCore.Settings
    let data: SettingsPageData
    let actions: SettingsActions

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(spacing: 18) {
                talk
                HubKeysCard()
            }
            .frame(maxWidth: .infinity)

            VStack(spacing: 18) {
                anywhere
                PracticeCard(triggerLabel: data.triggerLabel, result: data.practice)
            }
            .frame(width: viewport.isNarrow ? 340 : 400)
        }
    }

    private var talk: some View {
        let key = data.triggerKey
        return SettingsFormCard("Talk", footer: "Double-tap within \(settings.doubleTapWindowMs) ms; tap again to stop. "
                                + "Esc cancels, other keys pass through.") {
            SettingsRow("option", tile: .violet, title: "Trigger key", detail: "Hold to talk, let go to paste") {
                HubPopUp("Trigger key", selection: $settings.triggerSide,
                         options: TriggerSide.allCases.map { ($0, SettingsText.trigger($0)) }, width: 150)
            }
            SettingsRow("hand.tap.fill", tile: .blue, title: "Minimum hold", detail: "Shorter taps pass through") {
                HStack(spacing: 10) {
                    HubSlider("Minimum hold", value: Binding(get: { Double(min(max(settings.minHoldMs, 150), 300)) },
                                                            set: { settings.minHoldMs = Int(($0 / 10).rounded()) * 10 }),
                              in: 150...300, step: 10)
                        .frame(width: 110)
                    Text("\(settings.minHoldMs) ms").font(HubFont.calloutMedium).monospacedDigit().foregroundStyle(p.text)
                        .frame(width: 52, alignment: .trailing)
                }
            }
            SettingsRow("lock.fill", tile: .coral, title: "Double-tap for hands-free", detail: "Tap twice to lock the mic") {
                HStack(spacing: 10) {
                    KeyCombo([key, key], compact: false)
                    HubPopUp("Double-tap window", selection: $settings.doubleTapWindowMs,
                             options: SettingsText.doubleTapOptions, width: 104)
                }
            }
            SettingsRow("wand.and.stars", tile: .rose, title: "Command Mode", detail: "Hold ⇧ too to edit the selection",
                        divider: false) {
                HStack(spacing: 10) {
                    KeyCombo(["⇧", key], compact: false)
                    HubSwitch("Command Mode", isOn: $settings.commandModeEnabled)
                }
            }
        }
    }

    private var anywhere: some View {
        SettingsFormCard("Anywhere", footer: "These work in every app, even with the Hub closed.") {
            shortcutRow(.pasteLast, symbol: "doc.on.clipboard.fill", tile: .violet, title: "Paste last take", detail: nil)
            shortcutRow(.copyLast, symbol: "doc.on.doc.fill", tile: .blue, title: "Copy last take", detail: nil)
            shortcutRow(.undoCleanup, symbol: "arrow.uturn.backward", tile: .coral, title: "Undo cleanup",
                        detail: "Puts back what you said")
            shortcutRow(.newNote, symbol: "square.and.pencil", tile: .teal, title: "New Scratchpad note",
                        detail: "Opens a note you can dictate into")
            shortcutRow(.toggleMeeting, symbol: "person.2.wave.2.fill", tile: .indigo, title: "Start or stop notes",
                        detail: "Takes notes in the call you're on", divider: false)
        }
    }

    @ViewBuilder
    private func shortcutRow(_ slot: ShortcutSlot, symbol: String, tile: HubTile, title: String, detail: String?,
                             divider: Bool = true) -> some View {
        if let state = data.shortcuts[slot] {
            SettingsRow(symbol, tile: tile, title: title, detail: state.problem ?? detail, warning: state.problem != nil,
                        divider: divider) {
                ShortcutControl(title: title, state: state, onRecord: { actions.recordShortcut(slot) },
                                onToggle: { actions.setShortcutEnabled(slot, $0) })
            }
        }
    }
}

/// The Hub's own keys as a reference grid of keycaps (View and Window menus).
private struct HubKeysCard: View {
    @Environment(\.hubPalette) private var p
    private let items: [([String], String)] = [
        (["⌘", "1"], "Home"), (["⌘", "2"], "Insights"), (["⌘", "3"], "History"), (["⌘", "4"], "Notetaker"),
        (["⌘", "F"], "Search this page"), (["⌘", ","], "Settings"), (["⌘", "W"], "Close, keep dictating"),
        (["⌘", "↩"], "Insert again"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader("In the Hub")
            VStack(alignment: .leading, spacing: 0) {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                    ForEach(0..<4, id: \.self) { row in
                        GridRow {
                            cell(items[row])
                            cell(items[row + 4])
                        }
                    }
                }
                .padding(.vertical, 14)
                Text("⌘5 to ⌘8 open Dictionary, Snippets, Styles and Scratchpad; ⌘K searches too.")
                    .font(HubFont.subheadline).foregroundStyle(p.text3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 12)
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(CardBackground(radius: HubRadius.card))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Keys in the Hub")
        }
    }

    private func cell(_ item: ([String], String)) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 3) { ForEach(item.0, id: \.self) { KeyCap($0) } }
                .frame(width: 48, alignment: .leading)
            Text(item.1).font(HubFont.callout).foregroundStyle(p.text2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// A practice field for the trigger, with what the newest take did.
private struct PracticeCard: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubRenderMode) private var renderMode
    let triggerLabel: String
    let result: PracticeResult?
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader("Try it here")
            VStack(alignment: .leading, spacing: 10) {
                field
                if let result {
                    HStack(spacing: 6) {
                        Text("Last").font(HubFont.subheadline).foregroundStyle(p.text3)
                        HubTag(HubFormat.span(seconds: result.audioSeconds) + " of audio", symbol: "waveform")
                        statusTag(result)
                        Spacer(minLength: 4)
                        if let latency = result.latencyMs {
                            Text(HubFormat.latency(ms: latency)).font(HubFont.subheadlineMedium).monospacedDigit()
                                .foregroundStyle(p.text2)
                                .accessibilityLabel("Key up to text, \(HubFormat.latency(ms: latency))")
                        }
                    }
                    .accessibilityElement(children: .combine)
                } else {
                    Text("Your newest take shows here: how long, what happened and how fast.")
                        .font(HubFont.subheadline).foregroundStyle(p.text3)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(CardBackground(radius: HubRadius.card))
        }
    }

    @ViewBuilder private var field: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let prompt = "Hold \(triggerLabel) and say a test sentence"
        Group {
            if renderMode {
                HStack(spacing: 2) {
                    Rectangle().fill(p.accent).frame(width: 1.5, height: 16)
                    Text(prompt).font(HubFont.body).foregroundStyle(p.text3)
                    Spacer()
                }
            } else {
                TextField("Practice", text: $text, prompt: Text(prompt), axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(HubFont.body)
                    .lineLimit(1...3)
                    .focused($focused)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 12)
        .frame(minHeight: 44)
        .background(shape.fill(p.diffPane))
        .overlay(shape.strokeBorder(p.accent.opacity(renderMode || focused ? 0.55 : 0.25), lineWidth: 1.5))
        .overlay {
            if renderMode || focused {
                RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(p.accent.opacity(0.18), lineWidth: 3).padding(-3)
            }
        }
        .accessibilityLabel("Practice field")
    }

    @ViewBuilder
    private func statusTag(_ result: PracticeResult) -> some View {
        switch result.status {
        case .inserted: HubTag("Pasted " + HubFormat.words(result.words), symbol: "checkmark", tone: .good)
        case .copied: HubTag("Copied " + HubFormat.words(result.words), symbol: "doc.on.doc", tone: .neutral)
        case .noSpeech: HubTag("No speech heard", symbol: "mic.slash", tone: .warn)
        case .failed: HubTag("Failed", symbol: "exclamationmark.triangle.fill", tone: .warn)
        case .cancelled: HubTag("Cancelled", symbol: "xmark", tone: .neutral)
        default: HubTag("In progress", tone: .neutral)
        }
    }
}
