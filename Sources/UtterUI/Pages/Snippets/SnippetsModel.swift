import Foundation
import UtterCore

// MARK: - Page data

/// A short message after an action ("Added 9 snippets from Wispr Flow"), shown at the bottom of the page.
public struct SnippetsNotice: Sendable, Equatable, Identifiable {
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

/// Everything the Snippets page shows (DESIGN 10.7, 10.8), as values.
public struct SnippetsPageData: Sendable {
    public var now: Date
    /// In file order, which is the order they were added.
    public var snippets: [Snippet]
    /// Expansions inserted since the first of the local month (DESIGN 13); nil until loaded.
    public var usesThisMonth: Int?
    /// The hero was closed; Add new and Import move to the toolbar.
    public var heroDismissed: Bool
    /// Wispr Flow's database is on this Mac.
    public var wisprFlowFound: Bool
    /// snippets.json does not parse: edits are off until it is fixed, so a hand edit is never overwritten.
    public var problem: String?
    public var notice: SnippetsNotice?
    /// A snippet just added or imported: the list scrolls to it and it flashes once.
    public var flashID: Snippet.ID?

    public init(now: Date, snippets: [Snippet], usesThisMonth: Int? = nil, heroDismissed: Bool = false,
                wisprFlowFound: Bool = false, problem: String? = nil, notice: SnippetsNotice? = nil,
                flashID: Snippet.ID? = nil) {
        self.now = now
        self.snippets = snippets
        self.usesThisMonth = usesThisMonth
        self.heroDismissed = heroDismissed
        self.wisprFlowFound = wisprFlowFound
        self.problem = problem
        self.notice = notice
        self.flashID = flashID
    }
}

/// The files snippets import from (SPEC 9.12). Export is always JSON.
public enum SnippetsFileKind: String, Sendable, CaseIterable, Identifiable {
    case csv, json

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .csv: "CSV"
        case .json: "JSON"
        }
    }
}

/// The snippets the user kept in the import review: new ones, and conflicts whose imported text replaces theirs.
public struct SnippetImportChoice: Sendable, Equatable {
    public var new: [Snippet]
    public var replacing: [SnippetImport.Conflict]

    public init(new: [Snippet], replacing: [SnippetImport.Conflict]) {
        self.new = new
        self.replacing = replacing
    }

    public var isEmpty: Bool { new.isEmpty && replacing.isEmpty }
}

/// What the Snippets page can ask the app to do. Every write goes through the app; the page never sees a store.
public struct SnippetsActions: Sendable {
    /// Saves an added or edited snippet; returns nil when saved, else the reason to show in the sheet.
    public var save: @MainActor (SnippetEditorDraft) -> String?
    /// Adds a starter in one click.
    public var add: @MainActor (Snippet) -> Void
    public var delete: @MainActor (Set<Snippet.ID>) -> Void
    /// Copies the text the snippets type, as written (variables unfilled).
    public var copyText: @MainActor ([Snippet]) -> Void
    public var importWisprFlow: @MainActor () -> Void
    /// Opens a file panel; the kind narrows the file types, nil takes CSV or JSON.
    public var importFile: @MainActor (SnippetsFileKind?) -> Void
    /// A CSV or JSON file dropped on the page.
    public var importDropped: @MainActor (URL) -> Void
    /// Adds and replaces what the user kept in the import review.
    public var applyImport: @MainActor (SnippetImportReview, SnippetImportChoice) -> Void
    public var exportJSON: @MainActor () -> Void
    public var revealInFinder: @MainActor () -> Void
    public var setHeroDismissed: @MainActor (Bool) -> Void

