import AppKit
import Observation
import UtterCore
import UtterUI

/// History's data: the newest takes as column-only summaries (whole days, a few thousand rows at a time), the
/// filter and search over them, the selected take's record, deep-link reveals and the player. Store reads run
/// on the `HistoryStore` actor and the filtering off the main actor; the page gets one `HistoryPageData`.
@MainActor
@Observable
final class HistoryScreenModel {
    private(set) var data = HistoryPageData()
    private(set) var loaded = false
    var filter = HistoryFilter() {
        didSet { if filter != oldValue { scheduleFilter() } }
    }
    var selection: TakeID? {
        didSet { if selection != oldValue { loadDetail() } }
    }
    let player = HistoryPlayer()

    /// Rows loaded per step; the list asks for the next step when it reaches its end.
    static let pageSize = 3_000
    /// Text matches the store returns for one search.
    static let searchLimit = 2_000

    @ObservationIgnored private var context: HubContext?
    @ObservationIgnored private var rows: [TakeSummary] = []
    @ObservationIgnored private var visible: [TakeSummary] = []
    @ObservationIgnored private var index = HistorySearchIndex()
    @ObservationIgnored private var query = ""
    @ObservationIgnored private var textMatches: Set<TakeID> = []
    @ObservationIgnored private var limit = HistoryScreenModel.pageSize
    @ObservationIgnored private var canLoadMore = false
    @ObservationIgnored private var loadingMore = false
    @ObservationIgnored private var totals = HistoryTotals()
    @ObservationIgnored private var detail: HistoryDetailData?
    @ObservationIgnored private var reveal: HistoryReveal?
    @ObservationIgnored private var missingTake = false
    @ObservationIgnored private var sections: [HistoryDaySection] = []
    @ObservationIgnored private var scopes: [HistoryScopeOption] = []
    @ObservationIgnored private var apps: [HistoryScopeOption] = []
    @ObservationIgnored private var styles: [HistoryScopeOption] = []
    @ObservationIgnored private var filterTask: Task<Void, Never>?
    /// Counts filter runs; only the newest run writes its result, whichever finishes last.
    @ObservationIgnored private var filterGeneration = 0
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var detailTask: Task<Void, Never>?

    func attach(_ context: HubContext) {
        self.context = context
    }

    // MARK: Loading

    /// Reads the newest rows again (a take finished, a row changed), keeping the selection and the filter.
    func reload() async {
        guard let history = context?.history else { return }
        let limit = self.limit
        var fetched = await history.summaries(limit: limit + 1)
        let more = fetched.count > limit
        if more {
            fetched.removeLast()
            // The oldest loaded day comes whole, so its header counts every take of the day
            if let oldest = fetched.last?.day {
                fetched.removeAll { $0.day == oldest }
                fetched += await history.summaries(day: oldest, limit: 100_000)
            }
        }
        if more {
            // Older takes are not loaded: count them in the store; the word total is read again only when the
            // take count moved
            let takes = await history.count(statuses: [.inserted, .copied, .noSpeech])
            if takes != totals.takes || totals.words == 0 {
                totals = HistoryTotals(takes: takes, words: await history.insights(range: .allTime).words)
            }
        } else {
            totals = HistoryTotals(fetched)
        }
        rows = fetched
        canLoadMore = more
        if !query.isEmpty {
            textMatches = Set(await history.matchingIDs(search: query, limit: Self.searchLimit))
        }
        let today = LocalDay.today()
        index = await Task.detached(priority: .userInitiated) { HistorySearchIndex(fetched, today: today) }.value
        loaded = true
        let selected = selection
        await applyFilter()
        // The row may have changed (Clean again, a retry): read it again unless the selection moved anyway
        if let selected, selection == selected { refreshDetail() }
    }

    func loadMore() {
        guard canLoadMore, !loadingMore else { return }
        loadingMore = true
        limit += Self.pageSize
        Task {
            await reload()
            loadingMore = false
        }
    }

    // MARK: Filter and search

