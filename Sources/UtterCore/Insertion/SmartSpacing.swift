import Foundation

public enum SmartSpacing {
    /// Adjusts leading space, first-word case, trailing space and final period to fit the caret context.
    /// `assumePrecedingWord` is the no-AX heuristic: the previous Yapnip insertion went to the same window
    /// and no keys or clicks happened since.
    public static func fit(_ text: String, before: String?, after: String?, protectedTerms: Set<String>,
                           assumePrecedingWord: Bool) -> String {
        guard let first = text.first else { return text }
        // A straight quote opening the text starts a quotation, so it still wants a space before it.
        let startsTight = first.isWhitespace
            || (closingPunctuation.contains(first) && !straightQuotes.contains(first))
        var body = text
        var lead = ""
        var trail = ""

        if let before {
            if !startsTight, needsSpace(after: before) { lead = " " }
            if !endsSentence(before) { body = lowercasingFirstWord(body, protectedTerms: protectedTerms) }
        } else if assumePrecedingWord, !startsTight {
            lead = " "
        }

        if let after {
            if continuesSentence(after) { body = droppingFinalPeriod(body) }
            if let next = after.first, next.isLetter || next.isNumber, body.last?.isWhitespace == false {
                trail = " "
            }
        }
        return lead + body + trail
    }

    static let closingPunctuation: Set<Character> = [".", ",", ";", ":", "!", "?", ")", "]", "}", "\"", "'", "\u{201D}", "\u{2019}"]
    private static let sentenceEnders: Set<Character> = [".", "!", "?"]
    private static let closers: Set<Character> = [")", "]", "}", "\"", "'", "\u{201D}", "\u{2019}"]
    private static let straightQuotes: Set<Character> = ["\"", "'"]
    private static let listMarkers: Set<String> = ["-", "*", "+", ">", "\u{2022}"]
    private static let identifierMarks: Set<Character> = [".", "_", "/", "\\", "@", "#", "$", "`"]

    /// A letter, digit or closing punctuation before the caret. A straight quote after whitespace (or at the
    /// start) opens a quotation, so it does not count.
    private static func needsSpace(after before: String) -> Bool {
        guard let last = before.last else { return false }
        if last.isLetter || last.isNumber { return true }
        guard closingPunctuation.contains(last) else { return false }
        if straightQuotes.contains(last) {
            guard let previous = before.dropLast().last else { return false }
            return !previous.isWhitespace && !"([{".contains(previous)
        }
        return true
    }

    /// Empty text, a newline, `.`, `!` or `?` (possibly followed by closing quotes or brackets), or a line that
    /// holds only a list marker such as "-" or "2)" starts a new sentence.
    static func endsSentence(_ before: String) -> Bool {
        var chars = before[...]
        while let last = chars.last, last == " " || last == "\t" { chars = chars.dropLast() }
        guard let last = chars.last else { return true }
        if last.isNewline { return true }

        var core = chars
        while let c = core.last, closers.contains(c) { core = core.dropLast() }
        guard let end = core.last else { return true }
        if sentenceEnders.contains(end) { return true }

        let line = chars.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).last ?? chars
        let marker = line.trimmingCharacters(in: .whitespaces)
        if listMarkers.contains(marker) || marker.allSatisfy({ $0 == "#" }) { return true }
        if marker.count >= 2, marker.count <= 4, let tail = marker.last, ".)".contains(tail),
           marker.dropLast().allSatisfy(\.isNumber) {
            return true
        }
        return false
    }

    /// Lowercases a capitalized first word unless it is "I" (or an "I'" contraction), all caps, mixed case,
    /// identifier-like, or a protected dictionary term. Text that opens with punctuation is left alone.
    static func lowercasingFirstWord(_ text: String, protectedTerms: Set<String>) -> String {
        guard let first = text.first, first.isUppercase else { return text }
        let word = text.prefix { !$0.isWhitespace }
        let core = String(word).trimmingTrailing(closingPunctuation)

        if core == "I" || core.hasPrefix("I'") || core.hasPrefix("I\u{2019}") { return text }
        let letters = core.filter(\.isLetter)
        if letters.count >= 2, letters.allSatisfy(\.isUppercase) { return text }
        if core.dropFirst().contains(where: \.isUppercase) { return text }
        if core.contains(where: { $0.isNumber || identifierMarks.contains($0) }) { return text }
        if protectedTerms.contains(core) || startsWithProtectedPhrase(text, protectedTerms) { return text }

        return first.lowercased() + text.dropFirst()
    }

    private static func startsWithProtectedPhrase(_ text: String, _ terms: Set<String>) -> Bool {
        terms.contains { term in
            guard term.contains(" "), text.hasPrefix(term) else { return false }
            let next = text.dropFirst(term.count).first
            return next.map { !$0.isLetter && !$0.isNumber } ?? true
        }
    }

    /// The text after the caret starts (after spaces or tabs) with a lowercase letter.
    static func continuesSentence(_ after: String) -> Bool {
        guard let next = after.first(where: { $0 != " " && $0 != "\t" }) else { return false }
        return next.isLetter && next.isLowercase
    }

    /// Drops one final period, never an ellipsis.
    static func droppingFinalPeriod(_ text: String) -> String {
        guard text.hasSuffix("."), !text.hasSuffix("..") else { return text }
        return String(text.dropLast())
    }
}

private extension String {
    func trimmingTrailing(_ set: Set<Character>) -> String {
        var out = self[...]
        while let last = out.last, set.contains(last) { out = out.dropLast() }
        return String(out)
    }
}
