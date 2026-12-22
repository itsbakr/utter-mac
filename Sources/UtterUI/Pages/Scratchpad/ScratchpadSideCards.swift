import SwiftUI
import UtterCore

/// On the resting bar (DESIGN 10.10): the "Add to resting bar" switch, the hovered bar with its New note button
/// over a sliver of desktop, and the anywhere shortcut with Change.
struct ScratchpadRestingBarCard: View {
    @Environment(\.hubPalette) private var p
    let data: ScratchpadPageData
    let actions: ScratchpadActions

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CardHeader("On the resting bar", symbol: "capsule.fill", tile: .violet) {
                HubSwitch("Add to resting bar", isOn: Binding(get: { data.inRestingBar }, set: { actions.setInRestingBar($0) }))
                    .help("Adds a New note button to the \(AppIdentity.name) bar")
            }
            Text("Adds a New note button to the \(AppIdentity.name) bar, so a note is one click away in any app.")
                .font(HubFont.subheadline)
                .foregroundStyle(p.text3)
                .lineSpacing(1.5)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
            preview
                .frame(height: 60)
                .padding(.top, 12)
            ScratchpadShortcutLine(data: data, actions: actions)
                .padding(.top, 10)
            Spacer(minLength: 0)
        }
        .hubCard(padding: 16)
    }

    /// The bar as it shows on hover; while the bar is hidden in Settings it is faded, with a way to show it.
    private var preview: some View {
        ZStack(alignment: .bottom) {
            ScratchpadWallpaper()
            RestingBarPreview(newNote: data.inRestingBar)
                .padding(.bottom, 11)
                .opacity(data.restingBarShown ? 1 : 0.35)
            if !data.restingBarShown {
                Button(action: actions.showRestingBar) { HubButtonLabel("Show the \(AppIdentity.name) bar", symbol: "eye") }
                    .buttonStyle(.hub(.bordered, compact: true))
                    .frame(maxHeight: .infinity)
                    .help("Turns on Show the \(AppIdentity.name) bar when idle, in Settings > General")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(data.restingBarShown ? "Preview of the \(AppIdentity.name) bar" : "The \(AppIdentity.name) bar is hidden")
    }
}

/// "Or press ⌃ ⌥ N anywhere" with Change; while recording, "Press the new keys"; when off, Turn on.
struct ScratchpadShortcutLine: View {
    @Environment(\.hubPalette) private var p
    let data: ScratchpadPageData
    let actions: ScratchpadActions

    var body: some View {
        HStack(spacing: 5) {
            if data.recordingShortcut {
                Image(systemName: "record.circle").font(.system(size: 10, weight: .bold)).foregroundStyle(p.peachMark)
                    .symbolEffect(.pulse, options: .repeating)
                    .accessibilityHidden(true)
                Text("Press the new keys, or Esc").font(HubFont.subheadlineMedium).foregroundStyle(p.text2)
                    .lineLimit(1)
                Spacer(minLength: 4)
                link("Cancel") { actions.recordShortcut(false) }
            } else if let problem = data.shortcutProblem {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(p.warn)
                    .accessibilityHidden(true)
                Text(problem).font(HubFont.subheadline).foregroundStyle(p.warnText).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                link("Change") { actions.recordShortcut(true) }
            } else if let keys = data.shortcutKeys {
                Text("Or press").font(HubFont.subheadline).foregroundStyle(p.text3)
                KeyCombo(keys)
                Text("anywhere").font(HubFont.subheadline).foregroundStyle(p.text3)
                Spacer(minLength: 4)
                link("Change") { actions.recordShortcut(true) }
            } else {
                Text("The new note shortcut is off").font(HubFont.subheadline).foregroundStyle(p.text3).lineLimit(1)
                Spacer(minLength: 4)
                link("Turn on") { actions.setShortcutEnabled(true) }
            }
        }
        .contextMenu {
            if data.shortcutKeys != nil {
                Button("Turn off the shortcut") { actions.setShortcutEnabled(false) }
            }
        }
    }

    private func link(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(HubFont.subheadlineSemibold).foregroundStyle(p.accentStrong)
        }
        .buttonStyle(.plain)
        .fixedSize()
    }
}

/// The desktop sliver behind bar previews (DESIGN 2.9): one step lighter than the canvas, so the ink bar separates.
struct ScratchpadWallpaper: View {
    @Environment(\.hubPalette) private var p

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        shape.fill(LinearGradient(colors: p.isDark ? [Color(hex: 0x3A3163), Color(hex: 0x272038), Color(hex: 0x3D2934)]
                                                   : [Color(hex: 0xDCD3FF), Color(hex: 0xF3E9F6), Color(hex: 0xFFE1D4)],
                                  startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(shape.strokeBorder(p.hairline, lineWidth: 1))
    }
}

/// Polish (DESIGN 10.10): what it does, a one-line diff sample, the cost of a polish and its keys. Short windows
/// drop the keys, then the sample; the sentence stays.
struct ScratchpadPolishCard: View {
    @Environment(\.hubPalette) private var p

    static let sample = NotePolishReview(
        original: "I think we should probably meet at the library at ten.",
        polished: "Let's meet at the library at ten.")

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CardHeader("Polish", symbol: "sparkles", tile: .coral)
            ViewThatFits(in: .vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    intro
                    sample.padding(.top, 12)
                    cost.padding(.top, 10)
                    Spacer(minLength: 10)
                    keys
                }
                VStack(alignment: .leading, spacing: 0) {
                    intro
                    sample.padding(.top, 12)
                    cost.padding(.top, 10)
                    Spacer(minLength: 0)
                }
                VStack(alignment: .leading, spacing: 0) {
                    intro
                    cost.padding(.top, 10)
                    Spacer(minLength: 0)
                }
            }
        }
        .hubCard(padding: 16)
    }

    private var intro: some View {
        Text("One cleanup pass with the polish prompt. You see each change and keep it or not.")
            .font(HubFont.subheadline)
            .foregroundStyle(p.text3)
            .lineSpacing(1.5)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 10)
    }

    private var cost: some View {
        HStack(spacing: 5) {
            Image(systemName: "bolt.fill").font(.system(size: 9, weight: .bold)).accessibilityHidden(true)
            Text("About 1 s and 600 tokens a polish").font(HubFont.subheadlineMedium).monospacedDigit()
        }
        .foregroundStyle(p.text3)
    }

    private var keys: some View {
        VStack(alignment: .leading, spacing: 0) {
            HubDivider()
            HStack(spacing: 4) {
                KeyCombo(["⇧", "⌘", "P"])
                Text("Polish").font(HubFont.subheadline).foregroundStyle(p.text2).padding(.trailing, 8)
                KeyCombo(["⌘", "↩"])
                Text("Keep it").font(HubFont.subheadline).foregroundStyle(p.text2)
            }
            .padding(.top, 10)
        }
        .accessibilityElement(children: .combine)
    }

    private var sample: some View {
        let paragraph = NoteDiffLayout.paragraphs(Self.sample, view: .changes).first ?? []
        return Text(p.noteDiff(paragraph, size: 12))
            .font(.system(size: 12))
            .lineSpacing(3)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: HubRadius.well, style: .continuous).fill(p.diffPane))
            .overlay(RoundedRectangle(cornerRadius: HubRadius.well, style: .continuous).strokeBorder(p.hairline, lineWidth: 1))
            .accessibilityLabel("Example: " + NoteDiffLayout.spoken(paragraph))
    }
}
