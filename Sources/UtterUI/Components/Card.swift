import SwiftUI

/// A tactile card that opens with a header (icon tile, title, one trailing item) above its content
/// (DESIGN 8.5). For a card without a header use `.hubCard()` on any view.
public struct HubCard<Trailing: View, Content: View>: View {
    let symbol: String
    let tile: HubTile
    let title: String
    let padding: CGFloat
    let spacing: CGFloat
    let trailing: Trailing
    let content: Content

    public init(_ title: String, symbol: String, tile: HubTile, padding: CGFloat = HubSpace.card, spacing: CGFloat = 12,
                @ViewBuilder trailing: () -> Trailing, @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbol = symbol
        self.tile = tile
        self.padding = padding
        self.spacing = spacing
        self.trailing = trailing()
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            CardHeader(title, symbol: symbol, tile: tile) { trailing }
            content
        }
        .hubCard(padding: padding)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

extension HubCard where Trailing == EmptyView {
    public init(_ title: String, symbol: String, tile: HubTile, padding: CGFloat = HubSpace.card, spacing: CGFloat = 12,
                @ViewBuilder content: () -> Content) {
        self.init(title, symbol: symbol, tile: tile, padding: padding, spacing: spacing, trailing: { EmptyView() },
                  content: content)
    }
}

/// Card header: icon tile 24, the title in Headline, then one trailing chip, link or caption. 24 high.
public struct CardHeader<Trailing: View>: View {
    @Environment(\.hubPalette) private var p
    let title: String
    let symbol: String
    let tile: HubTile
    let trailing: Trailing

    public init(_ title: String, symbol: String, tile: HubTile, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.symbol = symbol
        self.tile = tile
        self.trailing = trailing()
    }

    public var body: some View {
        HStack(spacing: 10) {
            IconTile(symbol, tile: tile, size: 24)
            Text(title)
                .font(HubFont.headline)
                .foregroundStyle(p.text)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            trailing
        }
        .frame(minHeight: 24)
    }
}

extension CardHeader where Trailing == EmptyView {
    public init(_ title: String, symbol: String, tile: HubTile) {
        self.init(title, symbol: symbol, tile: tile) { EmptyView() }
    }
}

/// A trailing link in a card header or footer: "All history ›". A real button with the accent text.
public struct CardLink: View {
    @Environment(\.hubPalette) private var p
    let title: String
    let action: () -> Void

    public init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Text(title).font(HubFont.calloutSemibold)
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
            }
            .foregroundStyle(p.accentStrong)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

/// A 1 pt hairline divider, inset as given.
public struct HubDivider: View {
    @Environment(\.hubPalette) private var p
    let vertical: Bool

    public init(vertical: Bool = false) {
        self.vertical = vertical
    }

    public var body: some View {
        if vertical {
            Rectangle().fill(p.hairline).frame(width: 1)
        } else {
            Rectangle().fill(p.hairline).frame(height: 1)
        }
    }
}
