import Foundation
import Testing
import UtterCore
@testable import UtterUI

/// The Dictionary page's value logic: filters, counts, sort and search, the copy, the add and edit checks, the
/// import review and the export files. Words are invented. The views are checked by yapnip-render.
@Suite struct DictionaryPageTests {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles") ?? .gmt
        return calendar
    }()

    /// Mon 30 Nov 2026, 3:52 PM in California.
    static let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 15, minute: 52)) ?? Date()

    static func daysAgo(_ days: Int, hour: Int = 10) -> Date {
        let day = calendar.date(byAdding: .day, value: -days, to: calendar.startOfDay(for: now)) ?? now
        return calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day) ?? day
    }

    static func entry(_ term: String, heardAs: [String] = [], starred: Bool = false, uses: Int = 0, lastUsed: Int? = nil,
                      added: Int = 40, source: DictionaryEntry.Source = .manual) -> DictionaryEntry {
        DictionaryEntry(term: term, heardAs: heardAs, starred: starred, useCount: uses, lastUsed: lastUsed.map { daysAgo($0) },
                        source: source, createdAt: daysAgo(added))
    }

    static let words: [DictionaryEntry] = [
        entry("Zentrix", heardAs: ["zen tricks", "zentricks"], starred: true, uses: 12, lastUsed: 0),
        entry("Quorbel", heardAs: ["core bell"], uses: 12, lastUsed: 3, added: 2),
        entry("plinth deck", uses: 4, lastUsed: 1, added: 6),
        entry("Velmint", starred: true, uses: 0, added: 7),
        entry("Ondovane", heardAs: ["on the vane"], uses: 1, lastUsed: 40, added: 0),
    ]

    // MARK: Counts, filters, sort, search

    @Test func countsMatchTheFiltersAndTheWeekIsTheLastSevenLocalDays() {
        let counts = DictionaryList.counts(Self.words, now: Self.now, calendar: Self.calendar)
        #expect(counts == DictionaryCounts(words: 5, starred: 2, withHeardAs: 3, spellings: 4, addedThisWeek: 3))
        for filter in DictionaryFilter.allCases {
            let rows = DictionaryList.rows(Self.words, filter: filter, sort: .mostUsed, query: "", now: Self.now,
                                           calendar: Self.calendar)
            #expect(rows.count == counts.count(filter))
        }
        // Added 7 days ago is outside the week; 6 days ago is inside
        #expect(!DictionaryList.isAddedThisWeek(Self.words[3], now: Self.now, calendar: Self.calendar))
        #expect(DictionaryList.isAddedThisWeek(Self.words[2], now: Self.now, calendar: Self.calendar))
    }

    @Test func mostUsedBreaksTiesByStarThenRecency() {
        let rows = DictionaryList.rows(Self.words, filter: .all, sort: .mostUsed, query: "", now: Self.now, calendar: Self.calendar)
        #expect(rows.map(\.term) == ["Zentrix", "Quorbel", "plinth deck", "Ondovane", "Velmint"])
    }

    @Test func otherSortOrders() {
        func terms(_ sort: DictionarySort) -> [String] {
            DictionaryList.rows(Self.words, filter: .all, sort: sort, query: "", now: Self.now, calendar: Self.calendar).map(\.term)
        }
        #expect(terms(.recentlyUsed) == ["Zentrix", "plinth deck", "Quorbel", "Ondovane", "Velmint"])
        #expect(terms(.alphabetical) == ["Ondovane", "plinth deck", "Quorbel", "Velmint", "Zentrix"])
        #expect(terms(.newest) == ["Ondovane", "Quorbel", "plinth deck", "Velmint", "Zentrix"])
    }

    @Test func searchMatchesWordsAndHeardAsSpellingsIgnoringCaseAndAccents() {
        func terms(_ query: String) -> [String] {
            DictionaryList.rows(Self.words, filter: .all, sort: .alphabetical, query: query, now: Self.now,
                                calendar: Self.calendar).map(\.term)
        }
        #expect(terms("ZEN") == ["Zentrix"])
        #expect(terms("core") == ["Quorbel"])
        #expect(terms("plínth") == ["plinth deck"])
        #expect(terms("  ") == ["Ondovane", "plinth deck", "Quorbel", "Velmint", "Zentrix"])
        #expect(terms("nothing like it").isEmpty)
    }

    @Test func shiftClickSelectsTheRangeInListOrder() {
        let rows = DictionaryList.rows(Self.words, filter: .all, sort: .alphabetical, query: "", now: Self.now, calendar: Self.calendar)
        let range = DictionaryList.range(from: rows[3].id, to: rows[1].id, in: rows)
        #expect(range == Set(rows[1...3].map(\.id)))
        #expect(DictionaryList.range(from: nil, to: rows[2].id, in: rows) == [rows[2].id])
        #expect(DictionaryList.range(from: rows[0].id, to: UUID(), in: rows).isEmpty)
    }

    @Test func deleteStarAndTheRowMenuActOnlyOnShownRows() {
        let all = DictionaryList.rows(Self.words, filter: .all, sort: .alphabetical, query: "", now: Self.now, calendar: Self.calendar)
        let shown = DictionaryList.rows(Self.words, filter: .all, sort: .alphabetical, query: "zen", now: Self.now,
                                        calendar: Self.calendar)
        let zentrix = Self.words[0].id
        #expect(shown.map(\.id) == [zentrix])
        let selection: Set = [zentrix, Self.words[1].id, Self.words[3].id]

        // A search hides two of the three selected words: Delete and the menu leave them alone
        #expect(DictionaryList.targets(selection, in: shown) == [zentrix])
        #expect(DictionaryList.targets(selection, row: zentrix, in: shown) == [zentrix])
        // With every row shown the menu acts on the whole selection, or on an unselected row alone
        #expect(DictionaryList.targets(selection, in: all) == selection)
        #expect(DictionaryList.targets(selection, row: zentrix, in: all) == selection)
        #expect(DictionaryList.targets(selection, row: Self.words[2].id, in: all) == [Self.words[2].id])
    }

    // MARK: Copy

    @Test func subtitleSpellsOutUnits() {
        #expect(DictionaryText.subtitle(DictionaryCounts(words: 147, spellings: 14)) == "147 words · 14 heard-as spellings")
        #expect(DictionaryText.subtitle(DictionaryCounts(words: 1, spellings: 1)) == "1 word · 1 heard-as spelling")
        #expect(DictionaryText.subtitle(DictionaryCounts(words: 3)) == "3 words")
        #expect(DictionaryText.subtitle(DictionaryCounts()) == "Words Yapnip spells your way")
    }

    @Test func lastUsedReadsInLocalDays() {
        func text(_ date: Date?) -> String { DictionaryText.lastUsed(date, now: Self.now, calendar: Self.calendar) }
        #expect(text(nil) == "Never")
        #expect(text(Self.daysAgo(0, hour: 1)) == "Today")
        #expect(text(Self.daysAgo(1, hour: 23)) == "Yesterday")
        #expect(text(Self.daysAgo(9)) == "9 days ago")
        #expect(text(Self.daysAgo(30)) == "30 days ago")
        #expect(!text(Self.daysAgo(45)).contains("ago"))
    }

    @Test func sourcesHaveLabelsAndToneFamilies() {
        #expect(DictionaryText.sourceLabel(.seed) == "Starter")
        #expect(DictionaryText.sourceLabel(.csvImport) == "Import")
        #expect(DictionaryText.sourceLabel(.wisprImport) == "Wispr Flow")
        #expect(DictionaryText.sourceLabel(.historyFix) == "Fix in History")
        #expect(DictionaryText.sourceLabel(.manual) == "Manual")
        #expect(DictionaryText.sourceTone(.seed) == .starter)
        #expect(DictionaryText.sourceTone(.wisprImport) == .imported)
        #expect(DictionaryText.sourceTone(.historyFix) == .fixed)
        #expect(DictionaryText.sourceTone(.manual) == .manual)
    }

    @Test func rowReadsAsOneSentenceForVoiceOver() {
        let spoken = DictionaryText.spoken(Self.words[0], now: Self.now)
        #expect(spoken == "Zentrix, heard as zen tricks, zentricks, starred, 12 uses, last used today, from Manual")
        #expect(DictionaryText.spoken(Self.words[3], now: Self.now) == "Velmint, starred, not used yet, from Manual")
    }

    static func suggestion(kind: LearnSuggestion.Kind = .newVariant, evidence: LearnSuggestion.Evidence = .cleanupFixed,
                           count: Int = 3, fixed: Int = 3) -> LearnSuggestion {
        LearnSuggestion(id: CorrectionMiner.key(heardAs: "zen tricks", term: "Zentrix"), heardAs: "zen tricks", term: "Zentrix",
                        kind: kind, evidence: evidence, count: count, fixedCount: fixed, lastSeen: now,
                        exampleTakeIDs: [UUID()])
    }

    @Test func suggestionCopyNamesItsEvidence() {
        let fixed = Self.suggestion()
        #expect(DictionaryText.headline(fixed) == "\u{201C}zen tricks\u{201D} keeps turning into \u{201C}Zentrix\u{201D}")
        #expect(DictionaryText.message(fixed, short: true) == "Whisper heard \u{201C}zen tricks\u{201D} in 3 takes and cleanup fixed it each time.")
        #expect(DictionaryText.message(fixed).hasPrefix(DictionaryText.message(fixed, short: true) + " "))
        #expect(DictionaryText.acceptTitle(fixed) == "Add spelling")
        #expect(DictionaryText.evidenceChip(fixed).text == "Cleanup fixed it 3 times")
        #expect(DictionaryText.takesLink(fixed) == "See the 3 takes")

        let partly = Self.suggestion(kind: .newTerm, count: 3, fixed: 1)
        #expect(DictionaryText.acceptTitle(partly) == "Add word")
        #expect(DictionaryText.message(partly, short: true).hasSuffix("cleanup fixed it once."))
        #expect(DictionaryText.evidenceChip(partly).text == "Cleanup fixed it once")

        let misheard = Self.suggestion(evidence: .stillMisheard, count: 4, fixed: 0)
        #expect(DictionaryText.headline(misheard) == "\u{201C}zen tricks\u{201D} may be \u{201C}Zentrix\u{201D}")
        #expect(DictionaryText.evidenceChip(misheard).text == "Left as heard in 4 takes")
    }

    // MARK: Add and edit

    @Test func draftParsesSpellingsWithoutTheWordOrRepeats() {
        let draft = DictionaryWordDraft(term: "  Zen   trix ", heardAs: "zen tricks, Zen Tricks,, zen trix\nzentricks ,")
        #expect(draft.cleanTerm == "Zen trix")
        #expect(draft.heardAsList == ["zen tricks", "zentricks"])
        #expect(DictionaryWordDraft(Self.words[0]).heardAsList == ["zen tricks", "zentricks"])
    }

    @Test func draftIssuesBlockOnlyRealProblems() {
        let common: (String) -> Bool = { ["trees", "tree"].contains($0.lowercased()) }
        #expect(DictionaryWordDraft(term: " ").issues(in: Self.words) == [.emptyTerm])
        #expect(DictionaryWordDraft(term: String(repeating: "x", count: 61)).issues(in: Self.words, isCommonWord: common)
            .contains(.termTooLong))

        // Adding a word that is there merges into it; renaming onto another word is blocked
        let add = DictionaryWordDraft(term: "zentrix", heardAs: "zen trick")
        #expect(add.issues(in: Self.words, isCommonWord: common) == [.mergesInto("Zentrix")])
        var rename = DictionaryWordDraft(Self.words[1])
        rename.term = "Zentrix"
        #expect(rename.issues(in: Self.words, isCommonWord: common) == [.duplicateTerm("Zentrix")])

        // A spelling that is a word blocks; one owned by another word moves; an everyday word warns
        let issues = DictionaryWordDraft(term: "Fenloom", heardAs: "velmint, core bell, trees").issues(in: Self.words, isCommonWord: common)
        #expect(issues == [.heardAsIsWord("velmint"), .movesFrom("core bell", "Quorbel"), .everydayWord("trees")])
        #expect(issues.filter(\.blocksSave) == [.heardAsIsWord("velmint")])
        #expect(issues.allSatisfy { $0.message?.isEmpty == false })

        // Editing a word keeps its own spellings without notes
        #expect(DictionaryWordDraft(Self.words[0]).issues(in: Self.words, isCommonWord: common).isEmpty)

        // A word that is another word's heard-as spelling takes it from that word, as Correct a word does
        #expect(DictionaryWordDraft(term: "Core Bell").issues(in: Self.words, isCommonWord: common)
            == [.movesFrom("Core Bell", "Quorbel")])
        var renamed = DictionaryWordDraft(Self.words[3])
        renamed.term = "zentricks"
        #expect(renamed.issues(in: Self.words, isCommonWord: common) == [.movesFrom("zentricks", "Zentrix")])
    }

    // MARK: Import review

    @Test func importReviewSortsNewUpdatedAndKnownWords() {
        let imported = [
            Self.entry("Tarnquill", heardAs: ["tarn quill"], source: .wisprImport),
            Self.entry("ZENTRIX", heardAs: ["zen tricks", "zen trick"], source: .wisprImport),
            Self.entry("Quorbel", heardAs: ["core bell"], source: .wisprImport),
        ]
        let review = DictionaryImportReview(source: .wisprFlow, imported: imported, existing: Self.words)
        #expect(review.items.map(\.change) == [.new, .addsSpellings(["zen trick"]), .unchanged])
        #expect(review.defaultSelection == Set([imported[0].id, imported[1].id]))
        #expect(review.summary == "3 words: 1 new, 1 adds spellings, 1 already in your dictionary")
        #expect(review.sourceName == "Wispr Flow")
        #expect(!review.replacesStarterWords)
    }

    @Test func importIntoUntouchedStarterWordsReplacesThem() {
        let starters = [Self.entry("Glimdex", source: .seed), Self.entry("Caelmesh", source: .seed)]
        let imported = [Self.entry("Tarnquill", source: .csvImport)]
        #expect(DictionaryImportReview(source: .file(name: "words.csv", kind: .csv), imported: imported, existing: starters)
            .replacesStarterWords)
        var used = starters
        used[0].useCount = 2
        #expect(!DictionaryImportReview(source: .file(name: "words.csv", kind: .csv), imported: imported, existing: used)
            .replacesStarterWords)
        #expect(!DictionaryImportReview(source: .wisprFlow, imported: [], existing: starters).replacesStarterWords)
    }

    // MARK: Export

    @Test func csvExportImportsBackUnchanged() {
        let words = Self.words + [
            Self.entry("Hask, Inc.", heardAs: ["hask ink"]),
            Self.entry("Yarr \"loom\"", heardAs: ["yar loom"]),
            Self.entry("#obermint", heardAs: ["hash obermint"]),
        ]
        let csv = DictionaryExport.csv(words)
        #expect(csv.hasPrefix("term,heard as\n"))
        #expect(csv.contains("Zentrix,zen tricks;zentricks\n"))
        #expect(csv.contains("\"Hask, Inc.\",hask ink\n"))
        let back = LexiconImport.csv(csv)
        #expect(back.map(\.term) == words.map(\.term))
        #expect(back.map(\.heardAs) == words.map(\.heardAs))
    }

    @Test func textAndJSONExportsImportBack() throws {
        let text = DictionaryExport.text(Self.words)
        #expect(LexiconImport.lines(text).map(\.term) == Self.words.map(\.term))
        let json = try DictionaryExport.data(Self.words, as: .json)
        let back = try LexiconImport.json(json)
        #expect(back.map(\.term) == Self.words.map(\.term))
        #expect(back.map(\.starred) == Self.words.map(\.starred))
        #expect(DictionaryExport.fileName(.csv) == "yapnip-dictionary.csv")
        #expect(DictionaryExport.fileName(.text, appName: "Yapnip Dev") == "yapnip dev-dictionary.txt")
    }

    @Test func whisperPromptFigureUsesThePipelinePrompt() {
        let data = DictionaryPageData(now: Self.now, entries: Self.words)
        #expect(data.whisperPromptCharacters == Lexicon(entries: Self.words).whisperPrompt()?.count)
        #expect(data.whisperPromptCharacters <= data.whisperPromptLimit)
        #expect(DictionaryPageData(now: Self.now, entries: []).whisperPromptCharacters == 0)
    }
}
