import SwiftUI

/// One part of a segmented whole.
public struct BarPart: Identifiable, Sendable {
    public var id: String { name }
    public var name: String
    public var value: Double
    public var valueLabel: String
    public var color: Color

    public init(_ name: String, value: Double, valueLabel: String, color: Color) {
        self.name = name
        self.value = value
        self.valueLabel = valueLabel
        self.color = color
    }
}

/// One whole split into parts (DESIGN 9.5, 9.9): 2 pt gaps, 4 pt corners per part (a capsule when thin), no text
/// inside. A small non-zero part still draws a 3 pt sliver, sized honestly against the rest. Pair it with
/// `ChartLegend` listing every part with its value.
public struct SegmentedBar: View {
    let parts: [BarPart]
    let height: CGFloat
    let title: String

    public init(_ parts: [BarPart], height: CGFloat = 26, title: String) {
        self.parts = parts
        self.height = height
        self.title = title
    }

    public var body: some View {
        let visible = parts.filter { $0.value > 0 }
        let total = max(visible.reduce(0) { $0 + $1.value }, 0.0001)
        GeometryReader { geo in
            let usable = geo.size.width - CGFloat(max(0, visible.count - 1)) * 2
            HStack(spacing: 2) {
                ForEach(visible) { part in
                    RoundedRectangle(cornerRadius: min(4, height / 2), style: .continuous)
                        .fill(part.color)
                        .frame(width: max(3, usable * part.value / total))
                }
            }
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityValue(visible.map { "\($0.name) \($0.valueLabel)" }.joined(separator: ", "))
    }
}

/// A legend entry: an 8 pt swatch, the name in `text2` and its value in `text` (DESIGN 9.1: every legend entry
/// carries its value).
public struct LegendItem: View {
    @Environment(\.hubPalette) private var p
    let color: Color
    let name: String
    let value: String?

    public init(_ name: String, value: String? = nil, color: Color) {
        self.name = name
        self.value = value
        self.color = color
    }

    public var body: some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2, style: .continuous).fill(color).frame(width: 8, height: 8)
            Text(name).font(HubFont.subheadlineMedium).foregroundStyle(p.text2)
            if let value {
                Text(value).font(HubFont.subheadlineSemibold).monospacedDigit().foregroundStyle(p.text)
            }
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// A legend for every part of a `SegmentedBar`, in one row.
public struct ChartLegend: View {
    let parts: [BarPart]
    let spacing: CGFloat

    public init(_ parts: [BarPart], spacing: CGFloat = 12) {
        self.parts = parts
        self.spacing = spacing
    }

    public var body: some View {
        HStack(spacing: spacing) {
            ForEach(parts) { LegendItem($0.name, value: $0.valueLabel, color: $0.color) }
        }
    }
}
