import SwiftUI
import UtterCore

/// "Yapnip noticed" (DESIGN 8.13): one Teach Yapnip suggestion at a time on a warm card. Left, what Whisper heard
/// turning into the word; right, the evidence, Add spelling (or Add word), Dismiss, a link to the takes and one
/// evidence chip, with a pager when there are more. Nothing is added without the click.
struct DictionaryNoticedCard: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubViewport) private var viewport
    let suggestions: [LearnSuggestion]
    @Binding var index: Int
    /// The dictionary file does not parse: adding is off, with the reason as help.
    let addDisabledReason: String?
    let onAccept: (LearnSuggestion) -> Void
    let onDismiss: (LearnSuggestion) -> Void
    let onShowTakes: (LearnSuggestion) -> Void

    static let height: CGFloat = 156

    var body: some View {
        if !suggestions.isEmpty {
            card(current: min(max(0, index), suggestions.count - 1))
        }
    }

    private func card(current: Int) -> some View {
        let suggestion = suggestions[current]
        return HStack(alignment: .center, spacing: viewport.isNarrow ? 18 : 24) {
            DictionaryHeardAsArt(heard: suggestion.heardAs, term: suggestion.term)
                .frame(width: viewport.isNarrow ? 196 : 236)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles").font(.system(size: 10.5, weight: .bold)).foregroundStyle(p.peachMark)
                        .accessibilityHidden(true)
                    Eyebrow("\(AppIdentity.name) noticed", color: p.peachText)
                    Spacer(minLength: 8)
                    if suggestions.count > 1 { pager(current) }
                }
                Text(DictionaryText.headline(suggestion))
                    .font(HubFont.title3)
                    .foregroundStyle(p.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .padding(.top, 6)
                    .accessibilityAddTraits(.isHeader)
                Text(DictionaryText.message(suggestion, short: viewport.isNarrow))
                    .font(HubFont.callout)
                    .foregroundStyle(p.text2)
                    .lineSpacing(2)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 5)
                Spacer(minLength: 8)
                // The evidence chip drops first when the row is short of room; the buttons never shrink
                ViewThatFits(in: .horizontal) {
                    actionRow(suggestion, chip: true)
                    actionRow(suggestion, chip: false)
                }
            }
            .frame(maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(.leading, 16)
        .padding(.trailing, 20)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WarmCardBackground())
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(AppIdentity.name) noticed, suggestion \(current + 1) of \(suggestions.count)")
    }

    private func actionRow(_ suggestion: LearnSuggestion, chip: Bool) -> some View {
        HStack(spacing: 8) {
            Button { onAccept(suggestion) } label: {
                HubButtonLabel(DictionaryText.acceptTitle(suggestion), symbol: "plus")
            }
            .buttonStyle(.hub(.prominent, compact: true))
            .disabled(addDisabledReason != nil)
            .help(addDisabledReason ?? "Adds \(DictionaryText.quoted(suggestion.heardAs)) as a heard-as spelling of \(DictionaryText.quoted(suggestion.term))")
            Button { onDismiss(suggestion) } label: { HubButtonLabel("Dismiss") }
                .buttonStyle(.hub(.bordered, compact: true))
                .help("\(AppIdentity.name) won't suggest this again")
            if !suggestion.exampleTakeIDs.isEmpty {
                CardLink(DictionaryText.takesLink(suggestion)) { onShowTakes(suggestion) }
                    .padding(.leading, 6)
                    .help("Opens History at the newest of these takes")
            }
            Spacer(minLength: 8)
            if chip {
                let evidence = DictionaryText.evidenceChip(suggestion)
                HubChip(evidence.text, symbol: evidence.symbol, tone: .neutral)
            }
        }
    }

    private func pager(_ current: Int) -> some View {
        HStack(spacing: 8) {
            Text("\((current + 1).formatted()) of \(suggestions.count.formatted())")
                .font(HubFont.subheadlineMedium).monospacedDigit().foregroundStyle(p.text3)
                .accessibilityHidden(true)
            HStack(spacing: 2) {
                pageButton("chevron.left", label: "Previous suggestion", enabled: current > 0) { index = current - 1 }
                pageButton("chevron.right", label: "Next suggestion", enabled: current < suggestions.count - 1) { index = current + 1 }
            }
        }
    }

    /// A 22 pt round button inside a 24 pt hit area.
    private func pageButton(_ symbol: String, label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { action() }
        } label: {
            Image(systemName: symbol).font(.system(size: 9, weight: .bold))
                .foregroundStyle(enabled ? p.text2 : p.text3.opacity(0.5))
                .frame(width: 22, height: 22)
                .background(Circle().fill(enabled ? p.control : p.control.opacity(0.6)))
                .overlay(enabled ? Circle().strokeBorder(p.hairline, lineWidth: 1) : nil)
                .shadow(color: enabled ? p.shadowNear : .clear, radius: 1, y: 1)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
        .help(label)
    }
}

