import SwiftUI
import UtterCore

/// Snippets (DESIGN 10.7, 10.8): the Wispr-style hero ("The stuff you shouldn't have to re-type") with Add new, the
/// Import menu and trigger chips turning into text; then "Your snippets" full width with filters, a sort menu and
/// one row per trigger. With no snippets the page is the empty state with three coding prompts to start from. The
/// hero can be closed; Add new and Import then sit in the toolbar. The page fills the window and the list scrolls
/// inside its card.
///
/// Value driven: the snippets and figures come in `data`, and every change goes out through `actions`. The page
/// keeps only view state (filter, sort, selection, the open sheet).
public struct SnippetsPage: View {
    let data: SnippetsPageData
    let actions: SnippetsActions
    let search: HubPageSearch?
    @Binding var importReview: SnippetImportReview?

    @State private var filter: SnippetsFilter
    @State private var sort: SnippetsSort = .mostUsed
    @State private var selection: Set<Snippet.ID>
    @State private var anchor: Snippet.ID?
    @State private var draft: SnippetEditorDraft?
    @State private var pendingDelete: Set<Snippet.ID>?
    @State private var deleteAfterSheet: Set<Snippet.ID>?

    /// `selectedSnippetID` starts with that snippet selected (renders).
    public init(data: SnippetsPageData, actions: SnippetsActions = SnippetsActions(), search: HubPageSearch? = nil,
                importReview: Binding<SnippetImportReview?> = .constant(nil), filter: SnippetsFilter = .all,
                selectedSnippetID: Snippet.ID? = nil) {
        self.data = data
        self.actions = actions
        self.search = search
        _importReview = importReview
        _filter = State(initialValue: filter)
        _selection = State(initialValue: selectedSnippetID.map { [$0] } ?? [])
        _anchor = State(initialValue: selectedSnippetID)
    }

    /// snippets.json does not parse: every write is off, so a hand edit in progress is never overwritten.
    private var editable: Bool { data.problem == nil }
    private var query: String { search?.text.wrappedValue ?? "" }
    private var isEmpty: Bool { data.snippets.isEmpty }

    public var body: some View {
        content
            .hubPage("Snippets", subtitle: SnippetsText.subtitle(snippets: data.snippets.count, usesThisMonth: data.usesThisMonth),
                     search: search, scrolls: false) {
                SnippetsToolbar(isEmpty: isEmpty, heroDismissed: data.heroDismissed, wisprFlowFound: data.wisprFlowFound,
                                editable: editable, actions: actions, onAdd: { addSnippet() }, onImport: startImport)
            }
            .background { addShortcut }
            .sheet(item: $draft, onDismiss: {
                // Asked from the edit sheet: the confirmation waits until the sheet is gone
                if let ids = deleteAfterSheet {
                    deleteAfterSheet = nil
                    pendingDelete = ids
                }
            }) { draft in
                SnippetEditorSheet(draft: draft, snippets: data.snippets, now: data.now, onSave: actions.save,
                                   onDelete: { deleteAfterSheet = [$0] })
                    .hubTheme()
            }
            .sheet(item: $importReview) { review in
                SnippetImportSheet(review: review) { choice in actions.applyImport(review, choice) }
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
                Text("Text you already dictated stays as it is.")
            }
            .modifier(SnippetsFileDrop(enabled: editable, onDrop: actions.importDropped))
    }