    public init(save: @escaping @MainActor (SnippetEditorDraft) -> String? = { _ in nil },
                add: @escaping @MainActor (Snippet) -> Void = { _ in },
                delete: @escaping @MainActor (Set<Snippet.ID>) -> Void = { _ in },
                copyText: @escaping @MainActor ([Snippet]) -> Void = { _ in },
                importWisprFlow: @escaping @MainActor () -> Void = {},
                importFile: @escaping @MainActor (SnippetsFileKind?) -> Void = { _ in },
                importDropped: @escaping @MainActor (URL) -> Void = { _ in },
                applyImport: @escaping @MainActor (SnippetImportReview, SnippetImportChoice) -> Void = { _, _ in },
                exportJSON: @escaping @MainActor () -> Void = {},
                revealInFinder: @escaping @MainActor () -> Void = {},
                setHeroDismissed: @escaping @MainActor (Bool) -> Void = { _ in }) {
        self.save = save
        self.add = add
        self.delete = delete
        self.copyText = copyText
        self.importWisprFlow = importWisprFlow
        self.importFile = importFile
        self.importDropped = importDropped
        self.applyImport = applyImport
        self.exportJSON = exportJSON
        self.revealInFinder = revealInFinder
        self.setHeroDismissed = setHeroDismissed
    }
}

// MARK: - Variables

/// The fill-ins a snippet's text can hold (SPEC 5.6): `{date}` as yyyy-MM-dd, `{time}` as HH:mm, `{clipboard}`.
public enum SnippetVariable: String, Sendable, CaseIterable, Hashable {
    case date, time, clipboard

    /// "{date}", as written in the text.
    public var token: String { "{\(rawValue)}" }

    /// "Date", for tags and menus.
    public var title: String {
        switch self {
        case .date: "Date"
        case .time: "Time"
        case .clipboard: "Clipboard"
        }
    }

    public var symbol: String {
        switch self {
        case .date: "calendar"
        case .time: "clock"
        case .clipboard: "doc.on.clipboard"
        }
    }

    /// What it becomes, for the variables menu: "Today's date, as 2026-11-30".
    public func detail(now: Date, calendar: Calendar = .current) -> String {
        switch self {
        case .date: "Today's date, as \(value(now: now, calendar: calendar) ?? "")"
        case .time: "The time, as \(value(now: now, calendar: calendar) ?? "")"
        case .clipboard: "Whatever you copied last"
        }
    }

    /// The text it is filled with, as the pipeline writes it; nil for the clipboard, which the preview never reads.
    /// Always the Gregorian year, like the pipeline, whatever calendar the Mac uses; `calendar` gives the time zone.
    public func value(now: Date, calendar: Calendar = .current) -> String? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = calendar.timeZone
        switch self {
        case .date: formatter.dateFormat = "yyyy-MM-dd"
        case .time: formatter.dateFormat = "HH:mm"
        case .clipboard: return nil
        }
        return formatter.string(from: now)
    }
}

/// One piece of a snippet's text as the page draws it.
public enum SnippetPiece: Sendable, Equatable {
    /// Words typed as written.
    case text(String)
    /// A line break, drawn as ↩ in one-line previews.
    case lineBreak
    case variable(SnippetVariable)
}

// MARK: - Filters, sort and search

public enum SnippetsFilter: String, Sendable, CaseIterable, Hashable {
    case all, usedThisWeek, withVariables
}

public enum SnippetsSort: String, Sendable, CaseIterable, Hashable {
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

/// The figures above the snippet list.
public struct SnippetsCounts: Sendable, Equatable {
    public var snippets = 0
    public var usedThisWeek = 0
    public var withVariables = 0
    /// Uses of every snippet, all time.
    public var uses = 0

    public init(snippets: Int = 0, usedThisWeek: Int = 0, withVariables: Int = 0, uses: Int = 0) {
        self.snippets = snippets
        self.usedThisWeek = usedThisWeek
        self.withVariables = withVariables
        self.uses = uses
    }

    public func count(_ filter: SnippetsFilter) -> Int {
        switch filter {
        case .all: snippets
        case .usedThisWeek: usedThisWeek
        case .withVariables: withVariables
        }
    }
}

/// Filtering, sorting and searching the snippet list. Pure, so the page and its tests agree.
public enum SnippetsList {
    public static func counts(_ snippets: [Snippet], now: Date, calendar: Calendar = .current) -> SnippetsCounts {
        var counts = SnippetsCounts(snippets: snippets.count)
        for snippet in snippets {
            if isUsedThisWeek(snippet, now: now, calendar: calendar) { counts.usedThisWeek += 1 }
            if !SnippetsText.variables(in: snippet.expansion).isEmpty { counts.withVariables += 1 }
            counts.uses += snippet.useCount
        }
        return counts
    }

