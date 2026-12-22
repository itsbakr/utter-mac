import Foundation

/// Teach Yapnip (SPEC 9.11): finds heard-as spellings worth adding to the dictionary in the user's own history.
/// Pure and deterministic; precision over recall, because a wrong heard-as variant rewrites every later take.
///
/// Two kinds of evidence:
/// - **Cleanup fixed it.** The word diff of a take's Whisper text against its final text has a substitution of
///   1 to 3 words that sounds like what replaced it, and the replacement is a dictionary term or a distinctive
///   term (an inner capital, digit or dot, or an acronym). A substitution that names no term on its own may take
///   the unchanged word after or before it when that makes a dictionary phrase term ("broad branch" to
///   "prod branch"). It must recur in `minTakes` distinct takes.
/// - **Still misheard.** Words left unchanged in the final text that sound like a dictionary term, in at least
///   `minUnfixedTakes` distinct takes.
///
/// Spellings the dictionary already has, grammar (plurals, case, punctuation, numbers) and rewording are never
/// suggested. A single everyday word is never suggested alone: it becomes a two-word phrase when its takes share
/// the next word (or the previous one), and is dropped otherwise.
public enum CorrectionMiner {
    public struct Options: Sendable {
        public var minTakes = 2
        public var minUnfixedTakes = 3
        public var limit = 12
        public var exampleLimit = 5
        public var maxPhraseWords = 3

        public init() {}
    }

    /// The identity of a suggestion: lowercased heard-as and term.
    public static func key(heardAs: String, term: String) -> String {
        LexiconFiles.clean(heardAs).lowercased() + " \u{2192} " + LexiconFiles.clean(term).lowercased()
    }

    /// `decided` holds the keys already accepted or dismissed. `isCommonWord` says whether a single word is an
    /// everyday word (the app adds its spell checker to `CommonWords.isCommon`).
    public static func suggestions(samples: [LearnSample], entries: [DictionaryEntry], decided: Set<String>,
                                   isCommonWord: (String) -> Bool = CommonWords.isCommon,
                                   options: Options = Options()) -> [LearnSuggestion] {
        let index = TermIndex(entries)
        var occurrences: [Occurrence] = []
        for sample in samples {
            occurrences += Self.occurrences(in: sample, index: index, isCommonWord: isCommonWord, options: options)
        }

        var groups: [String: [Occurrence]] = [:]
        var needsPhrase: [String: [Occurrence]] = [:]
        for occurrence in occurrences {
            let key = key(heardAs: occurrence.heard, term: occurrence.term)
            if occurrence.singleCommonWord {
                needsPhrase[key, default: []].append(occurrence)
            } else {
                groups[key, default: []].append(occurrence)
            }
        }
        for (_, list) in needsPhrase {
            guard let phrase = phraseForm(of: list, options: options) else { continue }
            let key = key(heardAs: phrase.first?.heard ?? "", term: phrase.first?.term ?? "")
            guard !index.isKnown(heard: phrase.first?.heard ?? "") else { continue }
            groups[key, default: []] += phrase
        }

        var suggestions: [LearnSuggestion] = []
        for (key, list) in groups where !decided.contains(key) {
            guard let suggestion = suggestion(key: key, list, options: options) else { continue }
            suggestions.append(suggestion)
        }
        // The same heard words pointing at two terms: only the stronger one is shown.
        var byHeard: [String: LearnSuggestion] = [:]
        for suggestion in suggestions {
            let heard = suggestion.heardAs.lowercased()
            if let current = byHeard[heard], !isStronger(suggestion, than: current) { continue }
            byHeard[heard] = suggestion
        }
        return byHeard.values.sorted { isStronger($0, than: $1) }.prefix(options.limit).map { $0 }
    }

    // MARK: - Occurrences

    struct Occurrence {
        var heard: String
        var term: String
        var kind: LearnSuggestion.Kind
        var take: TakeID
        var date: Date
        var fixed: Bool
        var singleCommonWord: Bool
        /// The words around the heard words, in the Whisper text and the final text (equal by construction
        /// except at the ends of the text).
        var next: (raw: String, final: String)?
        var previous: (raw: String, final: String)?
    }

