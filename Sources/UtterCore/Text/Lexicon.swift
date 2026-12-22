import Foundation
import Synchronization

extension Lexicon {
    /// Starred terms, then the most corrected, then file order, as "A, B, C." within `maxCharacters`
    /// (whole terms only). A long list dilutes Whisper, so the default cap is short.
    public func whisperPrompt(maxCharacters: Int = GroqEndpoint.whisperGlossaryMaxCharacters) -> String? {
        var chosen: [String] = []
        var length = 1   // the closing period
        for term in Self.unique(promptOrder.map(\.term)) {
            let cost = term.unicodeScalars.count + (chosen.isEmpty ? 0 : 2)
            guard length + cost <= maxCharacters else { continue }
            chosen.append(term)
            length += cost
        }
        return chosen.isEmpty ? nil : chosen.joined(separator: ", ") + "."
    }

    /// Starred terms (up to 10) plus terms that appear or nearly appear in `text`; at most 40 terms and 80 tokens.
    public func glossary(for text: String, maxTerms: Int = 40, maxTokens: Int = 80) -> [String] {
        let ranked = ranked
        let starred = ranked.filter(\.starred).prefix(10)
        let near = Set(nearMisses(in: text).map(\.id))
        let present = ranked.filter { entry in
            near.contains(entry.id) || TextTools.containsWholeWord(text, entry.term)
                || entry.heardAs.contains { TextTools.containsWholeWord(text, $0) }
        }
        var terms: [String] = []
        for term in Self.unique((starred + present).map(\.term)) where terms.count < maxTerms {
            let candidate = terms + [term]
            if PromptBuilder.estimateTokens(candidate.joined(separator: ", ")) <= maxTokens { terms = candidate }
        }
        return terms
    }

    /// Replaces heard-as variants with terms (case-insensitive, whole word, longest first)
    /// and normalizes the case of distinctive terms. Returns the IDs of entries that fired.
    public func applyReplacements(_ text: String) -> (text: String, used: [UUID]) {
        guard !entries.isEmpty, !text.isEmpty else { return (text, []) }
        let matcher = ReplacementMatcher.cached(for: entries)
        guard let regex = matcher.pattern.regex else { return (text, []) }
        var output = text
        var used: [UUID] = []
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        for match in matches.reversed() {
            guard let range = Range(match.range, in: text) else { continue }
            let found = text[range]
            guard let replacement = matcher.table[ReplacementMatcher.key(found)] else { continue }
            let term = Self.inDomain(text, at: range) && !replacement.term.contains(" ")
                ? replacement.term.lowercased()
                : Self.sentenceCased(replacement.term, found: found, startsSentence: Self.startsSentence(text, at: range))
            guard term != found, let target = Range(match.range, in: output) else { continue }
            output.replaceSubrange(target, with: term)
            if !used.contains(replacement.id) { used.insert(replacement.id, at: 0) }
        }
        return (output, used)
    }

    /// An all-lowercase term ("pull request", "prod branch") keeps a capital the speaker's sentence start had.
    static func sentenceCased(_ term: String, found: Substring, startsSentence: Bool) -> String {
        guard startsSentence, found.first?.isUppercase == true, let first = term.first, first.isLowercase,
              !term.contains(where: \.isUppercase) else { return term }
        return first.uppercased() + term.dropFirst()
    }

    /// Part of a host name ("docs.superbase.com", "supabase.io"), where a term is written in lowercase.
    /// A file name such as "Supabase.ts" is not a host.
    static func inDomain(_ text: String, at range: Range<String.Index>) -> Bool {
        if range.lowerBound > text.startIndex {
            let dot = text.index(before: range.lowerBound)
            if text[dot] == ".", dot > text.startIndex, text[text.index(before: dot)].isLetter { return true }
        }
        let after = text[range.upperBound...]
        guard after.first == "." else { return false }
        let label = after.dropFirst().prefix { $0.isLetter }
        return topLevelDomains.contains(label.lowercased())
    }