    /// The toolbar search changed: filter the loaded rows at once, then ask the store for full-text matches.
    func setQuery(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text != query else { return }
        query = text
        // Matches of the previous text no longer apply; the store's matches for this one follow
        textMatches = []
        searchTask?.cancel()
        guard !text.isEmpty, let history = context?.history else {
            scheduleFilter()
            return
        }
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            let found = await history.matchingIDs(search: text, limit: Self.searchLimit)
            guard !Task.isCancelled, text == query else { return }
            textMatches = Set(found)
            await applyFilter()
        }
        scheduleFilter()
    }

    func clearSearch() {
        context?.hub.searchTexts[.history] = nil
        setQuery("")
        filter = HistoryFilter()
    }

    private func scheduleFilter() {
        filterTask?.cancel()
        filterTask = Task { await applyFilter() }
    }

    private func applyFilter() async {
        // A run cancelled before it starts must not outrank the one that replaced it
        guard !Task.isCancelled else { return }
        filterGeneration += 1
        let generation = filterGeneration
        let rows = rows, filter = filter, index = index, matches = textMatches
        let tokens = HistorySearchIndex.tokens(query)
        let today = LocalDay.today()
        let result = await Task.detached(priority: .userInitiated) {
            let visible = rows.filter {
                filter.matches($0) && (tokens.isEmpty || matches.contains($0.id) || index.matches($0.id, tokens: tokens))
            }
            return (visible, HistoryList.sections(visible, today: today), HistoryList.scopes(rows, selected: filter.scope),
                    HistoryList.appOptions(rows), HistoryList.styleOptions(rows))
        }.value
        guard !Task.isCancelled, generation == filterGeneration else { return }
        (visible, sections, scopes, apps, styles) = result
        if selection == nil || !visible.contains(where: { $0.id == selection }) {
            selection = visible.first?.id
        }
        publish()
    }

    // MARK: Selection and detail

    private func loadDetail() {
        reveal = nil
        refreshDetail()
    }

    private func refreshDetail() {
        detailTask?.cancel()
        guard let id = selection, let context else {
            detail = nil
            player.clear()
            publish()
            return
        }
        let history = context.history
        let row = rows.first { $0.id == id }
        let words = row?.words
        let rawWords = row?.counts?.rawWords
        let terms = HistoryDiff.dictionaryKeys(context.lexicon.snapshot.entries.map(\.term))
        detailTask = Task {
            guard let record = await history.record(id: id), !Task.isCancelled, selection == id else { return }
            let audio = DictationCoordinator.audioURL(for: record)
            let today = LocalDay.today()
            let made = await Task.detached(priority: .userInitiated) {
                HistoryDetailData(record: record, words: words, rawWords: rawWords, hasAudio: audio != nil,
                                  dictionaryTerms: terms, today: today)
            }.value
            guard !Task.isCancelled, selection == id else { return }
            detail = made
            player.load(id, url: audio, duration: record.audioSeconds)
            publish()
        }
    }

    // MARK: Deep links

    /// Selects `id`, loading older rows and clearing the filter and search when they would hide it, then asks the
    /// list to scroll it to the centre and flash it. A take that is gone shows a banner.
    func reveal(_ id: TakeID) async {
        guard let history = context?.history else { return }
        missingTake = false
        if !rows.contains(where: { $0.id == id }) {
            guard let position = await history.position(of: id) else {
                missingTake = true
                publish()
                return
            }
            limit = max(limit, position + 1)
            await reload()
        }
        guard rows.contains(where: { $0.id == id }) else {
            missingTake = true
            publish()
            return
        }
        if !visible.contains(where: { $0.id == id }) {
            filterTask?.cancel()
            searchTask?.cancel()
            context?.hub.searchTexts[.history] = nil
            query = ""
            textMatches = []
            filter = HistoryFilter()
            filterTask?.cancel()
            await applyFilter()
        }
        selection = id
        reveal = HistoryReveal(takeID: id)
        publish()
    }

    func revealHandled() {
        guard reveal != nil else { return }
        reveal = nil
        publish()
    }

    // MARK: Actions

    func copySpoken(_ id: TakeID) {
        guard let history = context?.history else { return }
        Task {
            guard let record = await history.record(id: id), let text = record.rawText ?? record.rulesText, !text.isEmpty else {
                NSSound.beep()
                return
            }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }

    func cleanAgain(_ id: TakeID, style: AppStyle?) {
        context?.actions.retry(id, model: nil, style: style)
    }

    func retryFromAudio(_ id: TakeID, model: WhisperModel?) {
        guard let context else { return }
        context.actions.retry(id, model: model ?? context.settings.settings.whisperModel, style: nil)
    }

    func teach(term: String, heardAs: String?) -> String? {
        guard let context else { return "Could not save the dictionary." }
        do {
            try context.lexicon.teach(term: term, heardAs: heardAs, source: .historyFix)
            refreshDetail()
            return nil
        } catch LexiconStoreError.termTooLong {
            return "A dictionary word has 60 characters at most."
        } catch LexiconStoreError.emptyTerm {
            return "Type the right spelling first."
        } catch LexiconStoreError.dictionaryUnreadable {
            return "Fix dictionary.json first, so your edits to it are kept."
        } catch {
            return "Could not save the dictionary."
        }
    }

    /// Deletes the row and its audio, then selects the take below it (or above, at the end of the list).
    func delete(_ id: TakeID) {
        guard let context else { return }
        let history = context.history
        let ids = visible.map(\.id)
        let next = ids.firstIndex(of: id).flatMap { at in
            at + 1 < ids.count ? ids[at + 1] : (at > 0 ? ids[at - 1] : nil)
        }
        if player.state.takeID == id { player.clear() }
        Task {
            let record = await history.record(id: id)
            do {
                try await history.delete(id: id)
            } catch {
                NSSound.beep()
                return
            }
            if let record, let url = DictationCoordinator.audioURL(for: record) {
                AppPaths.deleteAudioFiles(named: [url.lastPathComponent])
            }
            rows.removeAll { $0.id == id }
            if selection == id { selection = next }
            context.hub.refresh()
        }
    }

    func showInFinder(_ id: TakeID) {
        guard let history = context?.history else { return }
        Task {
            guard let record = await history.record(id: id), let url = DictationCoordinator.audioURL(for: record) else { return }
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    // MARK: Page data

    private func publish() {
        guard let context else { return }
        let settings = context.settings.settings
        let entries = context.lexicon.snapshot.entries
        var owners: [String: String] = [:]
        for entry in entries {
            for variant in entry.heardAs where owners[variant.lowercased()] == nil { owners[variant.lowercased()] = entry.term }
        }
        let chord = settings.pasteLastChord
        data = HistoryPageData(
            isFirstRun: loaded && rows.isEmpty && !canLoadMore,
            totals: totals, sections: sections, scopes: scopes, apps: apps, styles: styles, query: query,
            // The last detail stays up until the next one is read, so arrowing through the list never flashes
            detail: selection == nil ? nil : detail, canLoadMore: canLoadMore, reveal: reveal,
            missingTake: missingTake, dictionaryTerms: entries.map(\.term).sorted { $0.localizedCompare($1) == .orderedAscending },
            heardAsOwners: owners, triggerKey: "⌥", triggerSide: context.triggerSide,
            pasteLastKeys: chord.modifiers.symbols.map(String.init) + [KeyChord.keyNames[chord.keyCode] ?? "V"],
            today: LocalDay.today())
    }
}
