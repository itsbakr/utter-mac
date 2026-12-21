import Foundation

public enum PostFormat {
    /// Terminals: one line unless "new line" was spoken. Chat: drop the final period of a one-sentence message.
    public static func apply(_ text: String, style: AppStyle, traits: TargetTraits, spokenNewLine: Bool) -> String {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if traits.contains(.terminal), !spokenNewLine { t = oneLine(t) }
        if style == .chat { t = dropFinalPeriod(t) }
        return t
    }

    private static let bullet = TextPattern(#"^\s*[-*•]\s+"#)

    /// Joins lines with spaces (a comma after an unpunctuated line) and drops bullet markers.
    static func oneLine(_ text: String) -> String {
        let lines = text.split(whereSeparator: \.isNewline)
            .map { bullet.replace(String($0), with: "").trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        var out = ""
        for line in lines {
            if let last = out.last {
                out += (last.isLetter || last.isNumber) ? ", " : " "
            }
            out += line
        }
        return out
    }

    /// "Sounds good." becomes "Sounds good"; two sentences, "...", "?", "!" and "a.m." stay.
    static func dropFinalPeriod(_ text: String) -> String {
        guard text.hasSuffix("."), !text.hasSuffix(".."), !text.contains(where: \.isNewline) else { return text }
        let body = text.dropLast()
        var i = body.startIndex
        while i < body.endIndex {
            let next = body.index(after: i)
            if ".!?".contains(body[i]), next < body.endIndex, body[next].isWhitespace { return text }
            i = next
        }
        if let lastWord = body.split(separator: " ").last, lastWord.contains(".") { return text }
        return String(body)
    }
}
