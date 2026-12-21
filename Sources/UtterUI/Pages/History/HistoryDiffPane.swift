import SwiftUI
import UtterCore

enum HistoryTextView: Hashable { case changes, cleaned, spoken }

/// One full-width pane with its own header: the view picker and the counts (DESIGN 2.6, 10.3). Removed words are
/// struck in rust, added words violet and underlined, dictionary fixes green with a dotted underline. No washes;
/// paragraphs kept; it scrolls and never cuts a word.
struct HistoryDiffPane: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubRenderMode) private var renderMode
    let detail: HistoryDetailData
    @State private var view: HistoryTextView = .changes
    @State private var moreBelow = false

    static let fontSize: CGFloat = 12.5

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: HubRadius.well, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                HubSegmented("Text", selection: $view, segments: [
                    HubSegment(.changes, "Changes"),
                    HubSegment(.cleaned, detail.mode == .command ? "Result" : "Cleaned"),
                    HubSegment(.spoken, "What you said"),
                ])
                .fixedSize()
                Spacer(minLength: 8)
                legend
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            HubDivider()
            if renderMode {
                PaneOverflow(fill: p.diffPane) { content }
            } else {
                ScrollView(.vertical) { content }
                    .scrollIndicators(.automatic)
                    .onScrollGeometryChange(for: Bool.self) { geo in
                        geo.contentOffset.y + geo.containerSize.height < geo.contentSize.height - 2
                    } action: { _, more in
                        moreBelow = more
                    }
                    .overlay(alignment: .bottom) {
                        if moreBelow {
                            LinearGradient(colors: [p.diffPane.opacity(0), p.diffPane], startPoint: .top, endPoint: .bottom)
                                .frame(height: 28)
                                .allowsHitTesting(false)
                        }
                    }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(shape.fill(p.diffPane))
        .clipShape(shape)
        .overlay(shape.strokeBorder(p.hairline, lineWidth: 1))
    }

    @ViewBuilder private var legend: some View {
        if view == .changes && detail.diff.hasChanges {
            ViewThatFits(in: .horizontal) {
                legendRow(short: false, spacing: 12)
                legendRow(short: true, spacing: 10)
            }
        } else if let skipped = detail.skippedLabel, view == .changes {
            Text(skipped).font(HubFont.subheadlineMedium).foregroundStyle(p.text3).lineLimit(1)
        } else if view != .changes {
            Text(HubFormat.words(words(for: view))).font(HubFont.subheadlineMedium).monospacedDigit()
                .foregroundStyle(p.text3).lineLimit(1)
        }
    }

    private func words(for view: HistoryTextView) -> Int {
        switch view {
        case .changes, .cleaned: detail.finalText.map(HistoryDiff.words) ?? 0
        case .spoken: detail.spokenText.map(HistoryDiff.words) ?? 0
        }
    }

    /// Only the kinds the take has: a legend entry always names something on screen.
    private func legendRow(short: Bool, spacing: CGFloat) -> some View {
        HStack(spacing: spacing) {
            if detail.diff.removed > 0 { DiffLegendItem(kind: .removed, count: detail.diff.removed, short: short) }
            if detail.diff.added > 0 { DiffLegendItem(kind: .added, count: detail.diff.added, short: short) }
            if detail.diff.dictionary > 0 { DiffLegendItem(kind: .dictionary, count: detail.diff.dictionary, short: short) }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch view {
            case .changes:
                if detail.diff.paragraphs.isEmpty {
                    message
                } else {
                    paragraphs(detail.diff.paragraphs)
                }
            case .cleaned:
                if let text = detail.finalText { paragraphs(HistoryDiff.plain(text).paragraphs) } else { message }
            case .spoken:
                if let text = detail.spokenText { paragraphs(HistoryDiff.plain(text).paragraphs) } else { message }
            }
            if let note = detail.note, detail.hasText {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: detail.status == .failed || detail.chip.tone == .warn ? "exclamationmark.triangle" : "text.quote")
                        .font(.system(size: 10, weight: .semibold))
                        .accessibilityHidden(true)
                    Text(note).font(HubFont.subheadline).fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(p.text3)
                .padding(.top, 6)
            }
        }
        .textSelection(.enabled)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func paragraphs(_ list: [[HistoryDiff.Run]]) -> some View {
        ForEach(Array(list.enumerated()), id: \.offset) { _, runs in
            Text(attributed(runs))
                .font(.system(size: Self.fontSize))
                .lineSpacing(3.5)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel(Self.spoken(runs))
        }
    }

    private var message: some View {
        let text: String = if detail.textRemoved {
            "The text of this take was removed by your history setting. Its counts stay in Insights."
        } else {
            detail.note ?? "There is no text for this take."
        }
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: detail.textRemoved ? "eye.slash" : detail.status == .failed ? "exclamationmark.triangle" : "waveform.slash")
                .font(.system(size: 12, weight: .semibold))
                .accessibilityHidden(true)
            Text(text).font(HubFont.callout).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(p.text2)
    }

    /// VoiceOver says what each change is (DESIGN 12): "removed: um, I want to, added: Right".
    nonisolated static func spoken(_ runs: [HistoryDiff.Run]) -> String {
        runs.map { run in
            switch run.kind {
            case .same: run.text
            case .removed: " removed: \(run.text), "
            case .added: " added: \(run.text), "
            case .dictionary: " dictionary fix: \(run.text), "
            }
        }
        .joined()
    }

    /// One paragraph as styled runs.
    private func attributed(_ runs: [HistoryDiff.Run]) -> AttributedString {
        var out = AttributedString()
        for run in runs {
            var piece = AttributedString(run.text)
            switch run.kind {
            case .same:
                piece.foregroundColor = p.text
            case .removed:
                piece.foregroundColor = p.diffRemoved.opacity(0.9)
                piece.strikethroughStyle = Text.LineStyle(pattern: .solid, color: p.diffRemoved.opacity(0.8))
            case .added:
                piece.foregroundColor = p.diffAdded
                piece.font = .system(size: Self.fontSize, weight: .medium)
                piece.underlineStyle = Text.LineStyle(pattern: .solid, color: p.diffAdded.opacity(0.55))
            case .dictionary:
                piece.foregroundColor = p.diffDictionary
                piece.font = .system(size: Self.fontSize, weight: .semibold)
                piece.underlineStyle = Text.LineStyle(pattern: .dot, color: p.diffDictionary)
            }
            out += piece
        }
        return out
    }
}

