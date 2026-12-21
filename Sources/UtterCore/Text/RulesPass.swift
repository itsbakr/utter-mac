import Foundation

public struct RulesFlags: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let fillersOrHedges = RulesFlags(rawValue: 1 << 0)
    public static let correction = RulesFlags(rawValue: 1 << 1)
    public static let spokenFormatting = RulesFlags(rawValue: 1 << 2)
    public static let glossaryNearMiss = RulesFlags(rawValue: 1 << 3)
    public static let snippetPlaceholder = RulesFlags(rawValue: 1 << 4)
}

public struct RulesResult: Sendable, Equatable {
    public var text: String
    public var wordCount: Int
    public var flags: RulesFlags
    public var pressEnter: Bool
    /// True when the take was only "press enter".
    public var pressEnterOnly: Bool
    /// Placeholder token ("⟦S1⟧") to expanded snippet text.
    public var placeholders: [String: String]
    /// Set when the whole take was one snippet trigger; `text` is then the expansion.
    public var wholeTakeSnippet: UUID?
    public var snippetsUsed: [UUID]
    /// Words the mid-sentence snippet expansions differ from their spoken triggers by; the take's word counts
    /// leave them out (SPEC 9.9).
    public var snippetWords: Int
    public var dictionaryUsed: [UUID]
    public var hadSpokenNewLine: Bool

    public init(text: String) {
        self.text = text
        self.wordCount = 0
        self.flags = []
        self.pressEnter = false
        self.pressEnterOnly = false
        self.placeholders = [:]
        self.wholeTakeSnippet = nil
        self.snippetsUsed = []
        self.snippetWords = 0
        self.dictionaryUsed = []
        self.hadSpokenNewLine = false
    }

    /// `text` with placeholders replaced by their expansions: the fallback text.
    public var expandedText: String { SnippetExpander.restore(text, placeholders: placeholders) }
}

/// Deterministic cleanup before the LLM (SPEC 5.6). Every pattern is compiled once.
public enum RulesPass {
    public static func run(_ raw: String, lexicon: Lexicon, pressEnterEnabled: Bool,
                           clipboard: @Sendable () -> String? = { nil }, now: Date = Date()) -> RulesResult {
        var flags: RulesFlags = []
        var text = TextTools.normalizeWhitespace(raw)

        let fillers = removeFillers(text)
        text = fillers.text
        if fillers.found { flags.insert(.fillersOrHedges) }
        text = collapseDoubledWords(text)
        text = replaceDashes(text)
        let replaced = lexicon.applyReplacements(text)
        text = replaced.text

        // Press enter runs before snippets so a snippet expansion is never searched for the phrase.
        var pressEnter = false
        if pressEnterEnabled, let stripped = stripPressEnter(text) {
            text = stripped
            pressEnter = true
        }
        text = TextTools.tidy(normalizeEllipses(text))
        if !TextTools.hasAlphanumeric(text) { text = "" }

        let snippets = SnippetExpander.apply(text, snippets: lexicon.snippets, clipboard: clipboard, now: now)
        var result = RulesResult(text: snippets.text)
        result.placeholders = snippets.placeholders
        result.snippetsUsed = snippets.used
        result.snippetWords = snippets.words
        result.wholeTakeSnippet = snippets.wholeTake
        result.dictionaryUsed = replaced.used
        result.pressEnter = pressEnter
        result.pressEnterOnly = pressEnter && text.isEmpty

        if snippets.wholeTake == nil {
            flags.formUnion(markerFlags(text))
            if !snippets.placeholders.isEmpty { flags.insert(.snippetPlaceholder) }
            if !text.isEmpty, !lexicon.nearMisses(in: text).isEmpty { flags.insert(.glossaryNearMiss) }
            result.hadSpokenNewLine = Patterns.spokenNewLine.contains(text)
        }
        result.flags = flags
        result.wordCount = TextTools.wordCount(result.text)
        return result
    }

    /// After the LLM: exact dictionary spellings, dashes to commas, whitespace trim.
    public static func finalPass(_ text: String, lexicon: Lexicon) -> String {
        TextTools.tidy(replaceDashes(lexicon.applyReplacements(text).text))
    }

    // MARK: - Steps

