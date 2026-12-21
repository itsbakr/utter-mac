import SwiftUI
import UtterCore

/// Search across meetings (toolbar search): matches grouped by meeting, each meeting under its app icon, title
/// and day, each match with where it was found and its words in bold. A click opens the meeting at the match.
/// In the app the results scroll inside the card; renders fade the last one.
struct NotetakerPageSearchResults: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubRenderMode) private var renderMode
    let search: NotetakerSearchState
    let now: Date
    let actions: NotetakerActions

    var body: some View {
        let groups = NotetakerPageText.groups(search.hits)
        VStack(alignment: .leading, spacing: 0) {
            CardHeader("Results for \u{201C}\(search.query)\u{201D}", symbol: "magnifyingglass", tile: .indigo) {
                HStack(spacing: 6) {
                    if search.searching, !renderMode { ProgressView().controlSize(.mini) }
                    Text(NotetakerPageText.searchSummary(search))
                        .font(HubFont.subheadlineMedium).monospacedDigit().foregroundStyle(p.text3)
                }
            }
            .padding(.bottom, 6)
            if groups.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: search.searching ? "ellipsis" : "magnifyingglass")
                        .font(.system(size: 20, weight: .semibold)).foregroundStyle(p.text3.opacity(0.8))
                        .accessibilityHidden(true)
                    Text(search.searching ? "Searching meetings" : NotetakerPageText.noMatchesTitle(search.query))
                        .font(HubFont.title3).foregroundStyle(p.text).multilineTextAlignment(.center)
                    if !search.searching {
                        Text(NotetakerPageText.noMatchesDetail).font(HubFont.callout).foregroundStyle(p.text2)
                            .multilineTextAlignment(.center)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityElement(children: .combine)
            } else if renderMode {
                OverflowFade { results(groups) }
            } else {
                ScrollView(.vertical) { results(groups) }
                    .scrollIndicators(.automatic)
                    .scrollBounceBehavior(.basedOnSize)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(CardBackground())
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Search results")
    }

    private func results(_ groups: [NotetakerPageText.HitGroup]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                if index > 0 { RowSeparator() }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 10) {
                        NotetakerPageAppIcon(app: group.app, size: 24)
                        Text(group.title).font(HubFont.headline).foregroundStyle(p.text).lineLimit(1)
                        Spacer(minLength: 8)
                        Text(NotetakerPageText.when(group.startedAt, now: now))
                            .font(HubFont.subheadline).monospacedDigit().foregroundStyle(p.text3).lineLimit(1).fixedSize()
                    }
                    .padding(.horizontal, 4)
                    .padding(.bottom, 2)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)
                    ForEach(group.hits) { hit in HitRow(hit: hit, actions: actions) }
                }
            }
        }
        .padding(.top, 4)
        .padding(.bottom, 8)
    }
}

/// One match: where it was found, then the snippet with the matched words in bold.
private struct HitRow: View {
    @Environment(\.hubPalette) private var p
    let hit: NotetakerSearchHit
    let actions: NotetakerActions
    @State private var hovered = false

    var body: some View {
        Button { actions.openSearchHit(hit) } label: {
            VStack(alignment: .leading, spacing: 4) {
                HubTag(NotetakerPageText.sourceLabel(hit.hit), symbol: NotetakerPageText.sourceSymbol(hit.hit.source))
                Text(highlighted)
                    .font(HubFont.callout)
                    .lineSpacing(1.5)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background {
                if hovered {
                    RoundedRectangle(cornerRadius: HubRadius.row, style: .continuous).fill(p.neutralWash.opacity(0.6))
                }
            }
            // The text lines up with the meeting title: 4 + 24 + 10 = 28 + 10
            .padding(.leading, 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.hubPlain)
        .onHover { hovered = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(NotetakerPageText.sourceLabel(hit.hit)), \(hit.title): \(hit.hit.snippet)")
        .accessibilityHint("Opens the meeting at this match")
        .accessibilityAddTraits(.isButton)
    }

    /// The snippet in `text2` with the matched ranges in `text` and semibold. Ranges that do not fit the snippet
    /// are skipped.
    private var highlighted: AttributedString {
        let snippet = hit.hit.snippet
        var out = AttributedString(snippet)
        out.foregroundColor = p.text2
        for range in hit.hit.matches {
            guard range.lowerBound >= snippet.startIndex, range.upperBound <= snippet.endIndex,
                  let mapped = Range(range, in: out) else { continue }
            out[mapped].foregroundColor = p.text
            out[mapped].font = HubFont.calloutSemibold
        }
        return out
    }
}
