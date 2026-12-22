import Foundation
import Testing
@testable import UtterCore

/// Teach Yapnip (SPEC 9.11) on synthetic histories with invented words.
@Suite struct CorrectionMinerTests {
    private static let t0 = Date(timeIntervalSince1970: 1_796_000_000)

    private static let entries = [
        DictionaryEntry(term: "Zentrix"), DictionaryEntry(term: "Zentrex"), DictionaryEntry(term: "Quorbel"),
        DictionaryEntry(term: "prod branch"), DictionaryEntry(term: "Borde"),
        DictionaryEntry(term: "Kesselrun", heardAs: ["kessel run"]),
    ]

    /// Everyday words for these tests; the app adds its spell checker.
    private static let common: Set<String> = ["board", "broad", "make", "build", "bell", "open", "check", "settings"]

    private static func samples(_ pairs: [(raw: String, final: String)], start: Int = 0) -> [LearnSample] {
        pairs.enumerated().map { offset, pair in
            LearnSample(id: TakeID(), createdAt: t0.addingTimeInterval(Double(start + offset) * 3_600), raw: pair.raw,
                        final: pair.final)
        }
    }

    private static func repeated(_ raw: String, _ final: String, _ times: Int, start: Int = 0) -> [LearnSample] {
        samples(Array(repeating: (raw, final), count: times), start: start)
    }

    private func mine(_ samples: [LearnSample], decided: Set<String> = [],
                      options: CorrectionMiner.Options = .init()) -> [LearnSuggestion] {
        CorrectionMiner.suggestions(samples: samples, entries: Self.entries, decided: decided,
                                    isCommonWord: { Self.common.contains(TextTools.norm($0)) }, options: options)
    }

    @Test func aRepeatedFixOfADictionaryTermIsSuggested() throws {
        let takes = Self.repeated("open the zen tricks dashboard and check it", "Open the Zentrix dashboard and check it.", 2)
        let suggestion = try #require(mine(takes).first)
        #expect(suggestion.heardAs == "zen tricks" && suggestion.term == "Zentrix")
        #expect(suggestion.kind == .newVariant && suggestion.evidence == .cleanupFixed)
        #expect(suggestion.count == 2 && suggestion.fixedCount == 2 && suggestion.lastSeen == takes[1].createdAt)
        #expect(suggestion.exampleTakeIDs == [takes[1].id, takes[0].id])
        #expect(suggestion.id == CorrectionMiner.key(heardAs: "Zen  tricks", term: "ZENTRIX"))
        #expect(mine(Array(takes.prefix(1))).isEmpty)                          // once is not a pattern
        #expect(mine(takes, decided: [suggestion.id]).isEmpty)                  // accepted or dismissed before
    }

    @Test func distinctiveNewTermsAndAcronyms() {
        let takes = Self.repeated("ping the plinth deck service", "Ping the PlinthDeck service.", 2)
            + Self.repeated("the EBI returns a 500 on retry", "The API returns a 500 on retry.", 3, start: 10)
        let found = mine(takes)
        #expect(found.map(\.term) == ["API", "PlinthDeck"])
        #expect(found.allSatisfy { $0.kind == .newTerm && $0.evidence == .cleanupFixed })
        #expect(found.first?.heardAs == "ebi" && found.last?.heardAs == "plinth deck")
    }

    @Test func anEverydayWordBecomesAPhraseOrNothing() {
        // "broad" alone would break "broad strokes"; only the phrase the takes share is suggested.
        let phrase = Self.repeated("merge it into the broad branch today", "Merge it into the prod branch today.", 2)
        #expect(mine(phrase).map { "\($0.heardAs) > \($0.term)" } == ["broad branch > prod branch"])

        let scattered = Self.samples([("check the board config", "Check the Borde config."),
                                      ("open board settings", "Open Borde settings.")])
        #expect(mine(scattered).isEmpty)
        let shared = scattered + Self.samples([("then board settings again", "Then Borde settings again.")], start: 5)
        #expect(mine(shared).map { "\($0.heardAs) > \($0.term)" } == ["board settings > Borde settings"])
    }

