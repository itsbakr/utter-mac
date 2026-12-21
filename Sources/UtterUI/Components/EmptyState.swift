import SwiftUI

/// A starter card under an empty state: icon tile 32, a Headline title, keycaps or a short detail, and an
/// optional round add button (DESIGN 8.12).
public struct EmptyStateStarter: Identifiable {
    public let id: String
    public var symbol: String
    public var tile: HubTile
    public var title: String
    public var detail: String
    public var keys: [String]
    /// Shows a round add button that runs this action ("add this snippet").
    public var add: (@MainActor () -> Void)?

    public init(_ title: String, detail: String, symbol: String, tile: HubTile, keys: [String] = [],
                add: (@MainActor () -> Void)? = nil) {
        self.id = title
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.tile = tile
        self.keys = keys
        self.add = add
    }
}

/// An empty-state action button.
public struct EmptyStateAction {
    public var title: String
    public var symbol: String
    public var action: @MainActor () -> Void

    public init(_ title: String, symbol: String, action: @escaping @MainActor () -> Void) {
        self.title = title
        self.symbol = symbol
        self.action = action
    }
}

/// The shared empty-state pattern (DESIGN 8.12): an illustration on a lilac-to-peach glow (230 high), a Title
/// headline, one or two sentences (480 wide, centred), a prominent and a bordered button, and at the bottom an
/// eyebrow with three starter cards. Serves first runs and empty searches.
public struct HubEmptyState<Art: View>: View {
    @Environment(\.hubPalette) private var p
    let headline: String
    let message: String
    let primary: EmptyStateAction?
    let secondary: EmptyStateAction?
    let startersTitle: String?
    let starters: [EmptyStateStarter]
    let art: Art

    public init(_ headline: String, message: String, primary: EmptyStateAction? = nil, secondary: EmptyStateAction? = nil,
                startersTitle: String? = nil, starters: [EmptyStateStarter] = [], @ViewBuilder art: () -> Art) {
        self.headline = headline
        self.message = message
        self.primary = primary
        self.secondary = secondary
        self.startersTitle = startersTitle
        self.starters = starters
        self.art = art()
    }

    public var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            ZStack {
                Ellipse()
                    .fill(RadialGradient(colors: [HubBrand.lilac.opacity(p.isDark ? 0.22 : 0.45),
                                                  HubBrand.peach.opacity(p.isDark ? 0.06 : 0.18), .clear],
                                         center: .center, startRadius: 0, endRadius: 190))
                    .frame(width: 380, height: 300)
                art
            }
            .frame(height: 230)
            .accessibilityHidden(true)
            Text(headline)
                .font(HubFont.title)
                .foregroundStyle(p.text)
                .multilineTextAlignment(.center)
                .padding(.top, 8)
                .accessibilityAddTraits(.isHeader)
            Text(message)
                .font(HubFont.body)
                .foregroundStyle(p.text2)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .frame(maxWidth: 480)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
            if primary != nil || secondary != nil {
                HStack(spacing: 10) {
                    if let primary {
                        Button(action: primary.action) { HubButtonLabel(primary.title, symbol: primary.symbol) }
                            .buttonStyle(.hubProminent)
                    }
                    if let secondary {
                        Button(action: secondary.action) { HubButtonLabel(secondary.title, symbol: secondary.symbol) }
                            .buttonStyle(.hubBordered)
                    }
                }
                .padding(.top, 18)
            }
            Spacer(minLength: 0)
            if !starters.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    if let startersTitle { Eyebrow(startersTitle) }
                    HStack(spacing: 12) {
                        ForEach(starters) { starter in StarterCard(starter: starter) }
                    }
                }
            }
        }
    }
}

extension HubEmptyState where Art == EmptyView {
    public init(_ headline: String, message: String, primary: EmptyStateAction? = nil, secondary: EmptyStateAction? = nil) {
        self.init(headline, message: message, primary: primary, secondary: secondary) { EmptyView() }
    }
}

private struct StarterCard: View {
    @Environment(\.hubPalette) private var p
    let starter: EmptyStateStarter

    var body: some View {
        HStack(spacing: 12) {
            IconTile(starter.symbol, tile: starter.tile, size: 32, glyph: 15)
            VStack(alignment: .leading, spacing: 4) {
                Text(starter.title).font(HubFont.headline).foregroundStyle(p.text).lineLimit(1)
                HStack(spacing: 4) {
                    if !starter.keys.isEmpty { KeyCombo(starter.keys) }
                    Text(starter.detail).font(HubFont.subheadline).foregroundStyle(p.text3).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if let add = starter.add {
                Button(action: add) {
                    Image(systemName: "plus").font(.system(size: 10, weight: .bold)).foregroundStyle(p.accentStrong)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(p.accentWash))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Add \(starter.title)")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity)
        .background(CardBackground())
        .accessibilityElement(children: .combine)
    }
}

/// A compact empty or loading message inside a card: a symbol, one line and an optional detail.
public struct CardMessage: View {
    @Environment(\.hubPalette) private var p
    let symbol: String
    let title: String
    let detail: String?

    public init(_ title: String, symbol: String, detail: String? = nil) {
        self.title = title
        self.symbol = symbol
        self.detail = detail
    }

    public var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 20, weight: .semibold)).foregroundStyle(p.text3.opacity(0.8))
                .accessibilityHidden(true)
            Text(title).font(HubFont.headline).foregroundStyle(p.text2)
            if let detail {
                Text(detail).font(HubFont.callout).foregroundStyle(p.text3).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}
