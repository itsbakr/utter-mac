import AppKit
import SwiftUI

/// Stage timing from key up (DESIGN 9.6): one 13 pt row per stage in pipeline order, bars placed from key up on
/// one scale, quarter gridlines drawn once, a 58 pt label column and a right-aligned 58 pt millisecond column.
/// Whisper is violet and Cleanup coral everywhere; every other stage is grey. A note sits inside its bar when it
/// fits, else after it, else before it, and never over the millisecond column. A skipped stage says "skipped"
/// and its reason; a 0 ms stage draws no bar.
struct HistoryWaterfall: View {
    @Environment(\.hubPalette) private var p
    let stages: [HistoryStage]
    let scale: Double

    static let rowHeight: CGFloat = 13
    static let column: CGFloat = 58
    static let gap: CGFloat = 10

    var body: some View {
        VStack(spacing: 2) {
            ForEach(stages) { stage in
                HStack(spacing: Self.gap) {
                    Text(stage.kind.title)
                        .font(HubFont.subheadlineMedium)
                        .foregroundStyle(stage.ms == nil ? p.text3 : p.text2)
                        .frame(width: Self.column, alignment: .leading)
                    GeometryReader { geo in
                        plotRow(stage, width: geo.size.width)
                    }
                    .frame(height: Self.rowHeight)
                    Text(stage.ms.map(HistoryText.milliseconds) ?? "skipped")
                        .font(HubFont.subheadlineSemibold)
                        .monospacedDigit()
                        .foregroundStyle(stage.ms == nil ? p.text3
                                         : stage.kind == .whisper || stage.kind == .cleanup ? p.text : p.text2)
                        .frame(width: Self.column, alignment: .trailing)
                }
                .frame(height: Self.rowHeight)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(stage.kind.title)
                .accessibilityValue(spoken(stage))
            }
        }
        .background {
            GeometryReader { geo in
                let x0 = Self.column + Self.gap
                let width = max(0, geo.size.width - 2 * (Self.column + Self.gap))
                ForEach(0..<5, id: \.self) { quarter in
                    Rectangle()
                        .fill(quarter == 0 ? p.hairline.opacity(1.6) : p.hairline)
                        .frame(width: 1, height: geo.size.height)
                        .offset(x: x0 + width * CGFloat(quarter) / 4)
                }
            }
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Stage timings from key up")
    }

    @ViewBuilder private func plotRow(_ stage: HistoryStage, width: CGFloat) -> some View {
        let scale = max(scale, 1)
        let x = width * stage.start / scale
        ZStack(alignment: .leading) {
            if let ms = stage.ms, ms > 0 {
                let bar = max(4, width * ms / scale)
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(color(stage.kind))
                    .frame(width: bar, height: Self.rowHeight - 4)
                    .offset(x: min(x, max(0, width - bar)))
                if let note = stage.note {
                    let placement = Self.place(note: note, x: x, bar: bar, width: width)
                    Text(note)
                        .font(placement.inside ? HubFont.footnoteSemibold : HubFont.footnote)
                        .foregroundStyle(placement.inside ? insideInk(stage.kind) : p.text3)
                        .lineLimit(1)
                        .fixedSize()
                        .offset(x: placement.x)
                }
            } else if let note = stage.note {
                // A skipped stage: its reason where the stage would have started, kept inside the plot
                let trailing = stage.start / scale > 0.5
                Text(note).font(HubFont.footnote).foregroundStyle(p.text3).lineLimit(1).fixedSize()
                    .frame(width: width, alignment: trailing ? .trailing : .leading)
                    .offset(x: trailing ? 0 : x)
            }
        }
        .frame(width: width, height: Self.rowHeight, alignment: .leading)
    }

    private func color(_ kind: HistoryStage.Kind) -> Color {
        switch kind {
        case .whisper: p.seriesWhisper
        case .cleanup: p.seriesCleanup
        default: p.seriesOther
        }
    }

    /// White on light-mode Whisper (5.2:1); ink on Cleanup and on dark-mode Whisper, where white falls near 3.4:1.
    private func insideInk(_ kind: HistoryStage.Kind) -> Color {
        kind == .whisper && !p.isDark ? .white : HubBrand.ink
    }

    private func spoken(_ stage: HistoryStage) -> String {
        guard let ms = stage.ms else { return "skipped" + (stage.note.map { ", \($0)" } ?? "") }
        return "\(Int(ms.rounded())) milliseconds" + (stage.note.map { ", \($0)" } ?? "")
    }

    /// Where a note goes: inside the bar when it fits with 7 pt each side, else 6 pt after it, else before it.
    nonisolated static func place(note: String, x: CGFloat, bar: CGFloat, width: CGFloat) -> (inside: Bool, x: CGFloat) {
        let inside = textWidth(note, weight: .semibold) + 14 <= bar
        if inside { return (true, x + 7) }
        let outside = textWidth(note, weight: .medium)
        if x + bar + 6 + outside <= width { return (false, x + bar + 6) }
        return (false, max(0, x - outside - 6))
    }

    /// The width of a 10 pt note, measured with the system font.
    nonisolated static func textWidth(_ text: String, weight: NSFont.Weight) -> CGFloat {
        let font = NSFont.systemFont(ofSize: 10, weight: weight)
        return ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }
}
