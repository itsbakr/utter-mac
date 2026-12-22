import SwiftUI
import UtterCore

/// "Your snippets" (DESIGN 8.16, 10.7): filters (All, Used this week, With variables) with counts and a sort menu,
/// then 42 pt rows: the trigger as said, what Yapnip types on one line with its tags, uses, last used, and an
/// overflow menu on hover and selection. Click selects, Command-click and Shift-click extend, double-click or
/// Return edits, Delete removes (after a confirmation), Command-C copies the text. The list scrolls inside its
/// card and fades where it continues.
struct SnippetListCard: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubRenderMode) private var renderMode
    @Environment(\.hubViewport) private var viewport
    let rows: [Snippet]
    let counts: SnippetsCounts
    let now: Date
    let query: String
    let editable: Bool
    @Binding var filter: SnippetsFilter
    @Binding var sort: SnippetsSort
    @Binding var selection: Set<Snippet.ID>
    @Binding var anchor: Snippet.ID?
    let flashID: Snippet.ID?
    let onEdit: (Snippet) -> Void
    let onDelete: (Set<Snippet.ID>) -> Void
    let onCopy: ([Snippet]) -> Void
    let onAdd: (String) -> Void
    let onClearSearch: () -> Void

    @FocusState private var focused: Bool
    @State private var moreBelow = false

    var body: some View {
        let columns = SnippetColumns(narrow: viewport.isNarrow)
        VStack(alignment: .leading, spacing: 0) {
            // Narrow cards shorten the filters, then show the sort menu as an icon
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
        .accessibilityLabel("Your snippets")
    }

    // MARK: Header

    private func header(short: Bool, sortTitle: Bool) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                IconTile(HubSection.snippets.symbol, tile: HubSection.snippets.tile, size: 24)
                Text("Your snippets").font(HubFont.headline).foregroundStyle(p.text).fixedSize()
                    .accessibilityAddTraits(.isHeader)
            }
            HubSegmented("Show", selection: $filter, segments: [
                HubSegment(.all, "All", count: counts.snippets),
                HubSegment(.usedThisWeek, short ? "This week" : "Used this week", count: counts.usedThisWeek),
                HubSegment(.withVariables, short ? "Variables" : "With variables", count: counts.withVariables),
            ])
            .padding(.leading, 10)
            Spacer(minLength: 8)
            SnippetSortMenu(sort: $sort, showsTitle: sortTitle)
        }
    }

    private func columnHeader(_ columns: SnippetColumns) -> some View {
        HStack(spacing: 0) {
            columnTitle("You say").frame(width: columns.trigger, alignment: .leading)
            columnTitle("\(AppIdentity.name) types").frame(maxWidth: .infinity, alignment: .leading)
            columnTitle("Uses").frame(width: SnippetColumns.uses, alignment: .trailing)
            columnTitle("Last used").frame(width: columns.lastUsed, alignment: .leading).padding(.leading, SnippetColumns.gap)
            Color.clear.frame(width: SnippetColumns.overflow, height: 1)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 6)
        .accessibilityHidden(true)
    }

    private func columnTitle(_ text: String) -> some View {
        Text(text).font(HubFont.subheadlineSemibold).foregroundStyle(p.text3).lineLimit(1)
    }

    // MARK: Rows

    private func rowStack(_ columns: SnippetColumns) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, snippet in
                if index > 0 { separator(before: index) }
                row(snippet, columns: columns)
            }
        }
    }

    /// Hairlines inset to the text column, hidden next to a selected row.
    @ViewBuilder
    private func separator(before index: Int) -> some View {
        if selection.contains(rows[index - 1].id) || selection.contains(rows[index].id) {
            Color.clear.frame(height: 1)
        } else {
            RowSeparator(leadingInset: 10)
        }
    }

    private func scrollingRows(_ columns: SnippetColumns) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, snippet in
                        if index > 0 { separator(before: index) }
                        row(snippet, columns: columns).id(snippet.id)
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
                // Rows a search or filter hides stay selected but are not deleted
                let ids = selection.intersection(rows.map(\.id))
                if editable, !ids.isEmpty { onDelete(ids) }
            }
            .onKeyPress(.return) {
                guard editable, let snippet = singleSelected else { return .ignored }
                onEdit(snippet)
                return .handled
            }
            .onCopyCommand {
                let text = selectedRows.map(\.expansion)
                guard !text.isEmpty else { return [] }
                return [NSItemProvider(object: text.joined(separator: "\n\n") as NSString)]
            }
            .onChange(of: flashID, initial: true) {
                guard let flashID else { return }
                selection = [flashID]
                anchor = flashID
                withAnimation { proxy.scrollTo(flashID, anchor: .center) }
            }
        }
    }

    private func row(_ snippet: Snippet, columns: SnippetColumns) -> some View {
        let selected = selection.contains(snippet.id)
        return SnippetRow(snippet: snippet, now: now, columns: columns, selected: selected,
                          flashing: flashID == snippet.id) {
            menu(for: snippet)
        }
        .onTapGesture {
            selection = [snippet.id]
            anchor = snippet.id
            focused = true
        }
        .simultaneousGesture(TapGesture(count: 2).onEnded { if editable { onEdit(snippet) } })
        .highPriorityGesture(TapGesture().modifiers(.command).onEnded {
            if selection.contains(snippet.id) { selection.remove(snippet.id) } else { selection.insert(snippet.id) }
            anchor = snippet.id
            focused = true
        })
        .highPriorityGesture(TapGesture().modifiers(.shift).onEnded {
            selection = SnippetsList.range(from: anchor, to: snippet.id, in: rows)
            focused = true
        })
        .contextMenu { menu(for: snippet) }
        .accessibilityAction(named: "Edit") { if editable { onEdit(snippet) } }
        .accessibilityAction(named: "Copy text") { onCopy([snippet]) }
        .accessibilityAction(named: "Delete") { if editable { onDelete([snippet.id]) } }
    }

    /// Acts on the shown selection when the row is part of it, else on the row alone.
    @ViewBuilder
    private func menu(for snippet: Snippet) -> some View {
        let shown = selection.intersection(rows.map(\.id))
        let ids = shown.contains(snippet.id) && shown.count > 1 ? shown : [snippet.id]
        let targets = rows.filter { ids.contains($0.id) }
        let noun = targets.count == 1 ? "" : " \(HubFormat.count(targets.count, "snippet", "snippets"))"
        if targets.count == 1 {
            Button("Edit…") { onEdit(snippet) }.disabled(!editable)
        }
        Button(targets.count == 1 ? "Copy text" : "Copy the text of\(noun)") { onCopy(targets) }
        Divider()
        Button("Delete\(noun)…", role: .destructive) { onDelete(ids) }.disabled(!editable)
    }

    private var singleSelected: Snippet? {
        guard selection.count == 1, let id = selection.first else { return nil }
        return rows.first { $0.id == id }
    }

    private var selectedRows: [Snippet] { rows.filter { selection.contains($0.id) } }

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
                CardMessage("No snippets match \(SnippetsText.quoted(needle))", symbol: "magnifyingglass",
                            detail: "Search looks at what you say and what \(AppIdentity.name) types.")
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button(action: onClearSearch) { HubButtonLabel("Clear search") }
                        .buttonStyle(.hub(.bordered, compact: true))
                    if editable, needle.count <= 60 {
                        Button { onAdd(needle) } label: {
                            HubButtonLabel("Add \(SnippetsText.quoted(needle.lowercased()))", symbol: "plus")
                        }
                        .buttonStyle(.hub(.bordered, compact: true))
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            switch filter {
            case .usedThisWeek:
                CardMessage("None used in the last 7 days", symbol: "calendar",
                            detail: "Say a trigger in any app and its snippet shows here for a week.")
            case .withVariables:
                CardMessage("No snippets fill anything in", symbol: "curlybraces",
                            detail: "Put {date}, {time} or {clipboard} in a snippet and \(AppIdentity.name) fills it in as it types.")
            case .all:
                CardMessage("No snippets yet", symbol: HubSection.snippets.symbol)
            }
        }
    }
}

