import Foundation
import Testing
@testable import UtterCore

/// Skill files of the Ask bar's "/" menu (NOTETAKER.md 4.5): the header, the six built-ins, bad files skipped.
@Suite struct MeetingSkillsTests {
    @Test func headerParsesEveryField() throws {
        let text = """
        ---
        name: Follow-up email
        slash: /Email
        description: "A short recap"   # shown in the menu
        symbol: envelope
        scope: meeting          # meeting, or meetings (later)
        input: Summary + notes  # summary | summary+notes | transcript | excerpts
        model: openai/gpt-oss-120b
        search: decided, agreed, Decided
        ---
        Write a short follow-up email.

        Keep it under 100 words.
        """
        let skill = try #require(MeetingSkills.parse(text, builtIn: false))
        #expect(skill.name == "Follow-up email" && skill.slash == "email" && skill.id == "email")
        #expect(skill.scope == "meeting" && skill.input == .summaryAndNotes && skill.model == GroqEndpoint.meetingLargeModel)
        #expect(skill.body == "Write a short follow-up email.\n\nKeep it under 100 words." && !skill.builtIn)
        #expect(skill.detail == "A short recap" && skill.symbol == "envelope" && skill.search == ["decided", "agreed"])
    }

    @Test func optionalFieldsTakeTheirDefaults() throws {
        // A byte order mark and blank lines before the header; no scope, model, description, symbol or search.
        let text = "\u{FEFF}\n\n---\nname: Recap\nslash: recap\ninput: excerpts\n---\n\nSay what happened.\n"
        let skill = try #require(MeetingSkills.parse(text, builtIn: true))
        #expect(skill.scope == MeetingSkills.meetingScope && skill.model == GroqEndpoint.meetingLargeModel)
        #expect(skill.detail.isEmpty && skill.symbol == MeetingSkills.defaultSymbol && skill.search.isEmpty)
        #expect(skill.input == .excerpts && skill.builtIn && skill.body == "Say what happened.")
        // The small model is allowed; an odd symbol falls back to the default.
        let small = try #require(MeetingSkills.parse(
            "---\nname: Brief\nslash: brief_2\ninput: transcript\nmodel: openai/gpt-oss-20b\nsymbol: Bad Symbol!\n---\nBody",
            builtIn: true))
        #expect(small.model == GroqEndpoint.meetingSmallModel && small.symbol == MeetingSkills.defaultSymbol)
        #expect(MeetingSkill.Input(rawValue: "summary+notes") == .summaryAndNotes)
    }

    @Test(arguments: [
        "Just a body with no header.",
        "---\nname: Open\nslash: open\ninput: transcript\nThe header never closes.",
        "---\nslash: noname\ninput: transcript\n---\nBody",
        "---\nname: No slash\ninput: transcript\n---\nBody",
        "---\nname: No input\nslash: noinput\n---\nBody",
        "---\nname: Audio\nslash: audio\ninput: audio\n---\nBody",
        "---\nname: Spaces\nslash: two words\ninput: transcript\n---\nBody",
        "---\nname: Accent\nslash: caf\u{E9}\ninput: transcript\n---\nBody",
        "---\nname: Dash\nslash: -lead\ninput: transcript\n---\nBody",
        "---\nname: Across\nslash: across\nscope: meetings\ninput: transcript\n---\nBody",
        "---\nname: Cleanup\nslash: cleanup\ninput: transcript\nmodel: \(GroqEndpoint.cleanupModel)\n---\nBody",
        "---\nname: Empty\nslash: empty\ninput: transcript\n---\n   \n\n",
        "---\nname: Field\nslash: field\ninput: transcript\nnot a field\n---\nBody",
        "---\nname: \(String(repeating: "n", count: 61))\nslash: long\ninput: transcript\n---\nBody",
        "---\nname: Huge\nslash: huge\ninput: transcript\n---\n\(String(repeating: "word ", count: 700))",
    ])
    func badFilesAreSkipped(_ text: String) {
        #expect(MeetingSkills.parse(text, builtIn: true) == nil)
    }

    @Test func sixBuiltInsLoad() throws {
        let skills = MeetingSkills.builtIns()
        #expect(skills.map(\.name).sorted() == ["Action items", "Decision log", "Follow-up email", "Open questions",
                                                "Suggest questions", "What did I miss?"])
        #expect(Set(skills.map(\.slash)).count == 6 && skills.allSatisfy(\.builtIn))
        #expect(skills.allSatisfy { GroqEndpoint.meetingChatModels.contains($0.model) && $0.scope == "meeting" })
        #expect(skills.allSatisfy { !$0.detail.isEmpty && !$0.body.contains("\u{2014}") && !$0.body.contains("\u{2013}") })
        let missed = try #require(skills.first { $0.slash == MeetingSkills.whatDidIMissSlash })
        #expect(missed.name == "What did I miss?" && missed.model == GroqEndpoint.meetingSmallModel)
        #expect(skills.first { $0.slash == MeetingSkills.suggestQuestionsSlash }?.name == "Suggest questions")
        #expect(skills.first { $0.slash == "email" }?.input == .summaryAndNotes)
        #expect(skills.first { $0.slash == "decisions" }?.search.contains("decided") == true)
    }

    @Test func userSkillsLoadFromAFolderAndBadFilesAreSkipped() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("utter-skills-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func skill(_ name: String, _ slash: String) -> String {
            "---\nname: \(name)\nslash: \(slash)\ninput: transcript\n---\nCoach the user on \(name.lowercased())."
        }
        try "No header here.".write(to: folder.appending(path: "a_bad.md"), atomically: true, encoding: .utf8)
        try skill("Coach me", "coach").write(to: folder.appending(path: "b_coach.md"), atomically: true, encoding: .utf8)
        try skill("Second coach", "coach").write(to: folder.appending(path: "c_same.md"), atomically: true, encoding: .utf8)
        try skill("Listening", "listen").write(to: folder.appending(path: "d_listen.txt"), atomically: true, encoding: .utf8)
        let skills = MeetingSkills.load(directory: folder)
        #expect(skills.map(\.name) == ["Coach me"] && skills.allSatisfy { !$0.builtIn })
        #expect(MeetingSkills.load(directory: folder.appending(path: "missing")).isEmpty)
    }
}
