import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers
import UtterCore
import UtterUI

/// The Snippets screen's state and every write it makes. Snippets come from `LexiconStore`, the month's uses from
/// `HistoryStore` (DESIGN 13), imports from `SnippetImport` (SPEC 9.6, 9.12). Each edit starts from the store's live
/// snapshot, so use counts recorded meanwhile are kept.
@MainActor
@Observable
final class SnippetsScreenModel {
    var snippets: [Snippet] = []
    var usesThisMonth: Int?
    var problem: String?
    var wisprFlowFound = false
    var notice: SnippetsNotice?
    var flashID: Snippet.ID?
    var importReview: SnippetImportReview?
    var heroDismissed = UserDefaults.standard.bool(forKey: SnippetsScreenModel.heroDismissedKey)
    var now = Date()

    /// The file panel: open while set, narrowed to its kind (nil takes CSV or JSON).
    var fileImport: FileImportRequest?
    /// The save panel: open while set.
    var export: SnippetsExportDocument?

    struct FileImportRequest: Equatable {
        var kind: SnippetsFileKind?

        var contentTypes: [UTType] {
            switch kind {
            case .csv: [.commaSeparatedText, .plainText]
            case .json: [.json]
            case nil: [.commaSeparatedText, .json, .plainText]
            }
        }
    }

    /// Whether the Snippets intro is closed; a view preference, so it lives in the app's defaults.
    static let heroDismissedKey = "hub.snippets.heroDismissed"

    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var flashTask: Task<Void, Never>?

    var data: SnippetsPageData {
        SnippetsPageData(now: now, snippets: snippets, usesThisMonth: usesThisMonth, heroDismissed: heroDismissed,
                         wisprFlowFound: wisprFlowFound, problem: problem, notice: notice, flashID: flashID)
    }

    // MARK: Loading

    /// The snippets and the file state, read from memory at once.
    func reloadSnippets(_ context: HubContext) {
        let lexicon = context.lexicon
        let snapshot = lexicon.snapshot.snippets
        if snapshot != snippets { snippets = snapshot }
        let name = lexicon.snippetsURL.lastPathComponent
        let fileProblem = lexicon.problem?.split(separator: "\n").first { $0.hasPrefix(name) }.map(String.init)
        if fileProblem != problem { problem = fileProblem }
        let found = FileManager.default.fileExists(atPath: LexiconImport.wisprFlowDatabase.path)
        if found != wisprFlowFound { wisprFlowFound = found }
    }

    /// Everything: the snippets now, then the uses since the first of the local month, which read history.
    func reload(_ context: HubContext) async {
        now = Date()
        reloadSnippets(context)
        let today = LocalDay.today(now: now)
        let report = await context.history.insights(range: .days(today.day),
                                                    typingWPM: context.settings.settings.typingWPMForStats, now: now)
        usesThisMonth = report.snippetUses
    }

    // MARK: Snippets

    func save(_ draft: SnippetEditorDraft, context: HubContext) -> String? {
        guard problem == nil else { return "Fix snippets.json first, so your edits to it are kept." }
        let trigger = draft.cleanTrigger
        var savedID = draft.snippetID
        let saved = mutate(context) { snippets in
            if let id = draft.snippetID, let index = snippets.firstIndex(where: { $0.id == id }) {
                snippets[index].trigger = trigger
                snippets[index].expansion = draft.expansion
            } else {
                let snippet = Snippet(trigger: trigger, expansion: draft.expansion)
                savedID = snippet.id
                snippets.append(snippet)
            }
        }
        guard saved else { return "Could not save the snippets. Check that \(AppIdentity.name)'s folder can be written." }
        let quoted = "\u{201C}\(trigger)\u{201D}"
        show(SnippetsNotice(draft.isNew ? "Added \(quoted)" : "Saved \(quoted)"))
        if draft.isNew {
            flash(savedID)
            context.hub.refresh()
        }
        return nil
    }

    /// A starter, added in one click.
    func add(_ snippet: Snippet, context: HubContext) {
        guard problem == nil else { return }
        let key = SnippetImport.triggerKey(snippet.trigger)
        if let existing = context.lexicon.snapshot.snippets.first(where: { SnippetImport.triggerKey($0.trigger) == key }) {
            show(SnippetsNotice("\u{201C}\(existing.trigger)\u{201D} is already a trigger"))
            flash(existing.id)
            return
        }
        guard mutate(context, { $0.append(snippet) }) else { return }
        show(SnippetsNotice("Added \u{201C}\(snippet.trigger)\u{201D}"))
        flash(snippet.id)
        context.hub.refresh()
    }

    func delete(_ ids: Set<Snippet.ID>, context: HubContext) {
        guard problem == nil, !ids.isEmpty else { return }
        let removed = snippets.filter { ids.contains($0.id) }
        guard mutate(context, { $0.removeAll { ids.contains($0.id) } }) else { return }
        let what = removed.count == 1 ? "\u{201C}\(removed[0].trigger)\u{201D}" : HubFormat.count(removed.count, "snippet", "snippets")
        show(SnippetsNotice("Deleted \(what)"))
        context.hub.refresh()
    }

    func copy(_ chosen: [Snippet]) {
        guard !chosen.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(chosen.map(\.expansion).joined(separator: "\n\n"), forType: .string)
    }