    private static let topLevelDomains: Set<String> = ["com", "io", "dev", "ai", "app", "org", "net", "co", "so", "gg", "xyz", "cloud"]

    private static func startsSentence(_ text: String, at range: Range<String.Index>) -> Bool {
        let before = text[..<range.lowerBound]
        guard let last = before.last(where: { $0 != " " && $0 != "\t" }) else { return true }
        return ".!?\n".contains(last)
    }

    /// Dictionary terms with a fuzzy or phonetic near-miss in `text` that is not already spelled right.
    public func nearMisses(in text: String) -> [DictionaryEntry] {
        guard !entries.isEmpty, !text.isEmpty else { return [] }
        let maxWords = entries.map { $0.term.split(separator: " ").count }.max() ?? 1
        let index = NearMissIndex(text: text, maxWords: min(maxWords + 1, 5))
        return entries.filter { index.hasNearMiss(for: $0.term) }
    }

    /// The bundled seed dictionary (Resources/Seeds/dictionary_seed.txt), for yapnip-cli and tests.
    public static func bundledSeed() -> Lexicon {
        guard let url = Bundle.module.url(forResource: "dictionary_seed", withExtension: "txt", subdirectory: "Seeds"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return .empty }
        let terms = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
        return Lexicon(entries: terms.map { DictionaryEntry(term: $0, source: .seed, createdAt: .distantPast) })
    }

    /// Starred first, then most used; ties keep file order.
    private var ranked: [DictionaryEntry] {
        entries.enumerated().sorted { a, b in
            if a.element.starred != b.element.starred { return a.element.starred }
            if a.element.useCount != b.element.useCount { return a.element.useCount > b.element.useCount }
            return a.offset < b.offset
        }.map(\.element)
    }

    /// Starred first, then the terms the rules pass corrected most often (`useCount` counts replacements that
    /// changed the text), then file order, which an imported list ranks most-misspelled first.
    private var promptOrder: [DictionaryEntry] {
        entries.enumerated().sorted { a, b in
            let x = a.element, y = b.element
            if x.starred != y.starred { return x.starred }
            if x.useCount != y.useCount { return x.useCount > y.useCount }
            return a.offset < b.offset
        }.map(\.element)
    }

    private static func unique(_ terms: [String]) -> [String] {
        var seen = Set<String>()
        return terms.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }
}

/// Multiword terms and terms with an inner capital, digit or dot: safe to case-correct anywhere.
func isDistinctiveTerm(_ term: String) -> Bool {
    if term.contains(" ") { return true }
    return term.dropFirst().contains { $0.isUppercase || $0.isNumber || $0 == "." }
}

/// The compiled replacement table for one dictionary snapshot, cached because the dictionary rarely changes.
final class ReplacementMatcher: Sendable {
    struct Replacement: Sendable {
        let term: String
        let id: UUID
    }

    let pattern: TextPattern
    let table: [String: Replacement]

    private static let cache = Mutex<[Int: ReplacementMatcher]>([:])

    static func cached(for entries: [DictionaryEntry]) -> ReplacementMatcher {
        var hasher = Hasher()
        for entry in entries {
            hasher.combine(entry.id)
            hasher.combine(entry.term)
            hasher.combine(entry.heardAs)
            hasher.combine(entry.starred)
        }
        let fingerprint = hasher.finalize()
        if let hit = cache.withLock({ $0[fingerprint] }) { return hit }
        let matcher = ReplacementMatcher(entries: entries)
        cache.withLock { cache in
            if cache.count >= 4 { cache.removeAll() }
            cache[fingerprint] = matcher
        }
        return matcher
    }

    /// Everyday words an accent turns P-words into ("broad" for prod, "board" for pull, "Bing" for Ping).
    /// They are replaced only inside a heard-as phrase ("broad branch"), never on their own.
    static let neverAlone: Set<String> = ["broad", "board", "bing"]

