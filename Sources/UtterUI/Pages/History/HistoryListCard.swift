import SwiftUI
import UtterCore

/// The list column (DESIGN 8.8, 10.3): scope chips, then takes by day with sticky day headers, inside one card.
/// In the app it is a lazy scroll view, so thousands of rows cost only the rows on screen; renders draw the
/// rows that fit and fade the last one.
struct HistoryListCard: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubRenderMode) private var renderMode
    let data: HistoryPageData
    @Binding var selection: TakeID?
    @Binding var filter: HistoryFilter
    let actions: HistoryActions

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: HubRadius.card, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            HistoryScopeChips(scopes: data.scopes, filter: $filter)
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 2)
            if data.missingTake {
                MissingTakeBanner()
                    .padding(.horizontal, 12)
                    .padding(.top, 10)
            }
            if data.sections.isEmpty {
                noMatches
            } else if renderMode {
                OverflowFade {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(renderedSections) { section in
                            HistoryDayHeader(section: section)
                            ForEach(section.rows) { take in
                                HistoryTakeRow(take: take, selected: take.id == selection, flashing: false,
                                               tokens: tokens)
                            }
                        }
                    }
                }
            } else {
                HistoryScrollingList(data: data, selection: $selection, actions: actions, tokens: tokens)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(CardBackground())
        .clipShape(shape)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Takes")
    }

    private var tokens: [String] { HistorySearchIndex.tokens(data.query) }

    /// Renders start at the selected take's day when it sits further down, as the app scrolls to it.
    private var renderedSections: [HistoryDaySection] {
        var seen = 0
        for (index, section) in data.sections.enumerated() {
            if section.rows.contains(where: { $0.id == selection }) {
                return seen + section.rows.count > 6 && index > 0 ? Array(data.sections[index...]) : data.sections
            }
            seen += section.rows.count
        }
        return data.sections
    }

    private var noMatches: some View {
        VStack(spacing: 12) {
            CardMessage(data.query.isEmpty ? "No takes match the filter" : "No takes match \u{201C}\(data.query)\u{201D}",
                        symbol: data.query.isEmpty ? "line.3.horizontal.decrease.circle" : "magnifyingglass",
                        detail: data.query.isEmpty ? "Show every take, or pick another app or status."
                            : "Search finds the words of every take, app names, and days such as \u{201C}yesterday\u{201D} or \u{201C}30 Nov\u{201D}.")
                .fixedSize(horizontal: false, vertical: true)
            Button { actions.clearSearch() } label: { HubButtonLabel("Show every take", symbol: "xmark.circle") }
                .buttonStyle(.hub(.bordered, compact: true))
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The live list: lazy rows under pinned day headers, keyboard selection, reveal with a flash, and loading of
/// older takes at the end.
private struct HistoryScrollingList: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let data: HistoryPageData
    @Binding var selection: TakeID?
    let actions: HistoryActions
    let tokens: [String]
    @FocusState private var focused: Bool
    @State private var flashing: TakeID?
    @State private var confirmDelete: TakeID?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    ForEach(data.sections) { section in
                        Section {
                            ForEach(section.rows) { take in
                                row(take)
                            }
                        } header: {
                            HistoryDayHeader(section: section)
                                .background(p.card)
                        }
                    }
                    if data.canLoadMore {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Loading older takes").font(HubFont.subheadline).foregroundStyle(p.text3)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .onAppear { actions.loadMore() }
                    }
                }
                .padding(.bottom, 10)
            }
            .scrollIndicators(.automatic)
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
            .onMoveCommand { direction in move(direction, proxy: proxy) }
            .onCopyCommand {
                if let selection { actions.copy(selection) }
                return []
            }
            .onDeleteCommand { confirmDelete = selection }
            .onKeyPress(.space) {
                actions.togglePlay()
                return .handled
            }
            .onChange(of: data.reveal) { _, reveal in handle(reveal, proxy: proxy) }
            .onAppear { handle(data.reveal, proxy: proxy) }
            .confirmationDialog("Delete this take?", isPresented: Binding(get: { confirmDelete != nil },
                                                                          set: { if !$0 { confirmDelete = nil } }),
                                titleVisibility: .visible) {
                Button("Delete take", role: .destructive) {
                    if let id = confirmDelete { actions.delete(id) }
                    confirmDelete = nil
                }
            } message: {
                Text("Its text, audio and timings are deleted, and Insights stop counting it. This can\u{2019}t be undone.")
            }
        }
    }

    private func row(_ take: TakeSummary) -> some View {
        HistoryTakeRow(take: take, selected: take.id == selection, flashing: take.id == flashing, tokens: tokens)
            .id(take.id)
            .onTapGesture {
                selection = take.id
                focused = true
            }
            .contextMenu {
                Button("Copy") { actions.copy(take.id) }
                Button("Insert again") { actions.insertAgain(take.id) }
                    .disabled(take.preview == nil)
                Button("Copy what you said") { actions.copySpoken(take.id) }
                Divider()
                Button("Clean again") { actions.cleanAgain(take.id, nil) }
                    .disabled(take.mode != .dictation || take.preview == nil)
                Divider()
                Button("Delete take\u{2026}", role: .destructive) { confirmDelete = take.id }
            }
            .accessibilityAction { selection = take.id }
            .accessibilityAction(named: "Copy") { actions.copy(take.id) }
            .accessibilityAction(named: "Insert again") { actions.insertAgain(take.id) }
            .accessibilityAction(named: "Delete") { confirmDelete = take.id }
    }

    private var flat: [TakeID] { data.sections.flatMap { $0.rows.map(\.id) } }

    private func move(_ direction: MoveCommandDirection, proxy: ScrollViewProxy) {
        let ids = flat
        guard !ids.isEmpty else { return }
        let at = selection.flatMap { ids.firstIndex(of: $0) }
        let next: Int
        switch direction {
        case .up: next = max(0, (at ?? 1) - 1)
        case .down: next = min(ids.count - 1, (at ?? -1) + 1)
        default: return
        }
        selection = ids[next]
        proxy.scrollTo(ids[next])
    }

    private func handle(_ reveal: HistoryReveal?, proxy: ScrollViewProxy) {
        guard let reveal else { return }
        DispatchQueue.main.async {
            if reduceMotion {
                proxy.scrollTo(reveal.takeID, anchor: .center)
            } else {
                withAnimation(.easeOut(duration: 0.3)) { proxy.scrollTo(reveal.takeID, anchor: .center) }
            }
            focused = true
            flashing = reveal.takeID
            actions.revealHandled()
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1200))
            if flashing == reveal.takeID {
                withAnimation(.easeOut(duration: 0.4)) { flashing = nil }
            }
        }
    }
}

