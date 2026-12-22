import SwiftUI
import UtterCore

/// The Ask bar under the tabs (NOTETAKER.md 4.4 and 4.5, SPEC 14.13): one line that grows to four, "/" for the
/// skills menu, the quick chips (What did I miss?, Suggest questions) and, when the answers sheet is closed, a button
/// that opens it again. Return asks; with the skills menu open the arrow keys move through it and Return or Tab
/// picks. The field is a normal text field, so holding the dictation key dictates into it.
struct MeetingWindowAskBar: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubRenderMode) private var renderMode
    let ask: MeetingAskState
    let actions: MeetingWindowActions
    @Binding var draft: String
    @Binding var skillIndex: Int
    var focused: FocusState<Bool>.Binding
    /// Answers exist but their sheet is closed.
    let answersClosed: Bool
    let openAnswers: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: HubRadius.well, style: .continuous)
        // One field; only the items after it give way (titled chips, then icon chips, then the "/" hint) as the
        // window narrows, so the field keeps its focus and selection while the window is resized.
        HStack(alignment: .bottom, spacing: 8) {
            Image(systemName: "sparkle")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(ask.enabled ? p.accent : p.text3)
                .frame(height: 24)
                .accessibilityHidden(true)
            field
                .frame(minWidth: 200, maxWidth: .infinity, minHeight: 24, alignment: .leading)
            ViewThatFits(in: .horizontal) {
                trailing(chips: .full, hint: true)
                trailing(chips: .icons, hint: true)
                trailing(chips: .icons, hint: false)
                trailing(chips: .none, hint: false)
            }
            .layoutPriority(1)
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .frame(minHeight: 42)
        .background(ControlBackground(shape))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Ask")
    }

    private enum ChipStyle { case full, icons, none }

    private func trailing(chips style: ChipStyle, hint: Bool) -> some View {
        HStack(spacing: 8) {
            if hint && draft.isEmpty && !ask.skills.isEmpty { slashHint }
            if style != .none && !ask.chips.isEmpty {
                HStack(spacing: 6) {
                    ForEach(ask.chips, id: \.self) { chip in chipButton(chip, iconOnly: style == .icons) }
                }
            }
            if answersClosed {
                Button(action: openAnswers) { Image(systemName: "text.bubble") }
                    .buttonStyle(.hubIcon(size: 26))
                    .help("Show the answers")
                    .accessibilityLabel("Show the answers")
            }
        }
        .fixedSize()
    }

    @ViewBuilder
    private var field: some View {
        if renderMode {
            Text(draft.isEmpty ? Self.prompt : draft)
                .font(HubFont.body)
                .foregroundStyle(draft.isEmpty ? p.text3 : p.text)
                .lineLimit(1)
        } else {
            TextField(Self.prompt, text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(HubFont.body)
                .foregroundStyle(p.text)
                .lineLimit(1...4)
                .focused(focused)
                .disabled(!ask.enabled)
                .onSubmit(submit)
                .onKeyPress(keys: [.upArrow, .downArrow, .tab, .escape]) { press in handleMenuKey(press.key) }
                .onChange(of: draft) { skillIndex = 0 }
                .help(ask.enabled ? "Ask about this meeting, or type / for a skill"
                      : "Ask works once the meeting has a transcript and a Groq key is set")
                .accessibilityLabel("Ask anything about this meeting")
        }
    }

    static let prompt = "Ask anything about this meeting"

    private var slashHint: some View {
        Button {
            draft = "/"
            focused.wrappedValue = true
        } label: {
            HStack(spacing: 4) {
                KeyCap("/", compact: true)
                Text("skills").font(HubFont.subheadlineMedium).foregroundStyle(p.text3)
            }
            .frame(minHeight: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.hubPlain)
        .disabled(!ask.enabled)
        .fixedSize()
        .help("Type / for skills such as a follow-up email or a decision log")
        .accessibilityLabel("Skills")
    }

    private func chipButton(_ chip: MeetingAskChip, iconOnly: Bool) -> some View {
        Button { actions.askChip(chip) } label: {
            HStack(spacing: 4) {
                Image(systemName: Self.symbol(chip)).font(.system(size: 9.5, weight: .bold))
                if !iconOnly { Text(chip.title).font(HubFont.subheadlineSemibold) }
            }
            .foregroundStyle(p.accentStrong)
            .padding(.horizontal, iconOnly ? 0 : 9)
            .frame(minWidth: 24, minHeight: 24)
            .background(Capsule().fill(p.accentWash))
            .contentShape(Capsule())
        }
        .buttonStyle(.hubPlain)
        .disabled(!ask.enabled)
        .fixedSize()
        .help(chip == .whatDidIMiss ? "Catches you up on the last five minutes" : "Suggests questions to ask now")
        .accessibilityLabel(chip.title)
    }

    static func symbol(_ chip: MeetingAskChip) -> String {
        switch chip {
        case .whatDidIMiss: "clock.arrow.circlepath"
        case .suggestQuestions: "lightbulb.fill"
        }
    }

    // MARK: Asking

    private var matches: [MeetingSkillItem] { MeetingWindowText.skillMatches(draft, skills: ask.skills) }

    private func submit() {
        let matches = matches
        if !matches.isEmpty {
            let skill = matches[min(max(0, skillIndex), matches.count - 1)]
            // "/email" typed in full runs at once; a partial name picks the skill first
            if draft.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare("/\(skill.slash)") != .orderedSame {
                draft = MeetingWindowText.lineAfterPicking(skill)
                return
            }
        }
        guard ask.enabled, let request = MeetingWindowText.askRequest(draft, skills: ask.skills) else { return }
        actions.ask(request.question, request.skill)
        draft = ""
    }

    private func handleMenuKey(_ key: KeyEquivalent) -> KeyPress.Result {
        let matches = matches
        guard !matches.isEmpty else { return .ignored }
        switch key {
        case .upArrow:
            skillIndex = (skillIndex - 1 + matches.count) % matches.count
        case .downArrow:
            skillIndex = (skillIndex + 1) % matches.count
        case .tab:
            draft = MeetingWindowText.lineAfterPicking(matches[min(skillIndex, matches.count - 1)])
        case .escape:
            draft = ""
        default:
            return .ignored
        }
        return .handled
    }
}

/// The skills menu above the Ask bar while the line starts with "/" (SPEC 14.13): each skill's tile, title, slash
/// name and one line of what it does; the highlighted row follows the arrow keys.
struct MeetingWindowSkillsMenu: View {
    @Environment(\.hubPalette) private var p
    let skills: [MeetingSkillItem]
    let highlighted: Int
    let pick: (MeetingSkillItem) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Eyebrow("Skills", symbol: "wand.and.stars")
                .padding(.horizontal, 8)
                .padding(.top, 4)
                .padding(.bottom, 4)
            MeetingWindowSizedScroll(maxHeight: MeetingWindowLayout.skillsMaxHeight) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(skills.enumerated()), id: \.element.id) { index, skill in
                        Button { pick(skill) } label: { row(skill, selected: index == highlighted) }
                            .buttonStyle(.hubPlain)
                            .accessibilityLabel("\(skill.title), slash \(skill.slash). \(skill.detail)")
                    }
                }
            }
        }
        .padding(8)
        .frame(maxWidth: 420, alignment: .leading)
        .background(CardBackground(radius: HubRadius.well))
    }

    private func row(_ skill: MeetingSkillItem, selected: Bool) -> some View {
        HStack(spacing: 10) {
            IconTile(skill.symbol, tile: .violet, size: 24)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(skill.title).font(HubFont.headline).foregroundStyle(p.text)
                    Text("/\(skill.slash)").font(HubFont.subheadlineMedium).foregroundStyle(p.accentStrong)
                }
                Text(skill.detail).font(HubFont.subheadline).foregroundStyle(p.text3).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(height: 42)
        .hubRowSelection(selected)
        .contentShape(Rectangle())
    }
}

