import Charts
import SwiftUI

/// One bar of a `HubBarChart`.
public struct HubBarItem: Identifiable, Sendable {
    public var id: String { label }
    public var label: String
    public var value: Double
    /// The exact value shown above the bar ("0.94 s").
    public var valueLabel: String
    /// The one bar that tells the story, in `seriesCleanup` (DESIGN 9.1).
    public var highlighted: Bool

    public init(_ label: String, value: Double, valueLabel: String, highlighted: Bool = false) {
        self.label = label
        self.value = value
        self.valueLabel = valueLabel
        self.highlighted = highlighted
    }
}

/// Bars per category with Swift Charts (DESIGN 9.4): 26 wide, 4 pt corners, the exact value above each bar,
/// labels under a hairline baseline. One series in `seriesWhisper` at 72% (dark 80%); a highlighted bar in
/// `seriesCleanup`. Drawn to true scale from zero.
public struct HubBarChart: View {
    @Environment(\.hubPalette) private var p
    let items: [HubBarItem]
    let title: String
    let barWidth: CGFloat

    public init(_ items: [HubBarItem], title: String, barWidth: CGFloat = 26) {
        self.items = items
        self.title = title
        self.barWidth = barWidth
    }

    public var body: some View {
        let top = (items.map(\.value).max() ?? 1) * 1.18
        Chart(items) { item in
            BarMark(x: .value("Group", item.label), y: .value("Value", item.value), width: .fixed(barWidth))
                .foregroundStyle(item.highlighted ? p.seriesCleanup : p.seriesWhisper.opacity(p.isDark ? 0.8 : 0.72))
                .clipShape(UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4, style: .continuous))
                .annotation(position: .top, spacing: 4) {
                    Text(item.valueLabel)
                        .font(HubFont.subheadlineSemibold).monospacedDigit()
                        .foregroundStyle(item.highlighted ? p.text : p.text2)
                        .fixedSize()
                }
                .accessibilityLabel(item.label)
                .accessibilityValue(item.valueLabel)
            RuleMark(y: .value("Baseline", 0)).foregroundStyle(p.hairline).lineStyle(StrokeStyle(lineWidth: 1))
        }
        .chartYScale(domain: 0...max(top, 0.0001))
        .chartYAxis(.hidden)
        .chartXAxis {
            AxisMarks { _ in
                AxisValueLabel(centered: true).font(HubFont.subheadlineMedium).foregroundStyle(p.text3)
            }
        }
        .chartPlotStyle { $0.background(Color.clear) }
        .accessibilityLabel(title)
    }
}

/// A sparkline with Swift Charts (DESIGN 9.8): one series, 2 pt `accent` line, an 18% to 0% wash under it and
/// the latest point as an 8 pt dot with a 2 pt card ring.
public struct HubSparkline: View {
    @Environment(\.hubPalette) private var p
    let values: [Double]
    let title: String

    public init(_ values: [Double], title: String) {
        self.values = values
        self.title = title
    }

    public var body: some View {
        let lo = (values.min() ?? 0) * 0.85
        let hi = max((values.max() ?? 1) * 1.05, lo + 0.0001)
        let points = Array(values.enumerated())
        Chart {
            ForEach(points, id: \.offset) { index, value in
                AreaMark(x: .value("Day", index), yStart: .value("Base", lo), yEnd: .value("Value", value))
                    .foregroundStyle(LinearGradient(colors: [p.accent.opacity(0.18), p.accent.opacity(0)], startPoint: .top, endPoint: .bottom))
                LineMark(x: .value("Day", index), y: .value("Value", value))
                    .foregroundStyle(p.accent)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
            if let last = points.last {
                PointMark(x: .value("Day", last.offset), y: .value("Value", last.element))
                    .symbol {
                        Circle().fill(p.accent).frame(width: 8, height: 8)
                            .overlay(Circle().strokeBorder(p.cardTop, lineWidth: 2).padding(-2))
                    }
            }
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartYScale(domain: lo...hi)
        .chartXScale(range: .plotDimension(padding: 5))
        .accessibilityLabel(title)
        .accessibilityValue(values.last.map { $0.formatted(.number.precision(.fractionLength(0...2))) } ?? "")
    }
}

/// Small bars on one baseline for stat tiles: height by value, a zero still draws a 3 pt stub, first and last
/// labels under it (Takes today on Home).
public struct MiniBars: View {
    @Environment(\.hubPalette) private var p
    let values: [Double]
    let firstLabel: String
    let lastLabel: String
    let barWidth: CGFloat
    let gap: CGFloat
    let height: CGFloat

    public init(_ values: [Double], firstLabel: String = "", lastLabel: String = "", barWidth: CGFloat = 12, gap: CGFloat = 5,
                height: CGFloat = 20) {
        self.values = values
        self.firstLabel = firstLabel
        self.lastLabel = lastLabel
        self.barWidth = barWidth
        self.gap = gap
        self.height = height
    }

    public var body: some View {
        let top = max(values.max() ?? 1, 0.0001)
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .bottom, spacing: gap) {
                ForEach(Array(values.enumerated()), id: \.offset) { _, value in
                    UnevenRoundedRectangle(topLeadingRadius: 3, bottomLeadingRadius: 1, bottomTrailingRadius: 1, topTrailingRadius: 3,
                                           style: .continuous)
                        .fill(LinearGradient(colors: [p.accent, Color(hex: 0x9C87FF)], startPoint: .bottom, endPoint: .top))
                        .frame(width: barWidth, height: max(3, height * value / top))
                }
            }
            .frame(height: height, alignment: .bottom)
            if !firstLabel.isEmpty || !lastLabel.isEmpty {
                HStack {
                    Text(firstLabel)
                    Spacer(minLength: 2)
                    if values.count > 1 { Text(lastLabel) }
                }
                .font(HubFont.footnote)
                .foregroundStyle(p.text3)
                .frame(width: max(barWidth, CGFloat(values.count) * (barWidth + gap) - gap))
            }
        }
        .accessibilityHidden(true)
    }
}
