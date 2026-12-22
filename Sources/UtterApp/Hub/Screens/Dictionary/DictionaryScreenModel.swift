import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers
import UtterCore
import UtterUI

/// The Dictionary screen's state and every write it makes. Words come from `LexiconStore`, suggestions from
/// `CorrectionMiner` over `HistoryStore.learningSamples`, decisions go to `LearnedStore` (SPEC 9.6, 9.8, 9.11).
/// Each edit starts from the store's live snapshot, so use counts recorded meanwhile are kept.
@MainActor
@Observable
final class DictionaryScreenModel {
    var entries: [DictionaryEntry] = []
    var suggestions: [LearnSuggestion] = []
    var teachState: TeachUtterState = .loading
    var dismissed = 0
    var fixes: Int?
    var problem: String?
    var wisprFlowFound = false
    var notice: DictionaryNotice?
    var importReview: DictionaryImportReview?
    var now = Date()

    /// The file panel: open while set, narrowed to its kind (nil takes any dictionary file).
    var fileImport: FileImportRequest?
    /// The save panel: open while set.
    var export: ExportRequest?

    struct FileImportRequest: Equatable {
        var kind: DictionaryFileKind?

        var contentTypes: [UTType] {
            switch kind {
            case .csv: [.commaSeparatedText]
            case .json: [.json]
            case .text: [.plainText]
            case nil: [.commaSeparatedText, .json, .plainText, .text]
            }
        }
    }

    struct ExportRequest {
        var kind: DictionaryFileKind
        var document: DictionaryExportDocument
    }

    @ObservationIgnored let learned = LearnedStore()
    @ObservationIgnored private var noticeTask: Task<Void, Never>?

    /// The source of a taught suggestion: `learned` where this build has it, else Fix in History.
    static let teachSource = DictionaryEntry.Source(rawValue: "learned") ?? .historyFix

    var data: DictionaryPageData {
        DictionaryPageData(now: now, entries: entries, suggestions: suggestions, teachState: teachState,
                           dismissedSuggestions: dismissed, dictionaryFixes: fixes, problem: problem,
                           wisprFlowFound: wisprFlowFound, notice: notice)
    }

    // MARK: Loading

    /// The words and the file state, read from memory at once.
    func reloadEntries(_ context: HubContext) {
        let lexicon = context.lexicon
        let snapshot = lexicon.snapshot.entries
        if snapshot != entries { entries = snapshot }
        let name = lexicon.dictionaryURL.lastPathComponent
        let fileProblem = lexicon.problem?.split(separator: "\n").first { $0.hasPrefix(name) }.map(String.init)
        if fileProblem != problem { problem = fileProblem }
        let found = FileManager.default.fileExists(atPath: LexiconImport.wisprFlowDatabase.path)
        if found != wisprFlowFound { wisprFlowFound = found }
    }

    /// Everything: the words now, then the suggestions and the fix count, which read history.
    func reload(_ context: HubContext) async {
        now = Date()
        reloadEntries(context)
        let settings = context.settings.settings
        if settings.textRetention == .none {
            teachState = .needsSavedText
            suggestions = []
        } else if !settings.suggestSpellingsEnabled {
            // Settings > Privacy turned suggestions off: saved takes are not read for them
            teachState = .ready
            suggestions = []
        } else {
            let found = await TeachUtterSuggestions.load(history: context.history, lexicon: context.lexicon, learned: learned)
            suggestions = found
            teachState = .ready
        }
        dismissed = learned.dismissed.count
        let report = await context.history.insights(range: .allTime, typingWPM: settings.typingWPMForStats, now: now)
        fixes = report.dictionaryFixes
    }

    // MARK: Words