    /// Used on one of the last seven local days, today included: the Hub's one meaning of "this week".
    public static func isUsedThisWeek(_ snippet: Snippet, now: Date, calendar: Calendar = .current) -> Bool {
        guard let used = snippet.lastUsed,
              let start = calendar.date(byAdding: .day, value: -6, to: calendar.startOfDay(for: now)) else { return false }
        return used >= start && used <= now.addingTimeInterval(60)
    }

    public static func matches(_ snippet: Snippet, filter: SnippetsFilter, now: Date, calendar: Calendar = .current) -> Bool {
        switch filter {
        case .all: true
        case .usedThisWeek: isUsedThisWeek(snippet, now: now, calendar: calendar)
        case .withVariables: !SnippetsText.variables(in: snippet.expansion).isEmpty
        }
    }

    /// Every word of the query is in the trigger or the text, ignoring case and accents.
    public static func matches(_ snippet: Snippet, query: String) -> Bool {
        let words = query.split(whereSeparator: { $0.isWhitespace })
        guard !words.isEmpty else { return true }
        return words.allSatisfy { word in
            snippet.trigger.localizedStandardContains(word) || snippet.expansion.localizedStandardContains(word)
        }
    }

    public static func rows(_ snippets: [Snippet], filter: SnippetsFilter, sort: SnippetsSort, query: String, now: Date,
                            calendar: Calendar = .current) -> [Snippet] {
        let order = Dictionary(snippets.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        return snippets
            .filter { matches($0, filter: filter, now: now, calendar: calendar) && matches($0, query: query) }
            .sorted { isOrdered($0, $1, by: sort, order: order) }
    }

    static func isOrdered(_ a: Snippet, _ b: Snippet, by sort: SnippetsSort, order: [Snippet.ID: Int]) -> Bool {
        func byName() -> Bool {
            let result = a.trigger.localizedStandardCompare(b.trigger)
            return result == .orderedSame ? a.id.uuidString < b.id.uuidString : result == .orderedAscending
        }
        let aUsed = a.lastUsed ?? .distantPast
        let bUsed = b.lastUsed ?? .distantPast
        switch sort {
        case .mostUsed:
            if a.useCount != b.useCount { return a.useCount > b.useCount }
            if aUsed != bUsed { return aUsed > bUsed }
            return byName()
        case .recentlyUsed:
            if aUsed != bUsed { return aUsed > bUsed }
            if a.useCount != b.useCount { return a.useCount > b.useCount }
            return byName()
        case .alphabetical:
            return byName()
        case .newest:
            // The file keeps snippets in the order they were added, so the last one is the newest
            let aOrder = order[a.id] ?? 0
            let bOrder = order[b.id] ?? 0
            return aOrder != bOrder ? aOrder > bOrder : byName()
        }
    }

    /// The rows from `anchor` to `target` inclusive, in list order: a Shift-click selection.
    public static func range(from anchor: Snippet.ID?, to target: Snippet.ID, in rows: [Snippet]) -> Set<Snippet.ID> {
        guard let end = rows.firstIndex(where: { $0.id == target }) else { return [] }
        guard let anchor, let start = rows.firstIndex(where: { $0.id == anchor }) else { return [target] }
        return Set(rows[min(start, end)...max(start, end)].map(\.id))
    }
}

// MARK: - Copy

/// The words the page shows (DESIGN 14): sentence case, units in words, triggers in lower case as said.
public enum SnippetsText {
    /// "9 snippets · used 41 times this month".
    public static func subtitle(snippets: Int, usesThisMonth: Int?) -> String {
        guard snippets > 0 else { return "No snippets yet" }
        let head = HubFormat.count(snippets, "snippet", "snippets")
        guard let uses = usesThisMonth else { return head }
        switch uses {
        case 0: return "\(head) · none used this month"
        case 1: return "\(head) · used once this month"
        default: return "\(head) · used \(uses.formatted()) times this month"
        }
    }

    /// "14", or "None" before the first use.
    public static func uses(_ count: Int) -> String { count == 0 ? "None" : count.formatted() }

