import Foundation
import Testing
@testable import UtterCore

struct SkipFixture: Decodable, Sendable, CustomTestStringConvertible {
    let text: String
    let style: String
    let expected: String
    let why: String
    var testDescription: String { why }
}

private struct SkipFixtureFile: Decodable { let cases: [SkipFixture] }

private func skipFixtures() -> [SkipFixture] {
    (try? Fixtures.decode(SkipFixtureFile.self, "skip_fixtures.json").cases) ?? []
}

@Suite struct SkipRuleTests {
    // Keep the developer examples and their phonetic near misses independent of the app's starter list.
    private static let fixtureLexicon = Lexicon(entries: [
        "Supabase", "Conductor", "Claude Code", "Groq", "Gemini", "Tailwind", "useEffect", "useSWR",
        "ChatPanel", "GitHub", "Vercel", "README",
    ].map { DictionaryEntry(term: $0) })

    @Test func fortyFixtures() {
        #expect(skipFixtures().count == 40)
    }

    @Test(arguments: skipFixtures())
    func fixture(_ fixture: SkipFixture) throws {
        let style = try #require(AppStyle(rawValue: fixture.style))
        let rules = RulesPass.run(fixture.text, lexicon: Self.fixtureLexicon, pressEnterEnabled: true)
        let decision = SkipRule.decide(rules, style: style, cleanupEnabled: true, lean: false)
        #expect((decision == nil ? "call" : "skip") == fixture.expected, "flags \(rules.flags.rawValue)")
    }

    private func rules(_ text: String, flags: RulesFlags = [], words: Int = 5) -> RulesResult {
        var r = RulesResult(text: text)
        r.flags = flags
        r.wordCount = words
        return r
    }

    @Test func firstMatchingRuleWins() {
        var snippet = rules("https://calendly.com/x", flags: [.correction])
        snippet.wholeTakeSnippet = UUID()
        #expect(SkipRule.decide(snippet, style: .email, cleanupEnabled: false, lean: true) == .wholeTakeSnippet)

        var enter = rules("")
        enter.pressEnterOnly = true
        #expect(SkipRule.decide(enter, style: .raw, cleanupEnabled: false, lean: false) == .pressEnterOnly)

        #expect(SkipRule.decide(rules("x", flags: [.correction]), style: .raw, cleanupEnabled: true, lean: false) == .styleRaw)
        #expect(SkipRule.decide(rules("x"), style: .email, cleanupEnabled: false, lean: false) == .cleanupDisabled)
    }

    @Test func emailAlwaysCallsEvenWhenLeanOrShort() {
        #expect(SkipRule.decide(rules("Thanks"), style: .email, cleanupEnabled: true, lean: false) == nil)
        #expect(SkipRule.decide(rules("Thanks"), style: .email, cleanupEnabled: true, lean: true) == nil)
    }

    @Test func leanModeCallsOnlyForCorrectionsAndFormatting() {
        let long = rules("x", flags: [.fillersOrHedges], words: 80)
        #expect(SkipRule.decide(long, style: .general, cleanupEnabled: true, lean: true) == .leanMode)
        #expect(SkipRule.decide(rules("x", flags: [.correction], words: 80), style: .general, cleanupEnabled: true,
                                lean: true) == nil)
        #expect(SkipRule.decide(rules("x", flags: [.spokenFormatting]), style: .chat, cleanupEnabled: true,
                                lean: true) == nil)
    }

    @Test func shortAndCleanBoundary() {
        #expect(SkipRule.decide(rules("x", words: 25), style: .general, cleanupEnabled: true, lean: false) == .shortAndClean)
        #expect(SkipRule.decide(rules("x", words: 26), style: .general, cleanupEnabled: true, lean: false) == nil)
        for flag in [RulesFlags.fillersOrHedges, .correction, .spokenFormatting, .glossaryNearMiss, .snippetPlaceholder] {
            #expect(SkipRule.decide(rules("x", flags: flag), style: .code, cleanupEnabled: true, lean: false) == nil)
        }
    }
}
