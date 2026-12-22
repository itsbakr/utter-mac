import SwiftUI
import UtterCore

/// The word list (DESIGN 8.8, 10.4): filters (All, Starred, Heard-as, Added this week) with counts and a sort menu,
/// then a table of 37 pt rows: star, word, heard-as spellings as `inset` capsules, uses, last used and source.
/// Click selects, Command-click and Shift-click extend, double-click or Return edits, Delete removes (after a
/// confirmation), Command-C copies the words. The list scrolls inside its card and fades where it continues.
struct DictionaryWordListCard: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubRenderMode) private var renderMode
    @Environment(\.hubViewport) private var viewport
    let rows: [DictionaryEntry]
    let counts: DictionaryCounts
    let now: Date
    let query: String
    /// Off while dictionary.json does not parse.
    let editable: Bool
    @Binding var filter: DictionaryFilter
    @Binding var sort: DictionarySort
    @Binding var selection: Set<DictionaryEntry.ID>
    @Binding var anchor: DictionaryEntry.ID?
    let flashID: DictionaryEntry.ID?
    let onEdit: (DictionaryEntry) -> Void
    let onStar: (Set<DictionaryEntry.ID>, Bool) -> Void
    let onDelete: (Set<DictionaryEntry.ID>) -> Void
    let onCopy: ([String]) -> Void
    let onAdd: (String) -> Void

    @FocusState private var focused: Bool
    @State private var moreBelow = false

    var body: some View {
        let columns = DictionaryColumns(narrow: viewport.isNarrow)
        VStack(alignment: .leading, spacing: 0) {
            // Narrow cards shorten the last filter, then show the sort menu as an icon
            ViewThatFits(in: .horizontal) {
                header(short: false, sortTitle: true)
                header(short: true, sortTitle: true)
                header(short: true, sortTitle: false)
            }
            .padding(.bottom, 12)
            columnHeader(columns)
            HubDivider()
            if rows.isEmpty {
                emptyMessage.frame(maxHeight: .infinity)
            } else if renderMode {
                OverflowFade { rowStack(columns) }
            } else {
                scrollingRows(columns)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(CardBackground())
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Words")
    }

    // MARK: Header

    private func header(short: Bool, sortTitle: Bool) -> some View {
        HStack(spacing: 10) {
            HubSegmented("Show", selection: $filter, segments: [
                HubSegment(.all, "All", count: counts.words),
                HubSegment(.starred, "Starred", count: counts.starred),
                HubSegment(.heardAs, "Heard-as", count: counts.withHeardAs),
                HubSegment(.addedThisWeek, short ? "This week" : "Added this week", count: counts.addedThisWeek),
            ])
            Spacer(minLength: 8)
            DictionarySortMenu(sort: $sort, showsTitle: sortTitle)
        }
    }

    private func columnHeader(_ columns: DictionaryColumns) -> some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: DictionaryColumns.star, height: 1)
            columnTitle("Word").frame(width: columns.word, alignment: .leading)
            columnTitle("Heard as").frame(maxWidth: .infinity, alignment: .leading)
            columnTitle("Uses").frame(width: DictionaryColumns.uses, alignment: .trailing)
            columnTitle("Last used").frame(width: DictionaryColumns.lastUsed, alignment: .leading).padding(.leading, DictionaryColumns.gap)
            if columns.showsSource {
                columnTitle("Source").frame(width: DictionaryColumns.source, alignment: .leading)
            }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 6)
        .accessibilityHidden(true)
    }

    private func columnTitle(_ text: String) -> some View {
        Text(text).font(HubFont.subheadlineSemibold).foregroundStyle(p.text3).lineLimit(1)
    }

    // MARK: Rows

    private func rowStack(_ columns: DictionaryColumns) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, entry in
                if index > 0 { separator(before: index) }
                row(entry, columns: columns)
            }
        }
    }

    /// Hairlines inset to the text column, hidden next to a selected row.
    @ViewBuilder
    private func separator(before index: Int) -> some View {
        if selection.contains(rows[index - 1].id) || selection.contains(rows[index].id) {
            Color.clear.frame(height: 1)
        } else {
            RowSeparator(leadingInset: 36)
        }
    }

    private func scrollingRows(_ columns: DictionaryColumns) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, entry in
                        if index > 0 { separator(before: index) }
                        row(entry, columns: columns).id(entry.id)
                    }
                }
                .padding(.bottom, 8)
            }
            .scrollIndicators(.automatic)
            .onScrollGeometryChange(for: Bool.self) { geo in
                geo.contentOffset.y + geo.containerSize.height < geo.contentSize.height - 2
            } action: { _, more in
                moreBelow = more
            }
            .overlay(alignment: .bottom) {
                if moreBelow {
                    LinearGradient(colors: [p.card.opacity(0), p.card], startPoint: .top, endPoint: .bottom)
                        .frame(height: 36)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .onMoveCommand { direction in move(direction, proxy: proxy) }
            .onDeleteCommand {
                let ids = DictionaryList.targets(selection, in: rows)
                if editable, !ids.isEmpty { onDelete(ids) }
            }
            .onKeyPress(.return) {
                guard let entry = singleSelected else { return .ignored }
                onEdit(entry)
                return .handled
            }
            .onCopyCommand {
                let words = selectedTerms
                guard !words.isEmpty else { return [] }
                return [NSItemProvider(object: words.joined(separator: "\n") as NSString)]
            }
            .onChange(of: flashID) {
                if let flashID { withAnimation { proxy.scrollTo(flashID, anchor: .center) } }
            }
        }
    }

    private func row(_ entry: DictionaryEntry, columns: DictionaryColumns) -> some View {
        let selected = selection.contains(entry.id)
        return DictionaryWordRow(entry: entry, now: now, columns: columns, selected: selected, flashing: flashID == entry.id,
                       editable: editable) {
            onStar([entry.id], !entry.starred)
        }
        .onTapGesture {
            selection = [entry.id]
            anchor = entry.id
            focused = true
        }
        .simultaneousGesture(TapGesture(count: 2).onEnded { onEdit(entry) })
        .highPriorityGesture(TapGesture().modifiers(.command).onEnded {
            if selection.contains(entry.id) { selection.remove(entry.id) } else { selection.insert(entry.id) }
            anchor = entry.id
            focused = true
        })
        .highPriorityGesture(TapGesture().modifiers(.shift).onEnded {
            selection = DictionaryList.range(from: anchor, to: entry.id, in: rows)
            focused = true
        })
        .contextMenu { menu(for: entry) }
        .accessibilityAction(named: "Edit") { onEdit(entry) }
        .accessibilityAction(named: entry.starred ? "Unstar" : "Star") { onStar([entry.id], !entry.starred) }
        .accessibilityAction(named: "Delete") { if editable { onDelete([entry.id]) } }
    }

    /// Acts on the shown selection when the row is part of it, else on the row alone.
    @ViewBuilder
    private func menu(for entry: DictionaryEntry) -> some View {
        let ids = DictionaryList.targets(selection, row: entry.id, in: rows)
        let targets = rows.filter { ids.contains($0.id) }
        let allStarred = targets.allSatisfy(\.starred)
        let noun = targets.count == 1 ? "" : " \(HubFormat.words(targets.count))"
        if targets.count == 1 {
            Button("Edit…") { onEdit(entry) }.disabled(!editable)
        }
        Button((allStarred ? "Unstar" : "Star") + noun) { onStar(ids, !allStarred) }.disabled(!editable)
        Button(targets.count == 1 ? "Copy word" : "Copy\(noun)") { onCopy(targets.map(\.term)) }
        Divider()
        Button("Delete\(noun)…", role: .destructive) { onDelete(ids) }.disabled(!editable)
    }

    private var singleSelected: DictionaryEntry? {
        guard selection.count == 1, let id = selection.first else { return nil }
        return rows.first { $0.id == id }
    }

    private var selectedTerms: [String] { rows.filter { selection.contains($0.id) }.map(\.term) }

    private func move(_ direction: MoveCommandDirection, proxy: ScrollViewProxy) {
        guard !rows.isEmpty else { return }
        let current = rows.firstIndex { $0.id == anchor && selection.contains($0.id) }
            ?? rows.lastIndex { selection.contains($0.id) }
        let next: Int
        switch (direction, current) {
        case (.up, let at?): next = max(0, at - 1)
        case (.down, let at?): next = min(rows.count - 1, at + 1)
        case (.up, nil), (.down, nil): next = 0
        default: return
        }
        selection = [rows[next].id]
        anchor = rows[next].id
        proxy.scrollTo(rows[next].id)
    }

    // MARK: Empty

    @ViewBuilder
    private var emptyMessage: some View {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !needle.isEmpty {
            VStack(spacing: 12) {
                CardMessage("No words match \(DictionaryText.quoted(needle))", symbol: "magnifyingglass",
                            detail: "Search looks at words and their heard-as spellings.")
                    .fixedSize(horizontal: false, vertical: true)
                if editable, needle.count <= DictionaryWordDraft.maxTermLength {
                    Button { onAdd(needle) } label: { HubButtonLabel("Add \(DictionaryText.quoted(needle))", symbol: "plus") }
                        .buttonStyle(.hub(.bordered, compact: true))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            switch filter {
            case .starred:
                CardMessage("No starred words", symbol: "star",
                            detail: "Star a word to put it first in the Whisper prompt.")
            case .heardAs:
                CardMessage("No heard-as spellings yet", symbol: "arrow.triangle.swap",
                            detail: "Add the spellings Whisper writes for a word, and \(AppIdentity.name) fixes them before cleanup runs.")
            case .addedThisWeek:
                CardMessage("Nothing added this week", symbol: "calendar",
                            detail: "Words you add or import show here for seven days.")
            case .all:
                CardMessage("No words yet", symbol: HubSection.dictionary.symbol)
            }
        }
    }
}

/// Column widths (DESIGN 8.8). Below the narrow window width the source column drops and the word column
/// narrows, so the heard-as spellings keep room.
struct DictionaryColumns {
    static let star: CGFloat = 26
    static let uses: CGFloat = 38
    static let lastUsed: CGFloat = 92
    static let gap: CGFloat = 18
    static let source: CGFloat = 100

    let narrow: Bool

    var word: CGFloat { narrow ? 118 : 128 }
    var showsSource: Bool { !narrow }
}

/// One word: star, word, heard-as capsules (as many as fit, then "+2"), uses, last used, source dot and label.
struct DictionaryWordRow: View {
    @Environment(\.hubPalette) private var p
    let entry: DictionaryEntry
    let now: Date
    let columns: DictionaryColumns
    let selected: Bool
    let flashing: Bool
    let editable: Bool
    let onStar: () -> Void

    static let height: CGFloat = 37

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onStar) {
                Image(systemName: entry.starred ? "star.fill" : "star")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(entry.starred ? HubTile.amber.bottom : p.text3.opacity(0.6))
                    .padding(.leading, 2)
                    .frame(width: 24, height: 24, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!editable)
            .frame(width: DictionaryColumns.star, alignment: .leading)
            .help(entry.starred ? "Unstar" : "Star: starred words go first in the Whisper prompt")
            Text(entry.term)
                .font(HubFont.bodyMedium)
                .foregroundStyle(p.text)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: columns.word, alignment: .leading)
                .help(entry.term)
            DictionaryHeardAsChips(variants: entry.heardAs)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(entry.useCount.formatted())
                .font(HubFont.calloutSemibold)
                .monospacedDigit()
                .foregroundStyle(entry.useCount == 0 ? p.text3 : p.text)
                .frame(width: DictionaryColumns.uses, alignment: .trailing)
            Text(DictionaryText.lastUsed(entry.lastUsed, now: now))
                .font(HubFont.subheadline)
                .monospacedDigit()
                .foregroundStyle(entry.lastUsed == nil ? p.text3 : p.text2)
                .lineLimit(1)
                .frame(width: DictionaryColumns.lastUsed, alignment: .leading)
                .padding(.leading, DictionaryColumns.gap)
            if columns.showsSource {
                HStack(spacing: 5) {
                    Circle().fill(sourceColor).frame(width: 6, height: 6)
                    Text(DictionaryText.sourceLabel(entry.source)).font(HubFont.subheadline).foregroundStyle(p.text2).lineLimit(1)
                }
                .frame(width: DictionaryColumns.source, alignment: .leading)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: Self.height)
        .background {
            RoundedRectangle(cornerRadius: HubRadius.row, style: .continuous)
                .fill(p.accentWash)
                .opacity(flashing ? 1 : 0)
                .animation(.easeOut(duration: 0.6), value: flashing)
        }
        .hubRowSelection(selected)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(DictionaryText.spoken(entry, now: now))
        .accessibilityAddTraits(.isButton)
    }

    private var sourceColor: Color {
        switch DictionaryText.sourceTone(entry.source) {
        case .starter: p.seriesOther
        case .imported: HubTile.blue.bottom
        case .fixed: p.seriesDictionary
        case .manual: p.accent
        }
    }
}