    /// "Today", "Yesterday", the weekday within the last week, then the weekday and date (DESIGN 14); "Never"
    /// before the first use.
    public static func lastUsed(_ date: Date?, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        guard let date else { return "Never" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        switch days {
        case ..<1: return "Today"
        case 1: return "Yesterday"
        case 2...6: return date.formatted(style.weekday(.wide))
        default:
            let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
            style = sameYear ? style.weekday(.abbreviated).day().month(.abbreviated)
                : style.day().month(.abbreviated).year()
            return date.formatted(style)
        }
    }

    /// "last used today", "last used yesterday", "last used on Friday": the date inside a sentence.
    public static func lastUsedPhrase(_ date: Date, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        let label = lastUsed(date, now: now, calendar: calendar, locale: locale)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        return days < 2 ? "last used \(label.lowercased())" : "last used on \(label)"
    }

    /// A single word that people say in passing, so as a trigger it would expand mid-sentence: the everyday words
    /// Teach Yapnip avoids, plus words common in dictation to coding tools and chat.
    public static func isEverydayWord(_ word: String, isCommonWord: (String) -> Bool = CommonWords.isCommon) -> Bool {
        let key = SnippetImport.triggerKey(word)
        return !key.isEmpty && !key.contains(" ") && (isCommonWord(key) || everydayTriggerWords.contains(key))
    }

    static let everydayTriggerWords: Set<String> = [
        "about", "after", "back", "call", "code", "come", "cool", "day", "done", "email", "even", "first", "fix", "get",
        "give", "go", "good", "great", "hello", "hey", "hi", "know", "like", "link", "look", "make", "more", "new", "next",
        "nice", "ok", "okay", "one", "only", "other", "people", "please", "right", "run", "say", "see", "send", "sure",
        "take", "test", "thanks", "think", "time", "two", "use", "want", "way", "well", "work", "year",
    ]

    /// The variables the text uses, in the order they first appear.
    public static func variables(in text: String) -> [SnippetVariable] {
        guard text.contains("{") else { return [] }
        return SnippetVariable.allCases
            .compactMap { variable in text.range(of: variable.token).map { (variable, $0.lowerBound) } }
            .sorted { $0.1 < $1.1 }
            .map(\.0)
    }

    /// Braced words that are not variables ("{name}"): typed as written, which is rarely what was meant.
    public static func unknownPlaceholders(in text: String) -> [String] {
        guard text.contains("{") else { return [] }
        let known = Set(SnippetVariable.allCases.map(\.token))
        var out: [String] = []
        var rest = text[...]
        while let open = rest.firstIndex(of: "{") {
            let after = rest[rest.index(after: open)...]
            guard let close = after.firstIndex(of: "}") else { break }
            let token = String(rest[open...close])
            let inner = token.dropFirst().dropLast()
            if !known.contains(token), !inner.isEmpty, inner.count <= 24,
               inner.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }), !out.contains(token) {
                out.append(token)
            }
            rest = rest[rest.index(after: close)...]
        }
        return out
    }

    /// Lines of the text, not counting a trailing line break: "3 lines" in the row tags.
    public static func lineCount(_ text: String) -> Int {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return 0 }
        return trimmed.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count
    }