    static func occurrences(in sample: LearnSample, index: TermIndex, isCommonWord: (String) -> Bool,
                            options: Options) -> [Occurrence] {
        let a = TextTools.tokens(sample.raw)
        let b = TextTools.tokens(sample.final)
        guard !a.isEmpty, !b.isEmpty else { return [] }
        func spelling(_ tokens: ArraySlice<WordToken>, in text: String) -> String {
            tokens.map { String(text[$0.core]) }.joined(separator: " ")
        }
        var out: [Occurrence] = []
        for hunk in WordDiff.diff(a.map(\.norm), b.map(\.norm)).hunks {
            switch hunk.kind {
            case .replace:
                // The changed words alone, else with the next or the previous unchanged word, so a phrase term
                // ("prod branch") is found from a one-word change ("broad" to "prod").
                // The widened forms must name a dictionary phrase term, and never grow by a function word.
                guard !index.isKnown(heard: spelling(a[hunk.a], in: sample.raw)) else { continue }
                var windows = [(a: hunk.a, b: hunk.b, widened: false)]
                if hunk.a.upperBound < a.count, hunk.b.upperBound < b.count,
                   !CommonWords.isFunctionWord(a[hunk.a.upperBound].norm) {
                    windows.append((hunk.a.lowerBound..<(hunk.a.upperBound + 1),
                                    hunk.b.lowerBound..<(hunk.b.upperBound + 1), true))
                }
                if hunk.a.lowerBound > 0, hunk.b.lowerBound > 0, !CommonWords.isFunctionWord(a[hunk.a.lowerBound - 1].norm) {
                    windows.append(((hunk.a.lowerBound - 1)..<hunk.a.upperBound,
                                    (hunk.b.lowerBound - 1)..<hunk.b.upperBound, true))
                }
                for window in windows where (1...options.maxPhraseWords).contains(window.a.count)
                    && (1...options.maxPhraseWords).contains(window.b.count) {
                    let heard = spelling(a[window.a], in: sample.raw)
                    let target = spelling(b[window.b], in: sample.final)
                    guard let classified = classify(heard: heard, heardTokens: a[window.a], target: target,
                                                    targetTokens: b[window.b], index: index),
                          !window.widened || classified.kind == .newVariant else { continue }
                    var occurrence = Occurrence(heard: heard, term: classified.term, kind: classified.kind,
                                                take: sample.id, date: sample.createdAt, fixed: true,
                                                singleCommonWord: window.a.count == 1
                                                    && isCommonWord(a[window.a.lowerBound].norm))
                    if window.a.upperBound < a.count, window.b.upperBound < b.count {
                        occurrence.next = (String(sample.raw[a[window.a.upperBound].core]),
                                           String(sample.final[b[window.b.upperBound].core]))
                    }
                    if window.a.lowerBound > 0, window.b.lowerBound > 0 {
                        occurrence.previous = (String(sample.raw[a[window.a.lowerBound - 1].core]),
                                               String(sample.final[b[window.b.lowerBound - 1].core]))
                    }
                    out.append(occurrence)
                    break
                }
            case .same:
                guard !index.isEmpty else { continue }
                out += misheard(in: a[hunk.a], text: sample.raw, sample: sample, index: index,
                                isCommonWord: isCommonWord, options: options)
            case .delete, .insert:
                continue
            }
        }
        return out
    }

    /// The term for a substitution, or nil when it is grammar, rewording or a plain spelling of the same word.
    private static func classify(heard: String, heardTokens: ArraySlice<WordToken>, target: String,
                                 targetTokens: ArraySlice<WordToken>,
                                 index: TermIndex) -> (term: String, kind: LearnSuggestion.Kind)? {
        let heardKey = heardTokens.map(\.norm).joined()
        let targetKey = targetTokens.map(\.norm).joined()
        guard heard.count >= 2, target.count <= LexiconFiles.maxTermLength,
              (heardTokens + targetTokens).allSatisfy({ $0.norm.count <= 30 }),
              !targetTokens.allSatisfy({ CommonWords.isFunctionWord($0.norm) || $0.norm.allSatisfy(\.isNumber) }),
              !isInflection(heardKey, targetKey), !index.isKnown(heard: heard) else { return nil }
        // Same letters, same word count: only case or punctuation changed.
        if heardKey == targetKey, heardTokens.count == targetTokens.count { return nil }
        guard soundsAlike(heardKey, targetKey) else { return nil }
        if let entry = index.entry(forTerm: target) { return (entry.term, .newVariant) }
        guard isNewTermShaped(target) else { return nil }
        return (target, .newTerm)
    }

