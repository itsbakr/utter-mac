import SwiftUI

/// The brand plate as a card: the app icon's violet surface, used as a full surface once (the Home hero) and
/// for nothing else (DESIGN 1.1, 8.5). Content is white on violet.
public struct PlateCard<Content: View>: View {
    let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        content
            .padding(.leading, 22)
            .padding(.trailing, 18)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(PlateBackground())
            .environment(\.colorScheme, .dark)
    }
}

/// A translucent capsule on the plate: "53% above your 7-day average".
public struct PlateChip: View {
    let text: String
    let symbol: String?

    public init(_ text: String, symbol: String? = nil) {
        self.text = text
        self.symbol = symbol
    }

    public var body: some View {
        HStack(spacing: 5) {
            if let symbol { Image(systemName: symbol).font(.system(size: 9.5, weight: .bold)).accessibilityHidden(true) }
            Text(text).font(HubFont.subheadlineSemibold).monospacedDigit()
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 9)
        .frame(height: 22)
        .background(Capsule().fill(.white.opacity(0.14)))
        .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 1))
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// The top of a Library page, after Wispr Flow's page heroes (DESIGN 8.15): a warm card with a peach eyebrow, a
/// Title headline that says what the page is for (it wraps to two lines before the panel narrows), one sentence,
/// the page's actions with an optional caption that drops when it does not fit, and an illustration panel on the
/// right (380 to 430 wide) with two sparkles.
public struct LibraryHero<Actions: View, Art: View>: View {
    @Environment(\.hubPalette) private var p
    let eyebrow: String
    let symbol: String
    let headline: String
    let message: String
    let caption: String?
    let artWidth: CGFloat
    let actions: Actions
    let art: Art

    public init(eyebrow: String, symbol: String, headline: String, message: String, caption: String? = nil,
                artWidth: CGFloat = 396, @ViewBuilder actions: () -> Actions, @ViewBuilder art: () -> Art) {
        self.eyebrow = eyebrow
        self.symbol = symbol
        self.headline = headline
        self.message = message
        self.caption = caption
        self.artWidth = artWidth
        self.actions = actions()
        self.art = art()
    }

    public var body: some View {
        HStack(alignment: .center, spacing: 20) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Image(systemName: symbol).font(.system(size: 10.5, weight: .bold)).foregroundStyle(p.peachMark)
                        .accessibilityHidden(true)
                    Eyebrow(eyebrow, color: p.peachText)
                }
                Text(headline)
                    .font(HubFont.title)
                    .foregroundStyle(p.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
                    .accessibilityAddTraits(.isHeader)
                Text(message)
                    .font(HubFont.callout)
                    .foregroundStyle(p.text2)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
                Spacer(minLength: 10)
                // Narrow windows drop the caption; the buttons never shrink
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        actions
                        if let caption {
                            Text(caption).font(HubFont.subheadline).foregroundStyle(p.text3).padding(.leading, 2).fixedSize()
                        }
                    }
                    HStack(spacing: 8) { actions }
                }
            }
            .frame(maxWidth: 440, alignment: .leading)
            Spacer(minLength: 0)
            ZStack {
                ArtPanelBackground()
                art
                Image(systemName: "sparkle").font(.system(size: 11, weight: .bold)).foregroundStyle(p.peachMark.opacity(0.85))
                    .offset(x: artWidth / 2 - 30, y: 40)
                Image(systemName: "sparkle").font(.system(size: 8, weight: .bold)).foregroundStyle(p.accent.opacity(0.7))
                    .offset(x: -artWidth / 2 + 30, y: -52)
            }
            .frame(width: artWidth)
            .accessibilityHidden(true)
        }
        .padding(.leading, 22)
        .padding(.trailing, 18)
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WarmCardBackground())
        .accessibilityElement(children: .contain)
    }
}
