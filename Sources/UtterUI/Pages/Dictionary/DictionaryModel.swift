import Foundation
import UtterCore

// MARK: - Page data

/// Where the "Yapnip noticed" suggestions stand (DESIGN 8.13, SPEC 9.11).
public enum TeachUtterState: Sendable, Equatable {
    /// Mined from history; the list may be empty.
    case ready
    /// Mining has not finished yet.
    case loading
    /// Text retention keeps no text, so there are no takes to learn from.
    case needsSavedText
}

/// A short message after an action ("Added 30 words from Wispr Flow"), shown at the bottom of the page.
public struct DictionaryNotice: Sendable, Equatable, Identifiable {
    public enum Tone: Sendable, Equatable { case done, warning }

    public var id: UUID
    public var text: String
    public var tone: Tone

    public init(_ text: String, tone: Tone = .done, id: UUID = UUID()) {
        self.id = id
        self.text = text
        self.tone = tone
    }
}

/// Everything the Dictionary page shows (DESIGN 10.4), as values.
public struct DictionaryPageData: Sendable {
    public var now: Date
    public var entries: [DictionaryEntry]
    public var suggestions: [LearnSuggestion]
    public var teachState: TeachUtterState
    /// Suggestions the user dismissed; "Show dismissed suggestions again" appears when there are any.
    public var dismissedSuggestions: Int
    /// Heard-as replacements applied in all takes so far; nil until loaded.
    public var dictionaryFixes: Int?
    /// dictionary.json does not parse: edits are off until it is fixed, so a hand edit is never overwritten.
    public var problem: String?
    /// Wispr Flow's database is on this Mac.
    public var wisprFlowFound: Bool
    public var notice: DictionaryNotice?
    public var whisperPromptLimit: Int
    public var glossaryLimit: Int

    public init(now: Date, entries: [DictionaryEntry], suggestions: [LearnSuggestion] = [], teachState: TeachUtterState = .ready,
                dismissedSuggestions: Int = 0, dictionaryFixes: Int? = nil, problem: String? = nil,
                wisprFlowFound: Bool = false, notice: DictionaryNotice? = nil,
                whisperPromptLimit: Int = GroqEndpoint.whisperGlossaryMaxCharacters, glossaryLimit: Int = 40) {
        self.now = now
        self.entries = entries
        self.suggestions = suggestions
        self.teachState = teachState
        self.dismissedSuggestions = dismissedSuggestions
        self.dictionaryFixes = dictionaryFixes
        self.problem = problem
        self.wisprFlowFound = wisprFlowFound
        self.notice = notice
        self.whisperPromptLimit = whisperPromptLimit
        self.glossaryLimit = glossaryLimit
    }

    /// The characters the Whisper prompt uses now, from the same code the pipeline runs.
    public var whisperPromptCharacters: Int {
        Lexicon(entries: entries).whisperPrompt(maxCharacters: whisperPromptLimit)?.count ?? 0
    }
}

/// The files the Dictionary reads and writes.
public enum DictionaryFileKind: String, Sendable, CaseIterable, Identifiable {
    case csv, json, text

    public var id: String { rawValue }

    /// "CSV", for menus: "Export as CSV…".
    public var title: String {
        switch self {
        case .csv: "CSV"
        case .json: "JSON"
        case .text: "text"
        }
    }

    public var fileExtension: String {
        switch self {
        case .csv: "csv"
        case .json: "json"
        case .text: "txt"
        }
    }
}