    /// Windows of 1 to 3 unchanged words that sound like a dictionary term.
    private static func misheard(in tokens: ArraySlice<WordToken>, text: String, sample: LearnSample,
                                 index: TermIndex, isCommonWord: (String) -> Bool,
                                 options: Options) -> [Occurrence] {
        var out: [Occurrence] = []
        let maxWords = min(options.maxPhraseWords, index.maxWords + 1)
        // Each word is tested once, not once per window it is in.
        let function = tokens.map { CommonWords.functionWords.contains($0.norm) }
        var common: [Int: Bool] = [:]
        for start in tokens.indices {
            let offset = start - tokens.startIndex
            for length in 1...maxWords where start + length <= tokens.endIndex {
                let window = tokens[start..<(start + length)]
                if length == 1 {
                    if function[offset] { continue }
                    let everyday = common[offset] ?? isCommonWord(tokens[start].norm)
                    common[offset] = everyday
                    if everyday { continue }
                } else if function[offset] || function[offset + length - 1] {
                    continue
                }
                guard index.mayMatch(letterCount: window.reduce(0) { $0 + $1.norm.utf8.count }) else { continue }
                let letters = window.map(\.norm).joined()
                guard let entry = index.soundAlike(letters, words: length) else { continue }
                let heard = window.map { String(text[$0.core]) }.joined(separator: " ")
                guard !index.isKnown(heard: heard) else { continue }
                // Words that hold the term itself ("papers" for "paper", "Zentrix app" for "Zentrix") are the
                // term spelled right with more around it.
                let term = TextTools.norm(entry.term)
                guard letters == term || !letters.contains(term) else { continue }
                out.append(Occurrence(heard: heard, term: entry.term, kind: .newVariant, take: sample.id,
                                      date: sample.createdAt, fixed: false, singleCommonWord: false))
            }
        }
        return out
    }

    // MARK: - Aggregation

    /// The two-word phrase of a single everyday word, from the neighbour most of its takes share.
    private static func phraseForm(of list: [Occurrence], options: Options) -> [Occurrence]? {
        var best: [Occurrence] = []
        for side in [true, false] {
            var byNeighbour: [String: [Occurrence]] = [:]
            for occurrence in list {
                guard let neighbour = side ? occurrence.next : occurrence.previous,
                      !CommonWords.isFunctionWord(neighbour.raw) else { continue }
                byNeighbour[neighbour.raw.lowercased() + "|" + neighbour.final.lowercased(), default: []]
                    .append(occurrence)
            }
            for (_, group) in byNeighbour {
                guard Set(group.map(\.take)).count >= options.minTakes,
                      Set(group.map(\.take)).count > Set(best.map(\.take)).count else { continue }
                best = group.map { occurrence in
                    var phrase = occurrence
                    guard let neighbour = side ? occurrence.next : occurrence.previous else { return phrase }
                    phrase.heard = side ? occurrence.heard + " " + neighbour.raw : neighbour.raw + " " + occurrence.heard
                    phrase.term = side ? occurrence.term + " " + neighbour.final : neighbour.final + " " + occurrence.term
                    phrase.singleCommonWord = false
                    return phrase
                }
            }
        }
        return best.isEmpty ? nil : best
    }

    private static func suggestion(key: String, _ list: [Occurrence], options: Options) -> LearnSuggestion? {
        let takes = Set(list.map(\.take))
        let fixedTakes = Set(list.filter(\.fixed).map(\.take))
        let needed = fixedTakes.isEmpty ? options.minUnfixedTakes : options.minTakes
        guard takes.count >= needed, let newest = list.max(by: { $0.date < $1.date }) else { return nil }
        var examples: [TakeID] = []
        for occurrence in list.sorted(by: { $0.date > $1.date }) where !examples.contains(occurrence.take) {
            examples.append(occurrence.take)
            if examples.count == options.exampleLimit { break }
        }
        let kind: LearnSuggestion.Kind = list.contains { $0.kind == .newVariant } ? .newVariant : .newTerm
        let term = kind == .newVariant
            ? (list.first { $0.kind == .newVariant }?.term ?? newest.term)
            : mostCommon(list.map(\.term))
        return LearnSuggestion(id: key, heardAs: mostCommon(list.map { $0.heard.lowercased() }), term: term,
                               kind: kind, evidence: fixedTakes.isEmpty ? .stillMisheard : .cleanupFixed,
                               count: takes.count, fixedCount: fixedTakes.count, lastSeen: newest.date,
                               exampleTakeIDs: examples)
    }