    /// The text as pieces: words, line breaks and variables. `oneLine` drops blank lines and trims each line, for
    /// row previews where every break is drawn as one ↩.
    public static func pieces(_ text: String, oneLine: Bool = false) -> [SnippetPiece] {
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        if oneLine {
            lines = lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        var out: [SnippetPiece] = []
        for (index, line) in lines.enumerated() {
            if index > 0 { out.append(.lineBreak) }
            out += variablePieces(line)
        }
        return out
    }

    private static func variablePieces(_ line: String) -> [SnippetPiece] {
        var out: [SnippetPiece] = []
        var rest = line[...]
        while !rest.isEmpty {
            let next = SnippetVariable.allCases
                .compactMap { variable in rest.range(of: variable.token).map { (variable, $0) } }
                .min { $0.1.lowerBound < $1.1.lowerBound }
            guard let (variable, range) = next else {
                out.append(.text(String(rest)))
                break
            }
            if range.lowerBound > rest.startIndex { out.append(.text(String(rest[..<range.lowerBound]))) }
            out.append(.variable(variable))
            rest = rest[range.upperBound...]
        }
        return out
    }

    /// The text on one line for VoiceOver and help tags: breaks as spaces, variables by name.
    public static func plain(_ text: String, limit: Int = 120) -> String {
        var out = ""
        for piece in pieces(text, oneLine: true) {
            switch piece {
            case .text(let words): out += words
            case .lineBreak: out += " "
            case .variable(let variable): out += variable.rawValue
            }
        }
        out = out.split(whereSeparator: { $0 == " " }).joined(separator: " ")
        return out.count > limit ? String(out.prefix(limit - 1)) + "…" : out
    }

    /// VoiceOver for a snippet row (DESIGN 12): "print checklist, types: Check the size and margins…,
    /// used 14 times, today".
    public static func spoken(_ snippet: Snippet, now: Date, calendar: Calendar = .current) -> String {
        let uses = switch snippet.useCount {
        case 0: "not used yet"
        case 1: "used once"
        default: "used \(snippet.useCount.formatted()) times"
        }
        var parts = [snippet.trigger, "types: \(plain(snippet.expansion, limit: 80))", uses]
        if let used = snippet.lastUsed { parts.append(lastUsedPhrase(used, now: now, calendar: calendar)) }
        return parts.joined(separator: ", ")
    }

    static func quoted(_ text: String) -> String { "\u{201C}\(text)\u{201D}" }
}

// MARK: - Add and edit

/// The add and edit sheet's form: what you say and what Yapnip types.
public struct SnippetEditorDraft: Identifiable, Sendable, Equatable {
    /// The snippet being edited; nil adds one.
    public var snippetID: Snippet.ID?
    public var trigger: String
    public var expansion: String
    /// The sheet's identity, so a new draft is a new sheet.
    public let id: UUID

    public init(snippetID: Snippet.ID? = nil, trigger: String = "", expansion: String = "", id: UUID = UUID()) {
        self.snippetID = snippetID
        self.trigger = trigger
        self.expansion = expansion
        self.id = id
    }

    public init(_ snippet: Snippet) {
        self.init(snippetID: snippet.id, trigger: snippet.trigger, expansion: snippet.expansion)
    }

    public var isNew: Bool { snippetID == nil }

    /// Trimmed, with inner runs of spaces collapsed (the store's own rule).
    public var cleanTrigger: String { trigger.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") }

    /// The longest text the store keeps (SPEC 9.6).
    public static let maxExpansion = 4_000

    /// What to tell the user before saving: errors block Save, warnings and notes do not.
    public func issues(in snippets: [Snippet], isCommonWord: (String) -> Bool = CommonWords.isCommon) -> [SnippetDraftIssue] {
        var out: [SnippetDraftIssue] = []
        let key = SnippetImport.triggerKey(cleanTrigger)
        if key.isEmpty {
            out.append(.emptyTrigger)
        } else {
            if let other = snippets.first(where: { $0.id != snippetID && SnippetImport.triggerKey($0.trigger) == key }) {
                out.append(.duplicateTrigger(other.trigger))
            }
            if SnippetsText.isEverydayWord(key, isCommonWord: isCommonWord) { out.append(.everydayWord(key)) }
        }
        if expansion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            out.append(.emptyExpansion)
        } else if expansion.count > Self.maxExpansion {
            out.append(.expansionTooLong(expansion.count))
        }
        for token in SnippetsText.unknownPlaceholders(in: expansion) { out.append(.unknownVariable(token)) }
        return out
    }
}

/// A problem or note about a draft, in the order the sheet shows them.
public enum SnippetDraftIssue: Sendable, Equatable, Hashable {
    case emptyTrigger
    /// Another snippet has the same trigger as said.
    case duplicateTrigger(String)
    /// A single everyday word, which would expand whenever it is said.
    case everydayWord(String)
    case emptyExpansion
    case expansionTooLong(Int)
    /// "{name}": not a variable, so it is typed as written.
    case unknownVariable(String)

    public var blocksSave: Bool {
        switch self {
        case .emptyTrigger, .duplicateTrigger, .emptyExpansion, .expansionTooLong: true
        case .everydayWord, .unknownVariable: false
        }
    }

