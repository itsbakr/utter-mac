import SwiftUI
import UtterCore

/// Dictionary (DESIGN 10.4): the toolbar with search, Import, More and Add word; the "Yapnip noticed" Teach Yapnip
/// card; the word list with filters and a sort menu; and a side column with how Yapnip uses the words and where
/// to bring them from. The page fills the window and the list scrolls inside its card.
///
/// Value driven: the words, suggestions and figures come in `data`, and every change goes out through `actions`.
/// The page keeps only view state (filter, sort, selection, the open sheet).
public struct DictionaryPage: View {
    let data: DictionaryPageData
    let actions: DictionaryActions
    let search: HubPageSearch?
    @Binding var importReview: DictionaryImportReview?

    @State private var filter: DictionaryFilter
    @State private var sort: DictionarySort = .mostUsed
    @State private var selection: Set<DictionaryEntry.ID>
    @State private var anchor: DictionaryEntry.ID?
    @State private var suggestionIndex = 0
    @State private var added: AddedNote?
    @State private var flashTerm: String?
    @State private var draft: DictionaryWordDraft?
    @State private var pendingDelete: Set<DictionaryEntry.ID>?
    @State private var deleteAfterSheet: Set<DictionaryEntry.ID>?

    /// `selectedWordID` starts with that word selected (renders, and a word just added elsewhere).
    public init(data: DictionaryPageData, actions: DictionaryActions = DictionaryActions(), search: HubPageSearch? = nil,
                importReview: Binding<DictionaryImportReview?> = .constant(nil), filter: DictionaryFilter = .all,
                selectedWordID: DictionaryEntry.ID? = nil) {
        self.data = data
        self.actions = actions
        self.search = search
        _importReview = importReview
        _filter = State(initialValue: filter)
        _selection = State(initialValue: selectedWordID.map { [$0] } ?? [])
        _anchor = State(initialValue: selectedWordID)
    }

    private var counts: DictionaryCounts { DictionaryList.counts(data.entries, now: data.now) }

    /// dictionary.json does not parse: every write is off, so a hand edit in progress is never overwritten.
    private var editable: Bool { data.problem == nil }

    public var body: some View {
        content
            .hubPage("Dictionary", subtitle: DictionaryText.subtitle(counts), search: search, scrolls: false) {
                DictionaryToolbar(isEmpty: data.entries.isEmpty, wisprFlowFound: data.wisprFlowFound,
                                  dismissed: data.dismissedSuggestions, editable: editable, actions: actions,
                                  onAdd: { addWord() })
            }
            .background { addShortcut }
            .sheet(item: $draft, onDismiss: {
                // Asked from the edit sheet: the confirmation waits until the sheet is gone
                if let ids = deleteAfterSheet {
                    deleteAfterSheet = nil
                    pendingDelete = ids
                }
            }) { draft in
                DictionaryWordSheet(draft: draft, entries: data.entries, now: data.now, onSave: actions.save,
                                    onDelete: { deleteAfterSheet = [$0] })
                    .hubTheme()
            }
            .sheet(item: $importReview) { review in
                DictionaryImportSheet(review: review) { entries, snippets in actions.applyImport(review, entries, snippets) }
                    .hubTheme()
            }
            .confirmationDialog(deleteTitle, isPresented: Binding(get: { pendingDelete != nil },
                                                                  set: { if !$0 { pendingDelete = nil } }),
                                titleVisibility: .visible) {
                Button(deleteButtonTitle, role: .destructive) {
                    if let ids = pendingDelete {
                        actions.delete(ids)
                        selection.subtract(ids)
                    }
                    pendingDelete = nil
                }
            } message: {
                Text("Their heard-as spellings go too. Takes you already dictated keep their text.")
            }
            .task(id: added?.id) {
                guard added != nil else { return }
                try? await Task.sleep(for: .seconds(2))
                withAnimation(.easeInOut(duration: 0.3)) { added = nil }
            }
            .task(id: flashTerm) {
                guard flashTerm != nil else { return }
                try? await Task.sleep(for: .milliseconds(900))
                flashTerm = nil
            }
    }

