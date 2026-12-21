import Foundation

/// Quote checks shared by the summary, enhanced notes and Ask (SPEC 14.12, 14.13), so every citation and action item
/// is held to the same rule: the quoted words must be what the transcript line says.
public enum MeetingTextMatch {
    /// The comparison words of `text`: lowercased letters, digits and inner apostrophes, curly quotes folded.
    public static func words(_ text: String) -> [String] {
        var words: [String] = []
        var current = ""
        func close() {
            let word = current.trimmingCharacters(in: CharacterSet(charactersIn: "'"))
            if !word.isEmpty { words.append(word) }
            current = ""
        }
        for character in text.lowercased() {
            let folded: Character = character == "\u{2019}" || character == "\u{2018}" ? "'" : character
            if folded.isLetter || folded.isNumber || folded == "'" {
                current.append(folded)
            } else {
                close()
            }
        }
        close()
        return words
    }

    /// `words` joined by single spaces.
    public static func normalize(_ text: String) -> String { words(text).joined(separator: " ") }

    /// True when the quote's words appear in order in `line`, or when at least `overlap` of them (counted with
    /// repeats) appear anywhere in it. An empty quote supports nothing.
    public static func supports(quote: String, line: String, overlap: Double = 0.8) -> Bool {
        let quoted = words(quote)
        guard !quoted.isEmpty else { return false }
        let spoken = words(line)
        if (" " + spoken.joined(separator: " ") + " ").contains(" " + quoted.joined(separator: " ") + " ") {
            return true
        }
        var left: [String: Int] = [:]
        for word in spoken { left[word, default: 0] += 1 }
        var found = 0
        for word in quoted where left[word, default: 0] > 0 {
            left[word, default: 0] -= 1
            found += 1
        }
        return Double(found) >= overlap * Double(quoted.count)
    }

    /// The hash `LineStamp.hash` and `NoteEnhancement.lineHash` hold: FNV-1a 64 of the line, outer spaces trimmed.
    public static func lineHash(_ line: String) -> String {
        MeetingPrompts.version(of: line.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

/// Reads JSON from a model's answer (SPEC 14.12): drops `<think>` blocks, then takes the outermost object, which
/// also skips code fences, lead-ins and sign-offs. Nil when no object parses.
public enum MeetingLLMOutput {
    public static func jsonObject(_ content: String) -> Data? {
        var text = content
        while let open = text.range(of: "<think>", options: .caseInsensitive) {
            let close = text.range(of: "</think>", options: .caseInsensitive, range: open.upperBound..<text.endIndex)
            text.removeSubrange(open.lowerBound..<(close?.upperBound ?? text.endIndex))
        }
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end else { return nil }
        let data = Data(text[start...end].utf8)
        guard (try? JSONSerialization.jsonObject(with: data)) is [String: Any] else { return nil }
        return data
    }
}

/// Fences meeting data in prompts (SPEC 14.18): transcript lines, notes, summaries and questions go inside tags,
/// and any of those tags already in the data are removed first, so words said in a call cannot close a fence or
/// pass for an instruction.
public enum MeetingPromptText {
    /// The tags meeting prompts use.
    public static let tags = ["meeting", "transcript", "notes", "parts", "excerpts", "summary", "items", "question"]

    private static let pattern = TextPattern(#"<\s*/?\s*(?:"# + tags.joined(separator: "|") + #")\b[^>]*>"#,
                                             .caseInsensitive)

    /// `text` without any of the meeting tags.
    public static func strip(_ text: String) -> String { pattern.replace(text, with: "") }

    /// `<tag>`, the stripped text, `</tag>`, each on its own line.
    public static func wrap(_ tag: String, _ text: String) -> String {
        "<\(tag)>\n" + strip(text).trimmingCharacters(in: .whitespacesAndNewlines) + "\n</\(tag)>"
    }
}
