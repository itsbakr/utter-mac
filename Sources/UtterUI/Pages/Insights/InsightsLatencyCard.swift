import SwiftUI
import UtterCore

/// Key up to text (DESIGN 9.4, 9.5, 9.8, 10.2): the daily median as a sparkline with the median and p90, the
/// median by take length as bars with the bucket that waits on cleanup highlighted, and where a typical take
/// spends its time as a stage bar with a one-line insight.
struct InsightsLatencyCard: View {
    @Environment(\.hubPalette) private var p
    let report: InsightsReport
    let progressiveCleanup: Bool
    let narrow: Bool
    let openModels: @MainActor () -> Void

    var body: some View {
        let latency = report.latency
        Group {
            if let total = latency.total {
                HStack(alignment: .top, spacing: 0) {
                    summary(total, latency: latency)
                        .frame(width: narrow ? 150 : 188, alignment: .leading)
                    divider
                    buckets(latency)
                        .frame(width: narrow ? 262 : 272)
                    divider
                    stages(latency)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    CardHeader("Key up to text", symbol: "bolt.fill", tile: .amber)
                    CardMessage("No timed takes in this range", symbol: "bolt",
                                detail: "Each take records how long text took to land after you let go.")
                }
            }
        }
        .hubCard()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Key up to text")
    }

    // MARK: Median and the daily sparkline

    private func summary(_ total: LatencyPercentiles, latency: LatencySummary) -> some View {
        // The last 14 days with takes: a longer line turns into noise (DESIGN 9.8)
        let daily = Array(latency.dailyMedians.suffix(14))
        return VStack(alignment: .leading, spacing: 0) {
            CardHeader("Key up to text", symbol: "bolt.fill", tile: .amber)
            Spacer(minLength: 6)
            if daily.count >= 2, let first = daily.first?.day, let last = daily.last?.day {
                Text("Daily median, \(InsightsText.daySpan(first, last))")
                    .font(HubFont.footnote).foregroundStyle(p.text3).lineLimit(1)
                HubSparkline(daily.map(\.value), title: "Daily median key up to text")
                    .frame(height: 34)
                    .padding(.top, 4)
                    .accessibilityValue(daily.last.map { HubFormat.latency(ms: $0.value) } ?? "")
            } else {
                Text("One day with takes in this range").font(HubFont.footnote).foregroundStyle(p.text3)
            }
            Spacer(minLength: 4)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(InsightsText.seconds(total.p50Ms))
                    .font(HubFont.display(34)).monospacedDigit().foregroundStyle(p.text)
                    .contentTransition(.numericText())
                Text("s").font(HubFont.displayUnit(15)).foregroundStyle(p.text2)
                Text("median").font(HubFont.subheadlineMedium).foregroundStyle(p.text3).padding(.leading, 4)
            }
            .lineLimit(1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Median key up to text")
            .accessibilityValue(HubFormat.latency(ms: total.p50Ms))
            Text(InsightsText.p90Caption(total.p90Ms))
                .font(HubFont.subheadline).foregroundStyle(p.text3).lineLimit(1).minimumScaleFactor(0.9)
        }
    }

    // MARK: By take length

    private func buckets(_ latency: LatencySummary) -> some View {
        let highlighted = InsightsText.highlightedBucket(latency)
        let items = TakeLengthBucket.allCases.map { bucket -> HubBarItem in
            let value = latency.byBucket.first { $0.bucket == bucket }?.total
            return HubBarItem(bucket.displayName, value: value?.p50Ms ?? 0,
                              valueLabel: value.map { HubFormat.latency(ms: $0.p50Ms) } ?? "None",
                              highlighted: bucket == highlighted)
        }
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Eyebrow("By take length")
                Spacer(minLength: 4)
                if highlighted != nil {
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 2, style: .continuous).fill(p.seriesCleanup).frame(width: 8, height: 8)
                        Text("waits on cleanup").font(HubFont.footnote).foregroundStyle(p.text3)
                    }
                    .fixedSize()
                    .accessibilityElement(children: .combine)
                }
            }
            .frame(height: 24)
            HubBarChart(items, title: "Median key up to text by take length", barWidth: 26)
                .padding(.top, 8)
                .frame(maxHeight: .infinity)
        }
    }

    // MARK: Where a typical take spends it

    private func stages(_ latency: LatencySummary) -> some View {
        // One meaning everywhere: Whisper violet, Cleanup coral, every other stage grey (DESIGN 2.4)
        let series: [(String, Double?, Color)] = [
            ("Whisper", latency.stages.whisper, p.seriesWhisper),
            ("Cleanup", latency.stages.cleanup, p.seriesCleanup),
            ("Other", latency.stages.other, p.seriesOther),
        ]
        let parts = series.map { name, ms, color in
            BarPart(name, value: ms ?? 0, valueLabel: ms.map { HubFormat.latency(ms: $0) } ?? "None", color: color)
        }
        let suggest = latency.longTakesWaitOnCleanup && !progressiveCleanup
        return VStack(alignment: .leading, spacing: 0) {
            Eyebrow(narrow ? "A typical take" : "Where a typical take spends it")
                .frame(height: 24, alignment: .leading)
            Spacer(minLength: 8)
            SegmentedBar(parts, height: 26, title: "Median time per stage")
            ViewThatFits(in: .horizontal) {
                ChartLegend(parts)
                ChartLegend(parts, spacing: 8)
                VStack(alignment: .leading, spacing: 4) {
                    ChartLegend(Array(parts.prefix(2)), spacing: 10)
                    ChartLegend(Array(parts.dropFirst(2)))
                }
            }
            .padding(.top, 10)
            Spacer(minLength: 8)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "lightbulb.fill").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(HubTile.amber.bottom)
                        .padding(.top, 1)
                        .accessibilityHidden(true)
                    Text(InsightsText.latencyInsight(latency, progressiveCleanup: progressiveCleanup))
                        .font(HubFont.callout).foregroundStyle(p.text2).lineSpacing(1.5)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if suggest {
                    ViewThatFits(in: .horizontal) {
                        CardLink("Clean long takes while you speak", action: openModels)
                        CardLink("Clean while you speak", action: openModels)
                    }
                    .padding(.leading, 19)
                    .help("Settings, Models: clean long takes in parts while you talk")
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(WellBackground(radius: 10))
        }
    }

    private var divider: some View {
        HubDivider(vertical: true).padding(.horizontal, narrow ? 14 : 20).padding(.vertical, 2)
    }
}