/// What the Dictionary page can ask the app to do. Every write goes through the app; the page never sees a store.
public struct DictionaryActions: Sendable {
    /// Saves an added or edited word; returns nil when saved, else the reason to show in the sheet.
    public var save: @MainActor (DictionaryWordDraft) -> String?
    public var setStarred: @MainActor (Set<DictionaryEntry.ID>, Bool) -> Void
    public var delete: @MainActor (Set<DictionaryEntry.ID>) -> Void
    /// Teaches the suggestion (`TeachUtter.accept`); true when it reached the dictionary.
    public var acceptSuggestion: @MainActor (LearnSuggestion) -> Bool
    public var dismissSuggestion: @MainActor (LearnSuggestion) -> Void
    public var showDismissedAgain: @MainActor () -> Void
    public var importWisprFlow: @MainActor () -> Void
    /// Opens a file panel; the kind narrows the file types, nil takes any dictionary file.
    public var importFile: @MainActor (DictionaryFileKind?) -> Void
    /// Adds the words and snippets the user kept in the import review.
    public var applyImport: @MainActor (DictionaryImportReview, [DictionaryEntry], [Snippet]) -> Void
    public var export: @MainActor (DictionaryFileKind) -> Void
    public var revealInFinder: @MainActor () -> Void
    public var copyWords: @MainActor ([String]) -> Void
    public var open: @MainActor (HubRoute) -> Void

    public init(save: @escaping @MainActor (DictionaryWordDraft) -> String? = { _ in nil },
                setStarred: @escaping @MainActor (Set<DictionaryEntry.ID>, Bool) -> Void = { _, _ in },
                delete: @escaping @MainActor (Set<DictionaryEntry.ID>) -> Void = { _ in },
                acceptSuggestion: @escaping @MainActor (LearnSuggestion) -> Bool = { _ in false },
                dismissSuggestion: @escaping @MainActor (LearnSuggestion) -> Void = { _ in },
                showDismissedAgain: @escaping @MainActor () -> Void = {},
                importWisprFlow: @escaping @MainActor () -> Void = {},
                importFile: @escaping @MainActor (DictionaryFileKind?) -> Void = { _ in },
                applyImport: @escaping @MainActor (DictionaryImportReview, [DictionaryEntry], [Snippet]) -> Void = { _, _, _ in },
                export: @escaping @MainActor (DictionaryFileKind) -> Void = { _ in },
                revealInFinder: @escaping @MainActor () -> Void = {},
                copyWords: @escaping @MainActor ([String]) -> Void = { _ in },
                open: @escaping @MainActor (HubRoute) -> Void = { _ in }) {
        self.save = save
        self.setStarred = setStarred
        self.delete = delete
        self.acceptSuggestion = acceptSuggestion
        self.dismissSuggestion = dismissSuggestion
        self.showDismissedAgain = showDismissedAgain
        self.importWisprFlow = importWisprFlow
        self.importFile = importFile
        self.applyImport = applyImport
        self.export = export
        self.revealInFinder = revealInFinder
        self.copyWords = copyWords
        self.open = open
    }
}

// MARK: - Filters, sort and search

public enum DictionaryFilter: String, Sendable, CaseIterable, Hashable {
    case all, starred, heardAs, addedThisWeek
}

public enum DictionarySort: String, Sendable, CaseIterable, Hashable {
    case mostUsed, recentlyUsed, alphabetical, newest

    public var title: String {
        switch self {
        case .mostUsed: "Most used"
        case .recentlyUsed: "Recently used"
        case .alphabetical: "A to Z"
        case .newest: "Newest"
        }
    }
}

/// The figures above the word list.
public struct DictionaryCounts: Sendable, Equatable {
    public var words = 0
    public var starred = 0
    /// Words with at least one heard-as spelling.
    public var withHeardAs = 0
    /// Heard-as spellings across all words.
    public var spellings = 0
    public var addedThisWeek = 0

    public init(words: Int = 0, starred: Int = 0, withHeardAs: Int = 0, spellings: Int = 0, addedThisWeek: Int = 0) {
        self.words = words
        self.starred = starred
        self.withHeardAs = withHeardAs
        self.spellings = spellings
        self.addedThisWeek = addedThisWeek
    }

    public func count(_ filter: DictionaryFilter) -> Int {
        switch filter {
        case .all: words
        case .starred: starred
        case .heardAs: withHeardAs
        case .addedThisWeek: addedThisWeek
        }
    }
}

