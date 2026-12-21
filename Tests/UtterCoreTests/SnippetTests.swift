import Foundation
import Testing
@testable import UtterCore

@Suite struct SnippetTests {
    private let calendly = Snippet(trigger: "my calendly link", expansion: "https://calendly.com/alex/30min")
    private let signOff = Snippet(trigger: "sign off", expansion: "Best,\nAlex")
    private let formal = Snippet(trigger: "sign off formal", expansion: "Kind regards,\nAlex Morgan")
    private let stamp = Snippet(trigger: "insert stamp", expansion: "Logged {date} at {time}: {clipboard}")

    private func run(_ text: String, snippets: [Snippet], clipboard: @escaping @Sendable () -> String? = { nil },
                     now: Date = Date()) -> RulesResult {
        RulesPass.run(text, lexicon: Lexicon(snippets: snippets), pressEnterEnabled: true, clipboard: clipboard, now: now)
    }

    @Test func wholeTakeTriggerInsertsTheExpansion() {
        let result = run("My Calendly link.", snippets: [calendly])
        #expect(result.wholeTakeSnippet == calendly.id)
        #expect(result.text == calendly.expansion)
        #expect(result.snippetsUsed == [calendly.id])
        #expect(SkipRule.decide(result, style: .email, cleanupEnabled: true, lean: false) == .wholeTakeSnippet)
    }

    @Test func midSentenceTriggerBecomesAPlaceholder() {
        let result = run("Book a slot at my calendly link, then sign off.", snippets: [calendly, signOff])
        #expect(result.text == "Book a slot at ⟦S1⟧, then ⟦S2⟧.")
        #expect(result.placeholders == ["⟦S1⟧": calendly.expansion, "⟦S2⟧": signOff.expansion])
        #expect(result.flags.contains(.snippetPlaceholder))
        #expect(result.expandedText == "Book a slot at https://calendly.com/alex/30min, then Best,\nAlex.")
        #expect(result.wholeTakeSnippet == nil)
    }

    @Test func matchingIgnoresCaseAndPunctuation() {
        let result = run("Here's MY calendly, link for you.", snippets: [calendly])
        #expect(result.text == "Here's ⟦S1⟧ for you.")
    }

    @Test func longestTriggerWins() {
        let result = run("Thanks for the help, sign off formal", snippets: [signOff, formal])
        #expect(result.placeholders.values.contains(formal.expansion))
        #expect(!result.placeholders.values.contains(signOff.expansion))
    }

    @Test func variablesAreFilled() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 19, hour: 8, minute: 5)))
        let result = run("Insert stamp", snippets: [stamp], clipboard: { "build 42" }, now: now)
        #expect(result.text == "Logged 2026-11-19 at 08:05: build 42")
        #expect(SnippetExpander.fill("{clipboard}", clipboard: { nil }, now: now) == "")
    }

    @Test func restoreReplacesEveryPlaceholder() {
        let text = SnippetExpander.restore("⟦S1⟧ and ⟦S10⟧", placeholders: ["⟦S1⟧": "one", "⟦S10⟧": "ten"])
        #expect(text == "one and ten")
    }

    @Test func pressEnterIsNeverSearchedInsideAnExpansion() {
        let enter = Snippet(trigger: "deploy steps", expansion: "Run make deploy, press enter")
        let result = run("Deploy steps", snippets: [enter])
        #expect(result.text == enter.expansion)
        #expect(!result.pressEnter)
    }
}
