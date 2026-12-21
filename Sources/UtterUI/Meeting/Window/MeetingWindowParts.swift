import SwiftUI
import UtterCore

// Small pieces the meeting window's tabs share: citation chips, the live level bars, the activity indicator and the
// Markdown blocks of answers and an edited summary.

/// A cited time as a chip (SPEC 14.12): a click shows the transcript there; the context menu also plays the kept
/// audio from it. The quote the checks kept, when there is one, is its help tag. 20 high in a 24 pt target.
struct MeetingWindowCitationChip: View {
    @Environment(\.hubPalette) private var p
    let citation: Citation
    let audioKept: Bool
    let actions: MeetingWindowActions

    var body: some View {
        Button { actions.jumpTo(citation.ms) } label: {
            HStack(spacing: 3) {
                Image(systemName: "text.quote").font(.system(size: 8, weight: .bold)).accessibilityHidden(true)
                Text(MeetingWindowText.citationText(citation)).font(HubFont.subheadlineSemibold).monospacedDigit()
            }
            .foregroundStyle(p.accentStrong)
            .padding(.horizontal, 7)
            .frame(height: 20)
            .background(Capsule().fill(p.accentWash))
            .frame(minHeight: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.hubPlain)
        .fixedSize()
        .help(citation.quote.map { "\u{201C}\($0)\u{201D} Click to show it in the transcript." }
              ?? "Show this moment in the transcript")
        .contextMenu {
            Button("Show in transcript") { actions.jumpTo(citation.ms) }
            Button("Play from \(citation.stamp)") { actions.playFrom(citation.ms) }
                .disabled(!audioKept)
        }
        .accessibilityLabel(MeetingWindowText.citationLabel(citation))
        .accessibilityHint("Shows the transcript at this time")
    }
}

/// The chips of one bullet or answer, in the order given.
struct MeetingWindowCitations: View {
    let cites: [Citation]
    let audioKept: Bool
    let actions: MeetingWindowActions

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(cites.enumerated()), id: \.offset) { _, citation in
                MeetingWindowCitationChip(citation: citation, audioKept: audioKept, actions: actions)
            }
        }
        .fixedSize()
    }
}

/// A line of text with its citation chips right after it, on its first line, as summary bullets and enhanced notes
/// show them: the source sits next to the claim instead of across the card.
struct MeetingWindowCitedLine<Lead: View>: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubRenderMode) private var renderMode
    let text: AttributedString
    let cites: [Citation]
    var font: Font = HubFont.body
    var color: Color?
    let audioKept: Bool
    let actions: MeetingWindowActions
    let lead: Lead

    init(_ text: AttributedString, cites: [Citation], font: Font = HubFont.body, color: Color? = nil, audioKept: Bool,
         actions: MeetingWindowActions, @ViewBuilder lead: () -> Lead) {
        self.text = text
        self.cites = cites
        self.font = font
        self.color = color
        self.audioKept = audioKept
        self.actions = actions
        self.lead = lead()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            lead
            Text(text)
                .font(font)
                .foregroundStyle(color ?? p.text)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .modifier(MeetingWindowSelectable(enabled: !renderMode))
                .layoutPriority(1)
            if !cites.isEmpty {
                MeetingWindowCitations(cites: cites, audioKept: audioKept, actions: actions)
            }
            Spacer(minLength: 0)
        }
    }
}

extension MeetingWindowCitedLine where Lead == EmptyView {
    init(_ text: AttributedString, cites: [Citation], font: Font = HubFont.body, color: Color? = nil, audioKept: Bool,
         actions: MeetingWindowActions) {
        self.init(text, cites: cites, font: font, color: color, audioKept: audioKept, actions: actions) { EmptyView() }
    }
}

/// A bullet dot that sits on the first line's baseline.
struct MeetingWindowBullet: View {
    @Environment(\.hubPalette) private var p
    var color: Color?

    var body: some View {
        Text("\u{2022}").font(HubFont.bodySemibold).foregroundStyle(color ?? p.text3).accessibilityHidden(true)
    }
}