/// Filtering, sorting and searching the word list. Pure, so the page and its tests agree.
public enum DictionaryList {
    public static func counts(_ entries: [DictionaryEntry], now: Date, calendar: Calendar = .current) -> DictionaryCounts {
        var counts = DictionaryCounts(words: entries.count)
        for entry in entries {
            if entry.starred { counts.starred += 1 }
            if !entry.heardAs.isEmpty { counts.withHeardAs += 1 }
            counts.spellings += entry.heardAs.count
            if isAddedThisWeek(entry, now: now, calendar: calendar) { counts.addedThisWeek += 1 }
        }
        return counts
    }

    /// Added on one of the last seven local days, today included.
    public static func isAddedThisWeek(_ entry: DictionaryEntry, now: Date, calendar: Calendar = .current) -> Bool {
        let today = calendar.startOfDay(for: now)
        guard let start = calendar.date(byAdding: .day, value: -6, to: today) else { return false }
        return entry.createdAt >= start && entry.createdAt <= now.addingTimeInterval(60)
    }

    public static func matches(_ entry: DictionaryEntry, filter: DictionaryFilter, now: Date,
                               calendar: Calendar = .current) -> Bool {
        switch filter {
        case .all: true
        case .starred: entry.starred
        case .heardAs: !entry.heardAs.isEmpty
        case .addedThisWeek: isAddedThisWeek(entry, now: now, calendar: calendar)
        }
    }

    /// The query matches the word or a heard-as spelling, ignoring case and accents.
    public static func matches(_ entry: DictionaryEntry, query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return true }
        return entry.term.localizedStandardContains(needle) || entry.heardAs.contains { $0.localizedStandardContains(needle) }
    }

    public static func rows(_ entries: [DictionaryEntry], filter: DictionaryFilter, sort: DictionarySort, query: String,
                            now: Date, calendar: Calendar = .current) -> [DictionaryEntry] {
        entries
            .filter { matches($0, filter: filter, now: now, calendar: calendar) && matches($0, query: query) }
            .sorted { isOrdered($0, $1, by: sort) }
    }

    static func isOrdered(_ a: DictionaryEntry, _ b: DictionaryEntry, by sort: DictionarySort) -> Bool {
        func byName() -> Bool {
            let order = a.term.localizedStandardCompare(b.term)
            return order == .orderedSame ? a.id.uuidString < b.id.uuidString : order == .orderedAscending
        }
        let aUsed = a.lastUsed ?? .distantPast
        let bUsed = b.lastUsed ?? .distantPast
        switch sort {
        case .mostUsed:
            if a.useCount != b.useCount { return a.useCount > b.useCount }
            if a.starred != b.starred { return a.starred }
            if aUsed != bUsed { return aUsed > bUsed }
            return byName()
        case .recentlyUsed:
            if aUsed != bUsed { return aUsed > bUsed }
            if a.useCount != b.useCount { return a.useCount > b.useCount }
            return byName()
        case .alphabetical:
            return byName()
        case .newest:
            if a.createdAt != b.createdAt { return a.createdAt > b.createdAt }
            return byName()
        }
    }

    /// The rows from `anchor` to `target` inclusive, in list order: a Shift-click selection.
    public static func range(from anchor: DictionaryEntry.ID?, to target: DictionaryEntry.ID,
                             in rows: [DictionaryEntry]) -> Set<DictionaryEntry.ID> {
        guard let end = rows.firstIndex(where: { $0.id == target }) else { return [] }
        guard let anchor, let start = rows.firstIndex(where: { $0.id == anchor }) else { return [target] }
        return Set(rows[min(start, end)...max(start, end)].map(\.id))
    }

    /// What Delete, Star and the row menu act on: the selected rows the list shows, or `row` alone when it is not
    /// one of several of them. Rows a search or filter hides stay selected but are never acted on.
    public static func targets(_ selection: Set<DictionaryEntry.ID>, row: DictionaryEntry.ID? = nil,
                               in rows: [DictionaryEntry]) -> Set<DictionaryEntry.ID> {
        let shown = selection.intersection(rows.map(\.id))
        guard let row else { return shown }
        return shown.contains(row) && shown.count > 1 ? shown : [row]
    }
}

