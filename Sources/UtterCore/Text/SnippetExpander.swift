import Foundation

/// Spoken triggers to text (SPEC 5.6 step 6). Mid-sentence triggers become placeholders that the LLM must keep.
enum SnippetExpander {
    struct Output {
        var text: String
        var placeholders: [String: String] = [:]
        var used: [UUID] = []
        var wholeTake: UUID?
        /// Words the mid-sentence expansions differ from their triggers by (`WordDiff`), summed over the hits.
        var words = 0
    }

    static func placeholder(_ number: Int) -> String { "⟦S\(number)⟧" }

    static func apply(_ text: String, snippets: [Snippet], clipboard: () -> String?, now: Date) -> Output {
        let triggers = snippets
            .map { (words: TextTools.tokens($0.trigger).map(\.norm), snippet: $0) }
            .filter { !$0.words.isEmpty }
            .sorted { ($0.words.count, $0.snippet.trigger.count) > ($1.words.count, $1.snippet.trigger.count) }
        guard !triggers.isEmpty, !text.isEmpty else { return Output(text: text) }

        let tokens = TextTools.tokens(text)
        let norms = tokens.map(\.norm)
        if let whole = triggers.first(where: { $0.words == norms }) {
            return Output(text: fill(whole.snippet.expansion, clipboard: clipboard, now: now),
                          used: [whole.snippet.id], wholeTake: whole.snippet.id)
        }

        var hits: [(range: Range<String.Index>, snippet: Snippet)] = []
        var i = 0
        while i < tokens.count {
            let hit = triggers.first { trigger in
                i + trigger.words.count <= tokens.count && Array(norms[i..<i + trigger.words.count]) == trigger.words
            }
            guard let hit else {
                i += 1
                continue
            }
            let last = i + hit.words.count - 1
            hits.append((tokens[i].core.lowerBound..<tokens[last].core.upperBound, hit.snippet))
            i = last + 1
        }
        guard !hits.isEmpty else { return Output(text: text) }

        var output = Output(text: text)
        var result = ""
        var cursor = text.startIndex
        for (number, hit) in hits.enumerated() {
            let token = placeholder(number + 1)
            result += text[cursor..<hit.range.lowerBound] + token
            cursor = hit.range.upperBound
            let expansion = fill(hit.snippet.expansion, clipboard: clipboard, now: now)
            output.placeholders[token] = expansion
            output.words += WordDiff.counts(from: String(text[hit.range]), to: expansion).corrected
            if !output.used.contains(hit.snippet.id) { output.used.append(hit.snippet.id) }
        }
        result += text[cursor...]
        output.text = result
        return output
    }

    static func restore(_ text: String, placeholders: [String: String]) -> String {
        placeholders.reduce(text) { $0.replacingOccurrences(of: $1.key, with: $1.value) }
    }

    /// Fills {date} (yyyy-MM-dd), {time} (HH:mm) and {clipboard}.
    static func fill(_ expansion: String, clipboard: () -> String?, now: Date) -> String {
        guard expansion.contains("{") else { return expansion }
        var out = expansion
        if out.contains("{date}") { out = out.replacingOccurrences(of: "{date}", with: format(now, "yyyy-MM-dd")) }
        if out.contains("{time}") { out = out.replacingOccurrences(of: "{time}", with: format(now, "HH:mm")) }
        if out.contains("{clipboard}") { out = out.replacingOccurrences(of: "{clipboard}", with: clipboard() ?? "") }
        return out
    }

    private static func format(_ date: Date, _ pattern: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }
}