    private var content: some View {
        SnippetsLayout(hasProblem: data.problem != nil) {
            if let problem = data.problem {
                SnippetsProblemBanner(problem: problem, onReveal: actions.revealInFinder)
            }
        } main: {
            if isEmpty {
                SnippetsEmptyState(wisprFlowFound: data.wisprFlowFound, editable: editable, onAdd: { addSnippet() },
                                   onImport: startImport,
                                   onAddStarter: { actions.add(Snippet(trigger: $0.trigger, expansion: $0.expansion)) })
            } else {
                VStack(spacing: HubSpace.cardGap) {
                    if !data.heroDismissed {
                        SnippetsHero(wisprFlowFound: data.wisprFlowFound, editable: editable, onAdd: { addSnippet() },
                                     onImport: startImport, onDismiss: { setHeroDismissed(true) })
                            .frame(height: SnippetsHero.height)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                    listCard.frame(maxHeight: .infinity)
                }
            }
        }
        .overlay(alignment: .bottom) {
            if let notice = data.notice {
                SnippetsNoticeToast(notice: notice)
                    .padding(.bottom, 14)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .id(notice.id)
            }
        }
        .animation(.easeOut(duration: 0.25), value: data.notice?.id)
    }

    private var listCard: some View {
        SnippetListCard(rows: SnippetsList.rows(data.snippets, filter: filter, sort: sort, query: query, now: data.now),
                        counts: SnippetsList.counts(data.snippets, now: data.now), now: data.now, query: query,
                        editable: editable, filter: $filter, sort: $sort, selection: $selection, anchor: $anchor,
                        flashID: data.flashID,
                        onEdit: { snippet in if editable { draft = SnippetEditorDraft(snippet) } },
                        onDelete: { ids in if editable { pendingDelete = ids } },
                        onCopy: actions.copyText,
                        onAdd: { trigger in addSnippet(trigger: trigger.lowercased()) },
                        onClearSearch: { search?.text.wrappedValue = "" })
    }

    /// Command-N adds a snippet wherever the Add button sits (hero, toolbar or empty state).
    private var addShortcut: some View {
        Button("Add a snippet") { addSnippet() }
            .keyboardShortcut("n", modifiers: .command)
            .disabled(!editable)
            .opacity(0)
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func addSnippet(trigger: String = "") {
        guard editable else { return }
        draft = SnippetEditorDraft(trigger: trigger)
    }

    private func startImport(_ choice: SnippetImportMenu.Choice) {
        guard editable else { return }
        switch choice {
        case .wisprFlow: actions.importWisprFlow()
        case .file(let kind): actions.importFile(kind)
        }
    }

    private func setHeroDismissed(_ dismissed: Bool) {
        withAnimation(.easeInOut(duration: 0.3)) { actions.setHeroDismissed(dismissed) }
    }

    private var deleteTargets: [Snippet] {
        guard let ids = pendingDelete else { return [] }
        return data.snippets.filter { ids.contains($0.id) }
    }

    private var deleteTitle: String {
        let targets = deleteTargets
        if targets.count == 1, let trigger = targets.first?.trigger { return "Delete \(SnippetsText.quoted(trigger))?" }
        return "Delete \(HubFormat.count(targets.count, "snippet", "snippets"))?"
    }

    private var deleteButtonTitle: String {
        deleteTargets.count == 1 ? "Delete snippet" : "Delete \(HubFormat.count(deleteTargets.count, "snippet", "snippets"))"
    }
}

// MARK: - Layout

/// Fills the visible height: an optional problem banner, then the page.
private struct SnippetsLayout<Banner: View, Main: View>: View {
    @Environment(\.hubViewport) private var viewport
    let hasProblem: Bool
    let banner: Banner
    let main: Main

    init(hasProblem: Bool, @ViewBuilder banner: () -> Banner, @ViewBuilder main: () -> Main) {
        self.hasProblem = hasProblem
        self.banner = banner()
        self.main = main()
    }

    var body: some View {
        VStack(spacing: HubSpace.cardGap) {
            if hasProblem { banner.frame(height: SnippetsProblemBanner.height) }
            main.frame(maxHeight: .infinity)
        }
        .frame(height: max(360, viewport.height), alignment: .top)
    }
}

/// A CSV or JSON file dropped anywhere on the page opens the import review. Not in renders, where the drop target
/// cannot be drawn.
private struct SnippetsFileDrop: ViewModifier {
    @Environment(\.hubRenderMode) private var renderMode
    let enabled: Bool
    let onDrop: @MainActor (URL) -> Void

    func body(content: Content) -> some View {
        if renderMode {
            content
        } else {
            content.dropDestination(for: URL.self) { urls, _ in
                guard enabled, let url = urls.first(where: { ["csv", "json"].contains($0.pathExtension.lowercased()) })
                else { return false }
                onDrop(url)
                return true
            }
        }
    }
}

// MARK: - Toolbar

/// More (export, the file, the intro) and, once the hero is closed, Import and Add new. The app uses the system
/// toolbar controls; renders draw the Hub's buttons in their place. The empty page keeps the toolbar to search.
private struct SnippetsToolbar: View {
    @Environment(\.hubRenderMode) private var renderMode
    let isEmpty: Bool
    let heroDismissed: Bool
    let wisprFlowFound: Bool
    let editable: Bool
    let actions: SnippetsActions
    let onAdd: @MainActor () -> Void
    let onImport: @MainActor (SnippetImportMenu.Choice) -> Void

    var body: some View {
        if isEmpty {
            EmptyView()
        } else if renderMode {
            HStack(spacing: 8) {
                if heroDismissed {
                    SnippetImportMenu(wisprFlowFound: wisprFlowFound, enabled: editable, onChoose: onImport)
                }
                Button {} label: { Image(systemName: "ellipsis") }
                    .buttonStyle(.hubIcon)
                if heroDismissed {
                    Button {} label: { HubButtonLabel("Add new", symbol: "plus") }
                        .buttonStyle(.hubProminent)
                        .disabled(!editable)
                }
            }
        } else {
            if heroDismissed {
                Menu {
                    Button("From Wispr Flow…") { onImport(.wisprFlow) }.disabled(!wisprFlowFound)
                    Button("From a CSV file…") { onImport(.file(.csv)) }
                    Button("From a JSON file…") { onImport(.file(.json)) }
                } label: {
                    Label("Import", systemImage: "square.and.arrow.down")
                }
                .labelStyle(.titleAndIcon)
                .disabled(!editable)
                .help("Import snippets from Wispr Flow, a CSV or a JSON file. You review them before they are added.")
            }
            Menu {
                Button("Export as JSON…", action: actions.exportJSON)
                Button("Show snippets.json in Finder", action: actions.revealInFinder)
                Divider()
                Button(heroDismissed ? "Show the snippets intro" : "Hide the snippets intro") {
                    withAnimation(.easeInOut(duration: 0.3)) { actions.setHeroDismissed(!heroDismissed) }
                }
            } label: {
                Label("More", systemImage: "ellipsis")
            }
            .help("Export and more")
            if heroDismissed {
                Button(action: onAdd) {
                    Label("Add new", systemImage: "plus")
                }
                .labelStyle(.titleAndIcon)
                .buttonStyle(.borderedProminent)
                .tint(HubBrand.buttonBase)
                .disabled(!editable)
                .help("Add a snippet (Command-N)")
            }
        }
    }
}

// MARK: - Banners and messages

/// snippets.json does not parse: what is wrong, and that edits wait until it is fixed.
private struct SnippetsProblemBanner: View {
    @Environment(\.hubPalette) private var p
    let problem: String
    let onReveal: () -> Void

    static let height: CGFloat = 52

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 12, weight: .bold)).foregroundStyle(p.warn)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("\(AppIdentity.name) can't read your snippets file").font(HubFont.headline).foregroundStyle(p.text)
                Text("\(problem). \(AppIdentity.name) keeps the snippets it had; fix the file to edit them here.")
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
private struct SnippetsNoticeToast: View {
    @Environment(\.hubPalette) private var p
    let notice: SnippetsNotice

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

// MARK: - Sheets for renders

/// The Snippets sheets on their own, for renders: a sheet cannot be drawn into an image while presented.
public enum SnippetSheetPreview {
    /// The add and edit sheet with `draft` filled in and the preview saying `tryMode`'s phrase.
    @MainActor
    public static func editor(draft: SnippetEditorDraft, snippets: [Snippet], now: Date,
                              tryMode: SnippetTryMode = .onItsOwn, tryText: String = "") -> some View {
        SnippetEditorSheet(draft: draft, snippets: snippets, now: now, tryMode: tryMode, tryText: tryText,
                           onSave: { _ in nil }, onDelete: draft.isNew ? nil : { _ in })
    }

    /// The import review sheet, with `replacing` conflicts switched to the imported text.
    @MainActor
    public static func importReview(_ review: SnippetImportReview, replacing: Set<Snippet.ID> = []) -> some View {
        SnippetImportSheet(review: review, chosenReplace: replacing) { _ in }
    }
}