// MARK: - Copy

/// The words the page shows (DESIGN 14): sentence case, units in words, sources and dates in plain English.
public enum DictionaryText {
    /// "147 words · 14 heard-as spellings".
    public static func subtitle(_ counts: DictionaryCounts) -> String {
        guard counts.words > 0 else { return "Words \(AppIdentity.name) spells your way" }
        let words = HubFormat.words(counts.words)
        guard counts.spellings > 0 else { return words }
        return "\(words) · \(HubFormat.count(counts.spellings, "heard-as spelling", "heard-as spellings"))"
    }

    /// Where a word came from. `learned` is the Teach Yapnip source in newer builds.
    public static func sourceLabel(_ source: DictionaryEntry.Source) -> String {
        switch source.rawValue {
        case "seed": "Starter"
        case "wisprImport": "Wispr Flow"
        case "csvImport": "Import"
        case "historyFix": "Fix in History"
        case "selection": "Selection"
        case "learned": "Teach \(AppIdentity.name)"
        default: "Manual"
        }
    }

    /// The dot colour family of a source (DESIGN 8.8: Starter grey, Import blue, Fix in History green, Manual violet).
    public enum SourceTone: Sendable { case starter, imported, fixed, manual }

    public static func sourceTone(_ source: DictionaryEntry.Source) -> SourceTone {
        switch source.rawValue {
        case "seed": .starter
        case "wisprImport", "csvImport": .imported
        case "historyFix", "learned", "selection": .fixed
        default: .manual
        }
    }

    /// "Today", "Yesterday", "9 days ago", then the date ("20 Oct"); "Never" before the first use.
    public static func lastUsed(_ date: Date?, now: Date, calendar: Calendar = .current) -> String {
        guard let date else { return "Never" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date),
                                           to: calendar.startOfDay(for: now)).day ?? 0
        switch days {
        case ..<1: return "Today"
        case 1: return "Yesterday"
        case 2...30: return "\(days) days ago"
        default:
            let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
            return sameYear ? HubFormat.shortDay(date) : date.formatted(.dateTime.day().month(.abbreviated).year())
        }
    }

    /// "18 uses", "1 use", "Not used yet".
    public static func uses(_ count: Int) -> String {
        count == 0 ? "Not used yet" : HubFormat.count(count, "use", "uses")
    }

    /// VoiceOver for a word row: "Kubernetes, heard as cooper netties, starred, 18 uses, last used today, from Import".
    public static func spoken(_ entry: DictionaryEntry, now: Date) -> String {
        var parts = [entry.term]
        if !entry.heardAs.isEmpty { parts.append("heard as " + entry.heardAs.joined(separator: ", ")) }
        if entry.starred { parts.append("starred") }
        parts.append(entry.useCount == 0 ? "not used yet" : uses(entry.useCount))
        if entry.lastUsed != nil { parts.append("last used " + lastUsed(entry.lastUsed, now: now).lowercased()) }
        parts.append("from " + sourceLabel(entry.source))
        return parts.joined(separator: ", ")
    }

    // Teach Yapnip

    static func quoted(_ text: String) -> String { "\u{201C}\(text)\u{201D}" }

    /// "“brettier” keeps turning into “Prettier”".
    public static func headline(_ suggestion: LearnSuggestion) -> String {
        switch suggestion.evidence {
        case .cleanupFixed: "\(quoted(suggestion.heardAs)) keeps turning into \(quoted(suggestion.term))"
        case .stillMisheard: "\(quoted(suggestion.heardAs)) may be \(quoted(suggestion.term))"
        }
    }

    /// The evidence, then what adding it changes. `short` keeps only the evidence, for narrow windows.
    public static func message(_ suggestion: LearnSuggestion, short: Bool = false) -> String {
        let heard = quoted(suggestion.heardAs)
        let term = quoted(suggestion.term)
        let takes = HubFormat.takes(suggestion.count)
        let evidence: String
        let advice: String
        switch suggestion.evidence {
        case .cleanupFixed:
            let fixed = suggestion.fixedCount >= suggestion.count ? "each time"
                : suggestion.fixedCount == 1 ? "once" : "in \(suggestion.fixedCount.formatted()) of them"
            evidence = "Whisper heard \(heard) in \(takes) and cleanup fixed it \(fixed)."
            advice = suggestion.kind == .newTerm
                ? "Add \(term) with this heard-as spelling so it is right before cleanup runs, even on short takes that skip cleanup."
                : "Save it as a heard-as spelling so it is right before cleanup runs, even on short takes that skip cleanup."
        case .stillMisheard:
            evidence = "\(heard) reached your text unchanged in \(takes), and it sounds like \(term) from your dictionary."
            advice = "Add it as a heard-as spelling to fix it from your next take."
        }
        return short ? evidence : "\(evidence) \(advice)"
    }

    /// "Add spelling" when the word is in the dictionary, "Add word" when it is new (DESIGN 8.13).
    public static func acceptTitle(_ suggestion: LearnSuggestion) -> String {
        suggestion.kind == .newTerm ? "Add word" : "Add spelling"
    }

    /// The one neutral evidence chip: "Cleanup fixed it 3 times", "Left as heard in 3 takes".
    public static func evidenceChip(_ suggestion: LearnSuggestion) -> (text: String, symbol: String) {
        switch suggestion.evidence {
        case .cleanupFixed:
            let times = suggestion.fixedCount == 1 ? "once" : "\(suggestion.fixedCount.formatted()) times"
            return ("Cleanup fixed it \(times)", "wand.and.stars")
        case .stillMisheard:
            return ("Left as heard in \(HubFormat.takes(suggestion.count))", "waveform")
        }
    }

    /// "See the 3 takes", "See the take".
    public static func takesLink(_ suggestion: LearnSuggestion) -> String {
        suggestion.count == 1 ? "See the take" : "See the \(suggestion.count.formatted()) takes"
    }
}