    func save(_ draft: DictionaryWordDraft, context: HubContext) -> String? {
        guard problem == nil else { return "Fix dictionary.json first, so your edits to it are kept." }
        let term = draft.cleanTerm
        let variants = draft.heardAsList
        let saved = mutate(context) { entries in
            let target = draft.entryID.flatMap { id in entries.firstIndex { $0.id == id } }
                ?? (draft.isNew ? entries.firstIndex { $0.term.lowercased() == term.lowercased() } : nil)
            // A spelling, or the word itself, moves here from any other word: the newest fix wins, as with `teach`
            let moving = Set(variants.map { $0.lowercased() } + [term.lowercased()])
            for index in entries.indices where index != target {
                entries[index].heardAs.removeAll { moving.contains($0.lowercased()) }
            }
            if let target {
                entries[target].term = term
                if draft.isNew {
                    entries[target].heardAs += variants
                    entries[target].starred = entries[target].starred || draft.starred
                } else {
                    entries[target].heardAs = variants
                    entries[target].starred = draft.starred
                }
            } else {
                entries.append(DictionaryEntry(term: term, heardAs: variants, starred: draft.starred, source: .manual))
            }
        }
        guard saved else { return "Could not save the dictionary. Check that \(AppIdentity.name)'s folder can be written." }
        show(DictionaryNotice(draft.isNew ? "Added \u{201C}\(term)\u{201D}" : "Saved \u{201C}\(term)\u{201D}"))
        if draft.isNew { context.hub.refresh() }
        return nil
    }

    func setStarred(_ ids: Set<DictionaryEntry.ID>, _ starred: Bool, context: HubContext) {
        guard problem == nil else { return }
        mutate(context) { entries in
            for index in entries.indices where ids.contains(entries[index].id) { entries[index].starred = starred }
        }
    }

    func delete(_ ids: Set<DictionaryEntry.ID>, context: HubContext) {
        guard problem == nil, !ids.isEmpty else { return }
        let removed = entries.filter { ids.contains($0.id) }
        guard mutate(context, { $0.removeAll { ids.contains($0.id) } }) else { return }
        let what = removed.count == 1 ? "\u{201C}\(removed[0].term)\u{201D}" : HubFormat.words(removed.count)
        show(DictionaryNotice("Deleted \(what)"))
        context.hub.refresh()
    }

    func copy(_ words: [String]) {
        guard !words.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(words.joined(separator: "\n"), forType: .string)
    }

    /// Saves the whole list after `change`, starting from the live snapshot. False (with a notice) when the write
    /// fails; the store keeps its previous words then.
    @discardableResult
    private func mutate(_ context: HubContext, _ change: (inout [DictionaryEntry]) -> Void) -> Bool {
        var updated = context.lexicon.snapshot.entries
        change(&updated)
        do {
            try context.lexicon.save(entries: updated)
            reloadEntries(context)
            return true
        } catch {
            show(DictionaryNotice("Could not save the dictionary", tone: .warning))
            return false
        }
    }

    // MARK: Teach Yapnip

    func accept(_ suggestion: LearnSuggestion, context: HubContext) -> Bool {
        guard problem == nil else { return false }
        do {
            try TeachUtter.accept(suggestion, lexicon: context.lexicon, learned: learned, source: Self.teachSource)
        } catch {
            show(DictionaryNotice("Could not save the dictionary", tone: .warning))
            return false
        }
        suggestions.removeAll { $0.id == suggestion.id }
        reloadEntries(context)
        context.hub.refresh()
        return true
    }

    func dismiss(_ suggestion: LearnSuggestion, context: HubContext) {
        do {
            try learned.dismiss(suggestion)
        } catch {
            show(DictionaryNotice("Could not save the choice", tone: .warning))
            return
        }
        withAnimation(.easeInOut(duration: 0.3)) { suggestions.removeAll { $0.id == suggestion.id } }
        dismissed = learned.dismissed.count
        context.hub.refresh()
    }

    func showDismissedAgain(context: HubContext) {
        do {
            try learned.resetDismissed()
            dismissed = 0
            context.hub.refresh()
        } catch {
            show(DictionaryNotice("Could not save the choice", tone: .warning))
        }
    }

    // MARK: Import and export