    private static func isStronger(_ a: LearnSuggestion, than b: LearnSuggestion) -> Bool {
        if a.count != b.count { return a.count > b.count }
        if a.fixedCount != b.fixedCount { return a.fixedCount > b.fixedCount }
        if a.lastSeen != b.lastSeen { return a.lastSeen > b.lastSeen }
        return a.id < b.id
    }

    /// The most frequent spelling; ties go to the first seen.
    private static func mostCommon(_ values: [String]) -> String {
        var counts: [String: Int] = [:]
        for value in values { counts[value, default: 0] += 1 }
        return values.max { counts[$0, default: 0] < counts[$1, default: 0] } ?? ""
    }

    // MARK: - Word tests

    /// Same consonant skeleton, or close letters: at most a third of the longer side differs.
    static func soundsAlike(_ a: String, _ b: String) -> Bool {
        guard !a.isEmpty, !b.isEmpty else { return false }
        if Phonetic.key(a) == Phonetic.key(b) { return true }
        let x = Phonetic.normalized(a), y = Phonetic.normalized(b)
        let limit = max(1, Int(0.34 * Double(max(x.count, y.count))))
        return Phonetic.distance(x, y, max: limit) != nil
    }

    /// Plural and possessive pairs ("deploy", "deploys") are grammar.
    private static func isInflection(_ a: String, _ b: String) -> Bool {
        let (short, long) = a.count <= b.count ? (a, b) : (b, a)
        return long == short + "s" || long == short + "es"
    }

    /// A term worth adding when the dictionary lacks it: a word with an inner capital, digit or dot, a phrase
    /// with one such word or a capitalized word after its first, or an acronym of 2 to 6 capitals.
    static func isNewTermShaped(_ text: String) -> Bool {
        let words = text.split(separator: " ")
        func distinctive(_ word: Substring) -> Bool {
            word.dropFirst().contains { $0.isUppercase || $0.isNumber || $0 == "." }
        }
        func acronym(_ word: Substring) -> Bool {
            (2...6).contains(word.count) && word.allSatisfy { $0.isUppercase && $0.isLetter }
        }
        if words.count == 1, let word = words.first { return distinctive(word) || acronym(word) }
        return words.contains { distinctive($0) || acronym($0) }
            || words.dropFirst().contains { $0.first?.isUppercase == true }
    }
}

/// Dictionary terms and their heard-as spellings, indexed for the miner. One index serves one mining run and
/// remembers the answer for each word window it has seen, because takes repeat their words.
final class TermIndex {
    private struct Term {
        var entry: DictionaryEntry
        var letters: [UInt32]
        var key: String
        var words: Int
    }

    private var byTerm: [String: DictionaryEntry] = [:]
    private var known: Set<String> = []
    private var byKey: [String: [Int]] = [:]
    private var byFirst: [UInt32: [Int]] = [:]
    private var terms: [Term] = []
    private var seen: [String: Int] = [:]
    private(set) var maxWords = 0
    private var shortest = Int.max
    private var longest = 0

    init(_ entries: [DictionaryEntry]) {
        for entry in entries {
            byTerm[entry.term.lowercased()] = entry
            known.insert(LexiconFiles.clean(entry.term).lowercased())
            for variant in entry.heardAs { known.insert(LexiconFiles.clean(variant).lowercased()) }
            let letters = Phonetic.normalized(entry.term)
            guard letters.count >= 4, let first = letters.first else { continue }
            let words = entry.term.split(separator: " ").count
            let key = Self.key(TextTools.norm(entry.term))
            maxWords = max(maxWords, words)
            shortest = min(shortest, letters.count)
            longest = max(longest, letters.count)
            byKey[key, default: []].append(terms.count)
            byFirst[first, default: []].append(terms.count)
            terms.append(Term(entry: entry, letters: letters, key: key, words: words))
        }
    }

