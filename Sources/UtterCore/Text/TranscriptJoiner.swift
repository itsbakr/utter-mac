import Foundation

public enum TranscriptJoiner {
    /// Joins chunk texts in order and removes words duplicated across a boundary.
    public static func join(_ chunks: [String]) -> String {
        var result = ""
        for chunk in chunks.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) where !chunk.isEmpty {
            if result.isEmpty {
                result = chunk
                continue
            }
            let next = dropOverlap(previous: result, next: chunk)
            if !next.isEmpty { result += " " + next }
        }
        return result
    }

    /// The last `words` words of `text`, for the next chunk's Whisper prompt.
    public static func tail(of text: String, words: Int = 40) -> String {
        text.split(whereSeparator: \.isWhitespace).suffix(words).joined(separator: " ")
    }

    /// The longest repeated run of 2 to 6 words, compared without case or punctuation; a single
    /// repeated word only when it has 4 or more letters.
    static func dropOverlap(previous: String, next: String) -> String {
        let before = TextTools.tokens(previous).suffix(6).map(\.norm)
        let after = TextTools.tokens(next)
        let longest = min(6, before.count, after.count)
        var drop = 0
        if longest >= 2 {
            for k in stride(from: longest, through: 2, by: -1) where Array(after.prefix(k).map(\.norm)) == Array(before.suffix(k)) {
                drop = k
                break
            }
        }
        if drop == 0, let last = before.last, let first = after.first, first.norm == last,
           first.norm.filter(\.isLetter).count >= 4 {
            drop = 1
        }
        guard drop > 0 else { return next }
        guard drop < after.count else { return "" }
        let rest = String(next[after[drop - 1].core.upperBound...])
        return TextTools.tidy(rest.trimmingCharacters(in: CharacterSet(charactersIn: " ,;:")))
    }
}