// MARK: - Export

/// Dictionary files for export. JSON uses `LexiconImport.exportJSON` (the dictionary.json format); CSV and text
/// are written here in the formats `LexiconImport.csv` and `LexiconImport.lines` read back.
public enum DictionaryExport {
    /// "term,heard as" then one line per word, variants joined by ";". Fields with a comma, a quote, a leading
    /// "#" or outer spaces are quoted, so the file imports again unchanged.
    public static func csv(_ entries: [DictionaryEntry]) -> String {
        var lines = ["term,heard as"]
        for entry in entries {
            let variants = entry.heardAs.filter { !$0.contains(";") }.joined(separator: ";")
            lines.append(variants.isEmpty ? field(entry.term) : "\(field(entry.term)),\(field(variants))")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// One word per line. A word that starts with "#" would read as a comment, so it is left out.
    public static func text(_ entries: [DictionaryEntry]) -> String {
        entries.map(\.term).filter { !$0.hasPrefix("#") }.joined(separator: "\n") + "\n"
    }

    public static func data(_ entries: [DictionaryEntry], as kind: DictionaryFileKind) throws -> Data {
        switch kind {
        case .json: try LexiconImport.exportJSON(entries)
        case .csv: Data(csv(entries).utf8)
        case .text: Data(text(entries).utf8)
        }
    }

    /// "yapnip-dictionary.csv".
    public static func fileName(_ kind: DictionaryFileKind, appName: String = AppIdentity.name) -> String {
        "\(appName.lowercased())-dictionary.\(kind.fileExtension)"
    }

    static func field(_ value: String) -> String {
        let needsQuotes = value.contains(",") || value.contains("\"") || value.hasPrefix("#")
            || value != value.trimmingCharacters(in: .whitespaces)
        guard needsQuotes else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

// MARK: - Add and edit

/// The add and edit sheet's form: the word, its heard-as spellings as typed (comma separated) and the star.
public struct DictionaryWordDraft: Identifiable, Sendable, Equatable {
    /// The entry being edited; nil adds a word.
    public var entryID: DictionaryEntry.ID?
    public var term: String
    public var heardAs: String
    public var starred: Bool
    /// The sheet's identity, so a new draft is a new sheet.
    public let id: UUID

    public init(entryID: DictionaryEntry.ID? = nil, term: String = "", heardAs: String = "", starred: Bool = false,
                id: UUID = UUID()) {
        self.entryID = entryID
        self.term = term
        self.heardAs = heardAs
        self.starred = starred
        self.id = id
    }

    public init(_ entry: DictionaryEntry) {
        self.init(entryID: entry.id, term: entry.term, heardAs: entry.heardAs.joined(separator: ", "), starred: entry.starred)
    }

    public var isNew: Bool { entryID == nil }

    /// Trimmed, with inner runs of spaces collapsed (the dictionary's own rule).
    public var cleanTerm: String { Self.clean(term) }

    /// The spellings, split on commas and new lines, cleaned, without the word itself and without repeats.
    public var heardAsList: [String] {
        var seen = Set<String>()
        let term = cleanTerm.lowercased()
        return heardAs.split(whereSeparator: { $0 == "," || $0.isNewline })
            .map { Self.clean(String($0)) }
            .filter { !$0.isEmpty && $0.lowercased() != term && seen.insert($0.lowercased()).inserted }
    }

    static func clean(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    public static let maxTermLength = 60

    /// What to tell the user before saving: errors block Save, warnings and notes do not.
    public func issues(in entries: [DictionaryEntry], isCommonWord: (String) -> Bool = CommonWords.isCommon)
        -> [DictionaryDraftIssue] {
        var out: [DictionaryDraftIssue] = []
        let term = cleanTerm
        guard !term.isEmpty else { return [.emptyTerm] }
        if term.count > Self.maxTermLength { out.append(.termTooLong) }
        let others = entries.filter { $0.id != entryID }
        if let same = others.first(where: { $0.term.lowercased() == term.lowercased() }) {
            out.append(isNew ? .mergesInto(same.term) : .duplicateTerm(same.term))
        }
        // The word itself stops being a heard-as spelling of another word, or that word would replace it
        if let owner = others.first(where: { owner in
            owner.term.lowercased() != term.lowercased() && owner.heardAs.contains { $0.lowercased() == term.lowercased() }
        }) {
            out.append(.movesFrom(term, owner.term))
        }
        for variant in heardAsList {
            let lowered = variant.lowercased()
            if others.contains(where: { $0.term.lowercased() == lowered }) {
                out.append(.heardAsIsWord(variant))
            } else if let owner = others.first(where: { owner in
                owner.term.lowercased() != term.lowercased() && owner.heardAs.contains { $0.lowercased() == lowered }
            }) {
                out.append(.movesFrom(variant, owner.term))
            }
            if !variant.contains(" "), isCommonWord(variant) { out.append(.everydayWord(variant)) }
        }
        return out
    }
}

/// A problem or note about a draft, in the order the sheet shows them.
public enum DictionaryDraftIssue: Sendable, Equatable, Hashable {
    case emptyTerm
    case termTooLong
    /// Editing a word into the spelling of another word.
    case duplicateTerm(String)
    /// Adding a word that is already there: saving adds the spellings and star to it.
    case mergesInto(String)
    /// A heard-as spelling that is itself a word in the dictionary.
    case heardAsIsWord(String)
    /// A heard-as spelling that belongs to another word now; saving moves it here.
    case movesFrom(String, String)
    /// A single everyday word, which Yapnip would replace in every take.
    case everydayWord(String)

    public var blocksSave: Bool {
        switch self {
        case .emptyTerm, .termTooLong, .duplicateTerm, .heardAsIsWord: true
        case .mergesInto, .movesFrom, .everydayWord: false
        }
    }

    public var isWarning: Bool {
        switch self {
        case .everydayWord, .termTooLong, .duplicateTerm, .heardAsIsWord: true
        default: false
        }
    }

    /// The sentence the sheet shows; nil for an empty word, which only disables Save.
    public var message: String? {
        let q = DictionaryText.quoted
        switch self {
        case .emptyTerm: return nil
        case .termTooLong: return "Keep words to \(DictionaryWordDraft.maxTermLength) characters or fewer."
        case .duplicateTerm(let term): return "\(q(term)) is already in your dictionary."
        case .mergesInto(let term): return "\(q(term)) is already in your dictionary. Saving adds these spellings to it."
        case .heardAsIsWord(let variant): return "\(q(variant)) is a word in your dictionary, so it can't be a heard-as spelling."
        case .movesFrom(let variant, let term): return "\(q(variant)) moves here from \(q(term))."
        case .everydayWord(let variant):
            return "\(q(variant)) is an everyday word, so \(AppIdentity.name) would change it in every take. Add the phrase you say instead, with the word before or after it."
        }
    }
}

// MARK: - Import review

/// Words read from Wispr Flow or a file, waiting for the user to pick what to add.
public struct DictionaryImportReview: Identifiable, Sendable, Equatable {
    public enum Source: Sendable, Equatable {
        case wisprFlow
        case file(name: String, kind: DictionaryFileKind)
    }

    /// What adding an imported word changes.
    public enum Change: Sendable, Equatable {
        case new
        /// The word is there; these spellings are new.
        case addsSpellings([String])
        /// The word and all its spellings are there already.
        case unchanged
    }

    public struct Item: Identifiable, Sendable, Equatable {
        public var entry: DictionaryEntry
        public var change: Change
        public var id: DictionaryEntry.ID { entry.id }
    }

    public let id: UUID
    public var source: Source
    public var items: [Item]
    /// Wispr Flow snippets whose triggers are not in snippets.json yet.
    public var snippets: [Snippet]
    /// The dictionary still holds only the untouched starter words, so the import replaces them and its order
    /// decides the Whisper prompt.
    public var replacesStarterWords: Bool

    public init(source: Source, imported: [DictionaryEntry], existing: [DictionaryEntry], snippets: [Snippet] = [],
                id: UUID = UUID()) {
        self.id = id
        self.source = source
        self.snippets = snippets
        replacesStarterWords = !imported.isEmpty
            && existing.allSatisfy { $0.source == .seed && $0.useCount == 0 && !$0.starred }
        var byTerm: [String: DictionaryEntry] = [:]
        for entry in existing { byTerm[entry.term.lowercased()] = byTerm[entry.term.lowercased()] ?? entry }
        items = imported.map { entry in
            guard let current = byTerm[entry.term.lowercased()] else { return Item(entry: entry, change: .new) }
            let known = Set(current.heardAs.map { $0.lowercased() } + [current.term.lowercased()])
            let fresh = entry.heardAs.filter { !known.contains($0.lowercased()) }
            return Item(entry: entry, change: fresh.isEmpty ? .unchanged : .addsSpellings(fresh))
        }
    }

    /// "Wispr Flow", "team-words.csv".
    public var sourceName: String {
        switch source {
        case .wisprFlow: "Wispr Flow"
        case .file(let name, _): name
        }
    }

    public var newCount: Int { items.filter { $0.change == .new }.count }
    public var updateCount: Int { items.filter { if case .addsSpellings = $0.change { true } else { false } }.count }
    public var unchangedCount: Int { items.filter { $0.change == .unchanged }.count }

    /// Words worth adding start checked; ones already there do not.
    public var defaultSelection: Set<DictionaryEntry.ID> {
        Set(items.filter { $0.change != .unchanged }.map(\.id))
    }

    /// "38 words: 30 new, 6 add spellings, 2 already in your dictionary".
    public var summary: String {
        var parts: [String] = []
        if newCount > 0 { parts.append("\(newCount.formatted()) new") }
        if updateCount > 0 { parts.append("\(updateCount.formatted()) \(updateCount == 1 ? "adds spellings" : "add spellings")") }
        if unchangedCount > 0 { parts.append("\(unchangedCount.formatted()) already in your dictionary") }
        let head = HubFormat.words(items.count)
        return parts.isEmpty ? head : "\(head): \(parts.joined(separator: ", "))"
    }
}