/// Text selection in the app; renders cannot draw the selection machinery.
struct MeetingWindowSelectable: ViewModifier {
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.textSelection(.enabled)
        } else {
            content
        }
    }
}

/// A live level meter: `count` bars rising in height, lit up to the level in the track's colour (You violet,
/// Them peach) and the rest in that colour at low opacity. The lit bars follow the input at 0.09 s ease out
/// (DESIGN 11).
struct MeetingWindowLevelBars: View {
    let level: Float
    let count: Int
    let color: Color
    var unlitOpacity: Double = 0.22
    var height: CGFloat = 12

    var body: some View {
        let lit = MeetingWindowText.litBars(level: level, count: count)
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<count, id: \.self) { index in
                Capsule()
                    .fill(index < lit ? color : color.opacity(unlitOpacity))
                    .frame(width: 3, height: barHeight(index))
            }
        }
        .frame(height: height, alignment: .bottom)
        .animation(.easeOut(duration: 0.09), value: lit)
        .accessibilityHidden(true)
    }

    private func barHeight(_ index: Int) -> CGFloat {
        guard count > 1 else { return height }
        let low = height * 0.42
        return low + (height - low) * CGFloat(index) / CGFloat(count - 1)
    }
}

/// A small activity indicator: the system one in the app, a still ring in renders.
struct MeetingWindowSpinner: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubRenderMode) private var renderMode
    var size: CGFloat = 12

    var body: some View {
        if renderMode {
            Circle()
                .trim(from: 0.1, to: 0.8)
                .stroke(p.accent, style: StrokeStyle(lineWidth: 1.75, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        } else {
            ProgressView()
                .controlSize(size > 12 ? .small : .mini)
                .frame(width: size + 2, height: size + 2)
        }
    }
}

/// Markdown blocks: headings in Headline, bullets with a dot or a checkbox glyph, numbered items and paragraphs,
/// 13 regular with line spacing 3.
struct MeetingWindowMarkdownView: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubRenderMode) private var renderMode
    let blocks: [MeetingWindowMarkdownBlock]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                blockView(block)
                    .padding(.top, index > 0 && isHeading(block) ? 8 : 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func blockView(_ block: MeetingWindowMarkdownBlock) -> some View {
        switch block {
        case let .heading(level, text):
            Text(MeetingWindowText.inline(text))
                .font(level <= 2 ? HubFont.headline : HubFont.bodySemibold)
                .foregroundStyle(p.text)
                .accessibilityAddTraits(.isHeader)
        case let .bullet(text, checked):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let checked {
                    Image(systemName: checked ? "checkmark.square.fill" : "square")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(checked ? p.accent : p.text3)
                        .accessibilityLabel(checked ? "Done" : "Not done")
                } else {
                    MeetingWindowBullet()
                }
                paragraph(text)
            }
        case let .numbered(number, text):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(number).font(HubFont.bodyMedium).monospacedDigit().foregroundStyle(p.text3)
                paragraph(text)
            }
        case .paragraph(let text):
            paragraph(text)
        }
    }

    private func paragraph(_ text: String) -> some View {
        Text(MeetingWindowText.inline(text))
            .font(HubFont.body)
            .foregroundStyle(p.text)
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(MeetingWindowSelectable(enabled: !renderMode))
    }

    private func isHeading(_ block: MeetingWindowMarkdownBlock) -> Bool {
        if case .heading = block { return true }
        return false
    }
}

/// A scrolling column in the app, the same column clipped with the overflow fade in renders (DESIGN 8.8).
/// `fade` is the colour of the surface it sits on.
struct MeetingWindowScrollColumn<Content: View>: View {
    @Environment(\.hubRenderMode) private var renderMode
    let fade: Color?
    let content: Content

    init(fade: Color? = nil, @ViewBuilder content: () -> Content) {
        self.fade = fade
        self.content = content()
    }

    var body: some View {
        if renderMode {
            OverflowFade(fadeColor: fade) { content }
        } else {
            ScrollView(.vertical) { content }
                .scrollIndicators(.automatic)
        }
    }
}
