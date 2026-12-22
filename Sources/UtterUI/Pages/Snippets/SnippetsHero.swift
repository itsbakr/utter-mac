import SwiftUI
import UtterCore

/// The Snippets hero (DESIGN 8.15, 10.7), after Wispr Flow's: what the page is for, Add new and the Import menu,
/// and trigger chips turning into text. It can be closed: a close button shows while the pointer is over it, and
/// the context menu and the toolbar's More menu hide it too. Add new and Import then move to the toolbar.
struct SnippetsHero: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubRenderMode) private var renderMode
    let wisprFlowFound: Bool
    let editable: Bool
    let onAdd: @MainActor () -> Void
    let onImport: @MainActor (SnippetImportMenu.Choice) -> Void
    let onDismiss: @MainActor () -> Void
    @State private var hovering = false

    static let height: CGFloat = 184

    var body: some View {
        LibraryHero(eyebrow: "Snippets", symbol: HubSection.snippets.symbol,
                    headline: "The stuff you shouldn't have to re-type",
                    message: "Say a short trigger and \(AppIdentity.name) types the whole thing, word for word.",
                    caption: "Wispr Flow, CSV or JSON") {
            Button(action: onAdd) { HubButtonLabel("Add new", symbol: "plus") }
                .buttonStyle(.hubProminent)
                .disabled(!editable)
                .help("Add a snippet (Command-N)")
            SnippetImportMenu(wisprFlowFound: wisprFlowFound, enabled: editable, onChoose: onImport)
        } art: {
            SnippetChipsArt()
        }
        .overlay(alignment: .topTrailing) {
            if !renderMode {
                Button(action: onDismiss) {
                    // Drawn 18 on the card's corner, clear of the art panel; the target is 24
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(p.text2)
                        .frame(width: 18, height: 18)
                        .background(ControlBackground(Circle()).shadow(color: p.shadowFar, radius: 4, y: 2))
                        .frame(width: 24, height: 24)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .padding(1)
                .opacity(hovering ? 1 : 0)
                .animation(.easeOut(duration: 0.15), value: hovering)
                .accessibilityLabel("Hide the snippets intro")
                .help("Hide this intro. Add new and Import move to the toolbar.")
            }
        }
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Hide this intro", action: onDismiss)
        }
        .accessibilityAction(named: "Hide the snippets intro", onDismiss)
    }
}

/// "Import ⌄": Wispr Flow, a CSV file or a JSON file. Every import opens a review sheet first. Renders draw the
/// button alone.
struct SnippetImportMenu: View {
    @Environment(\.hubRenderMode) private var renderMode
    let wisprFlowFound: Bool
    let enabled: Bool
    var compact = false
    let onChoose: @MainActor (Choice) -> Void

    enum Choice: Sendable { case wisprFlow, file(SnippetsFileKind?) }

    var body: some View {
        if renderMode {
            Button {} label: { HubButtonLabel("Import", symbol: "square.and.arrow.down", menu: true) }
                .buttonStyle(.hub(.bordered, compact: compact))
                .disabled(!enabled)
        } else {
            Menu {
                Button("From Wispr Flow…") { onChoose(.wisprFlow) }.disabled(!wisprFlowFound)
                Button("From a CSV file…") { onChoose(.file(.csv)) }
                Button("From a JSON file…") { onChoose(.file(.json)) }
            } label: {
                HubButtonLabel("Import", symbol: "square.and.arrow.down", menu: true)
                    .modifier(SnippetBorderedChrome(compact: compact))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(!enabled)
            .help(wisprFlowFound ? "Import snippets from Wispr Flow, a CSV or a JSON file. You review them before they are added."
                : "Import snippets from a CSV or JSON file. You review them before they are added.")
        }
    }
}

/// Spoken triggers, an arrow, and what lands: three example pairs laid out loosely like cards on a desk, then the
/// fill-ins. The examples are illustrations, not the user's snippets.
struct SnippetChipsArt: View {
    @Environment(\.hubPalette) private var p

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            pair("print checklist", "Check the size and margins…", tilt: -1.5, offset: -8)
            pair("club inbox", "studio@example.org", tilt: 1.2, offset: 22)
            pair("gallery link", "example.org/gallery", tilt: -0.8, offset: 4)
            HStack(spacing: 5) {
                Text("Fill in").font(HubFont.subheadlineMedium).foregroundStyle(p.text3)
                ForEach(SnippetVariable.allCases, id: \.self) { variable in
                    SnippetVariableToken(variable: variable)
                }
            }
            .padding(.top, 3)
        }
    }

    private func pair(_ trigger: String, _ expansion: String, tilt: Double, offset: CGFloat) -> some View {
        HStack(spacing: 8) {
            SpokenChip(trigger)
            Image(systemName: "arrow.right").font(.system(size: 10, weight: .bold)).foregroundStyle(p.peachMark)
            SnippetPaperChip(text: expansion)
        }
        .rotationEffect(.degrees(tilt))
        .offset(x: offset)
    }
}

/// What lands in the text field, drawn as a small white card: the right side of a trigger pair.
struct SnippetPaperChip: View {
    @Environment(\.hubPalette) private var p
    let text: String
    var height: CGFloat = 28

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        Text(text)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(p.text)
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(height: height)
            .background(shape.fill(p.isDark ? p.cardTop : Color.white)
                .shadow(color: p.shadowNear, radius: 1, y: 1)
                .shadow(color: p.shadowFar, radius: 6, y: 3))
            .overlay(shape.strokeBorder(p.hairline, lineWidth: 1))
            .fixedSize()
    }
}

/// A variable as written, "{date}", in SF Mono on an accent capsule.
struct SnippetVariableToken: View {
    @Environment(\.hubPalette) private var p
    let variable: SnippetVariable

    var body: some View {
        Text(variable.token)
            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
            .foregroundStyle(p.accentStrong)
            .padding(.horizontal, 6)
            .frame(height: 20)
            .background(Capsule().fill(p.accentWash))
            .fixedSize()
            .accessibilityLabel(variable.title)
    }
}

/// The bordered Hub button's look (DESIGN 8.4) for a menu's label: menus take a plain button style, so the
/// chrome is drawn on the label itself.
struct SnippetBorderedChrome: ViewModifier {
    @Environment(\.hubPalette) private var p
    @Environment(\.isEnabled) private var isEnabled
    var compact = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: compact ? HubRadius.buttonCompact : HubRadius.button, style: .continuous)
        content
            .font(HubFont.calloutSemibold)
            .foregroundStyle(p.text)
            .padding(.horizontal, compact ? 10 : 12)
            .frame(height: compact ? 26 : 28)
            .background {
                ZStack {
                    shape.fill(LinearGradient(colors: [p.controlTop, p.controlBase], startPoint: .top, endPoint: .bottom))
                        .shadow(color: p.shadowNear, radius: 1, y: 1)
                    shape.strokeBorder(p.hairline, lineWidth: 1)
                    shape.inset(by: 1).strokeBorder(LinearGradient(colors: [p.highlight, .clear], startPoint: .top, endPoint: .center),
                                                    lineWidth: 1)
                }
            }
            .opacity(isEnabled ? 1 : 0.5)
            .contentShape(shape)
    }
}