    private var content: some View {
        DictionaryLayout(hasTopCard: topCardHeight != nil, topCardHeight: topCardHeight ?? 0,
                         hasProblem: data.problem != nil) {
            if let problem = data.problem {
                ProblemBanner(problem: problem, onReveal: actions.revealInFinder)
            }
        } top: {
            topCard
        } main: {
            if data.entries.isEmpty {
                DictionaryEmptyState(wisprFlowFound: data.wisprFlowFound, editable: editable, actions: actions,
                                     onAdd: { addWord() })
            } else {
                mainRow
            }
        }
        .overlay(alignment: .bottom) {
            if let notice = data.notice {
                NoticeToast(notice: notice)
                    .padding(.bottom, 14)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .id(notice.id)
            }
        }
        .animation(.easeOut(duration: 0.25), value: data.notice?.id)
    }

    private var topCardHeight: CGFloat? {
        if added != nil { return DictionaryAddedCard.height }
        switch data.teachState {
        case .needsSavedText: return DictionaryNoticedUnavailable.height
        case .ready, .loading: return data.suggestions.isEmpty ? nil : DictionaryNoticedCard.height
        }
    }

    @ViewBuilder
    private var topCard: some View {
        if let added {
            DictionaryAddedCard(heard: added.heard, term: added.term)
                .transition(.opacity)
        } else if data.teachState == .needsSavedText {
            DictionaryNoticedUnavailable { actions.open(.settings(.privacy)) }
        } else if !data.suggestions.isEmpty {
            DictionaryNoticedCard(suggestions: data.suggestions, index: $suggestionIndex,
                        addDisabledReason: editable ? nil : "Fix dictionary.json first, so your edits to it are kept",
                        onAccept: accept, onDismiss: { actions.dismissSuggestion($0) },
                        onShowTakes: { suggestion in
                            if let id = suggestion.exampleTakeIDs.first { actions.open(.history(id)) }
                        })
                .transition(.opacity)
        }
    }

    private var mainRow: some View {
        DictionaryMainRow {
            DictionaryWordListCard(rows: DictionaryList.rows(data.entries, filter: filter, sort: sort,
                                                   query: search?.text.wrappedValue ?? "", now: data.now),
                         counts: counts, now: data.now, query: search?.text.wrappedValue ?? "", editable: editable,
                         filter: $filter, sort: $sort, selection: $selection, anchor: $anchor,
                         flashID: flashID,
                         onEdit: { entry in if editable { draft = DictionaryWordDraft(entry) } },
                         onStar: { ids, starred in actions.setStarred(ids, starred) },
                         onDelete: { ids in pendingDelete = ids },
                         onCopy: actions.copyWords,
                         onAdd: { term in addWord(term: term) })
        } side: {
            DictionaryPathsCard(promptCharacters: data.whisperPromptCharacters, promptLimit: data.whisperPromptLimit,
                          spellings: counts.spellings, fixes: data.dictionaryFixes, glossaryLimit: data.glossaryLimit)
            DictionaryImportSourcesCard(wisprFlowFound: data.wisprFlowFound, enabled: editable,
                              onWisprFlow: actions.importWisprFlow, onFile: { actions.importFile($0) })
        }
    }

    /// Command-N adds a word wherever Add word sits (the toolbar, or the empty state, which keeps the toolbar to
    /// More).
    private var addShortcut: some View {
        Button("Add word") { addWord() }
            .keyboardShortcut("n", modifiers: .command)
            .disabled(!editable)
            .opacity(0)
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var flashID: DictionaryEntry.ID? {
        guard let flashTerm else { return nil }
        return data.entries.first { $0.term.lowercased() == flashTerm }?.id
    }

    private func addWord(term: String = "") {
        guard editable else { return }
        draft = DictionaryWordDraft(term: term)
    }

    private func accept(_ suggestion: LearnSuggestion) {
        guard actions.acceptSuggestion(suggestion) else { return }
        withAnimation(.easeInOut(duration: 0.3)) {
            added = AddedNote(heard: suggestion.heardAs, term: suggestion.term)
        }
        flashTerm = suggestion.term.lowercased()
    }

    private var deleteTargets: [DictionaryEntry] {
        guard let ids = pendingDelete else { return [] }
        return data.entries.filter { ids.contains($0.id) }
    }

    private var deleteTitle: String {
        let targets = deleteTargets
        if targets.count == 1, let term = targets.first?.term { return "Delete \(DictionaryText.quoted(term))?" }
        return "Delete \(HubFormat.words(targets.count))?"
    }

    private var deleteButtonTitle: String {
        deleteTargets.count == 1 ? "Delete word" : "Delete \(HubFormat.words(deleteTargets.count))"
    }
}

/// The word and spellings just added, shown for 2 s.
private struct AddedNote: Equatable {
    let id = UUID()
    let heard: String
    let term: String
}

// MARK: - Layout

/// Fills the visible height: an optional problem banner, the suggestion card, then the main row.
private struct DictionaryLayout<Banner: View, Top: View, Main: View>: View {
    @Environment(\.hubViewport) private var viewport
    let hasTopCard: Bool
    let topCardHeight: CGFloat
    let hasProblem: Bool
    let banner: Banner
    let top: Top
    let main: Main

