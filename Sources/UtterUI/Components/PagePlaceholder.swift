import SwiftUI

/// The empty-state pattern for a page whose content is not ready: its tile as the illustration, a headline and
/// one sentence. Also used while a page's first load runs.
public struct PagePlaceholder: View {
    @Environment(\.hubPalette) private var p
    let section: HubSection
    let headline: String
    let message: String

    public init(_ section: HubSection, headline: String, message: String) {
        self.section = section
        self.headline = headline
        self.message = message
    }

    public var body: some View {
        HubEmptyState(headline, message: message) {
            ZStack {
                IconTile(section.symbol, tile: section.tile, size: 72, glyph: 32)
                    .rotationEffect(.degrees(-6))
                Image(systemName: "sparkle").font(.system(size: 13, weight: .bold)).foregroundStyle(p.peachMark).offset(x: 58, y: -44)
                Image(systemName: "sparkle").font(.system(size: 9, weight: .bold)).foregroundStyle(p.accent.opacity(0.7)).offset(x: -62, y: 36)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 420)
    }
}