/// "abc 26 removed": a style sample, then the count (DESIGN 9.11).
struct DiffLegendItem: View {
    @Environment(\.hubPalette) private var p
    let kind: HistoryDiff.Kind
    let count: Int
    let short: Bool

    var body: some View {
        HStack(spacing: 5) {
            switch kind {
            case .removed:
                Text("abc").font(HubFont.subheadlineSemibold).foregroundStyle(p.diffRemoved)
                    .strikethrough(true, color: p.diffRemoved)
            case .added:
                Text("abc").font(HubFont.subheadlineSemibold).foregroundStyle(p.diffAdded)
                    .underline(true, color: p.diffAdded)
            case .dictionary, .same:
                Text("Abc").font(HubFont.subheadlineSemibold).foregroundStyle(p.diffDictionary)
                    .underline(true, pattern: .dot, color: p.diffDictionary)
            }
            Text(short ? count.formatted() : "\(count.formatted()) \(name)")
                .font(HubFont.subheadlineMedium).monospacedDigit().foregroundStyle(p.text2)
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(count.formatted()) \(name)")
    }

    private var name: String {
        switch kind {
        case .removed: "removed"
        case .added: "added"
        case .dictionary, .same: count == 1 ? "dictionary fix" : "dictionary fixes"
        }
    }
}

/// Renders: the pane's text clipped to its space, with the bottom fade and a scroll indicator when it continues.
private struct PaneOverflow<Content: View>: View {
    @Environment(\.hubPalette) private var p
    let fill: Color
    let content: Content

    init(fill: Color, @ViewBuilder content: () -> Content) {
        self.fill = fill
        self.content = content()
    }

    var body: some View {
        PaneOverflowLayout {
            content
            LinearGradient(colors: [fill.opacity(0), fill], startPoint: .top, endPoint: .bottom)
            Capsule().fill(p.text3.opacity(0.45))
        }
        .clipped()
    }
}

private struct PaneOverflowLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let ideal = subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: proposal.width ?? ideal.width, height: proposal.height ?? ideal.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let ideal = subviews[0].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: ideal.height))
        let overflows = ideal.height > bounds.height + 0.5
        let fade: CGFloat = overflows ? 28 : 0
        subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.maxY - fade), anchor: .topLeading,
                          proposal: ProposedViewSize(width: bounds.width, height: fade))
        let indicator = overflows ? max(24, bounds.height * bounds.height / ideal.height - 16) : 0
        subviews[2].place(at: CGPoint(x: bounds.maxX - 8, y: bounds.minY + 8), anchor: .topLeading,
                          proposal: ProposedViewSize(width: overflows ? 4 : 0, height: indicator))
    }
}