/// Column widths (DESIGN 8.16). Below the narrow window width the trigger and last used columns narrow, so the
/// text keeps room.
struct SnippetColumns {
    static let uses: CGFloat = 52
    static let gap: CGFloat = 24
    static let overflow: CGFloat = 28
    static let rowHeight: CGFloat = 42

    let narrow: Bool

    var trigger: CGFloat { narrow ? 186 : 200 }
    var lastUsed: CGFloat { narrow ? 88 : 96 }
}

/// One snippet: the trigger capsule (with an amber mark when it is a single everyday word), the text on one line
/// with line breaks as ↩ and variables in SF Mono, then the tags; uses; last used; the overflow menu.
struct SnippetRow<MenuItems: View>: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubRenderMode) private var renderMode
    let snippet: Snippet
    let now: Date
    let columns: SnippetColumns
    let selected: Bool
    let flashing: Bool
    let menu: MenuItems
    @State private var hovering = false

    init(snippet: Snippet, now: Date, columns: SnippetColumns, selected: Bool, flashing: Bool,
         @ViewBuilder menu: () -> MenuItems) {
        self.snippet = snippet
        self.now = now
        self.columns = columns
        self.selected = selected
        self.flashing = flashing
        self.menu = menu()
    }

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 5) {
                SnippetTriggerCapsule(trigger: snippet.trigger)
                if let word = everydayWord {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(p.warn)
                        .help("\(SnippetsText.quoted(word)) is an everyday word, so it expands whenever you say it. Two or more words are safer.")
                        .accessibilityLabel("Everyday word")
                }
            }
            .frame(width: columns.trigger, alignment: .leading)
            SnippetExpansionLine(expansion: snippet.expansion)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(SnippetsText.plain(snippet.expansion, limit: 400))
            Text(SnippetsText.uses(snippet.useCount))
                .font(snippet.useCount == 0 ? HubFont.subheadline : HubFont.calloutSemibold)
                .monospacedDigit()
                .foregroundStyle(snippet.useCount == 0 ? p.text3 : p.text)
                .frame(width: SnippetColumns.uses, alignment: .trailing)
            Text(SnippetsText.lastUsed(snippet.lastUsed, now: now))
                .font(HubFont.subheadline)
                .monospacedDigit()
                .foregroundStyle(snippet.lastUsed == nil ? p.text3 : p.text2)
                .lineLimit(1)
                .frame(width: columns.lastUsed, alignment: .leading)
                .padding(.leading, SnippetColumns.gap)
            overflow.frame(width: SnippetColumns.overflow, height: SnippetColumns.overflow)
        }
        .padding(.horizontal, 10)
        .frame(height: SnippetColumns.rowHeight)
        .background {
            RoundedRectangle(cornerRadius: HubRadius.row, style: .continuous)
                .fill(p.accentWash)
                .opacity(flashing ? 1 : 0)
                .animation(.easeOut(duration: 0.6), value: flashing)
        }
        .hubRowSelection(selected)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(SnippetsText.spoken(snippet, now: now))
        .accessibilityAddTraits(.isButton)
    }

    private var everydayWord: String? {
        let key = SnippetImport.triggerKey(snippet.trigger)
        return SnippetsText.isEverydayWord(key) ? key : nil
    }

    @ViewBuilder
    private var overflow: some View {
        let shown = selected || hovering
        if renderMode {
            Image(systemName: "ellipsis").font(.system(size: 11, weight: .bold)).foregroundStyle(p.text2)
                .opacity(shown ? 1 : 0)
        } else {
            Menu { menu } label: {
                Image(systemName: "ellipsis").font(.system(size: 11, weight: .bold)).foregroundStyle(p.text2)
                    .frame(width: SnippetColumns.overflow, height: SnippetColumns.overflow)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .opacity(shown ? 1 : 0)
            .accessibilityLabel("More for \(snippet.trigger)")
            .help("Edit, copy or delete")
        }
    }
}