    func importWisprFlow(context: HubContext) {
        let lexicon = context.lexicon
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try LexiconImport.wisprFlowLexicon() }
            }.value
            switch result {
            case .success(let found):
                // Snippets are offered only while snippets.json can be read, so a hand edit to it is never replaced
                let snippetsName = lexicon.snippetsURL.lastPathComponent
                let snippetsBroken = lexicon.problem?.split(separator: "\n").contains { $0.hasPrefix(snippetsName) } ?? false
                let snippets = snippetsBroken ? [] : LexiconStore.newSnippets(found.snippets, beside: lexicon.snapshot.snippets)
                if found.entries.isEmpty && snippets.isEmpty {
                    show(DictionaryNotice("Wispr Flow has no words to import", tone: .warning))
                } else {
                    importReview = DictionaryImportReview(source: .wisprFlow, imported: found.entries,
                                                          existing: lexicon.snapshot.entries, snippets: snippets)
                }
            case .failure(let error as LexiconImportError) where error == .notFound:
                wisprFlowFound = false
                show(DictionaryNotice("Wispr Flow's dictionary isn't on this Mac", tone: .warning))
            case .failure:
                show(DictionaryNotice("Could not read the Wispr Flow dictionary", tone: .warning))
            }
        }
    }

    func importFile(at url: URL, context: HubContext) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let name = url.lastPathComponent
        let kind: DictionaryFileKind = switch url.pathExtension.lowercased() {
        case "csv": .csv
        case "json": .json
        default: .text
        }
        do {
            let found = try LexiconImport.file(at: url)
            guard !found.isEmpty else {
                show(DictionaryNotice("No words found in \(name)", tone: .warning))
                return
            }
            importReview = DictionaryImportReview(source: .file(name: name, kind: kind), imported: found,
                                                  existing: context.lexicon.snapshot.entries)
        } catch {
            show(DictionaryNotice("Could not read \(name)", tone: .warning))
        }
    }

    func applyImport(_ review: DictionaryImportReview, entries chosen: [DictionaryEntry], snippets: [Snippet],
                     context: HubContext) {
        guard problem == nil else { return }
        let lexicon = context.lexicon
        let before = Set(lexicon.snapshot.entries.map { $0.term.lowercased() })
        do {
            let replaced = try review.replacesStarterWords && lexicon.importReplacingSeed(chosen)
            if !replaced && !chosen.isEmpty { try lexicon.merge(imported: chosen) }
        } catch {
            show(DictionaryNotice("Could not save the dictionary", tone: .warning))
            return
        }
        // The words are saved by now, so a snippet write that fails is reported on its own
        var addedSnippets = 0
        var snippetsError: String?
        if !snippets.isEmpty {
            do {
                addedSnippets = try lexicon.add(snippets: snippets)
            } catch LexiconStoreError.snippetsUnreadable {
                snippetsError = "Fix snippets.json first to add the snippets"
            } catch {
                snippetsError = "Could not save the snippets"
            }
        }
        reloadEntries(context)
        let newWords = chosen.filter { !before.contains($0.term.lowercased()) }.count
        let updated = chosen.count - newWords
        var parts: [String] = []
        if newWords > 0 { parts.append(HubFormat.words(newWords)) }
        if updated > 0 { parts.append("new spellings for \(HubFormat.words(updated))") }
        if addedSnippets > 0 { parts.append(HubFormat.count(addedSnippets, "snippet", "snippets")) }
        let list = parts.count > 1 ? parts.dropLast().joined(separator: ", ") + " and " + (parts.last ?? "") : parts.first ?? ""
        let added = list.isEmpty ? "Nothing new to add" : "Added \(list) from \(review.sourceName)"
        if let snippetsError {
            show(DictionaryNotice(list.isEmpty ? snippetsError : "\(added). \(snippetsError)", tone: .warning))
        } else {
            show(DictionaryNotice(added))
        }
        context.hub.refresh()
    }

    func export(_ kind: DictionaryFileKind, context: HubContext) {
        do {
            let data = try DictionaryExport.data(context.lexicon.snapshot.entries, as: kind)
            export = ExportRequest(kind: kind, document: DictionaryExportDocument(data: data))
        } catch {
            show(DictionaryNotice("Could not export the dictionary", tone: .warning))
        }
    }

    func exportFinished(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url): show(DictionaryNotice("Exported to \(url.lastPathComponent)"))
        case .failure(let error as CocoaError) where error.code == .userCancelled: break
        case .failure: show(DictionaryNotice("Could not export the dictionary", tone: .warning))
        }
        export = nil
    }

    func revealInFinder(context: HubContext) {
        NSWorkspace.shared.activateFileViewerSelecting([context.lexicon.dictionaryURL])
    }

    // MARK: Notices

    /// Shows `notice` for 4 s.
    func show(_ notice: DictionaryNotice) {
        self.notice = notice
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, self?.notice?.id == notice.id else { return }
            self?.notice = nil
        }
    }
}

/// An exported dictionary file for the save panel.
struct DictionaryExportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.commaSeparatedText, .json, .plainText] }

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

extension DictionaryFileKind {
    var contentType: UTType {
        switch self {
        case .csv: .commaSeparatedText
        case .json: .json
        case .text: .plainText
        }
    }
}