    init(hasTopCard: Bool, topCardHeight: CGFloat, hasProblem: Bool, @ViewBuilder banner: () -> Banner,
         @ViewBuilder top: () -> Top, @ViewBuilder main: () -> Main) {
        self.hasTopCard = hasTopCard
        self.topCardHeight = topCardHeight
        self.hasProblem = hasProblem
        self.banner = banner()
        self.top = top()
        self.main = main()
    }

    var body: some View {
        VStack(spacing: HubSpace.cardGap) {
            if hasProblem { banner.frame(height: ProblemBanner.height) }
            if hasTopCard { top.frame(height: topCardHeight) }
            main.frame(maxHeight: .infinity)
        }
        .frame(height: max(360, viewport.height), alignment: .top)
        .animation(.easeInOut(duration: 0.3), value: topCardHeight)
    }
}

/// The word list beside the side column (292 wide; 264 below the narrow window width). The side cards share the
/// height.
private struct DictionaryMainRow<List: View, Side: View>: View {
    @Environment(\.hubViewport) private var viewport
    let list: List
    let side: Side

    init(@ViewBuilder list: () -> List, @ViewBuilder side: () -> Side) {
        self.list = list()
        self.side = side()
    }

    var body: some View {
        HStack(alignment: .top, spacing: HubSpace.cardGap) {
            list
            VStack(spacing: HubSpace.cardGap) { side }
                .frame(width: viewport.isNarrow ? 264 : 292)
        }
    }
}

// MARK: - Toolbar

/// Import (Wispr Flow or a file), More (export, dismissed suggestions, reveal the file) and Add word. The app uses
/// the system toolbar controls; renders draw the Hub's buttons in their place. With no words the empty state
/// offers Add word and the imports, so the toolbar keeps only More, its exports off (as Snippets does).
private struct DictionaryToolbar: View {
    @Environment(\.hubRenderMode) private var renderMode
    let isEmpty: Bool
    let wisprFlowFound: Bool
    let dismissed: Int
    let editable: Bool
    let actions: DictionaryActions
    let onAdd: @MainActor () -> Void

    var body: some View {
        if renderMode {
            HStack(spacing: 8) {
                if !isEmpty {
                    Button {} label: { HubButtonLabel("Import", symbol: "square.and.arrow.down", menu: true) }
                        .buttonStyle(.hubBordered)
                        .disabled(!editable)
                }
                Button {} label: { Image(systemName: "ellipsis") }
                    .buttonStyle(.hubIcon)
                if !isEmpty {
                    Button {} label: { HubButtonLabel("Add word", symbol: "plus") }
                        .buttonStyle(.hubProminent)
                        .disabled(!editable)
                }
            }
        } else {
            if !isEmpty {
                Menu {
                    Button("From Wispr Flow…", action: actions.importWisprFlow).disabled(!wisprFlowFound)
                    Button("From a CSV, JSON or text file…") { actions.importFile(nil) }
                } label: {
                    Label("Import", systemImage: "square.and.arrow.down")
                }
                .labelStyle(.titleAndIcon)
                .disabled(!editable)
                .help(editable ? "Import words from Wispr Flow or a file. You review them before they are added."
                      : "Fix dictionary.json first, so the words you import are kept")
            }
            Menu {
                Section("Export") {
                    ForEach(DictionaryFileKind.allCases) { kind in
                        Button("Export as \(kind.title)…") { actions.export(kind) }.disabled(isEmpty)
                    }
                }
                Divider()
                Button("Show dismissed suggestions again", action: actions.showDismissedAgain).disabled(dismissed == 0)
                Button("Show dictionary.json in Finder", action: actions.revealInFinder)
            } label: {
                Label("More", systemImage: "ellipsis")
            }
            .help("Export and more")
            if !isEmpty {
                Button(action: onAdd) {
                    Label("Add word", systemImage: "plus")
                }
                .labelStyle(.titleAndIcon)
                .buttonStyle(.borderedProminent)
                .tint(HubBrand.buttonBase)
                .disabled(!editable)
                .help("Add a word (Command-N)")
            }
        }
    }
}

// MARK: - Banners and messages

/// dictionary.json does not parse: what is wrong, and that edits wait until it is fixed.
private struct ProblemBanner: View {
    @Environment(\.hubPalette) private var p
    let problem: String
    let onReveal: () -> Void

