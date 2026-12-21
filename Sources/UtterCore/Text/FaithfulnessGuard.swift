// The word-overlap check adapts Yap Sources/Services/TranscriptCleanupService.swift `isFaithful`, and the
// refusal patterns adapt Blitztext BlitztextShared/AI/RewriteGuard.swift (both MIT).
import Foundation

/// Decides whether the cleanup output is an edit of the transcript or something else (SPEC 5.9).
public enum FaithfulnessGuard {
    /// nil accepts the LLM output; otherwise the reason to fall back to the rules text.
    public static func check(input: String, output: String, lexicon: Lexicon, placeholders: [String]) -> FallbackReason? {
        let out = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard TextTools.hasAlphanumeric(out) else { return .emptyOutput }

        let inputWords = countWords(input)
        if inputWords >= 8 {
            let ratio = Double(countWords(out)) / Double(inputWords)
            if ratio < 0.5 || ratio > 1.4 { return .guardLength }
        }
        if opensWithAnswer(out, input: input) || refuses(out, input: input)
            || !isFaithful(input: input, output: out, vocabulary: lexicon.entries.map(\.term))
            || !keepsSpokenWords(input: input, output: out) {
            return .guardAnswer
        }
        if missesProtectedToken(input: input, output: out, lexicon: lexicon) { return .guardProtectedToken }
        if !placeholdersIntact(out, expected: placeholders) { return .guardPlaceholder }
        return nil
    }

    /// Strips think tags, code fences, wrapping quotes, echoed <transcript> tags and echoed <dictionary> or
    /// <previous> blocks.
    public static func unwrap(_ output: String) -> String { unwrap(output, input: "") }

