import Foundation
import UtterCore

/// Mines Teach Yapnip suggestions (SPEC 9.11) for the Dictionary page and the sidebar badge: the delivered takes
/// of the last 90 days, the dictionary and the decided keys, off the main actor at utility priority. Never during
/// a take: the Hub reloads only after a take settles.
///
/// The last result is kept with what it was mined from, so the page and the badge reloading together mine once.
@MainActor
enum TeachUtterSuggestions {
    static let lookback: TimeInterval = 90 * 86_400

    private struct Inputs: Equatable {
        var newestTake: TakeID?
        var takes: Int
        var entries: [DictionaryEntry]
        var decided: Set<String>
    }

    private static var last: (inputs: Inputs, suggestions: [LearnSuggestion])?

    static func load(history: HistoryStore, lexicon: LexiconStore, learned: LearnedStore,
                     now: Date = Date()) async -> [LearnSuggestion] {
        let decided = await Task.detached(priority: .utility) {
            learned.load()
            return learned.decidedKeys
        }.value
        let samples = await history.learningSamples(since: now.addingTimeInterval(-lookback))
        let entries = lexicon.snapshot.entries
        // Use counts change with every take and do not change what is mined
        let unused = entries.map { entry -> DictionaryEntry in
            var entry = entry
            entry.useCount = 0
            entry.lastUsed = nil
            return entry
        }
        let inputs = Inputs(newestTake: samples.first?.id, takes: samples.count, entries: unused, decided: decided)
        if let last, last.inputs == inputs { return last.suggestions }
        let found = await Task.detached(priority: .utility) {
            CorrectionMiner.suggestions(samples: samples, entries: entries, decided: decided)
        }.value
        last = (inputs, found)
        return found
    }
}
