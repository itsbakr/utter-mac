import Foundation
import SwiftUI
import UtterCore
import UtterUI

extension RenderFixture {
    /// History from the fixture, read through `HistoryStore.summaries` and `record(id:)` as the app does, with
    /// a sample email selected and its audio paused part way.
    func historyPage() async -> AnyView {
        await historyPage(selecting: selectedTakeID)
    }

    /// The long take with a heard-as fix: the dictionary colour, the pane's scroll fade and the
    /// list starting at the take's day.
    func historyLongProof() async -> AnyView {
        await historyPage(selecting: longTakeID, dictionary: ("Harborlight", "harbor light", "Harborlight"))
    }

    /// A one-word take that skipped cleanup.
    func historyOneWordProof() async -> AnyView {
        await historyPage(selecting: oneWordTakeID, progress: 0.6)
    }

    /// A search: "export" finds takes by their words; the matched word starts are drawn darker.
    func historySearchProof() async -> AnyView {
        await historyPage(selecting: selectedTakeID, query: "export")
    }

    /// History before the first take (DESIGN 10.6).
    func historyEmptyPage() -> AnyView {
        let data = HistoryPageData(isFirstRun: true, today: today)
        return AnyView(HistoryPage(data: data, selection: .constant(nil), filter: .constant(HistoryFilter()),
                                   playback: HistoryPlaybackState(), search: historySearch()))
    }

    /// The page with `id` selected. `dictionary` swaps a word of the take for a misheard spelling and a
    /// dictionary word, so the dictionary diff colour shows; `query` searches as the toolbar field would.
    func historyPage(selecting id: TakeID, progress: Double = 0.38, query: String = "",
                     dictionary: (word: String, heard: String, term: String)? = nil) async -> AnyView {
        let rows = await store.summaries(limit: 5_000)
        let index = HistorySearchIndex(rows, today: today, calendar: calendar)
        let tokens = HistorySearchIndex.tokens(query)
        let visible = rows.filter { tokens.isEmpty || index.matches($0.id, tokens: tokens) }
        var detail: HistoryDetailData?
        var playback = HistoryPlaybackState()
        if var record = await store.record(id: id) {
            var terms: [String] = []
            if let dictionary {
                record.finalText = record.finalText.map { Self.replacingFirst(dictionary.word, with: dictionary.term, in: $0) }
                record.rawText = record.rawText.map { Self.replacingFirst(dictionary.word, with: dictionary.heard, in: $0) }
                terms = [dictionary.term]
            }
            detail = HistoryDetailData(record: record, words: rows.first { $0.id == id }?.words, hasAudio: true,
                                       dictionaryTerms: HistoryDiff.dictionaryKeys(terms), today: today, calendar: calendar)
            playback = HistoryPlaybackState(takeID: id, isAvailable: true, position: record.audioSeconds * progress,
                                            duration: record.audioSeconds, waveform: Self.levels(seed: Int(id.uuid.15), count: 160))
        }
        let data = HistoryPageData(
            totals: HistoryTotals(rows), sections: HistoryList.sections(visible, today: today, calendar: calendar),
            scopes: HistoryList.scopes(rows), apps: HistoryList.appOptions(rows), styles: HistoryList.styleOptions(rows),
            query: query, detail: detail, dictionaryTerms: ["Harborlight"], today: today)
        return AnyView(HistoryPage(data: data, selection: .constant(id), filter: .constant(HistoryFilter()),
                                   playback: playback, search: historySearch(query)))
    }

    private func historySearch(_ query: String = "") -> HubPageSearch {
        HubPageSearch(text: .constant(query), prompt: HubSection.history.searchPrompt ?? "Search")
    }

    /// Speech-like loudness from three overlapping waves. Synthetic: the app measures the kept audio.
    static func levels(seed: Int, count: Int) -> [Double] {
        (0..<count).map { i in
            let x = Double(i) * 0.45 + Double(seed % 5)
            return 0.22 + 0.78 * abs(sin(x * 0.37) * 0.55 + sin(x * 0.11 + 1.3) * 0.35 + sin(x * 1.7) * 0.10)
        }
    }

    static func replacingFirst(_ word: String, with replacement: String, in text: String) -> String {
        guard let range = text.range(of: word) else { return text }
        return text.replacingCharacters(in: range, with: replacement)
    }
}