    static func key(_ text: some StringProtocol) -> String {
        text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private init(entries: [DictionaryEntry]) {
        var table: [String: Replacement] = [:]
        for entry in entries.sorted(by: { $0.starred && !$1.starred }) {
            let term = entry.term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty else { continue }
            var keys = entry.heardAs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && !Self.neverAlone.contains($0.lowercased()) }
            if isDistinctiveTerm(term) { keys.append(term) }
            for key in keys.map(Self.key) where table[key] == nil {
                table[key] = Replacement(term: term, id: entry.id)
            }
        }
        let alternatives = table.keys.sorted { ($0.count, $0) > ($1.count, $1) }.map { key in
            key.split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: #"\s+"#)
        }
        let body = alternatives.isEmpty ? "(?!)" : alternatives.joined(separator: "|")
        pattern = TextPattern(#"(?<![\p{L}\p{N}_])(?:"# + body + #")(?![\p{L}\p{N}_])"#, .caseInsensitive)
        self.table = table
    }
}

/// Distinct word n-grams of a transcript, indexed for near-miss lookups against dictionary terms.
struct NearMissIndex {
    private struct Candidate {
        let original: String
        let norm: [UInt32]
        let words: Int
    }

    private var candidates: [Candidate] = []
    /// Exact n-grams, so "already spelled right" is a set lookup.
    private var originals: Set<String> = []
    private var byNorm: [[UInt32]: [Int]] = [:]
    private var byKey: [String: [Int]] = [:]
    /// First scalar and length, so the edit-distance scan only visits plausible lengths.
    private var byShape: [UInt64: [Int]] = [:]

    init(text: String, maxWords: Int) {
        let words = TextTools.tokens(text).map { String(text[$0.core]) }
        for n in 1...max(1, maxWords) where n <= words.count {
            for start in 0...(words.count - n) {
                add(words[start..<start + n].joined(separator: " "), words: n)
            }
        }
        // Parts of URLs, emails, paths and file names ("docs.superbase.com" holds "superbase").
        for word in words where word.contains(where: { "./@_-:".contains($0) }) {
            for part in word.split(whereSeparator: { "./@_-:".contains($0) }) { add(String(part), words: 1) }
        }
    }

    private mutating func add(_ original: String, words: Int) {
        guard originals.insert(original).inserted else { return }
        let norm = Phonetic.normalized(original)
        guard norm.count >= 3 else { return }
        let index = candidates.count
        candidates.append(Candidate(original: original, norm: norm, words: words))
        byNorm[norm, default: []].append(index)
        byKey[Phonetic.key(original), default: []].append(index)
        byShape[Self.shape(norm[0], norm.count), default: []].append(index)
    }

    private static func shape(_ first: UInt32, _ length: Int) -> UInt64 { UInt64(first) << 16 | UInt64(length) }

    func hasNearMiss(for rawTerm: String) -> Bool {
        let term = rawTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !originals.contains(term) else { return false }
        let termNorm = Phonetic.normalized(term)
        guard termNorm.count >= 3 else { return false }
        let termWords = max(1, term.split(separator: " ").count)
        let allowedWords = max(1, termWords - 1)...(termWords + 1)
        func eligible(_ i: Int) -> Bool { allowedWords.contains(candidates[i].words) }

        if let hits = byNorm[termNorm], hits.contains(where: eligible) { return true }

        let key = Phonetic.key(term)
        if key.count >= 3, let hits = byKey[key], hits.contains(where: { i in
            eligible(i) && Phonetic.distance(candidates[i].norm, termNorm, max: max(2, termNorm.count / 2)) != nil
        }) {
            return true
        }

        let limit = termNorm.count >= 8 ? 2 : (termNorm.count >= 4 ? 1 : 0)
        guard limit > 0 else { return false }
        for length in (termNorm.count - limit)...(termNorm.count + limit) {
            guard let hits = byShape[Self.shape(termNorm[0], length)] else { continue }
            if hits.contains(where: { eligible($0) && Phonetic.distance(candidates[$0].norm, termNorm, max: limit) != nil }) {
                return true
            }
        }
        return false
    }
}
