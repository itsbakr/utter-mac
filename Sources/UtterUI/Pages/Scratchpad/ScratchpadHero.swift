import SwiftUI

/// The Library hero of Scratchpad (DESIGN 8.15, 10.10): what the page is for, Start new note with its anywhere
/// shortcut and Open last note; the art shows a checklist note being dictated into, with a Polish chip.
struct ScratchpadHero: View {
    let shortcutKeys: [String]?
    let canOpenLast: Bool
    let narrow: Bool
    let actions: ScratchpadActions

    static let artWidth: CGFloat = 380
    static let narrowArtWidth: CGFloat = 300

    var body: some View {
        let artWidth = narrow ? Self.narrowArtWidth : Self.artWidth
        LibraryHero(eyebrow: "Scratchpad", symbol: "square.and.pencil",
                    headline: "For quick thoughts you want to come back to",
                    message: "Brain dumps, to-do lists, a message to polish before you send it. Dictate into a note like anywhere else.",
                    artWidth: artWidth) {
            Button(action: actions.newNote) {
                HubButtonLabel("Start new note", symbol: "square.and.pencil", shortcut: shortcutKeys?.joined())
            }
            .buttonStyle(.hubProminent)
            .keyboardShortcut("n", modifiers: .command)
            .help("Opens an empty note in its own window (Command-N here)")
            Button(action: actions.openLast) {
                HubButtonLabel("Open last note", symbol: "arrow.up.forward.square")
            }
            .buttonStyle(.hubBordered)
            .disabled(!canOpenLast)
        } art: {
            ScratchpadNoteArt()
                .scaleEffect(artWidth / Self.artWidth)
        }
    }
}

/// A checklist note on paper with a sheet behind it, the listening pill over it and a Polish chip: a note you
/// talk into and then polish.
struct ScratchpadNoteArt: View {
    @Environment(\.hubPalette) private var p

    private static let items: [(String, Bool)] = [
        ("Frame the sunset prints", true), ("Collect the gallery keys", true), ("Set up the guest book", false),
    ]

    var body: some View {
        ZStack {
            // The sheet behind
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(p.isDark ? Color(hex: 0x2B2533) : Color(hex: 0xFFF9F3))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(p.hairline, lineWidth: 1))
                .frame(width: 190, height: 118)
                .rotationEffect(.degrees(-7))
                .offset(x: -34, y: -4)
            // The note
            VStack(alignment: .leading, spacing: 7) {
                Text("Things to try this week")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(p.text)
                ForEach(Array(Self.items.enumerated()), id: \.offset) { _, item in
                    HStack(spacing: 6) {
                        Image(systemName: item.1 ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(item.1 ? HubTile.teal.bottom : p.text3)
                        Text(item.0)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(item.1 ? p.text3 : p.text2)
                            .strikethrough(item.1, color: p.text3.opacity(0.6))
                    }
                }
                HStack(spacing: 2) {
                    Capsule().fill(p.text3.opacity(0.22)).frame(width: 96, height: 5)
                    Rectangle().fill(p.accent).frame(width: 1.5, height: 12)
                }
            }
            .padding(14)
            .frame(width: 214, alignment: .leading)
            .background(CardBackground(radius: 13))
            .rotationEffect(.degrees(3))
            .offset(x: 22, y: -8)
            // The pill, listening
            HStack {
                VoiceBars([0.35, 0.6, 0.85, 0.55, 1.0, 0.7, 0.9, 0.5, 0.3], barWidth: 3, gap: 2.5, height: 18,
                          colors: HubBrand.voiceBar)
            }
            .padding(.horizontal, 15)
            .frame(height: 34)
            .hubPill()
            .scaleEffect(0.9)
            .offset(x: -70, y: 58)
            // Polish
            HStack(spacing: 4) {
                Image(systemName: "sparkles").font(.system(size: 9.5, weight: .bold))
                Text("Polish").font(HubFont.subheadlineSemibold)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(Capsule().fill(LinearGradient(colors: [HubBrand.buttonTop, HubBrand.buttonBase],
                                                      startPoint: .top, endPoint: .bottom))
                .shadow(color: HubBrand.plateShadow.opacity(0.35), radius: 4, y: 2))
            .rotationEffect(.degrees(-4))
            .offset(x: 128, y: -60)
        }
        .accessibilityHidden(true)
    }
}