/// The answers sheet over the bottom of the tab (NOTETAKER.md 7.2): the newest answer open, earlier ones of this
/// meeting under a disclosure, and suggested questions after Suggest questions. × closes it until something new
/// arrives.
struct MeetingWindowAnswersSheet: View {
    @Environment(\.hubPalette) private var p
    let ask: MeetingAskState
    let audioKept: Bool
    let actions: MeetingWindowActions
    let close: () -> Void
    @State private var showEarlier = false

    var body: some View {
        let earlier = Array(ask.cards.dropLast().reversed())
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                if earlier.isEmpty {
                    Eyebrow(ask.cards.isEmpty ? "Suggested questions" : "Answer", symbol: "sparkle")
                } else {
                    Button { withAnimation(.easeOut(duration: 0.2)) { showEarlier.toggle() } } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .bold))
                                .rotationEffect(.degrees(showEarlier ? 90 : 0))
                            Text(MeetingWindowText.earlierQuestions(earlier.count)).font(HubFont.subheadlineSemibold)
                        }
                        .foregroundStyle(p.text2)
                        .frame(minHeight: 24)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.hubPlain)
                    .accessibilityLabel(MeetingWindowText.earlierQuestions(earlier.count))
                    .accessibilityValue(showEarlier ? "Shown" : "Hidden")
                }
                Spacer(minLength: 8)
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(p.text3)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.hubPlain)
                .help("Close the answers")
                .accessibilityLabel("Close the answers")
            }
            .padding(.leading, 14)
            .padding(.trailing, 8)
            .padding(.top, 8)
            MeetingWindowSizedScroll(maxHeight: MeetingWindowLayout.answersMaxHeight) {
                VStack(alignment: .leading, spacing: 12) {
                    if showEarlier {
                        ForEach(earlier) { card in
                            MeetingWindowAnswerCardView(card: card, skills: ask.skills, audioKept: audioKept, actions: actions)
                            HubDivider()
                        }
                    }
                    if let newest = ask.cards.last {
                        MeetingWindowAnswerCardView(card: newest, skills: ask.skills, audioKept: audioKept, actions: actions)
                    }
                    if !ask.suggestions.isEmpty { suggestions(header: !ask.cards.isEmpty) }
                }
                .padding(.horizontal, 14)
                .padding(.top, 6)
                .padding(.bottom, 14)
            }
        }
        .background(CardBackground(radius: HubRadius.card))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Answers")
    }

    private func suggestions(header: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if header {
                HubDivider().padding(.bottom, 8)
                Eyebrow("Suggested questions", symbol: "lightbulb.fill").padding(.bottom, 2)
            }
            ForEach(Array(ask.suggestions.enumerated()), id: \.offset) { _, question in
                Button { actions.ask(question, nil) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "arrow.turn.down.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(p.accent)
                        Text(question)
                            .font(HubFont.callout)
                            .foregroundStyle(p.text)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(minHeight: 24)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.hubPlain)
                .disabled(!ask.enabled)
                .help("Ask this")
            }
        }
    }
}

