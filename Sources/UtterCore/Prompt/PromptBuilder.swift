import Foundation

public struct BuiltPrompt: Sendable, Equatable {
    public var system: String
    public var user: String
    /// Estimated tokens before the transcript (system plus dictionary line).
    public var overheadTokens: Int
    public var maxCompletionTokens: Int

    public init(system: String, user: String, overheadTokens: Int, maxCompletionTokens: Int) {
        self.system = system
        self.user = user
        self.overheadTokens = overheadTokens
        self.maxCompletionTokens = maxCompletionTokens
    }
}

/// Chat messages for cleanup and Command Mode (SPEC 6.2 to 6.4), in the benchmarked format.
public enum PromptBuilder {
    /// Added to Command Mode prompts when the result goes into a terminal, where a newline runs a command.
    static let terminalNote = "The result goes into a terminal: output plain text on one line, no markdown."
    /// Added only when the transcript holds snippet placeholders; without it qwen drops them as noise.
    static let placeholderNote = "Tokens like ⟦S1⟧ stand for text the speaker inserts: keep each one exactly once, where it is."

    /// `previous` is the end of the text already cleaned before this part of a progressive take (SPEC 5.11):
    /// sent as read-only `<previous>` context with the `cleanup_previous.md` note. nil gives the plain prompt.
    public static func cleanup(rulesText: String, style: AppStyle, glossary: [String], library: PromptLibrary,
                               previous: String? = nil) -> BuiltPrompt {
        let fragment = library.styles[style] ?? ""
        var system = fragment.isEmpty ? library.base : library.base + "\n\n" + fragment
        let context = previous.map { strip($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        let previousBlock = context.isEmpty || library.previousContext.isEmpty
            ? "" : "<previous>" + context + "</previous>\n"
        if !previousBlock.isEmpty { system += "\n\n" + library.previousContext }
        if rulesText.contains("⟦S") { system += "\n\n" + placeholderNote }
        let dictionary = dictionaryLine(glossary)
        let transcript = strip(rulesText)
        return BuiltPrompt(system: system,
                           user: dictionary + previousBlock + "<transcript>" + transcript + "</transcript>",
                           overheadTokens: estimateTokens(system) + estimateTokens(dictionary) + estimateTokens(previousBlock),
                           maxCompletionTokens: cleanupCompletionTokens(for: transcript))
    }

    public static func command(selection: String?, instruction: String, glossary: [String], traits: TargetTraits,
                               library: PromptLibrary) -> BuiltPrompt {
        let spoken = strip(instruction)
        let dictionary = dictionaryLine(glossary)
        var system: String
        let user: String
        let maxTokens: Int
        if let selection, !selection.isEmpty {
            let material = strip(selection)
            system = library.command
            user = dictionary + "<selected_text>\n" + material + "\n</selected_text>\n<instruction>" + spoken + "</instruction>"
            maxTokens = min(2_000, 2 * estimateTokens(material) + 200)
        } else {
            system = library.commandWrite
            user = dictionary + "<instruction>" + spoken + "</instruction>"
            maxTokens = min(2_000, max(GroqEndpoint.cleanupCompletionTokensFloor, 2 * estimateTokens(spoken) + 200))
        }
        if traits.contains(.terminal) { system += "\n" + terminalNote }
        return BuiltPrompt(system: system, user: user,
                           overheadTokens: estimateTokens(system) + estimateTokens(dictionary),
                           maxCompletionTokens: maxTokens)
    }

    /// About 3.5 UTF-8 bytes per token, rounded up; good enough for budgets.
    public static func estimateTokens(_ text: String) -> Int { (text.utf8.count * 2 + 6) / 7 }

    /// `min(4096, max(400, 2 x estimated transcript tokens))`.
    public static func cleanupCompletionTokens(for transcript: String) -> Int {
        min(GroqEndpoint.cleanupCompletionTokensCeiling,
            max(GroqEndpoint.cleanupCompletionTokensFloor, 2 * estimateTokens(transcript)))
    }

    private static let tags = TextPattern(#"</?(?:transcript|dictionary|selected_text|instruction|previous)>"#,
                                          .caseInsensitive)

    /// Removes literal prompt tags so dictated or selected text cannot close our own tags.
    static func strip(_ text: String) -> String { tags.replace(text, with: "") }

    static func dictionaryLine(_ glossary: [String]) -> String {
        let terms = glossary.map { strip($0).trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return terms.isEmpty ? "" : "<dictionary>" + terms.joined(separator: ", ") + "</dictionary>\n"
    }
}