/// Heard-as spellings as `inset` capsules; "None" when there are none. When they do not all fit, the first ones
/// show with a "+2" capsule for the rest.
struct DictionaryHeardAsChips: View {
    @Environment(\.hubPalette) private var p
    let variants: [String]

    var body: some View {
        if variants.isEmpty {
            Text("None").font(HubFont.subheadline).foregroundStyle(p.text3)
        } else {
            ViewThatFits(in: .horizontal) {
                ForEach(Array((1...variants.count).reversed()), id: \.self) { shown in
                    HStack(spacing: 4) {
                        ForEach(variants.prefix(shown), id: \.self) { capsule($0).fixedSize() }
                        if shown < variants.count { capsule("+\(variants.count - shown)").fixedSize() }
                    }
                }
                HStack(spacing: 4) {
                    capsule(variants[0])
                    if variants.count > 1 { capsule("+\(variants.count - 1)").fixedSize() }
                }
            }
            .help(variants.joined(separator: ", "))
        }
    }

    private func capsule(_ text: String) -> some View {
        Text(text)
            .font(HubFont.subheadlineMedium)
            .foregroundStyle(p.text2)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .frame(height: 20)
            .background(Capsule().fill(p.inset))
            .overlay(Capsule().strokeBorder(p.insetStroke, lineWidth: 1))
    }
}

/// "Most used ⌄": a borderless menu of sort orders, or only its icon when the card is narrow. Drawn in renders.
struct DictionarySortMenu: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubRenderMode) private var renderMode
    @Binding var sort: DictionarySort
    var showsTitle = true

    var body: some View {
        if renderMode {
            label
        } else {
            Menu {
                Picker("Sort by", selection: $sort) {
                    ForEach(DictionarySort.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                label
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Sort by, \(sort.title)")
            .help("Sort words: \(sort.title)")
        }
    }

    private var label: some View {
        HStack(spacing: 4) {
            if showsTitle {
                Text(sort.title).font(HubFont.calloutMedium).foregroundStyle(p.text2)
                Image(systemName: "chevron.down").font(.system(size: 8.5, weight: .bold)).foregroundStyle(p.text3)
            } else {
                Image(systemName: "arrow.up.arrow.down").font(.system(size: 11, weight: .semibold)).foregroundStyle(p.text2)
                    .frame(width: 24)
            }
        }
        .frame(minHeight: 24)
        .fixedSize()
        .contentShape(Rectangle())
    }
}