    public var isWarning: Bool {
        switch self {
        case .duplicateTrigger, .everydayWord, .expansionTooLong: true
        default: false
        }
    }

    /// The sentence the sheet shows; nil for an empty field, which only disables Save.
    public var message: String? {
        let q = SnippetsText.quoted
        switch self {
        case .emptyTrigger, .emptyExpansion: return nil
        case .duplicateTrigger(let trigger): return "\(q(trigger)) is already a trigger. Edit that snippet, or say something else."
        case .everydayWord(let word):
            return "\(q(word)) is an everyday word, so it would expand whenever you say it. Use two or more words, like \(q("my " + word))."
        case .expansionTooLong(let count):
            return "Keep the text to \(SnippetEditorDraft.maxExpansion.formatted()) characters or fewer. It has \(count.formatted())."
        case .unknownVariable(let token):
            return "\(token) isn't a fill-in, so it is typed as written. \(AppIdentity.name) fills in {date}, {time} and {clipboard}."
        }
    }
}

// MARK: - Live preview

/// What Yapnip types for a spoken phrase with one snippet, from the same rules pass the pipeline runs (SPEC 5.6).
/// Mid-sentence, cleanup then tidies the words around the snippet and keeps the snippet as written.
public struct SnippetTryResult: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// The whole take is the trigger: typed as written, no cleanup call.
        case onItsOwn
        /// The trigger is inside a sentence.
        case inSentence
        /// The phrase does not contain the trigger.
        case noMatch
        /// Nothing to try yet: no trigger, no text or nothing said.
        case empty
    }

    /// One piece of the typed result.
    public enum Piece: Sendable, Equatable {
        /// Words from the sentence around the snippet.
        case said(String)
        /// Words of the snippet.
        case typed(String)
        case lineBreak
        /// A fill-in with its value; the clipboard has none, the preview never reads it.
        case variable(SnippetVariable, value: String?)
    }

    public var kind: Kind
    public var pieces: [Piece]

    public init(kind: Kind, pieces: [Piece] = []) {
        self.kind = kind
        self.pieces = pieces
    }

    /// The result as plain text, the clipboard drawn as "{clipboard}".
    public var text: String {
        pieces.map { piece in
            switch piece {
            case .said(let words), .typed(let words): words
            case .lineBreak: "\n"
            case .variable(let variable, let value): value ?? variable.token
            }
        }.joined()
    }
}

public enum SnippetTry {
    /// Runs `phrase` through the rules pass with only this snippet, and returns what lands in the text field.
    public static func run(phrase: String, trigger: String, expansion: String, now: Date,
                           calendar: Calendar = .current) -> SnippetTryResult {
        let said = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !SnippetImport.triggerKey(trigger).isEmpty,
              !expansion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !said.isEmpty else {
            return SnippetTryResult(kind: .empty)
        }
        let snippet = Snippet(trigger: trigger, expansion: expansion)
        let result = RulesPass.run(said, lexicon: Lexicon(snippets: [snippet]), pressEnterEnabled: false,
                                   clipboard: { nil }, now: now)
        if result.wholeTakeSnippet != nil {
            return SnippetTryResult(kind: .onItsOwn, pieces: typed(expansion, now: now, calendar: calendar))
        }
        guard !result.placeholders.isEmpty else {
            return SnippetTryResult(kind: .noMatch, pieces: result.text.isEmpty ? [] : [.said(result.text)])
        }
        var pieces: [SnippetTryResult.Piece] = []
        var rest = result.text[...]
        while let open = rest.range(of: "⟦S") {
            guard let close = rest[open.upperBound...].range(of: "⟧") else { break }
            if open.lowerBound > rest.startIndex { pieces.append(.said(String(rest[..<open.lowerBound]))) }
            let token = String(rest[open.lowerBound..<close.upperBound])
            if result.placeholders[token] != nil { pieces += typed(expansion, now: now, calendar: calendar) }
            rest = rest[close.upperBound...]
        }
        if !rest.isEmpty { pieces.append(.said(String(rest))) }
        return SnippetTryResult(kind: .inSentence, pieces: pieces)
    }