/// The trigger as said: an `accentWash` capsule with a waveform glyph and `accentStrong` 12 semibold text; a long
/// trigger truncates inside the capsule.
struct SnippetTriggerCapsule: View {
    @Environment(\.hubPalette) private var p
    let trigger: String
    var maxWidth: CGFloat = 178

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "waveform").font(.system(size: 9.5, weight: .bold)).foregroundStyle(p.accent)
                .accessibilityHidden(true)
            Text(trigger).font(HubFont.calloutSemibold).foregroundStyle(p.accentStrong).lineLimit(1).truncationMode(.tail)
        }
        .padding(.horizontal, 9)
        .frame(height: 24)
        .background(Capsule().fill(p.accentWash))
        .frame(maxWidth: maxWidth, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// What a snippet types, on one line: words in `text2`, each line break as a `text3` ↩, variables in SF Mono
/// semibold `accentStrong`, then tags for the line count and each variable. The words truncate before the tags,
/// and never inside a variable: a line that does not fit ends before a variable with "…", and the tags name it.
struct SnippetExpansionLine: View {
    @Environment(\.hubPalette) private var p
    let expansion: String

    var body: some View {
        let lines = SnippetsText.lineCount(expansion)
        let variables = SnippetsText.variables(in: expansion)
        let pieces = SnippetsText.pieces(expansion, oneLine: true)
        let cuts = Self.cuts(pieces)
        HStack(spacing: 6) {
            ViewThatFits(in: .horizontal) {
                Text(attributed(pieces)).font(HubFont.callout).lineLimit(1).fixedSize()
                // Then the words before each later variable, longest first, as long as they fit whole
                ForEach(cuts.dropFirst().reversed(), id: \.self) { cut in
                    Text(attributed(pieces[..<cut], ellipsis: true)).font(HubFont.callout).lineLimit(1).fixedSize()
                }
                // Last, the words before the first variable, which may truncate in its words
                Text(cuts.first.map { attributed(pieces[..<$0], ellipsis: true) } ?? attributed(pieces))
                    .font(HubFont.callout).lineLimit(1).truncationMode(.tail)
            }
            .layoutPriority(-1)
            if lines > 1 { HubTag("\(lines.formatted()) lines", symbol: "text.alignleft") }
            ForEach(variables.prefix(2), id: \.self) { variable in
                HubTag(variable.title, symbol: variable.symbol, tone: .accent)
            }
            Spacer(minLength: 0)
        }
    }

    /// Where the line may end early, in order: the index of each variable with words before it.
    nonisolated static func cuts(_ pieces: [SnippetPiece]) -> [Int] {
        var sawWords = false
        var out: [Int] = []
        for (index, piece) in pieces.enumerated() {
            switch piece {
            case .text(let words): sawWords = sawWords || !words.trimmingCharacters(in: .whitespaces).isEmpty
            case .lineBreak: break
            case .variable: if sawWords { out.append(index) }
            }
        }
        return out
    }

    /// The pieces as one attributed line. `ellipsis` ends it with "…" in place of the trailing line breaks,
    /// spaces and punctuation that led into the variable cut off after it.
    private func attributed(_ pieces: some Collection<SnippetPiece>, ellipsis: Bool = false) -> AttributedString {
        var items = Array(pieces)
        if ellipsis {
            while case .lineBreak? = items.last { items.removeLast() }
            if case .text(let words)? = items.last {
                items[items.count - 1] = .text(String(words.reversed().drop { $0.isWhitespace || ":,;-(".contains($0) }.reversed()))
            }
        }
        var out = AttributedString()
        for piece in items {
            switch piece {
            case .text(let words):
                var part = AttributedString(words)
                part.foregroundColor = p.text2
                out += part
            case .lineBreak:
                var part = AttributedString(" ↩ ")
                part.foregroundColor = p.text3
                out += part
            case .variable(let variable):
                var part = AttributedString(variable.token)
                part.foregroundColor = p.accentStrong
                part.font = .system(size: 12, weight: .semibold, design: .monospaced)
                out += part
            }
        }
        if ellipsis {
            var part = AttributedString("\u{2026}")
            part.foregroundColor = p.text2
            out += part
        }
        return out
    }
}

/// "Most used ⌄": a borderless menu of sort orders, or only its icon when the card is narrow. Drawn in renders.
struct SnippetSortMenu: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubRenderMode) private var renderMode
    @Binding var sort: SnippetsSort
    var showsTitle = true

    var body: some View {
        if renderMode {
            label
        } else {
            Menu {
                Picker("Sort by", selection: $sort) {
                    ForEach(SnippetsSort.allCases, id: \.self) { Text($0.title).tag($0) }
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
            .help("Sort snippets: \(sort.title)")
        }
    }

    private var label: some View {
        HStack(spacing: 4) {
            if showsTitle {
                Text(sort.title).font(HubFont.calloutMedium).foregroundStyle(p.text2)
            } else {
                Image(systemName: "arrow.up.arrow.down").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(p.text2)
            }
            Image(systemName: "chevron.down").font(.system(size: 8.5, weight: .bold)).foregroundStyle(p.text3)
        }
        .frame(minHeight: 24)
        .contentShape(Rectangle())
    }
}
