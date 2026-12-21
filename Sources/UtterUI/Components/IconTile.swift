import SwiftUI

/// A rounded square with a tile gradient, a white inner highlight, a white SF Symbol and the tile shadow
/// (DESIGN 8.1). Sizes: 22 sidebar, 24 card headers, 26 form rows and side cards, 28 stat tiles, 32 starters,
/// 40 illustrations. Decorative: VoiceOver reads the label next to it.
public struct IconTile: View {
    @Environment(\.hubPalette) private var p
    let symbol: String
    let tile: HubTile
    let size: CGFloat
    let glyph: CGFloat?

    public init(_ symbol: String, tile: HubTile, size: CGFloat = 24, glyph: CGFloat? = nil) {
        self.symbol = symbol
        self.tile = tile
        self.size = size
        self.glyph = glyph
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: HubRadius.tile(size), style: .continuous)
        shape
            .fill(LinearGradient(colors: tile.colors, startPoint: .top, endPoint: .bottom))
            .overlay(
                shape.inset(by: 0.5)
                    .strokeBorder(LinearGradient(colors: [.white.opacity(p.highContrast ? 0 : 0.55), .white.opacity(0)],
                                                 startPoint: .top, endPoint: .center), lineWidth: 1)
            )
            .overlay(
                Image(systemName: symbol)
                    .font(.system(size: glyph ?? Self.defaultGlyph(size), weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.18), radius: 0.5, y: 0.5)
            )
            .frame(width: size, height: size)
            .shadow(color: tile.bottom.opacity(0.32), radius: 2.5, y: 1.5)
            .accessibilityHidden(true)
    }

    /// Glyph sizes from DESIGN 8.1: 11 at 22, 12 at 24, 13 at 26, 15 at 32, half the tile otherwise.
    static func defaultGlyph(_ size: CGFloat) -> CGFloat {
        switch size {
        case ..<23: 11
        case ..<25: 12
        case ..<27: 13
        case 32: 15
        default: size * 0.5
        }
    }
}