    private static func typed(_ expansion: String, now: Date, calendar: Calendar) -> [SnippetTryResult.Piece] {
        SnippetsText.pieces(expansion).map { piece in
            switch piece {
            case .text(let words): .typed(words)
            case .lineBreak: .lineBreak
            case .variable(let variable): .variable(variable, value: variable.value(now: now, calendar: calendar))
            }
        }
    }
}

// MARK: - Import review

/// Snippets read from Wispr Flow or a file, sorted against the current list, waiting for the user to pick.
public struct SnippetImportReview: Identifiable, Sendable, Equatable {
    public enum Source: Sendable, Equatable {
        case wisprFlow
        case file(name: String, kind: SnippetsFileKind)
    }

    public let id: UUID
    public var source: Source
    public var plan: SnippetImport.Plan

    public init(source: Source, plan: SnippetImport.Plan, id: UUID = UUID()) {
        self.id = id
        self.source = source
        self.plan = plan
    }

    /// "Wispr Flow", "team-snippets.csv".
    public var sourceName: String {
        switch source {
        case .wisprFlow: "Wispr Flow"
        case .file(let name, _): name
        }
    }

    /// New snippets start checked; conflicts keep the user's text until they choose the imported one.
    public var defaultNew: Set<Snippet.ID> { Set(plan.new.map(\.id)) }

    /// "12 snippets: 9 new, 2 differ from yours, 1 already here".
    public var summary: String {
        let total = plan.new.count + plan.conflicts.count + plan.unchanged.count
        var parts: [String] = []
        if !plan.new.isEmpty { parts.append("\(plan.new.count.formatted()) new") }
        if !plan.conflicts.isEmpty {
            parts.append("\(plan.conflicts.count.formatted()) \(plan.conflicts.count == 1 ? "differs" : "differ") from yours")
        }
        if !plan.unchanged.isEmpty { parts.append("\(plan.unchanged.count.formatted()) already here") }
        let head = HubFormat.count(total, "snippet", "snippets")
        return parts.isEmpty ? head : "\(head): \(parts.joined(separator: ", "))"
    }

    /// The line under the list about rows that will not change anything.
    public var footnote: String? {
        var parts: [String] = []
        if !plan.unchanged.isEmpty {
            parts.append(plan.unchanged.count == 1 ? "1 snippet already matches yours." : "\(plan.unchanged.count.formatted()) snippets already match yours.")
        }
        if plan.skipped > 0 {
            let rows = plan.skipped == 1 ? "1 row was" : "\(plan.skipped.formatted()) rows were"
            parts.append("\(rows) skipped: no trigger, no text, a repeat, or over \(SnippetEditorDraft.maxExpansion.formatted()) characters.")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// "Add 9 snippets", "Add 2 and replace 1", "Replace 1".
    public static func applyTitle(new: Int, replacing: Int) -> String {
        switch (new, replacing) {
        case (0, 0): "Add snippets"
        case (_, 0): "Add \(HubFormat.count(new, "snippet", "snippets"))"
        case (0, _): "Replace \(replacing.formatted())"
        default: "Add \(new.formatted()) and replace \(replacing.formatted())"
        }
    }
}

// MARK: - Starters

/// The sample snippets the empty page offers (DESIGN 8.12), added in one click.
public enum SnippetStarters {
    public struct Starter: Sendable, Identifiable {
        public var trigger: String
        public var expansion: String
        public var detail: String
        public var symbol: String
        public var tile: HubTile
        public var id: String { trigger }
    }

    public static let all: [Starter] = [
        Starter(trigger: "meeting agenda",
                expansion: "Agenda for {date}\n1. Updates\n2. Decisions\n3. Next steps",
                detail: "A dated outline", symbol: "calendar", tile: .violet),
        Starter(trigger: "quick follow up",
                expansion: "Thanks for your time today. Could you send me the next steps when you have a moment?",
                detail: "Ask for next steps", symbol: "envelope.fill", tile: .coral),
        Starter(trigger: "print checklist",
                expansion: "Check the size and margins, load the paper and print one test copy.",
                detail: "Before printing", symbol: "list.bullet.clipboard.fill", tile: .mint),
    ]
}
