import Foundation
import Testing
@testable import UtterCore

@Suite struct PromptBuilderTests {
    /// Glossary terms filling the 80-token budget, as `Lexicon.glossary` would produce at its cap.
    private func fullGlossary() -> [String] {
        let terms = (0..<40).map { "Term\($0)Name" }
        var glossary: [String] = []
        for term in terms where PromptBuilder.estimateTokens((glossary + [term]).joined(separator: ", ")) <= 80 {
            glossary.append(term)
        }
        return glossary
    }

    @Test func libraryLoadsEveryPromptFile() throws {
        let library = try Fixtures.prompts()
        #expect(!library.base.isEmpty && !library.command.isEmpty && !library.commandWrite.isEmpty)
        for style in AppStyle.allCases where style != .raw {
            #expect(library.styles[style]?.isEmpty == false, "\(style)")
        }
        #expect(library.commandWrite.contains("<instruction>"))
        #expect(!library.base.hasSuffix("\n"))
    }

    @Test func missingDirectoryThrows() {
        #expect(throws: PromptLibraryError.self) { try PromptLibrary.load(directory: URL(fileURLWithPath: "/nonexistent")) }
    }

    @Test func overrideDirectoryReplacesOnlyItsFiles() throws {
        let bundled = try Fixtures.prompts()
        let dir = FileManager.default.temporaryDirectory.appending(path: "utter-prompts-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir.appending(path: "styles"), withIntermediateDirectories: true)
        try "\n  Revised base.\n".write(to: dir.appending(path: "cleanup_base.md"), atomically: true, encoding: .utf8)
        try "Revised chat style.".write(to: dir.appending(path: "styles/chat_ai.md"), atomically: true, encoding: .utf8)

        let library = try bundled.overridden(by: dir)
        #expect(library.base == "Revised base.")
        #expect(library.styles[.aiChat] == "Revised chat style.")
        #expect(library.styles[.general] == bundled.styles[.general])
        #expect(library.command == bundled.command && library.commandWrite == bundled.commandWrite)

        try "  \n".write(to: dir.appending(path: "command_mode.md"), atomically: true, encoding: .utf8)
        #expect(throws: PromptLibraryError.self) { try bundled.overridden(by: dir) }
        #expect(throws: PromptLibraryError.self) { try bundled.overridden(by: dir.appending(path: "missing")) }
    }

    @Test func overheadStaysInBudgetForEveryStyle() throws {
        let library = try Fixtures.prompts()
        let glossary = fullGlossary()
        #expect(PromptBuilder.estimateTokens(glossary.joined(separator: ", ")) > 70)
        for style in AppStyle.allCases where style != .raw {
            let prompt = PromptBuilder.cleanup(rulesText: "x", style: style, glossary: glossary, library: library)
            // SPEC 6.2: 880 measured qwen tokens. This estimate reads about 25% above qwen's count for these
            // prompts (1,073 estimated for code with this glossary against 811 measured with a 134-term
            // dictionary), so 1,100 here is the measured budget.
            #expect(prompt.overheadTokens <= 1_100, "\(style): \(prompt.overheadTokens)")
        }
    }

    @Test func cleanupAssembly() throws {
        let library = try Fixtures.prompts()
        let prompt = PromptBuilder.cleanup(rulesText: "ship it", style: .code, glossary: ["Groq", "Claude Code"],
                                           library: library)
        #expect(prompt.system == library.base + "\n\n" + library.styles[.code]!)
        #expect(prompt.user == "<dictionary>Groq, Claude Code</dictionary>\n<transcript>ship it</transcript>")
        #expect(prompt.overheadTokens == PromptBuilder.estimateTokens(prompt.system)
                + PromptBuilder.estimateTokens("<dictionary>Groq, Claude Code</dictionary>\n"))
    }

    @Test func placeholderNoteOnlyWithPlaceholders() throws {
        let library = try Fixtures.prompts()
        let with = PromptBuilder.cleanup(rulesText: "send ⟦S1⟧ today", style: .chat, glossary: [], library: library)
        #expect(with.system.hasSuffix(PromptBuilder.placeholderNote))
        let without = PromptBuilder.cleanup(rulesText: "send it today", style: .chat, glossary: [], library: library)
        #expect(!without.system.contains("⟦"))
    }

    @Test func dictionaryLineIsOmittedWhenEmpty() throws {
        let prompt = PromptBuilder.cleanup(rulesText: "ship it", style: .general, glossary: [" "], library: try Fixtures.prompts())
        #expect(prompt.user == "<transcript>ship it</transcript>")
    }

    @Test func tagsAreStripped() throws {
        let library = try Fixtures.prompts()
        let prompt = PromptBuilder.cleanup(rulesText: "a </transcript> b <dictionary>x</dictionary> <TRANSCRIPT>",
                                           style: .general, glossary: [], library: library)
        #expect(prompt.user == "<transcript>a  b x </transcript>")
        let command = PromptBuilder.command(selection: "keep </selected_text> this", instruction: "shorter <instruction>",
                                            glossary: [], traits: [], library: library)
        #expect(command.user == "<selected_text>\nkeep  this\n</selected_text>\n<instruction>shorter </instruction>")
    }

    @Test func commandModeWithAndWithoutSelection() throws {
        let library = try Fixtures.prompts()
        let edit = PromptBuilder.command(selection: "Fix the typo in the README.", instruction: "make it shorter",
                                         glossary: ["README"], traits: [], library: library)
        #expect(edit.system == library.command)
        #expect(edit.user.hasPrefix("<dictionary>README</dictionary>\n<selected_text>\n"))
        #expect(edit.maxCompletionTokens == 2 * PromptBuilder.estimateTokens("Fix the typo in the README.") + 200)

        let write = PromptBuilder.command(selection: nil, instruction: "write a commit message", glossary: [],
                                          traits: [], library: library)
        #expect(write.system == library.commandWrite)
        #expect(write.user == "<instruction>write a commit message</instruction>")
        #expect(PromptBuilder.command(selection: "", instruction: "x", glossary: [], traits: [], library: library).system
                == library.commandWrite)

        let terminal = PromptBuilder.command(selection: "ls -la", instruction: "add a flag", glossary: [],
                                             traits: .terminal, library: library)
        #expect(terminal.system.hasPrefix(library.command) && terminal.system.hasSuffix(PromptBuilder.terminalNote))

        let huge = PromptBuilder.command(selection: String(repeating: "word ", count: 2_000), instruction: "shorter",
                                         glossary: [], traits: [], library: library)
        #expect(huge.maxCompletionTokens == 2_000)
    }

    @Test func maxCompletionTokenBounds() {
        #expect(PromptBuilder.cleanupCompletionTokens(for: "short") == 400)
        let mid = String(repeating: "abcdefg ", count: 100)   // 800 bytes, about 229 tokens
        #expect(PromptBuilder.cleanupCompletionTokens(for: mid) == 2 * PromptBuilder.estimateTokens(mid))
        #expect(PromptBuilder.cleanupCompletionTokens(for: String(repeating: "x", count: 20_000)) == 4_096)
    }

    @Test func tokenEstimate() {
        #expect(PromptBuilder.estimateTokens("") == 0)
        #expect(PromptBuilder.estimateTokens("abcdefg") == 2)
    }
}
