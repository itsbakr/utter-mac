import SwiftUI
import UtterCore

/// The Summary tab (NOTETAKER.md 4.3 and 7.2, SPEC 14.12). Before the summary: Summarize now when possible, the
/// reason it waits, or the progress steps while it is written. Once ready: the TL;DR, Topics, Decisions, Action
/// items with checkboxes, owner and due chips and "Unverified" or faded stale items, and Open questions, each
/// bullet with citation chips that show the transcript there. "Update summary" shows when the transcript or notes
/// changed after it was written. Edit opens the summary as Markdown; the action items stay a checklist below it.
struct MeetingWindowSummaryTab: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubRenderMode) private var renderMode
    let summary: MeetingSummaryState
    let live: Bool
    let audioKept: Bool
    let actions: MeetingWindowActions
    /// The Markdown being edited; nil when not editing. The window keeps it, so switching tabs loses nothing.
    @Binding var draft: String?

    var body: some View {
        switch summary.phase {
        case .notStarted(let canSummarizeNow):
            notStarted(canSummarizeNow: canSummarizeNow)
        case .waiting(let reason):
            message("The summary is waiting", symbol: "hourglass", detail: reason)
        case .generating(let steps):
            generating(steps)
        case .ready:
            if let text = draft, !renderMode {
                editor(text)
            } else {
                ready
            }
        case .failed(let reason):
            VStack(spacing: 12) {
                message("Couldn't write the summary", symbol: "exclamationmark.triangle.fill", detail: reason, tone: .warn)
                    .fixedSize(horizontal: false, vertical: true)
                Button(action: actions.regenerateSummary) { HubButtonLabel("Try again", symbol: "arrow.clockwise") }
                    .buttonStyle(.hubBordered)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: Before the summary

    @ViewBuilder
    private func notStarted(canSummarizeNow: Bool) -> some View {
        let detail = switch (live, canSummarizeNow) {
        case (true, true): "\(AppIdentity.name) writes it when you stop. Summarize now reads what is transcribed so far."
        case (true, false): "\(AppIdentity.name) writes it when you stop, from the transcript and your notes."
        case (false, true): "It waits for the rest of the transcript. Summarize now uses the lines transcribed so far."
        case (false, false): "There isn't enough transcript to summarize yet."
        }
        VStack(spacing: 14) {
            message(live ? "The summary comes after the call" : "No summary yet", symbol: "sparkles", detail: detail)
                .fixedSize(horizontal: false, vertical: true)
            if canSummarizeNow {
                Button(action: actions.summarizeNow) { HubButtonLabel("Summarize now", symbol: "sparkles") }
                    .buttonStyle(.hubProminent)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func message(_ title: String, symbol: String, detail: String?, tone: ChipTone = .neutral) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(tone == .warn ? p.warn : p.text3.opacity(0.8))
                .accessibilityHidden(true)
            Text(title).font(HubFont.headline).foregroundStyle(p.text2)
            if let detail {
                Text(detail)
                    .font(HubFont.callout)
                    .foregroundStyle(p.text3)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }

    /// "Writing the summary" over the steps: done ones ticked, the running one with an indicator, the rest waiting.
    private func generating(_ steps: [SummaryProgressStep]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                IconTile("sparkles", tile: .violet, size: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Writing the summary").font(HubFont.title3Plain).foregroundStyle(p.text)
                    Text("Keep writing in My thoughts meanwhile; your notes go into the summary.")
                        .font(HubFont.subheadline)
                        .foregroundStyle(p.text3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                ForEach(steps) { step in
                    HStack(spacing: 10) {
                        stepGlyph(step.state)
                        Text(step.title)
                            .font(step.state == .running ? HubFont.bodySemibold : HubFont.body)
                            .monospacedDigit()
                            .foregroundStyle(step.state == .waiting ? p.text3 : p.text)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(step.title), \(stepWord(step.state))")
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(WellBackground())
        }
        .frame(maxWidth: 420)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, 24)
    }

    @ViewBuilder
    private func stepGlyph(_ state: SummaryProgressStep.State) -> some View {
        switch state {
        case .done:
            Image(systemName: "checkmark.circle.fill").font(.system(size: 13, weight: .semibold)).foregroundStyle(p.good)
                .frame(width: 16)
        case .running:
            MeetingWindowSpinner(size: 12).frame(width: 16)
        case .waiting:
            Image(systemName: "circle.dotted").font(.system(size: 13, weight: .regular)).foregroundStyle(p.text3)
                .frame(width: 16)
        }
    }

    private func stepWord(_ state: SummaryProgressStep.State) -> String {
        switch state {
        case .done: "done"
        case .running: "in progress"
        case .waiting: "waiting"
        }
    }

    // MARK: The summary

    private var ready: some View {
        VStack(spacing: 0) {
            if let message = MeetingWindowText.summaryUpdateMessage(summary) { outdatedBar(message) }
            MeetingWindowScrollColumn(fade: p.card) {
                VStack(alignment: .leading, spacing: 20) {
                    if let markdown = summary.editedMarkdown {
                        let parts = MeetingWindowText.editedSummaryParts(markdown)
                        HubTag("Edited by you", symbol: "pencil", tone: .neutral)
                        if !parts.before.isEmpty { MeetingWindowMarkdownView(blocks: parts.before) }
                        if !summary.actionItems.isEmpty { actionItems }
                        if !parts.after.isEmpty { MeetingWindowMarkdownView(blocks: parts.after) }
                    } else if let doc = summary.doc {
                        leadSections(doc)
                        if !summary.actionItems.isEmpty { actionItems }
                        if !doc.openQuestions.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Eyebrow("Open questions")
                                bullets(doc.openQuestions, symbol: "questionmark.circle.fill")
                            }
                        }
                    } else if !summary.actionItems.isEmpty {
                        actionItems
                    }
                    if summary.doc == nil && summary.editedMarkdown == nil && summary.actionItems.isEmpty {
                        message("The summary is empty", symbol: "sparkles", detail: "Regenerate writes it again from the transcript.")
                            .frame(height: 160)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 20)
                .padding(.bottom, 24)
            }
        }
    }

    /// "Update summary": the transcript or notes changed after the summary was written.
    private func outdatedBar(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: summary.updateFailure == nil ? "arrow.triangle.2.circlepath" : "exclamationmark.triangle.fill")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(p.accent)
                .accessibilityHidden(true)
            Text(message)
                .font(HubFont.callout)
                .foregroundStyle(p.text2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: actions.regenerateSummary) { HubButtonLabel("Update summary", symbol: "sparkles") }
                .buttonStyle(.hub(.bordered, compact: true))
                .help("Writes the summary again; the current one stays until the new one is ready")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(p.accentWash.opacity(0.6))
        .overlay(alignment: .bottom) { HubDivider() }
        .accessibilityElement(children: .contain)
    }

    /// TL;DR, Topics and Decisions; Action items and Open questions follow (NOTETAKER.md 4.3).
    @ViewBuilder
    private func leadSections(_ doc: MeetingSummaryDoc) -> some View {
        let tldr = doc.tldr.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tldr.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Eyebrow("TL;DR", color: p.peachText)
                Text(MeetingWindowText.inline(tldr))
                    .font(HubFont.body)
                    .foregroundStyle(p.text)
                    .lineSpacing(3.5)
                    .fixedSize(horizontal: false, vertical: true)
                    .modifier(MeetingWindowSelectable(enabled: !renderMode))
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(WellBackground())
        }
        if !doc.topics.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Eyebrow("Topics")
                ForEach(Array(doc.topics.enumerated()), id: \.offset) { _, topic in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(topic.title).font(HubFont.headline).foregroundStyle(p.text)
                            .accessibilityAddTraits(.isHeader)
                        bullets(topic.bullets)
                    }
                }
            }
        }
        if !doc.decisions.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Eyebrow("Decisions")
                bullets(doc.decisions, symbol: "checkmark.seal.fill")
            }
        }
    }

    private func bullets(_ items: [CitedText], symbol: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                MeetingWindowCitedLine(MeetingWindowText.inline(item.text), cites: item.cites, audioKept: audioKept,
                                       actions: actions) {
                    if let symbol {
                        Image(systemName: symbol)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(p.text3)
                            .frame(width: 12)
                            .accessibilityHidden(true)
                    } else {
                        MeetingWindowBullet().frame(width: 12)
                    }
                }
            }
        }
    }

    // MARK: Action items

    private var actionItems: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Eyebrow("Action items")
                Spacer(minLength: 8)
                Text(MeetingWindowText.actionProgress(summary.actionItems))
                    .font(HubFont.subheadlineMedium)
                    .monospacedDigit()
                    .foregroundStyle(p.text3)
            }
            VStack(alignment: .leading, spacing: 4) {
                ForEach(summary.actionItems) { item in actionRow(item) }
            }
        }
    }

    /// One action item: its checkbox, then the task followed by its owner, due and check chips and the chip of the
    /// time it was said, on the same line when they fit, else under it. Items left out of the latest summary stay,
    /// faded.
    private func actionRow(_ item: ActionItem) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Button { actions.setActionItemDone(item.id, !item.done) } label: {
                Image(systemName: item.done ? "checkmark.square.fill" : "square")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(item.done ? p.accent : p.text3)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.hubPlain)
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4.5 }
            .accessibilityLabel(item.text)
            .accessibilityValue(item.done ? "Done" : "Not done")
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    itemText(item).fixedSize()
                    itemChips(item)
                    Spacer(minLength: 0)
                }
                VStack(alignment: .leading, spacing: 4) {
                    itemText(item).fixedSize(horizontal: false, vertical: true)
                    itemChips(item)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 1)
        .opacity(item.stale ? 0.55 : 1)
        .accessibilityElement(children: .contain)
    }

    private func itemText(_ item: ActionItem) -> some View {
        Text(item.text)
            .font(HubFont.body)
            .strikethrough(item.done, color: p.text3)
            .foregroundStyle(item.done ? p.text2 : p.text)
            .lineSpacing(3)
            .modifier(MeetingWindowSelectable(enabled: !renderMode))
    }

    @ViewBuilder
    private func itemChips(_ item: ActionItem) -> some View {
        let owner = (item.owner ?? "").trimmingCharacters(in: .whitespaces)
        let due = (item.due ?? "").trimmingCharacters(in: .whitespaces)
        let unverified = !item.verified && !item.manual
        if !owner.isEmpty || !due.isEmpty || unverified || item.stale || item.citeMs != nil {
            HStack(spacing: 5) {
                if !owner.isEmpty {
                    HubTag(owner, symbol: "person.fill", tone: MeetingWindowText.ownerTone(owner))
                }
                if !due.isEmpty {
                    HubTag(due, symbol: "calendar", tone: .neutral)
                }
                if unverified {
                    HubTag("Unverified", symbol: "exclamationmark.triangle.fill", tone: .warn)
                        .help("\(AppIdentity.name) couldn't find these words near the cited time. Check the transcript")
                }
                if item.stale {
                    HubTag("Not in the latest summary", tone: .neutral)
                }
                if let ms = item.citeMs {
                    MeetingWindowCitationChip(citation: Citation(ms: ms, quote: item.quote), audioKept: audioKept,
                                              actions: actions)
                        .padding(.leading, 2)
                }
            }
            .fixedSize()
        }
    }

    // MARK: Editing

    /// The summary as Markdown in a plain editor: Save keeps it (an edited summary is never replaced by automatic
    /// updates), Cancel leaves it as it was.
    private func editor(_ text: String) -> some View {
        VStack(spacing: 0) {
            TextEditor(text: Binding(get: { draft ?? text }, set: { draft = $0 }))
                .font(.system(size: 13))
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .accessibilityLabel("Summary")
            HubDivider()
            HStack(spacing: 8) {
                Text("Markdown. Action items stay a checklist under the summary.")
                    .font(HubFont.subheadline)
                    .foregroundStyle(p.text3)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Button("Cancel") { draft = nil }
                    .buttonStyle(.hub(.bordered, compact: true))
                    .keyboardShortcut(.cancelAction)
                Button {
                    actions.editSummary(draft ?? text)
                    draft = nil
                } label: {
                    HubButtonLabel("Save", symbol: "checkmark", shortcut: "⌘↩")
                }
                .buttonStyle(.hub(.prominent, compact: true))
                .keyboardShortcut(.return, modifiers: .command)
            }
            .padding(.horizontal, 14)
            .frame(height: 48)
        }
    }
}