    @Test func knownSpellingsGrammarAndRewordingAreIgnored() {
        let known = Self.repeated("restart the kessel run job", "Restart the Kesselrun job.", 3)
        let plural = Self.repeated("restart quorbels now", "Restart Quorbel now.", 3)
        let reworded = Self.repeated("make the button blue", "Build the button blue.", 3)
        let caseOnly = Self.repeated("open zentrix", "Open Zentrix.", 3)
        let numbers = Self.repeated("retry three times", "Retry 3 times.", 3)
        #expect(mine(known + plural + reworded + caseOnly + numbers).isEmpty)
    }

    @Test func misheardTermsLeftInTheTextNeedThreeTakes() throws {
        let kept = "restart the kwor bell worker before lunch"
        #expect(mine(Self.repeated(kept, kept, 2)).isEmpty)
        let suggestion = try #require(mine(Self.repeated(kept, kept, 3)).first)
        #expect(suggestion.heardAs == "kwor bell" && suggestion.term == "Quorbel")
        #expect(suggestion.evidence == .stillMisheard && suggestion.fixedCount == 0 && suggestion.count == 3)
        // A spelling the dictionary already has is not misheard, nor are words that hold the term itself.
        #expect(mine(Self.repeated("restart Quorbel now", "Restart Quorbel now.", 4)).isEmpty)
        #expect(mine(Self.repeated("check the quorbels page", "Check the quorbels page.", 4)).isEmpty)
        #expect(mine(Self.repeated("open zentrix app logs", "Open zentrix app logs.", 4)).isEmpty)
    }

    @Test func theStrongerOfTwoTermsWinsAndTheListIsCapped() {
        let takes = Self.repeated("open the zen tricks dashboard", "Open the Zentrix dashboard.", 3)
            + Self.repeated("open the zen tricks dashboard", "Open the Zentrex dashboard.", 2, start: 10)
        let found = mine(takes)
        #expect(found.map(\.term) == ["Zentrix"] && found.first?.count == 3)

        var options = CorrectionMiner.Options()
        options.limit = 1
        let many = Self.repeated("ping the plinth deck service", "Ping the PlinthDeck service.", 2)
            + Self.repeated("the EBI returns a 500", "The API returns a 500.", 3, start: 10)
        #expect(mine(many, options: options).map(\.term) == ["API"])
    }

    @Test func thousandSamplesMineQuickly() {
        let filler = "please check the queue worker logs and rename the cache key before the release goes out today"
        var takes = (0..<1_000).map { i in
            LearnSample(id: TakeID(), createdAt: Self.t0.addingTimeInterval(Double(i)), raw: "um so \(filler) \(i)",
                        final: "\(filler.prefix(1).uppercased())\(filler.dropFirst()) \(i).")
        }
        takes += Self.repeated("open the zen tricks dashboard", "Open the Zentrix dashboard.", 2)
        let entries = Self.entries + (0..<40).map { DictionaryEntry(term: "Termo\($0)x") }
        let start = ContinuousClock.now
        let found = CorrectionMiner.suggestions(samples: takes, entries: entries, decided: [],
                                                isCommonWord: CommonWords.isCommon)
        #expect(ContinuousClock.now - start < .seconds(5))           // a debug build, often on a busy machine
        #expect(found.map(\.term) == ["Zentrix"])
    }

    @Test func wordTests() {
        #expect(CorrectionMiner.soundsAlike("ebi", "api") && CorrectionMiner.soundsAlike("zentricks", "zentrix"))
        #expect(!CorrectionMiner.soundsAlike("make", "build"))
        #expect(CorrectionMiner.isNewTermShaped("PlinthDeck") && CorrectionMiner.isNewTermShaped("QPI"))
        #expect(CorrectionMiner.isNewTermShaped("Next.js") && CorrectionMiner.isNewTermShaped("plinth Deck"))
        #expect(!CorrectionMiner.isNewTermShaped("Build") && !CorrectionMiner.isNewTermShaped("pull request"))
        #expect(CommonWords.isCommon("Board") && CommonWords.isFunctionWord("the") && !CommonWords.isCommon("zentrix"))
        #expect(CommonWords.isCommon("papers") && CommonWords.isCommon("merged") && CommonWords.isCommon("models"))
        #expect(CommonWords.isCommon("running") && !CommonWords.isCommon("zentrixes"))
        // The miner's byte-level key equals the shared phonetic key.
        for word in ["photograph", "cache", "zentricks", "quorbel", "kworbell", "xenon", "ebi", "api", "cycle",
                     "broadbranch", "prodbranch", "anthropic", "entropic", "q4report", "aaa", "hhw", "bookkeeper"] {
            #expect(TermIndex.key(word) == Phonetic.key(word), "\(word)")
        }
        #expect(TermIndex.key("café") == Phonetic.key("café"))
    }
}