    /// Saves the whole list after `change`, starting from the live snapshot. False (with a notice) when the write
    /// fails; the store keeps its previous snippets then.
    @discardableResult
    private func mutate(_ context: HubContext, _ change: (inout [Snippet]) -> Void) -> Bool {
        var updated = context.lexicon.snapshot.snippets
        change(&updated)
        do {
            try context.lexicon.save(snippets: updated)
            reloadSnippets(context)
            return true
        } catch {
            show(SnippetsNotice("Could not save the snippets", tone: .warning))
            return false
        }
    }

    func setHeroDismissed(_ dismissed: Bool) {
        heroDismissed = dismissed
        UserDefaults.standard.set(dismissed, forKey: Self.heroDismissedKey)
    }

    // MARK: Import and export

    func importWisprFlow(context: HubContext) {
        let current = context.lexicon.snapshot.snippets
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try SnippetImport.wisprFlow() }
            }.value
            switch result {
            case .success(let batch):
                review(batch, source: .wisprFlow, current: current, emptyMessage: "Wispr Flow has no snippets to import")
            case .failure(let error as LexiconImportError) where error == .notFound:
                wisprFlowFound = false
                show(SnippetsNotice("Wispr Flow isn't on this Mac", tone: .warning))
            case .failure:
                show(SnippetsNotice("Could not read Wispr Flow's snippets", tone: .warning))
            }
        }
    }

    func importFile(at url: URL, context: HubContext) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let name = url.lastPathComponent
        let kind: SnippetsFileKind = url.pathExtension.lowercased() == "json" ? .json : .csv
        do {
            let batch = try SnippetImport.file(at: url)
            review(batch, source: .file(name: name, kind: kind), current: context.lexicon.snapshot.snippets,
                   emptyMessage: "No snippets found in \(name)")
        } catch {
            show(SnippetsNotice("Could not read \(name)", tone: .warning))
        }
    }

    /// Opens the review sheet, or says why there is nothing to review.
    private func review(_ batch: SnippetImport.Batch, source: SnippetImportReview.Source, current: [Snippet],
                        emptyMessage: String) {
        let plan = SnippetImport.plan(batch, into: current)
        if batch.snippets.isEmpty {
            show(SnippetsNotice(emptyMessage, tone: .warning))
        } else if plan.isEmpty {
            show(SnippetsNotice(plan.unchanged.count == 1 ? "You already have that snippet"
                                : "You already have all \(plan.unchanged.count.formatted()) of these snippets"))
        } else {
            importReview = SnippetImportReview(source: source, plan: plan)
        }
    }

    /// Adds the new snippets and replaces the chosen texts. The choice is planned again against the live list,
    /// so a snippet added meanwhile is never duplicated.
    func applyImport(_ review: SnippetImportReview, choice: SnippetImportChoice, context: HubContext) {
        guard problem == nil, !choice.isEmpty else { return }
        let lexicon = context.lexicon
        let live = lexicon.snapshot.snippets
        let replaceKeys = Set(choice.replacing.map { SnippetImport.triggerKey($0.existing.trigger) })
        var plan = SnippetImport.plan(SnippetImport.Batch(snippets: choice.new + choice.replacing.map(\.imported)), into: live)
        plan.conflicts = plan.conflicts.filter { replaceKeys.contains(SnippetImport.triggerKey($0.existing.trigger)) }
        let updated = SnippetImport.apply(plan, to: live, duplicates: .replaceExisting)
        do {
            try lexicon.save(snippets: updated)
        } catch {
            show(SnippetsNotice("Could not save the snippets", tone: .warning))
            return
        }
        reloadSnippets(context)
        var parts: [String] = []
        if !plan.new.isEmpty { parts.append(HubFormat.count(plan.new.count, "snippet", "snippets")) }
        if !plan.conflicts.isEmpty { parts.append("new text for \(plan.conflicts.count.formatted())") }
        let added = Set(updated.map(\.id)).subtracting(live.map(\.id))
        show(SnippetsNotice(parts.isEmpty ? "Nothing new to add"
                            : "Added \(parts.joined(separator: " and ")) from \(review.sourceName)"))
        flash(updated.last { added.contains($0.id) }?.id ?? plan.conflicts.first?.existing.id)
        context.hub.refresh()
    }

    func exportJSON(context: HubContext) {
        do {
            export = SnippetsExportDocument(data: try SnippetImport.exportJSON(context.lexicon.snapshot.snippets))
        } catch {
            show(SnippetsNotice("Could not export the snippets", tone: .warning))
        }
    }

    func exportFinished(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url): show(SnippetsNotice("Exported to \(url.lastPathComponent)"))
        case .failure(let error as CocoaError) where error.code == .userCancelled: break
        case .failure: show(SnippetsNotice("Could not export the snippets", tone: .warning))
        }
        export = nil
    }

    func revealInFinder(context: HubContext) {
        NSWorkspace.shared.activateFileViewerSelecting([context.lexicon.snippetsURL])
    }

    // MARK: Notices

    /// Shows `notice` for 4 s.
    func show(_ notice: SnippetsNotice) {
        self.notice = notice
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, self?.notice?.id == notice.id else { return }
            self?.notice = nil
        }
    }

    /// Selects `id`, scrolls to it and flashes it once.
    private func flash(_ id: Snippet.ID?) {
        guard let id else { return }
        flashID = id
        flashTask?.cancel()
        flashTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled, self?.flashID == id else { return }
            self?.flashID = nil
        }
    }
}

/// An exported snippets.json for the save panel.
struct SnippetsExportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }

    var data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