    private enum Patterns {
        static let filler = TextPattern(
            #"(,[ \t]*)?(?<![\p{L}\p{N}'’\-])(um+|uh+|uhm+|erm+|er|hm+|mm+|ah+)(?![\p{L}\p{N}'’\-])([ \t]*,)?"#,
            .caseInsensitive)
        static let doubled = TextPattern(
            #"(?<![\p{L}\p{N}'’])(the|a|an|to|i|and|of|in|is|it|we|you|for|on)(?:\s+\1)+(?![\p{L}\p{N}'’])"#,
            .caseInsensitive)
        static let digitDash = TextPattern(#"(\d)[ \t]*[\x{2013}\x{2014}][ \t]*(\d)"#)
        static let dash = TextPattern(#"[ \t]*[\x{2014}\x{2013}]+[ \t]*"#)
        static let spacedHyphen = TextPattern(#"(?<=\S)[ \t]+-{1,2}[ \t]+(?=\S)"#)
        static let pressEnter = TextPattern(#"\b(?:press|hit)\s+(?:enter|return)\b[\s.,;:!?]*$"#, .caseInsensitive)
        static let trailingConjunction = TextPattern(#"(?:[,;]?\s*\b(?:and then|and|then))?[\s,;:]*$"#, .caseInsensitive)
        static let leadingEllipsis = TextPattern(#"^[ \t]*(?:\.{3,}|…)[ \t]*"#, .anchorsMatchLines)
        static let trailingEllipsis = TextPattern(#"[ \t]*(?:\.{3,}|…)[ \t]*$"#, .anchorsMatchLines)
        static let innerEllipsis = TextPattern(#"(?<=\S)[ \t]*(?:\.{3,}|…)(?=[ \t]+\S)"#)
        static let spokenNewLine = TextPattern(#"\b(?:new ?line|new paragraph)\b"#, .caseInsensitive)
        static let hedges = TextPattern(#"\b(?:you know|i mean|sort of|kind of|basically)\b"#, .caseInsensitive)
        static let like = TextPattern(#"\blike\b"#, .caseInsensitive)
        static let leadingSo = TextPattern(#"^\W*(?:(?:okay|ok)\W+)?so\b"#, .caseInsensitive)
        static let correction = TextPattern(
            #"\b(?:actually|no,? wait|wait|sorry|scratch that|make that|rather|no,? no|let me rephrase)\b"#,
            .caseInsensitive)
        static let spokenFormatting = TextPattern(
            #"\b(?:new ?line|new paragraph|bullet(?: point)?|number one|first|second|period|comma|colon|semicolon|question mark|exclamation (?:mark|point)|dot|at sign|slash|underscore|dash|hyphen)\b"#,
            .caseInsensitive)
    }

    /// Words before "like" that make it a verb or a comparison, not a filler.
    private static let likeNotFiller: Set<String> = [
        "would", "i'd", "we'd", "you'd", "they'd", "he'd", "she'd", "look", "looks", "looked", "looking",
        "seem", "seems", "feel", "feels", "felt", "something", "anything", "nothing", "don't", "didn't",
        "do", "does", "doesn't", "just", "sounds", "more", "much", "really",
    ]

    /// Words before "press enter" that make it ordinary text ("tell them to press enter").
    private static let pressEnterGuards: Set<String> = [
        "to", "don't", "dont", "not", "never", "can't", "cannot", "didn't", "won't", "shouldn't", "you",
    ]

    static func removeFillers(_ text: String) -> (text: String, found: Bool) {
        let matches = Patterns.filler.matches(text)
        guard !matches.isEmpty else { return (text, false) }
        var output = ""
        var cursor = text.startIndex
        var capitalizeNext = false
        var found = false
        for match in matches {
            guard let whole = Range(match.range, in: text),
                  let word = Range(match.range(at: 2), in: text) else { continue }
            let filler = text[word]
            if filler.count > 1, filler == filler.uppercased() { continue }   // ER, MM: acronyms
            if match.range(at: 1).location == NSNotFound, precededByDigit(text, before: word.lowerBound) {
                continue   // "5 mm" is a unit; "at 2, uh," is a filler
            }
            found = true
            append(text[cursor..<whole.lowerBound], to: &output, capitalize: &capitalizeNext)
            let atSentenceStart = TextTools.endsSentence(output)
            if atSentenceStart, filler.first?.isUppercase == true { capitalizeNext = true }
            output += " "
            cursor = whole.upperBound
        }
        append(text[cursor...], to: &output, capitalize: &capitalizeNext)
        return (TextTools.tidy(output), found)
    }

    private static func append(_ segment: Substring, to output: inout String, capitalize: inout Bool) {
        guard capitalize, let first = segment.firstIndex(where: { $0.isLetter || $0.isNumber }) else {
            output += segment
            return
        }
        capitalize = false
        let wordEnd = segment[first...].firstIndex(where: { !$0.isLetter }) ?? segment.endIndex
        let word = segment[first..<wordEnd]
        if word == word.lowercased(), segment[first].isLetter {
            output += segment[..<first] + word.prefix(1).uppercased() + word.dropFirst() + segment[wordEnd...]
        } else {
            output += segment
        }
    }

    private static func precededByDigit(_ text: String, before index: String.Index) -> Bool {
        var i = index
        while i > text.startIndex {
            i = text.index(before: i)
            let c = text[i]
            if c == " " || c == "\t" { continue }
            return c.isNumber
        }
        return false
    }

    static func collapseDoubledWords(_ text: String) -> String {
        Patterns.doubled.replace(text, with: "$1")
    }

    static func replaceDashes(_ text: String) -> String {
        var t = Patterns.digitDash.replace(text, with: "$1-$2")
        t = Patterns.dash.replace(t, with: ", ")
        t = Patterns.spacedHyphen.replace(t, with: ", ")
        return TextTools.tidy(t)
    }

    /// Strips a trailing "press enter", "press return", "hit enter" or "hit return"; nil when there is none.
    static func stripPressEnter(_ text: String) -> String? {
        guard let match = Patterns.pressEnter.firstMatch(text),
              let range = Range(match.range, in: text) else { return nil }
        let before = text[..<range.lowerBound]
        if let previous = TextTools.lastWord(before)?.lowercased().replacingOccurrences(of: "’", with: "'"),
           pressEnterGuards.contains(previous) {
            return nil
        }
        let endedSentence = text[range].contains { ".!?".contains($0) }
        var rest = Patterns.trailingConjunction.replace(String(before), with: "")
        rest = rest.trimmingCharacters(in: .whitespacesAndNewlines)
        if endedSentence, let last = rest.last, last.isLetter || last.isNumber || last == ")" || last == "\"" {
            rest += "."
        }
        return rest
    }

    static func normalizeEllipses(_ text: String) -> String {
        var t = Patterns.leadingEllipsis.replace(text, with: "")
        t = Patterns.trailingEllipsis.replace(t, with: ".")
        return Patterns.innerEllipsis.replace(t, with: ",")
    }

    static func markerFlags(_ text: String) -> RulesFlags {
        var flags: RulesFlags = []
        if Patterns.hedges.contains(text) || Patterns.leadingSo.contains(text) || hasFillerLike(text) {
            flags.insert(.fillersOrHedges)
        }
        if Patterns.correction.contains(text) { flags.insert(.correction) }
        if Patterns.spokenFormatting.contains(text) { flags.insert(.spokenFormatting) }
        return flags
    }

    private static func hasFillerLike(_ text: String) -> Bool {
        for match in Patterns.like.matches(text) {
            guard let range = Range(match.range, in: text) else { continue }
            let previous = TextTools.lastWord(text[..<range.lowerBound])?.lowercased()
                .replacingOccurrences(of: "’", with: "'")
            if let previous, likeNotFiller.contains(previous) { continue }
            return true
        }
        return false
    }
}

// MARK: - Shared text helpers for the Text, Prompt and Pipeline files

/// A compiled NSRegularExpression. Invalid patterns compile to nil and match nothing; tests cover every pattern.
struct TextPattern: @unchecked Sendable {
    let regex: NSRegularExpression?

    init(_ pattern: String, _ options: NSRegularExpression.Options = []) {
        regex = try? NSRegularExpression(pattern: pattern, options: options)
    }

    func replace(_ text: String, with template: String) -> String {
        guard let regex else { return text }
        return regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text),
                                              withTemplate: template)
    }

    func matches(_ text: String) -> [NSTextCheckingResult] {
        regex?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? []
    }

    func firstMatch(_ text: String) -> NSTextCheckingResult? {
        regex?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
    }

    func contains(_ text: String) -> Bool { firstMatch(text) != nil }
}

/// A whitespace-separated token with its comparison form (lowercase letters and digits only).
struct WordToken {
    let range: Range<String.Index>
    /// The token without surrounding punctuation.
    let core: Range<String.Index>
    let norm: String
}

enum TextTools {
    private static let horizontalSpace = TextPattern(#"[ \t ]+"#)
    private static let spaceBeforePunctuation = TextPattern(#" +([,.;:!?]+)(?=\s|$)"#)
    private static let repeatedCommas = TextPattern(#",(?:[ \t]*,)+"#)
    private static let commaBeforeStop = TextPattern(#",[ \t]*([.!?])"#)
    /// "done., next" loses the comma; "e.g., next" keeps it (a single letter before the stop).
    private static let commaAfterStop = TextPattern(#"(?<=\p{L}{2}|\p{N}|\))([.!?])[ \t]*,(?=\s|$)|([;:])[ \t]*,"#)
    private static let leadingPunctuation = TextPattern(#"^[ \t]*(?:[,;:]+|\.(?!\.))(?:[ \t]+|$)"#, .anchorsMatchLines)
    private static let trailingLineSpace = TextPattern(#"[ \t]+$"#, .anchorsMatchLines)
    private static let leadingLineSpace = TextPattern(#"(?<=\n)[ \t]+(?=\S)"#)
    private static let trailingComma = TextPattern(#"[,;]+\s*$"#)
    private static let manyNewlines = TextPattern(#"\n{3,}"#)

    /// NFC, single spaces, trimmed lines and text. Newlines are kept.
    static func normalizeWhitespace(_ text: String) -> String {
        let nfc = text.precomposedStringWithCanonicalMapping.replacingOccurrences(of: "\r\n", with: "\n")
        var t = horizontalSpace.replace(nfc, with: " ")
        t = trailingLineSpace.replace(t, with: "")
        t = leadingLineSpace.replace(t, with: "")
        t = manyNewlines.replace(t, with: "\n\n")
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Fixes the debris left by deletions: doubled spaces and commas, spaces before punctuation,
    /// commas next to full stops, leading punctuation and a trailing comma.
    static func tidy(_ text: String) -> String {
        var t = horizontalSpace.replace(text, with: " ")
        t = spaceBeforePunctuation.replace(t, with: "$1")
        t = repeatedCommas.replace(t, with: ",")
        t = commaBeforeStop.replace(t, with: "$1")
        t = commaAfterStop.replace(t, with: "$1$2")
        t = leadingPunctuation.replace(t, with: "")
        t = trailingLineSpace.replace(t, with: "")
        t = leadingLineSpace.replace(t, with: "")
        t = manyNewlines.replace(t, with: "\n\n")
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        t = trailingComma.replace(t, with: "")
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func hasAlphanumeric(_ text: some StringProtocol) -> Bool {
        text.contains { $0.isLetter || $0.isNumber }
    }

    /// Words with at least one letter or digit.
    static func wordCount(_ text: some StringProtocol) -> Int {
        text.split(whereSeparator: \.isWhitespace).filter { $0.contains { $0.isLetter || $0.isNumber } }.count
    }

    /// True when `text` is empty or its last non-space character ends a sentence or a line.
    static func endsSentence(_ text: some StringProtocol) -> Bool {
        guard let last = text.last(where: { $0 != " " && $0 != "\t" }) else { return true }
        return ".!?\n".contains(last)
    }

    static func lastWord(_ text: some StringProtocol) -> String? {
        text.split(whereSeparator: { $0.isWhitespace }).last.map {
            String($0).trimmingCharacters(in: CharacterSet.punctuationCharacters.subtracting(["'", "’"]))
        }
    }

    /// Lowercase letters and digits only.
    static func norm(_ text: some StringProtocol) -> String {
        String(String.UnicodeScalarView(text.lowercased().unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0)
        }))
    }

    /// Lowercase words of letters and digits, joined by single spaces.
    static func phraseKey(_ text: String) -> String {
        tokens(text).map(\.norm).joined(separator: " ")
    }

    /// Whitespace-separated tokens that contain at least one letter or digit.
    static func tokens(_ text: String) -> [WordToken] {
        var out: [WordToken] = []
        var index = text.startIndex
        while index < text.endIndex {
            guard !text[index].isWhitespace else {
                index = text.index(after: index)
                continue
            }
            let start = index
            while index < text.endIndex, !text[index].isWhitespace { index = text.index(after: index) }
            let range = start..<index
            let token = text[range]
            guard let first = token.firstIndex(where: { $0.isLetter || $0.isNumber }),
                  let last = token.lastIndex(where: { $0.isLetter || $0.isNumber }) else { continue }
            let core = first..<text.index(after: last)
            out.append(WordToken(range: range, core: core, norm: norm(text[core])))
        }
        return out
    }

    /// Case-insensitive (unless `caseSensitive`) whole-word search for a phrase.
    static func containsWholeWord(_ text: String, _ phrase: String, caseSensitive: Bool = false) -> Bool {
        guard !phrase.isEmpty else { return false }
        var searchRange = text.startIndex..<text.endIndex
        let options: String.CompareOptions = caseSensitive ? [] : [.caseInsensitive]
        while let found = text.range(of: phrase, options: options, range: searchRange) {
            let beforeOK = found.lowerBound == text.startIndex || !isWordCharacter(text[text.index(before: found.lowerBound)])
            let afterOK = found.upperBound == text.endIndex || !isWordCharacter(text[found.upperBound])
            if beforeOK, afterOK { return true }
            searchRange = text.index(after: found.lowerBound)..<text.endIndex
        }
        return false
    }

    static func isWordCharacter(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" }

    static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        let d = ContinuousClock.now - start
        return Double(d.components.seconds) * 1_000 + Double(d.components.attoseconds) / 1e15
    }
}
