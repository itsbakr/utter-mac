import SwiftUI
import UtterCore

// Row 1 of Insights (DESIGN 10.2): Speaking pace, Words dictated, Fixes made.

// MARK: - Speaking pace

/// The speed gauge against the typing speed, with the ratio and its basis in a peach chip (DESIGN 9.3). The pace
/// includes pauses, so there is no talking-speed marker and no comparison with other people.
struct InsightsPaceCard: View {
    @Environment(\.hubPalette) private var p
    let report: InsightsReport

    var body: some View {
        let wpm = report.pace.wordsPerMinute
        VStack(alignment: .leading, spacing: 0) {
            CardHeader("Speaking pace", symbol: "gauge.with.needle.fill", tile: .violet)
            Spacer(minLength: 0)
            SpeedGauge(value: wpm ?? 0, maxValue: InsightsText.gaugeMax(wpm), marker: Double(report.typingWPM),
                       markerLabel: "Typing", unit: "words per minute", diameter: 168)
                .frame(maxWidth: .infinity)
                // The typing label sits outside the arc on the leading side
                .padding(.leading, 18)
                .help(rollingHelp)
            Spacer(minLength: 0)
            Group {
                if let ratio = InsightsText.typingRatio(report.pace.typingRatio, typingWPM: report.typingWPM) {
                    HubChip(ratio, symbol: "hare.fill", tone: .peach)
                } else {
                    HubChip("No speech in this range yet", symbol: "waveform", tone: .neutral)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .hubCard()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Speaking pace")
    }

    /// The newest 20 takes, whatever the range: the pace you speak at lately.
    private var rollingHelp: String {
        guard let rolling = report.pace.rollingWordsPerMinute else { return "Spoken words per minute of voiced audio" }
        return "Your latest \(Insights.rollingPaceTakes) takes: \(Int(rolling.rounded())) words per minute"
    }
}

// MARK: - Words dictated

/// Words in the range, as college essays drawn as a stack of paper, and the time saved against typing.
struct InsightsWordsCard: View {
    @Environment(\.hubPalette) private var p
    let report: InsightsReport

    var body: some View {
        let sheets = InsightsText.paperSheets(essays: report.essays)
        VStack(alignment: .leading, spacing: 0) {
            CardHeader("Words dictated", symbol: "text.quote", tile: .rose)
            FigureText(report.words.formatted(), unit: HubFormat.unit(report.words, "word", "words"), size: 34, unitSize: 13)
                .padding(.top, 10)
            ViewThatFits(in: .horizontal) {
                caption(InsightsText.wordsCaption(report.words))
                caption(InsightsText.wordsCaption(report.words, short: true))
            }
            Spacer(minLength: 6)
            if sheets.sheets > 0 {
                ViewThatFits(in: .horizontal) {
                    paper(sheets, note: "Each sheet is \(sheets.essaysPerSheet.formatted()) essays")
                    paper(sheets, note: "\(sheets.essaysPerSheet.formatted()) essays each")
                }
                .padding(.leading, 4)
                .accessibilityHidden(true)
            }
            Spacer(minLength: 8)
            if let saved = InsightsText.timeSaved(report.timeSaved),
               let short = InsightsText.timeSaved(report.timeSaved, short: true) {
                let symbol = report.timeSaved.savedMinutes > 0 ? "stopwatch.fill" : "keyboard"
                let tone: ChipTone = report.timeSaved.savedMinutes > 0 ? .peach : .neutral
                ViewThatFits(in: .horizontal) {
                    HubChip(saved, symbol: symbol, tone: tone)
                    HubChip(short, symbol: symbol, tone: tone)
                }
                .help("Typing \(HubFormat.words(report.words)) at \(report.typingWPM) words per minute, "
                          + "against \(HubFormat.span(seconds: report.timeSaved.talkingMinutes * 60)) of talking")
            }
        }
        .hubCard()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Words dictated")
    }

    /// The stack, and its scale beside it once a sheet stands for more than one essay.
    private func paper(_ sheets: (sheets: Double, essaysPerSheet: Int), note: String) -> some View {
        HStack(alignment: .bottom, spacing: 10) {
            InsightsPaperStack(sheets: sheets.sheets)
            if sheets.essaysPerSheet > 1 {
                Text(note).font(HubFont.footnote).foregroundStyle(p.text3).fixedSize()
            }
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(HubFont.subheadline).foregroundStyle(p.text3).lineLimit(1).fixedSize()
    }
}

/// One sheet of paper per college essay (650 words), fanned like a stack set down on a desk; a partial essay is
/// the last sheet, faded (DESIGN 9.10).
struct InsightsPaperStack: View {
    let sheets: Double

    static let sheetWidth: CGFloat = 32
    static let step: CGFloat = 15

    var body: some View {
        let count = max(1, Int(sheets.rounded(.up)))
        ZStack(alignment: .bottomLeading) {
            ForEach(0..<count, id: \.self) { index in
                let partial = Double(index) >= sheets.rounded(.down) && sheets.truncatingRemainder(dividingBy: 1) > 0
                let t = Double(index) - Double(count - 1) / 2
                PaperSheet(partial: partial)
                    .rotationEffect(.degrees(t * 5.5), anchor: .bottom)
                    .offset(x: CGFloat(index) * Self.step, y: CGFloat(abs(t)) * 1.6)
            }
        }
        .frame(width: CGFloat(count - 1) * Self.step + Self.sheetWidth + 2, height: 50, alignment: .bottomLeading)
    }

    private struct PaperSheet: View {
        @Environment(\.hubPalette) private var p
        let partial: Bool

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
            ZStack(alignment: .topLeading) {
                shape.fill(p.isDark ? Color(hex: 0x2C2A3B) : Color.white)
                VStack(alignment: .leading, spacing: 3) {
                    Capsule().fill(p.peachMark.opacity(partial ? 0.35 : 0.9)).frame(width: 14, height: 2.5)
                    ForEach(0..<(partial ? 2 : 5), id: \.self) { line in
                        Capsule().fill(p.text3.opacity(p.isDark ? 0.45 : 0.32)).frame(width: line == 4 ? 10 : 20, height: 1.5)
                    }
                }
                .padding(.top, 6)
                .padding(.leading, 5)
            }
            .frame(width: InsightsPaperStack.sheetWidth, height: 42)
            .overlay(shape.strokeBorder(p.isDark ? Color.white.opacity(0.10) : HubBrand.ink.opacity(0.10), lineWidth: 1))
            .shadow(color: p.isDark ? .black.opacity(0.35) : HubBrand.plateShadow.opacity(0.10), radius: 2, y: 1)
            .opacity(partial ? 0.7 : 1)
        }
    }
}

// MARK: - Fixes made

/// What cleanup and the dictionary changed between what you said and what was typed: a proportion bar of fillers,
/// restarts and rewording and dictionary fixes, a row per part, and the share of spoken words (DESIGN 9.9).
struct InsightsFixesCard: View {
    @Environment(\.hubPalette) private var p
    let report: InsightsReport
    /// Narrow cards drop "of words" from the share chip, so the title keeps its room.
    var compact = false

    var body: some View {
        let fixes = InsightsText.fixes(report)
        let parts = [
            BarPart("Fillers removed", value: Double(fixes.fillers), valueLabel: fixes.fillers.formatted(), color: p.seriesCleanup),
            BarPart("Restarts and rewording", value: Double(fixes.rewording), valueLabel: fixes.rewording.formatted(),
                    color: p.seriesWhisper),
            BarPart("Dictionary fixes", value: Double(fixes.dictionary), valueLabel: fixes.dictionary.formatted(),
                    color: p.seriesDictionary),
        ]
        let snippets = report.snippetUses
        VStack(alignment: .leading, spacing: 0) {
            CardHeader("Fixes made", symbol: "wand.and.stars", tile: .mint) {
                if let share = fixes.share {
                    HubChip(compact ? HubFormat.percentOneDecimal(share) : "\(HubFormat.percentOneDecimal(share)) of words",
                            tone: .neutral)
                        .help("Fixes as a share of the \(HubFormat.words(fixes.spokenWords)) you said")
                }
            }
            FigureText(fixes.total.formatted(), unit: fixes.total == 1 ? "word fixed" : "words fixed", size: 34, unitSize: 13)
                .padding(.top, 10)
            Text(InsightsText.fixesCaption(report))
                .font(HubFont.subheadline).foregroundStyle(p.text3).lineLimit(1)
            Spacer(minLength: 8)
            if fixes.total > 0 {
                SegmentedBar(parts, height: 8, title: "Fixes made")
            } else {
                Capsule().fill(p.track).frame(height: 8).accessibilityHidden(true)
            }
            VStack(spacing: snippets > 0 ? 4 : 7) {
                ForEach(parts) { part in
                    row(part.name, value: part.valueLabel) {
                        RoundedRectangle(cornerRadius: 2, style: .continuous).fill(part.color).frame(width: 8, height: 8)
                    }
                }
                if snippets > 0 {
                    // Snippets type whole texts for you; they are uses, not words, so they stay out of the bar
                    row("Snippets typed for you", value: snippets.formatted()) {
                        Image(systemName: "text.badge.plus").font(.system(size: 8, weight: .bold)).foregroundStyle(p.text3)
                            .frame(width: 8, height: 8)
                    }
                }
            }
            .padding(.top, snippets > 0 ? 8 : 11)
        }
        .hubCard()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Fixes made")
    }

    private func row<Swatch: View>(_ name: String, value: String, @ViewBuilder swatch: () -> Swatch) -> some View {
        HStack(spacing: 8) {
            swatch()
            Text(name).font(HubFont.calloutMedium).foregroundStyle(p.text2).lineLimit(1)
            Spacer(minLength: 6)
            Text(value).font(HubFont.headline).monospacedDigit().foregroundStyle(p.text)
        }
        .accessibilityElement(children: .combine)
    }
}
