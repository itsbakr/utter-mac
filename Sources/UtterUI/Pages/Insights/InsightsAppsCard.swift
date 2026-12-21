import SwiftUI
import UtterCore

/// Where your words go (DESIGN 10.2): one row per kind of app, with the icon of its busiest app, the apps it
/// holds (a browser by site), its take count, its share of words as a meter and its words. Messages, email and
/// docs with nothing yet, or the kinds past the rows that fit, collapse into one muted line.
struct InsightsAppsCard: View {
    @Environment(\.hubPalette) private var p
    let report: InsightsReport
    /// Narrow cards drop the "Share of words" caption; each row still names its words.
    var compact = false

    var body: some View {
        let layout = InsightsText.categoryLayout(report)
        VStack(alignment: .leading, spacing: 0) {
            CardHeader("Where your words go", symbol: "square.grid.2x2.fill", tile: .blue) {
                if !compact {
                    Text("Share of words").font(HubFont.subheadlineMedium).foregroundStyle(p.text3)
                }
            }
            if layout.rows.isEmpty {
                CardMessage("No takes in this range", symbol: "square.grid.2x2",
                            detail: "Each app you dictate into shows up here.")
            } else {
                VStack(spacing: layout.rows.count > 2 ? 10 : 14) {
                    ForEach(layout.rows) { row in CategoryRowView(row: row) }
                }
                .padding(.top, layout.rows.count > 2 ? 12 : 16)
                Spacer(minLength: 8)
                if let footer = layout.footer {
                    HubDivider()
                    footerView(footer).padding(.top, 11)
                }
            }
        }
        .hubCard()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Where your words go")
    }

    private func footerView(_ footer: InsightsText.CategoryFooter) -> some View {
        HStack(spacing: 10) {
            switch footer {
            case .unused(let categories):
                HStack(spacing: -4) {
                    ForEach(categories) { category in
                        IconTile(Self.symbol(category), tile: .slate, size: 20, glyph: 9).opacity(0.55)
                    }
                }
            case .more(let rest):
                AppIconStack(bundleIDs: rest.compactMap { usage in
                    report.apps.first { $0.category == usage.category }?.bundleID
                }.prefix(3).map { $0 }, size: 20)
            }
            ViewThatFits(in: .horizontal) {
                ForEach([3, 2, 1], id: \.self) { names in
                    Text(InsightsText.footerText(footer, names: names))
                        .font(HubFont.subheadlineMedium).foregroundStyle(p.text3).lineLimit(1).fixedSize()
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    static func symbol(_ category: AppCategory) -> String {
        switch category {
        case .coding: "chevron.left.forwardslash.chevron.right"
        case .aiChat: "sparkles"
        case .messaging: "bubble.left.fill"
        case .email: "envelope.fill"
        case .docs: "doc.text.fill"
        case .web: "globe"
        case .other: "square.grid.2x2.fill"
        }
    }
}

private struct CategoryRowView: View {
    @Environment(\.hubPalette) private var p
    let row: InsightsText.CategoryRow

    var body: some View {
        HStack(spacing: 12) {
            AppIconView(bundleID: row.bundleID, size: 34)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(row.category.displayName).font(HubFont.headline).foregroundStyle(p.text).lineLimit(1).fixedSize()
                    Text(row.detail).font(HubFont.subheadline).foregroundStyle(p.text3).lineLimit(1)
                    Spacer(minLength: 6)
                    Text(InsightsText.share(row.share)).font(HubFont.headline).monospacedDigit().foregroundStyle(p.text)
                        .fixedSize()
                }
                HStack(spacing: 10) {
                    HubMeter(row.share, height: 7, minFill: 7)
                    Text(HubFormat.words(row.words)).font(HubFont.subheadline).monospacedDigit().foregroundStyle(p.text3)
                        .lineLimit(1)
                        .fixedSize()
                        .frame(minWidth: 74, alignment: .trailing)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.category.displayName)
        .accessibilityValue("\(InsightsText.share(row.share)) of words, \(HubFormat.words(row.words)). \(row.detail)")
    }
}