/// Scope chips: All, the busiest apps, AI chat. Narrow lists drop the icons, then the last chip.
struct HistoryScopeChips: View {
    @Environment(\.hubPalette) private var p
    let scopes: [HistoryScopeOption]
    @Binding var filter: HistoryFilter

    var body: some View {
        ViewThatFits(in: .horizontal) {
            chips(scopes, icons: true, spacing: 6)
            chips(scopes, icons: false, spacing: 6)
            chips(Array(scopes.prefix(3)), icons: false, spacing: 5)
            chips(Array(scopes.prefix(2)), icons: false, spacing: 5)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Show")
    }

    private func chips(_ options: [HistoryScopeOption], icons: Bool, spacing: CGFloat) -> some View {
        HStack(spacing: spacing) {
            ForEach(options) { option in
                let selected = filter.scope == option.scope
                ScopeChip(option.title, selected: selected, action: {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                        filter.scope = selected && option.scope != .all ? .all : option.scope
                    }
                }) {
                    if let symbol = option.symbol {
                        Image(systemName: symbol).font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(selected ? Color.white : p.accent)
                            .accessibilityHidden(true)
                    } else if icons, let bundleID = option.bundleID {
                        AppIconView(bundleID: bundleID, size: 14)
                    }
                }
                .accessibilityValue(HubFormat.takes(option.count))
            }
        }
    }
}

/// "Today 30 Nov" with "5 takes · 558 words" on the right.
struct HistoryDayHeader: View {
    @Environment(\.hubPalette) private var p
    let section: HistoryDaySection

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(section.title).font(HubFont.headline).foregroundStyle(p.text).fixedSize()
            Text(section.subtitle).font(HubFont.subheadline).foregroundStyle(p.text3).fixedSize()
            Spacer(minLength: 4)
            Text(section.summary).font(HubFont.subheadlineMedium).monospacedDigit().foregroundStyle(p.text3)
                .lineLimit(1)
        }
        .padding(.horizontal, 18)
        .padding(.top, 14)
        .padding(.bottom, 6)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// A take in the list (DESIGN 8.8): app icon 26; the time (never wraps) with tags and "1m 12s · 130 words ·