    var isEmpty: Bool { terms.isEmpty }

    func entry(forTerm term: String) -> DictionaryEntry? { byTerm[LexiconFiles.clean(term).lowercased()] }

    /// Already a term or a heard-as spelling of one.
    func isKnown(heard: String) -> Bool { known.contains(LexiconFiles.clean(heard).lowercased()) }

    /// False when no term is close enough in length for `soundAlike` to match (it allows 2 letters, or a
    /// quarter of the longer side); a cheap test before a window's letters are joined.
    func mayMatch(letterCount count: Int) -> Bool {
        guard count >= 4, !terms.isEmpty else { return false }
        let slack = max(2, Int(0.25 * Double(max(count, longest))))
        return count >= shortest - slack && count <= longest + slack
    }

    /// A term that `letters` (joined lowercase letters and digits of `words` words) sounds like but does not
    /// spell: the same key within 2 letters of length, or the same first letter within an edit distance of a
    /// quarter of the longer side.
    func soundAlike(_ letters: String, words: Int) -> DictionaryEntry? {
        let memo = letters + "|" + String(words)
        if let index = seen[memo] { return index < 0 ? nil : terms[index].entry }
        let scalars = letters.unicodeScalars.map(\.value)
        let key = Self.key(letters)
        func matches(_ term: Term) -> Bool {
            // The same letters in as many words is the term itself in another case.
            if term.letters == scalars { return term.words != words }
            if term.key == key, abs(term.letters.count - scalars.count) <= 2 { return true }
            let limit = max(1, Int(0.25 * Double(max(term.letters.count, scalars.count))))
            return abs(term.letters.count - scalars.count) <= limit
                && Phonetic.distance(term.letters, scalars, max: limit) != nil
        }
        let candidates = (byKey[key] ?? []) + (scalars.first.flatMap { byFirst[$0] } ?? [])
        let found = candidates.first { matches(terms[$0]) }
        seen[memo] = found ?? -1
        return found.map { terms[$0].entry }
    }

    /// `Phonetic.key` for lowercase ASCII letters and digits, without building characters (the miner keys
    /// every word window); anything else goes to `Phonetic.key`.
    static func key(_ letters: String) -> String {
        let bytes = Array(letters.utf8)
        guard bytes.allSatisfy({ $0 < 0x80 }) else { return Phonetic.key(letters) }
        let vowels: Set<UInt8> = Set("aeiouy".utf8)
        var out: [UInt8] = []
        var vowelSinceLast = false
        func push(_ c: UInt8) {
            if out.last != c || vowelSinceLast { out.append(c) }
            vowelSinceLast = false
        }
        var i = 0
        while i < bytes.count {
            let c = bytes[i]
            let next: UInt8? = i + 1 < bytes.count ? bytes[i + 1] : nil
            switch Character(UnicodeScalar(c)) {
            case "a", "e", "i", "o", "u", "y", "h", "w":
                if out.isEmpty, vowels.contains(c) { out.append(UInt8(ascii: "a")) }
                if vowels.contains(c) { vowelSinceLast = true }
            case "b", "p":
                if c == UInt8(ascii: "p"), next == UInt8(ascii: "h") {
                    push(UInt8(ascii: "f"))
                    i += 1
                } else {
                    push(UInt8(ascii: "b"))
                }
            case "c":
                if let next, Set("eiy".utf8).contains(next) { push(UInt8(ascii: "s")) } else { push(UInt8(ascii: "k")) }
                if next == UInt8(ascii: "k") { i += 1 }
            case "k", "q", "g": push(UInt8(ascii: "k"))
            case "d", "t": push(UInt8(ascii: "t"))
            case "f", "v": push(UInt8(ascii: "f"))
            case "s", "z": push(UInt8(ascii: "s"))
            case "x":
                push(UInt8(ascii: "k"))
                push(UInt8(ascii: "s"))
            default: push(c)
            }
            i += 1
        }
        return String(decoding: out, as: UTF8.self)
    }
}