/// The card after a click on Add: "Added. Applies from your next take." for 2 s, then the next suggestion.
struct DictionaryAddedCard: View {
    @Environment(\.hubPalette) private var p
    let heard: String
    let term: String

    static let height: CGFloat = 60

    var body: some View {
        HStack(spacing: 12) {
            IconTile("checkmark", tile: .mint, size: 28, glyph: 13)
            VStack(alignment: .leading, spacing: 2) {
                Text("Added. Applies from your next take.").font(HubFont.headline).foregroundStyle(p.text)
                Text("\(DictionaryText.quoted(heard)) now becomes \(DictionaryText.quoted(term)) before cleanup runs.")
                    .font(HubFont.callout).foregroundStyle(p.text2).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WarmCardBackground())
        .accessibilityElement(children: .combine)
    }
}

/// A slim warm strip in place of the suggestion card when there is nothing to learn from: text retention keeps
/// no text.
struct DictionaryNoticedUnavailable: View {
    @Environment(\.hubPalette) private var p
    let onOpenPrivacy: () -> Void

    static let height: CGFloat = 52

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkles").font(.system(size: 11, weight: .bold)).foregroundStyle(p.peachMark)
                .accessibilityHidden(true)
            Text("Suggestions need saved text. \(AppIdentity.name) learns spellings from the takes it keeps.")
                .font(HubFont.callout).foregroundStyle(p.text2).lineLimit(1)
            Spacer(minLength: 8)
            CardLink("Privacy settings", action: onOpenPrivacy)
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WarmCardBackground())
        .accessibilityElement(children: .contain)
    }
}

/// What Whisper heard, and the word it should be: a struck word in a plate-coloured voice pill, an arrow, and a
/// white word card with the mint dictionary tile (DESIGN 8.13).
struct DictionaryHeardAsArt: View {
    @Environment(\.hubPalette) private var p
    let heard: String
    let term: String

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            ZStack {
                ArtPanelBackground()
                VStack(spacing: 8) {
                    HStack(spacing: 7) {
                        VoiceBars([0.4, 0.8, 1.0, 0.6, 0.75], barWidth: 2.5, gap: 2, height: 13)
                        Text(DictionaryText.quoted(heard))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .strikethrough(true, color: .white.opacity(0.6))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .background(Capsule().fill(LinearGradient(colors: [HubBrand.plateTop, HubBrand.plateMid],
                                                              startPoint: .top, endPoint: .bottom)))
                    .overlay(Capsule().strokeBorder(.white.opacity(0.25), lineWidth: 1))
                    .shadow(color: HubBrand.plateShadow.opacity(0.30), radius: 6, y: 3)
                    .frame(maxWidth: width * 0.72)
                    .rotationEffect(.degrees(-3))
                    .offset(x: -width * 0.11)

                    Image(systemName: "arrow.down").font(.system(size: 11, weight: .bold)).foregroundStyle(p.peachMark)

                    HStack(spacing: 8) {
                        IconTile(HubSection.dictionary.symbol, tile: .mint, size: 22, glyph: 11)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(term).font(.system(size: 13, weight: .bold)).foregroundStyle(p.text).lineLimit(1)
                            Text("heard as \(DictionaryText.quoted(heard))").font(HubFont.footnote).foregroundStyle(p.text3)
                                .lineLimit(1)
                        }
                    }
                    .padding(.leading, 8)
                    .padding(.trailing, 14)
                    .frame(height: 38)
                    .background {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(p.isDark ? p.cardTop : Color.white)
                            .shadow(color: p.shadowNear, radius: 1, y: 1)
                            .shadow(color: p.shadowFar, radius: 8, y: 4)
                    }
                    .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(p.hairline, lineWidth: 1))
                    .frame(maxWidth: width * 0.78)
                    .rotationEffect(.degrees(2))
                    .offset(x: width * 0.09)
                }
                Image(systemName: "sparkle").font(.system(size: 11, weight: .bold)).foregroundStyle(p.peachMark.opacity(0.8))
                    .offset(x: width * 0.39, y: -40)
                Image(systemName: "sparkle").font(.system(size: 8, weight: .bold)).foregroundStyle(p.accent.opacity(0.7))
                    .offset(x: -width * 0.40, y: 38)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("\(heard) becomes \(term)")
    }
}