    /// As `unwrap`, but keeps code fences and quotes the input itself had.
    static func unwrap(_ output: String, input: String) -> String {
        var t = Patterns.think.replace(output, with: "")
        if let close = t.range(of: "</think>", options: .caseInsensitive) { t = String(t[close.upperBound...]) }
        if let open = t.range(of: "<think>", options: .caseInsensitive) { t = String(t[..<open.lowerBound]) }
        t = Patterns.dictionaryEcho.replace(t, with: "")
        t = Patterns.previousEcho.replace(t, with: "")
        t = Patterns.transcriptTag.replace(t, with: "")
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        if !input.contains("```"), t.hasPrefix("```") {
            t = Patterns.fenceOpen.replace(t, with: "")
            t = Patterns.fenceClose.replace(t, with: "")
            t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let label = Patterns.label.firstMatch(t), let range = Range(label.range, in: t),
           !Patterns.label.contains(input) {
            t = String(t[range.upperBound...])
        }
        let quotes: [(Character, Character)] = [("\"", "\""), ("“", "”")]
        let inputStart = input.trimmingCharacters(in: .whitespaces).first
        for (open, close) in quotes where t.count >= 2 && t.first == open && t.last == close && inputStart != open {
            t = String(t.dropFirst().dropLast())
        }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Checks

    private enum Patterns {
        static let think = TextPattern(#"<think>[\s\S]*?</think>"#, .caseInsensitive)
        static let dictionaryEcho = TextPattern(#"<dictionary>[\s\S]*?</dictionary>\s*"#, .caseInsensitive)
        static let previousEcho = TextPattern(#"<previous>[\s\S]*?</previous>\s*"#, .caseInsensitive)
        static let transcriptTag = TextPattern(#"</?transcript>"#, .caseInsensitive)
        static let fenceOpen = TextPattern(#"^```[^\n]*\n?"#)
        static let fenceClose = TextPattern(#"\n?```\s*$"#)
        static let label = TextPattern(#"^(?:cleaned|corrected|edited)?\s*(?:text|output|transcript|result):\s*"#,
                                       .caseInsensitive)
        static let listMarker = TextPattern(#"^(?:\d+[.)]|[-*•])$"#)
        static let digits = TextPattern(#"\d[\d,]*"#)
        static let correction = TextPattern(
            #"\b(?:actually|no,? wait|wait|sorry|scratch that|make that|rather|no,? no|let me rephrase|i mean)\b"#,
            .caseInsensitive)
        static let refusals: [TextPattern] = [
            TextPattern(#"\bi (?:can't|cannot|can not|am unable to|'m unable to|am not able to) (?:help|assist)\b"#,
                        .caseInsensitive),
            TextPattern(#"\bi'm sorry,? but i (?:can't|cannot)\b"#, .caseInsensitive),
            TextPattern(#"\bas an ai\b"#, .caseInsensitive),
        ]
        static let placeholder = TextPattern(#"⟦S\d+⟧"#)
    }

    static let answerOpenings = [
        "sure, here", "sure! here", "here's", "here is", "certainly", "of course", "i can't", "i cannot",
        "i'm sorry", "i am sorry", "as an ai", "i'd be happy", "i would be happy",
    ]

    /// Words with a letter or digit, ignoring list markers ("1.", "-") and line breaks.
    static func countWords(_ text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace)
            .filter { TextTools.hasAlphanumeric($0) && !Patterns.listMarker.contains(String($0)) }
            .count
    }

    private static func plain(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func opensWithAnswer(_ output: String, input: String) -> Bool {
        let out = plain(output)
        let head = plain(input)
        return answerOpenings.contains { opening in
            out.hasPrefix(opening) && !head.prefix(opening.count + 25).contains(opening)
        }
    }

    static func refuses(_ output: String, input: String) -> Bool {
        let out = output.replacingOccurrences(of: "’", with: "'")
        let inp = input.replacingOccurrences(of: "’", with: "'")
        return Patterns.refusals.contains { $0.contains(out) && !$0.contains(inp) }
    }

    /// Lowercased words longer than 2 characters, split at anything that is not a letter or digit.
    private static func significantWords(_ s: String) -> [String] {
        s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count > 2 }
    }

    /// Yap's test: nearly every significant output word must already be in the input or the dictionary.
    /// Digits and words built by joining spoken parts ("acme labs" to "acmelabs") count as present.
    /// Short outputs are checked too: a one-word answer ("Paris") has no word of the question.
    static func isFaithful(input: String, output: String, vocabulary: [String]) -> Bool {
        let allowed = Set(significantWords(input)).union(vocabulary.flatMap(significantWords))
        let compact = TextTools.norm(input)
        let outputWords = significantWords(output).filter { !$0.allSatisfy(\.isNumber) }
        guard !outputWords.isEmpty else { return true }
        let hits = outputWords.filter { allowed.contains($0) || compact.contains($0) }.count
        return Double(hits) / Double(outputWords.count) >= 0.6
    }

    /// Words a cleanup may drop or turn into symbols and digits, so they do not count for `keepsSpokenWords`.
    static let droppableWords: Set<String> = [
        "like", "basically", "literally", "actually", "know", "mean", "sort", "kind", "okay", "yeah", "well",
        "just", "really", "you",
        "new", "line", "paragraph", "bullet", "point", "period", "comma", "colon", "semicolon", "question",
        "mark", "exclamation", "dot", "sign", "slash", "backslash", "underscore", "dash", "hyphen", "quote",
        "unquote", "open", "close", "paren", "parenthesis", "bracket", "brace", "hash", "star", "asterisk",
        "tilde", "backtick", "equals", "plus", "ampersand", "percent", "dollar",
        "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve",
        "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen", "twenty", "thirty",
        "forty", "fifty", "sixty", "seventy", "eighty", "ninety", "hundred", "thousand", "million", "billion",
        "first", "second", "third", "number",
    ]

    /// The reverse of `isFaithful`, at every length: an answer drops the words of the question, so at least
    /// half of the significant words spoken after the last correction must still be in the output.
    static func keepsSpokenWords(input: String, output: String) -> Bool {
        let start = lastCorrectionRange(input)?.upperBound ?? input.startIndex
        let spoken = Set(significantWords(String(input[start...])).filter { !$0.allSatisfy(\.isNumber) })
            .subtracting(droppableWords)
        guard !spoken.isEmpty else { return true }
        let outputWords = Set(significantWords(output))
        let compact = TextTools.norm(output)
        let kept = spoken.filter { outputWords.contains($0) || compact.contains($0) }.count
        return Double(kept) >= Double(spoken.count) * 0.5
    }

    static func missesProtectedToken(input rawInput: String, output rawOutput: String, lexicon: Lexicon) -> Bool {
        // Placeholders have their own check; their digits are not numbers the speaker said.
        let input = Patterns.placeholder.replace(rawInput, with: " ")
        let output = Patterns.placeholder.replace(rawOutput, with: " ")
        let cutoff = lastCorrectionOffset(input)
        let outputLower = output.lowercased()
        let outputDigits = Set(digitRuns(output).map(\.value))

        for run in digitRuns(input) where run.offset >= cutoff && !outputDigits.contains(run.value) {
            return true
        }
        for token in TextTools.tokens(input) {
            let offset = input.distance(from: input.startIndex, to: token.core.lowerBound)
            guard offset >= cutoff else { continue }
            let core = String(input[protectedRange(token, in: input)])
            if isProtected(core), !outputLower.contains(core.lowercased()),
               !respelledWithTerm(core, output: output, lexicon: lexicon) { return true }
        }
        for entry in lexicon.entries where TextTools.containsWholeWord(input, entry.term) {
            guard let last = input.range(of: entry.term, options: [.caseInsensitive, .backwards]),
                  input.distance(from: input.startIndex, to: last.lowerBound) >= cutoff else { continue }
            if !TextTools.containsWholeWord(output, entry.term) { return true }
        }
        return false
    }

    /// The LLM fixed a misheard part of a protected token with a dictionary term ("docs.superbase.com" to
    /// "docs.supabase.com/guides/auth"): an output word holds a term the token lacks and starts within 2 edits of it.
    static func respelledWithTerm(_ token: String, output: String, lexicon: Lexicon) -> Bool {
        let source = TextTools.norm(token)
        guard source.count >= 6 else { return false }
        let terms = lexicon.entries.map { TextTools.norm($0.term) }.filter { $0.count >= 3 && !source.contains($0) }
        guard !terms.isEmpty else { return false }
        let a = Phonetic.normalized(source)
        for word in output.split(whereSeparator: \.isWhitespace) {
            let candidate = TextTools.norm(word)
            guard terms.contains(where: { candidate.contains($0) }) else { continue }
            let b = Phonetic.normalized(candidate)
            let lower = max(1, a.count - 2)
            let upper = min(b.count, a.count + 2)
            guard lower <= upper else { continue }
            for length in lower...upper where Phonetic.distance(a, Array(b.prefix(length)), max: 2) != nil {
                return true
            }
        }
        return false
    }

    /// The token without sentence punctuation, but keeping a leading "~", "." or "--" and inner symbols.
    private static func protectedRange(_ token: WordToken, in text: String) -> Range<String.Index> {
        var lower = token.core.lowerBound
        while lower > token.range.lowerBound {
            let previous = text.index(before: lower)
            guard "~.-/@".contains(text[previous]) else { break }
            lower = previous
        }
        return lower..<token.core.upperBound
    }

    static func isProtected(_ token: String) -> Bool {
        guard token.count >= 2, !Patterns.placeholder.contains(token) else { return false }
        if token.contains("@"), token.split(separator: "@").last?.contains(".") == true { return true }
        if token.contains("://") || (token.contains("/") && TextTools.hasAlphanumeric(token)) { return true }
        if token.hasPrefix("~") || token.hasPrefix("--") { return true }
        if token.hasPrefix("."), token.dropFirst().first?.isLetter == true { return true }
        if token.contains("_"), token.first != "_" || token.count > 2 { return true }
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        if parts.count >= 2, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" } }),
           parts.last?.contains(where: \.isLetter) == true, parts.contains(where: { $0.count > 1 }) {
            return true   // file.ext, domains, Next.js; not a.m. or e.g.
        }
        if token.contains("-"), token.contains(where: \.isNumber), token.contains(where: \.isLetter) { return true }
        let letters = token.filter(\.isLetter)
        guard letters.count == token.count else { return false }
        let inner = token.dropFirst()
        if token.first?.isLowercase == true, inner.contains(where: \.isUppercase) { return true }   // camelCase
        if token.first?.isUppercase == true, inner.contains(where: \.isLowercase),
           inner.dropFirst().contains(where: \.isUppercase) {
            return true   // PascalCase with an inner capital
        }
        return false
    }

    private static func digitRuns(_ text: String) -> [(value: String, offset: Int)] {
        Patterns.digits.matches(text).compactMap { match in
            guard let range = Range(match.range, in: text) else { return nil }
            let value = text[range].replacingOccurrences(of: ",", with: "")
            return (value, text.distance(from: text.startIndex, to: range.lowerBound))
        }
    }

    /// Character offset of the last correction marker; tokens before it may be dropped by backtracking.
    private static func lastCorrectionOffset(_ text: String) -> Int {
        guard let range = lastCorrectionRange(text) else { return 0 }
        return text.distance(from: text.startIndex, to: range.lowerBound)
    }

    private static func lastCorrectionRange(_ text: String) -> Range<String.Index>? {
        Patterns.correction.matches(text).last.flatMap { Range($0.range, in: text) }
    }

    static func placeholdersIntact(_ output: String, expected: [String]) -> Bool {
        let found = Patterns.placeholder.matches(output).compactMap { Range($0.range, in: output).map { String(output[$0]) } }
        return found.sorted() == expected.sorted()
    }
}