    static let height: CGFloat = 52

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 12, weight: .bold)).foregroundStyle(p.warn)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("\(AppIdentity.name) can't read your dictionary file").font(HubFont.headline).foregroundStyle(p.text)
                Text("\(problem). \(AppIdentity.name) keeps the words it had; fix the file to edit them here.")
                    .font(HubFont.subheadline).foregroundStyle(p.text2).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Button(action: onReveal) { HubButtonLabel("Show in Finder") }
                .buttonStyle(.hub(.bordered, compact: true))
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            let shape = RoundedRectangle(cornerRadius: HubRadius.card, style: .continuous)
            shape.fill(p.warnWash).overlay(shape.strokeBorder(p.warn.opacity(0.35), lineWidth: 1))
        }
        .accessibilityElement(children: .contain)
    }
}

/// A short message after an action, at the bottom of the page.
private struct NoticeToast: View {
    @Environment(\.hubPalette) private var p
    let notice: DictionaryNotice

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: notice.tone == .done ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(notice.tone == .done ? p.good : p.warn)
                .accessibilityHidden(true)
            Text(notice.text).font(HubFont.calloutMedium).foregroundStyle(p.text).lineLimit(1)
        }
        .padding(.horizontal, 14)
        .frame(height: 32)
        .background(ControlBackground(Capsule()).shadow(color: p.shadowFar, radius: 10, y: 4))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isStaticText)
    }
}

/// No words yet: the shared empty-state pattern (DESIGN 8.12) with the heard-as picture, Add word, and the three
/// import sources as starters.
private struct DictionaryEmptyState: View {
    let wisprFlowFound: Bool
    let editable: Bool
    let actions: DictionaryActions
    let onAdd: @MainActor () -> Void

    var body: some View {
        HubEmptyState(
            "Teach \(AppIdentity.name) your words",
            message: "Add the names, tools and jargon you say. \(AppIdentity.name) spells them your way in every app and fixes what Whisper mishears before cleanup runs.",
            primary: primary, secondary: secondary, startersTitle: "Or bring them from", starters: starters
        ) {
            DictionaryHeardAsArt(heard: "zen tricks", term: "Zentrix")
                .frame(width: 260, height: 150)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var primary: EmptyStateAction? {
        guard editable else { return nil }
        return EmptyStateAction("Add word", symbol: "plus", action: onAdd)
    }

    private var secondary: EmptyStateAction? {
        guard editable, wisprFlowFound else { return nil }
        return EmptyStateAction("Import from Wispr Flow", symbol: "square.and.arrow.down", action: actions.importWisprFlow)
    }

    private var starters: [EmptyStateStarter] {
        let actions = actions
        let wispr: (@MainActor () -> Void)? = wisprFlowFound && editable ? actions.importWisprFlow : nil
        var csv: (@MainActor () -> Void)?
        var text: (@MainActor () -> Void)?
        if editable {
            csv = { @MainActor in actions.importFile(.csv) }
            text = { @MainActor in actions.importFile(.text) }
        }
        return [
            EmptyStateStarter("Wispr Flow", detail: wisprFlowFound ? "Its dictionary and spellings" : "Not found on this Mac",
                              symbol: "waveform", tile: .violet, add: wispr),
            EmptyStateStarter("CSV file", detail: "word, heard as", symbol: "tablecells.fill", tile: .mint, add: csv),
            EmptyStateStarter("Text file", detail: "One word per line", symbol: "doc.plaintext.fill", tile: .slate, add: text),
        ]
    }
}