/// `learned.json` and accepting a suggestion (SPEC 9.8, 9.11).
@Suite(.timeLimit(.minutes(1))) struct LearnedStoreTests {
    private let dir = FileManager.default.temporaryDirectory.appending(path: "utter-learned-\(UUID().uuidString)")
    private let t0 = Date(timeIntervalSince1970: 1_796_000_000)

    private func suggestion(_ heard: String, _ term: String) -> LearnSuggestion {
        LearnSuggestion(id: CorrectionMiner.key(heardAs: heard, term: term), heardAs: heard, term: term,
                        kind: .newVariant, evidence: .cleanupFixed, count: 2, fixedCount: 2, lastSeen: t0,
                        exampleTakeIDs: [TakeID()])
    }

    @Test func decisionsPersistAndAreNeverSuggestedAgain() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "learned.json")
        let store = LearnedStore(url: url)
        store.load()
        #expect(store.decidedKeys.isEmpty)
        let zen = suggestion("zen tricks", "Zentrix")
        let broad = suggestion("broad branch", "prod branch")
        try store.accept(zen, at: t0)
        try store.dismiss(broad, at: t0)
        #expect(store.decidedKeys == [zen.id, broad.id])
        let mode = (try FileManager.default.attributesOfItem(atPath: url.path))[.posixPermissions] as? Int
        #expect(mode == 0o600)

        let reloaded = LearnedStore(url: url)
        reloaded.load()
        #expect(reloaded.accepted == [LearnedStore.Decision(key: zen.id, heardAs: "zen tricks", term: "Zentrix", at: t0)])
        #expect(reloaded.dismissed.map(\.key) == [broad.id])
        // Accepting a dismissed suggestion moves it; "show dismissed again" clears only dismissals.
        try reloaded.accept(broad, at: t0)
        #expect(reloaded.dismissed.isEmpty && reloaded.accepted.count == 2)
        try reloaded.dismiss(suggestion("kwor bell", "Quorbel"))
        try reloaded.resetDismissed()
        #expect(reloaded.dismissed.isEmpty && reloaded.decidedKeys.count == 2)
        try reloaded.deleteAll()
        #expect(reloaded.decidedKeys.isEmpty && !FileManager.default.fileExists(atPath: url.path))
        // A broken file means nothing was decided.
        try Data("{".utf8).write(to: url)
        reloaded.load()
        #expect(reloaded.decidedKeys.isEmpty)
    }

    @Test func acceptingTeachesTheDictionaryFirst() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let lexicon = LexiconStore(dictionaryURL: dir.appending(path: "dictionary.json"),
                                   snippetsURL: dir.appending(path: "snippets.json"))
        try lexicon.save(entries: [DictionaryEntry(term: "Zentrix")])
        let learned = LearnedStore(url: dir.appending(path: "learned.json"))
        let zen = suggestion("zen tricks", "Zentrix")
        try TeachUtter.accept(zen, lexicon: lexicon, learned: learned, at: t0)
        #expect(lexicon.snapshot.entries.first?.heardAs == ["zen tricks"])
        #expect(learned.decidedKeys == [zen.id])

        let tooLong = suggestion("x", String(repeating: "y", count: 61))
        #expect(throws: LexiconStoreError.termTooLong) {
            try TeachUtter.accept(tooLong, lexicon: lexicon, learned: learned)
        }
        #expect(learned.decidedKeys == [zen.id])
    }
}
