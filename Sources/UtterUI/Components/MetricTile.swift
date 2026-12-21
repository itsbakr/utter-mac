import SwiftUI

/// A display figure with its unit on one baseline: "9 min", "11 days", "0.81 s median".
public struct FigureText: View {
    @Environment(\.hubPalette) private var p
    let value: String
    let unit: String?
    let size: CGFloat
    let unitSize: CGFloat
    let color: Color?

    public init(_ value: String, unit: String? = nil, size: CGFloat = 32, unitSize: CGFloat = 14, color: Color? = nil) {
        self.value = value
        self.unit = unit
        self.size = size
        self.unitSize = unitSize
        self.color = color
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(value)
                .font(HubFont.display(size))
                .monospacedDigit()
                .foregroundStyle(color ?? p.text)
                .contentTransition(.numericText())
            if let unit {
                Text(unit).font(HubFont.displayUnit(unitSize)).foregroundStyle(p.text2)
            }
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}

/// Stat tile (DESIGN 8.9): a tactile card, 132 wide, with an icon tile 28 and an optional peach chip on top, a
/// 34 pt micro chart, then the figure, a Headline label and a one-line caption.
public struct MetricTile<Viz: View>: View {
    @Environment(\.hubPalette) private var p
    let symbol: String
    let tile: HubTile
    let value: String
    let unit: String
    let title: String
    let caption: String
    let badge: String?
    let width: CGFloat?
    let viz: Viz

    public init(_ title: String, value: String, unit: String, caption: String, symbol: String, tile: HubTile,
                badge: String? = nil, width: CGFloat? = 132, @ViewBuilder viz: () -> Viz) {
        self.title = title
        self.value = value
        self.unit = unit
        self.caption = caption
        self.symbol = symbol
        self.tile = tile
        self.badge = badge
        self.width = width
        self.viz = viz()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                IconTile(symbol, tile: tile, size: 28)
                Spacer(minLength: 0)
                if let badge { HubChip(badge, symbol: "star.fill", tone: .peach) }
            }
            viz
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 34, alignment: .bottomLeading)
                .padding(.top, 12)
            Spacer(minLength: 6)
            FigureText(value, unit: unit, size: 32)
            Text(title).font(HubFont.headline).foregroundStyle(p.text).padding(.top, 1).lineLimit(1)
            Text(caption).font(HubFont.subheadline).foregroundStyle(p.text3).lineLimit(1)
        }
        .padding(HubSpace.cardDense)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .frame(width: width)
        .frame(maxWidth: width == nil ? .infinity : nil)
        .background(CardBackground())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue("\(value) \(unit). \(caption)")
    }
}

/// One cell of a metric strip (History facts): icon and label in Subheadline `text3`, the value in 16 semibold
/// rounded (DESIGN 8.9).
public struct MetricStripCell: View {
    @Environment(\.hubPalette) private var p
    let label: String
    let value: String
    let symbol: String?

    public init(_ label: String, value: String, symbol: String? = nil) {
        self.label = label
        self.value = value
        self.symbol = symbol
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                if let symbol { Image(systemName: symbol).font(.system(size: 9.5, weight: .semibold)).accessibilityHidden(true) }
                Text(label).font(HubFont.subheadline).lineLimit(1)
            }
            .foregroundStyle(p.text3)
            Text(value).font(.system(size: 16, weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(p.text)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Metric cells in a well, separated by 30 pt hairlines.
public struct MetricStrip: View {
    let cells: [MetricStripCell]

    public init(_ cells: [MetricStripCell]) {
        self.cells = cells
    }

    public var body: some View {
        HStack(spacing: 14) {
            ForEach(Array(cells.enumerated()), id: \.offset) { index, cell in
                if index > 0 { HubDivider(vertical: true).frame(height: 30) }
                cell
                if index < cells.count - 1 { Spacer(minLength: 0) }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(WellBackground())
    }
}

/// Label and value on one line: the label column in `text3`, the value in Subheadline semibold.
public struct StatPair: View {
    @Environment(\.hubPalette) private var p
    let label: String
    let value: String
    let labelWidth: CGFloat?

    public init(_ label: String, value: String, labelWidth: CGFloat? = 110) {
        self.label = label
        self.value = value
        self.labelWidth = labelWidth
    }

    public var body: some View {
        HStack(spacing: 8) {
            Text(label).font(HubFont.callout).foregroundStyle(p.text3)
                .frame(width: labelWidth, alignment: .leading)
            Text(value).font(HubFont.calloutSemibold).monospacedDigit().foregroundStyle(p.text)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}