/// One answer (SPEC 14.13): the question (or the skill's name) with the skill's slash tag, then the answer by
/// state: a pending line, a failure with Try again, or the Markdown answer with a chip when the meeting did not
/// cover it or its sources could not be checked; its citation chips, Copy and Insert (at the cursor in My thoughts).
struct MeetingWindowAnswerCardView: View {
    @Environment(\.hubPalette) private var p
    let card: MeetingAnswerCard
    let skills: [MeetingSkillItem]
    let audioKept: Bool
    let actions: MeetingWindowActions

    var body: some View {
        let state = MeetingWindowText.answerState(card)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let skill = card.skill { HubTag("/\(skill)", tone: .accent) }
                Text(question)
                    .font(HubFont.headline)
                    .foregroundStyle(p.text)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            switch state {
            case .pending:
                HStack(spacing: 8) {
                    MeetingWindowSpinner(size: 11)
                    Text("Reading the meeting\u{2026}").font(HubFont.callout).foregroundStyle(p.text3)
                }
                .accessibilityElement(children: .combine)
            case .failed(let reason):
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(p.warn)
                        .accessibilityHidden(true)
                    Text(reason)
                        .font(HubFont.callout)
                        .foregroundStyle(p.warnText)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Try again") { actions.ask(card.question, card.skill) }
                        .buttonStyle(.hub(.bordered, compact: true))
                }
            case .notEnough:
                HubChip("Not covered in this meeting", symbol: "questionmark.circle.fill", tone: .neutral)
                answer
            case .sourcesUnchecked:
                HubChip("Sources could not be checked", symbol: "exclamationmark.triangle.fill", tone: .warn)
                    .help("The answer cites times, but \(AppIdentity.name) couldn't find its quotes there. Check the transcript")
                answer
            case .answered:
                answer
            }
            if card.markdown != nil { footer }
        }
        .accessibilityElement(children: .contain)
    }

    private var question: String {
        let typed = card.question.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty { return typed }
        return skills.first { $0.slash == card.skill }?.title ?? card.skill.map { "/\($0)" } ?? "Question"
    }

    @ViewBuilder
    private var answer: some View {
        if let markdown = card.markdown, !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            MeetingWindowMarkdownView(blocks: MeetingWindowText.markdownBlocks(markdown))
        }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            if !card.citations.isEmpty {
                MeetingWindowCitations(cites: card.citations, audioKept: audioKept, actions: actions)
            }
            Spacer(minLength: 8)
            Button { actions.copyAnswer(card.id) } label: { HubButtonLabel("Copy", symbol: "doc.on.doc") }
                .buttonStyle(.hub(.bordered, compact: true))
                .help("Copies the answer as Markdown")
            Button { actions.insertAnswer(card.id) } label: { HubButtonLabel("Insert", symbol: "text.insert") }
                .buttonStyle(.hub(.bordered, compact: true))
                .help("Inserts the answer at the cursor in My thoughts")
        }
    }
}

/// Content at its own height up to `maxHeight` (and the space given), scrolling past it in the app and fading out
/// in renders.
struct MeetingWindowSizedScroll<Content: View>: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubRenderMode) private var renderMode
    let maxHeight: CGFloat
    let content: Content

    init(maxHeight: CGFloat, @ViewBuilder content: () -> Content) {
        self.maxHeight = maxHeight
        self.content = content()
    }

    var body: some View {
        MeetingWindowCappedHeight(maxHeight: maxHeight) {
            ViewThatFits(in: .vertical) {
                content.fixedSize(horizontal: false, vertical: true)
                if renderMode {
                    OverflowFade(fadeColor: p.card) { content }
                } else {
                    ScrollView(.vertical) { content }.scrollIndicators(.automatic)
                }
            }
        }
    }
}

/// Offers its one subview at most `maxHeight` and takes the height the subview chooses, so a short answer hugs its
/// text while a long one scrolls in the capped space.
struct MeetingWindowCappedHeight: Layout {
    var maxHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let cap = min(maxHeight, proposal.height ?? maxHeight)
        let size = child.sizeThatFits(ProposedViewSize(width: proposal.width, height: cap))
        return CGSize(width: proposal.width ?? size.width, height: min(size.height, cap))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                              proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}