/// 0.94 s" on the right; then two lines of the text. When tags leave too little room the length drops first.
struct HistoryTakeRow: View {
    @Environment(\.hubPalette) private var p
    let take: TakeSummary
    let selected: Bool
    let flashing: Bool
    let tokens: [String]

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            AppIconView(bundleID: take.appBundleID, size: 26)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(HubFormat.time(take.createdAt)).font(HubFont.calloutSemibold).monospacedDigit()
                        .foregroundStyle(p.text).fixedSize()
                    ForEach(tags, id: \.text) { tag in HubTag(tag.text, symbol: tag.symbol, tone: tag.tone) }
                    Spacer(minLength: 4)
                    ViewThatFits(in: .horizontal) {
                        meta(full: true)
                        meta(full: false)
                        EmptyView()
                    }
                }
                preview
                    .font(HubFont.callout)
                    .lineSpacing(1.5)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background {
            let shape = RoundedRectangle(cornerRadius: HubRadius.row, style: .continuous)
            if selected {
                shape.fill(p.accentWash).overlay(shape.strokeBorder(p.accent.opacity(p.isDark ? 0.45 : 0.32), lineWidth: 1))
            }
            if flashing { shape.fill(p.accentWash) }
        }
        .padding(.horizontal, 8)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder private var preview: some View {
        if let text = take.preview, !text.isEmpty {
            Text(HistoryHighlight.attributed(text, tokens: tokens, base: p.text2, mark: p.text))
        } else {
            Text(placeholder).foregroundStyle(p.text3)
        }
    }

    private var placeholder: String {
        switch take.status {
        case .noSpeech: "Nothing was heard, so nothing was inserted."
        case .failed: "Could not transcribe. Open it to retry from the audio."
        case .cancelled: "Cancelled before anything was heard."
        default: "Text removed by your history setting."
        }
    }

    private func meta(full: Bool) -> some View {
        var parts: [String] = []
        if full { parts.append(HubFormat.span(seconds: take.audioSeconds)) }
        if take.status != .noSpeech && take.status != .failed { parts.append(HubFormat.words(take.words)) }
        if let ms = take.totalMs { parts.append(HubFormat.latency(ms: ms)) }
        return Text(parts.joined(separator: " · "))
            .font(HubFont.subheadline)
            .monospacedDigit()
            .foregroundStyle(p.text3)
            .lineLimit(1)
            .fixedSize()
    }

    struct Tag {
        var text: String
        var tone: ChipTone
        var symbol: String?
    }

    var tags: [Tag] {
        var out: [Tag] = []
        switch take.status {
        case .failed: out.append(Tag(text: "Failed", tone: .warn, symbol: "exclamationmark.triangle.fill"))
        case .cancelled: out.append(Tag(text: "Cancelled", tone: .neutral))
        case .noSpeech: out.append(Tag(text: "No speech", tone: .neutral))
        case .copied: out.append(Tag(text: "Copied", tone: .neutral))
        default: break
        }
        if take.mode == .command { out.append(Tag(text: "Command", tone: .accent)) }
        if take.style != .general && take.style != .raw && out.count < 2 {
            out.append(Tag(text: take.style.historyName, tone: .accent))
        }
        if out.count < 2 {
            if take.fallbackReason != nil {
                out.append(Tag(text: "Fallback", tone: .warn, symbol: "exclamationmark.triangle.fill"))
            } else if take.skipReason != nil && take.status != .noSpeech {
                out.append(Tag(text: "as spoken", tone: .neutral))
            }
        }
        return out
    }

    private var spoken: String {
        var parts = [HistoryText.appName(take), HubFormat.time(take.createdAt), HubFormat.words(take.words)]
        if let ms = take.totalMs { parts.append("\((ms / 1000).formatted(.number.precision(.fractionLength(2)))) seconds") }
        parts.append(HistoryDetailData.chipText(take.status))
        parts += tags.map(\.text).filter { $0.lowercased() != HistoryDetailData.chipText(take.status).lowercased() }
        return parts.joined(separator: ", ") + ". " + (take.preview ?? placeholder)
    }
}

/// The search words drawn in the preview: the matched word starts in `text` and semibold.
enum HistoryHighlight {
    static func attributed(_ text: String, tokens: [String], base: Color, mark: Color) -> AttributedString {
        var out = AttributedString(text)
        out.foregroundColor = base
        guard !tokens.isEmpty else { return out }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        for token in tokens {
            var searchStart = text.startIndex
            while let found = text.range(of: token, options: options, range: searchStart..<text.endIndex) {
                searchStart = found.upperBound
                let startsWord = found.lowerBound == text.startIndex
                    || !(text[text.index(before: found.lowerBound)].isLetter || text[text.index(before: found.lowerBound)].isNumber)
                guard startsWord, let range = Range(found, in: out) else { continue }
                out[range].foregroundColor = mark
                out[range].font = HubFont.calloutSemibold
            }
        }
        return out
    }
}

/// A deep link to a take that was deleted or removed by retention.
private struct MissingTakeBanner: View {
    @Environment(\.hubPalette) private var p

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "questionmark.circle.fill").font(.system(size: 12, weight: .semibold)).foregroundStyle(p.warnText)
                .accessibilityHidden(true)
            Text("That take is no longer in History.").font(HubFont.subheadlineMedium).foregroundStyle(p.text2)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(RoundedRectangle(cornerRadius: HubRadius.row, style: .continuous).fill(p.warnWash))
        .accessibilityElement(children: .combine)
    }
}

extension HistoryDetailData {
    /// The status as one word, for VoiceOver.
    static func chipText(_ status: TakeStatus) -> String {
        switch status {
        case .inserted: "inserted"
        case .copied: "copied"
        case .noSpeech: "no speech"
        case .failed: "failed"
        case .cancelled: "cancelled"
        case .recording, .processing: "in progress"
        }
    }
}
