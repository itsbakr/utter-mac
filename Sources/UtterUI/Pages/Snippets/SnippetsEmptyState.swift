import SwiftUI
import UtterCore

/// No snippets yet (DESIGN 8.12, 10.8): a spoken trigger unfolding into a sheet of text, what snippets are for,
/// Add new snippet and an import, then three sample snippets that are added in one click.
struct SnippetsEmptyState: View {
    let wisprFlowFound: Bool
    let editable: Bool
    let onAdd: @MainActor () -> Void
    let onImport: @MainActor (SnippetImportMenu.Choice) -> Void
    let onAddStarter: @MainActor (SnippetStarters.Starter) -> Void

    var body: some View {
        HubEmptyState(
            "The stuff you shouldn't have to re-type",
            message: "Say a short trigger in any app and \(AppIdentity.name) types the whole text, word for word. Bring yours from Wispr Flow, a CSV or a JSON file.",
            primary: primary, secondary: secondary, startersTitle: "Try a sample snippet", starters: starters
        ) {
            SnippetEmptyArt()
                .frame(width: 400, height: 200)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var primary: EmptyStateAction? {
        guard editable else { return nil }
        return EmptyStateAction("Add new snippet", symbol: "plus", action: onAdd)
    }

    /// Wispr Flow when it is on this Mac, else a CSV or JSON file.
    private var secondary: EmptyStateAction? {
        guard editable else { return nil }
        let onImport = onImport
        if wisprFlowFound {
            return EmptyStateAction("Import from Wispr Flow", symbol: "square.and.arrow.down") { onImport(.wisprFlow) }
        }
        return EmptyStateAction("Import a CSV or JSON file", symbol: "square.and.arrow.down") { onImport(.file(nil)) }
    }

    private var starters: [EmptyStateStarter] {
        SnippetStarters.all.map { starter in
            let onAddStarter = onAddStarter
            let add: (@MainActor () -> Void)? = editable ? { @MainActor in onAddStarter(starter) } : nil
            return EmptyStateStarter(SnippetsText.quoted(starter.trigger), detail: starter.detail, symbol: starter.symbol,
                                     tile: starter.tile, add: add)
        }
    }
}

/// A spoken trigger on the plate, an arrow, and the paper sheet of text it becomes, with a ghost sheet behind.
struct SnippetEmptyArt: View {
    @Environment(\.hubPalette) private var p

    var body: some View {
        ZStack {
            // A ghost sheet behind
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(p.isDark ? Color.white.opacity(0.05) : Color.white.opacity(0.6))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(p.hairline, lineWidth: 1))
                .frame(width: 200, height: 96)
                .rotationEffect(.degrees(-6))
                .offset(x: 64, y: -34)
            // The text the trigger becomes: a sheet with lines
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    IconTile(HubSection.snippets.symbol, tile: HubSection.snippets.tile, size: 20, glyph: 10)
                    Capsule().fill(p.text3.opacity(0.4)).frame(width: 70, height: 6)
                }
                ForEach([0.95, 0.85, 0.9, 0.55], id: \.self) { width in
                    Capsule().fill(p.text3.opacity(0.2)).frame(width: 200 * width, height: 5)
                }
            }
            .padding(14)
            .frame(width: 236, alignment: .leading)
            .background(CardBackground(radius: 14))
            .rotationEffect(.degrees(4))
            .offset(x: 44, y: -14)
            SpokenChip("print checklist")
                .scaleEffect(1.25)
                .rotationEffect(.degrees(-4))
                .offset(x: -120, y: 66)
            Image(systemName: "arrow.up.right").font(.system(size: 16, weight: .bold)).foregroundStyle(p.peachMark)
                .offset(x: -36, y: 36)
            Image(systemName: "sparkle").font(.system(size: 13, weight: .bold)).foregroundStyle(p.peachMark)
                .offset(x: 176, y: -70)
            Image(systemName: "sparkle").font(.system(size: 9, weight: .bold)).foregroundStyle(p.accent.opacity(0.7))
                .offset(x: -170, y: -30)
        }
        .accessibilityHidden(true)
    }
}
