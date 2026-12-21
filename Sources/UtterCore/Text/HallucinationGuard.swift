// Credit and doubtful-phrase lists adapted from Blitztext
// BlitztextShared/Transcription/HallucinationFilter.swift (MIT, English entries only).
import Foundation

public enum HallucinationGuard {
    /// Whole-sentence credits Whisper copies from subtitled training data.
    static let credits: [String] = [
        "thanks for watching", "thank you for watching", "thank you so much for watching",
        "please subscribe", "like and subscribe", "please like and subscribe",
        "subtitles by the amara org community",
    ]
    /// A sentence starting with one of these is a credit line.
    static let creditPrefixes = ["subtitles by", "transcribed by", "captions by"]

    /// Phrases people do say, dropped only when there was hardly any voiced audio.
    static let doubtful: Set<String> = [
        "thank you", "thanks", "thank you very much", "you", "bye", "bye bye", "okay", "ok", "hmm",
        "music", "applause",
    ]

    /// Cleans one Whisper chunk result. Returns "" when the chunk is a hallucination or prompt echo.
    public static func filter(_ text: String, voicedSeconds: TimeInterval, whisperPrompt: String?) -> String {
        filter(text, voicedSeconds: voicedSeconds, glossaryPrompt: whisperPrompt, previousTail: nil)
    }

    /// `glossaryPrompt` is the "A, B, C." part of the Whisper prompt, `previousTail` the previous chunk's words.
    /// `termShare` false skips the rule that drops a short text made mostly of glossary words: meeting lines after a
    /// chunk's first, since Whisper reads its prompt back at the start of its answer.
    static func filter(_ text: String, voicedSeconds: TimeInterval, glossaryPrompt: String?,
                       previousTail: String?, termShare: Bool = true) -> String {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard TextTools.hasAlphanumeric(t) else { return "" }
        t = removeCredits(t)
        guard TextTools.hasAlphanumeric(t) else { return "" }
        if voicedSeconds < 0.3, doubtful.contains(TextTools.phraseKey(t)) { return "" }
        if isPromptEcho(t, glossaryPrompt: glossaryPrompt, previousTail: previousTail, voicedSeconds: voicedSeconds,
                        termShare: termShare) {
            return ""
        }
        if let previousTail { t = dropEchoedTail(t, tail: previousTail) }
        t = collapseLoops(t)
        return TextTools.hasAlphanumeric(t) ? t : ""
    }

    // MARK: - Steps

    static func removeCredits(_ text: String) -> String {
        let sentences = sentenceRanges(text)
        let doomed = sentences.filter { isCredit(TextTools.phraseKey(String(text[$0]))) }
        guard !doomed.isEmpty else { return text }
        var out = text
        for range in doomed.reversed() { out.removeSubrange(range) }
        return TextTools.tidy(out)
    }

    private static func isCredit(_ key: String) -> Bool {
        if credits.contains(key) || creditPrefixes.contains(where: { key == $0 || key.hasPrefix($0 + " ") }) {
            return true
        }
        let words = key.split(separator: " ").count
        return credits.contains { credit in
            (" " + key + " ").contains(" " + credit + " ") && words <= credit.split(separator: " ").count + 4
        }
    }

    /// Sentence ranges, each including its closing punctuation and following spaces.
    private static func sentenceRanges(_ text: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var start = text.startIndex
        var i = text.startIndex
        while i < text.endIndex {
            let c = text[i]
            var next = text.index(after: i)
            if c.isNewline || ("!?…".contains(c)) || (c == "." && (next == text.endIndex || text[next].isWhitespace)) {
                while next < text.endIndex, text[next].isWhitespace || ".!?…".contains(text[next]) {
                    next = text.index(after: next)
                }
                ranges.append(start..<next)
                start = next
            }
            i = next
        }
        if start < text.endIndex { ranges.append(start..<text.endIndex) }
        return ranges
    }

    static func isPromptEcho(_ text: String, glossaryPrompt: String?, previousTail: String?,
                             voicedSeconds: TimeInterval, termShare: Bool = true) -> Bool {
        let fullPrompt = [glossaryPrompt, previousTail].compactMap { $0 }.joined(separator: " ")
        let textKey = TextTools.phraseKey(text)
        let promptKey = TextTools.phraseKey(fullPrompt)
        guard !textKey.isEmpty, !promptKey.isEmpty else { return false }

        let terms = glossaryTerms(glossaryPrompt).map(TextTools.phraseKey).filter { !$0.isEmpty }
        let spokenTerms = terms.filter { (" " + textKey + " ").contains(" " + $0 + " ") }.count
        // A single clearly voiced term ("Supabase.") is a real dictation, not an echo.
        guard spokenTerms >= 2 || voicedSeconds < 1.0 else { return false }

        if textKey == promptKey || promptKey.hasPrefix(textKey + " ") { return true }
        let words = textKey.split(separator: " ").map(String.init)
        let termWords = Set(terms.flatMap { $0.split(separator: " ").map(String.init) })
        guard termShare, !termWords.isEmpty, words.count <= 12 else { return false }
        return Double(words.filter(termWords.contains).count) / Double(words.count) >= 0.6
    }

    /// "A, B, C." back to its terms.
    static func glossaryTerms(_ prompt: String?) -> [String] {
        guard var body = prompt?.trimmingCharacters(in: .whitespacesAndNewlines), !body.isEmpty else { return [] }
        if body.hasSuffix(".") { body.removeLast() }
        return body.components(separatedBy: ", ").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Removes a chunk's opening words when they repeat the end of the previous chunk (at least 3 words).
    static func dropEchoedTail(_ text: String, tail: String) -> String {
        let tailNorms = TextTools.tokens(tail).map(\.norm)
        let tokens = TextTools.tokens(text)
        let longest = min(tailNorms.count, tokens.count)
        guard longest >= 3 else { return text }
        for k in stride(from: longest, through: 3, by: -1)
        where Array(tokens.prefix(k).map(\.norm)) == Array(tailNorms.suffix(k)) {
            return k == tokens.count ? "" : TextTools.tidy(String(text[tokens[k].range.lowerBound...]))
        }
        return text
    }

    /// Any 1 to 6 word sequence repeated 4 or more times in a row collapses to one occurrence.
    static func collapseLoops(_ text: String) -> String {
        var t = text
        for n in 1...6 {
            let tokens = TextTools.tokens(t)
            guard tokens.count >= n * 4 else { break }
            var removals: [Range<String.Index>] = []
            var i = 0
            while i + n * 4 <= tokens.count {
                let unit = tokens[i..<i + n].map(\.norm)
                var repeats = 1
                while i + (repeats + 1) * n <= tokens.count,
                      tokens[(i + repeats * n)..<(i + (repeats + 1) * n)].map(\.norm) == unit {
                    repeats += 1
                }
                if repeats >= 4 {
                    removals.append(tokens[i + n - 1].core.upperBound..<tokens[i + repeats * n - 1].core.upperBound)
                    i += repeats * n
                } else {
                    i += 1
                }
            }
            for range in removals.reversed() { t.removeSubrange(range) }
            if !removals.isEmpty { t = TextTools.tidy(t) }
        }
        return t
    }
}
