import Foundation
import Testing
@testable import UtterCore

private func fit(_ text: String, before: String?, after: String? = nil, terms: Set<String> = [],
                 assume: Bool = false) -> String {
    SmartSpacing.fit(text, before: before, after: after, protectedTerms: terms, assumePrecedingWord: assume)
}

@Suite("SmartSpacing") struct SmartSpacingTests {
    @Test func continuesASentenceWithSpaceAndLowercase() {
        #expect(fit("And more.", before: "Hello world") == " and more.")
        #expect(fit("and more", before: "Hello world") == " and more")
        #expect(fit("Then run it.", before: "Fix the test,") == " then run it.")
    }

    @Test func keepsCapitalAfterSentenceEnd() {
        #expect(fit("Then run it.", before: "Fix the test.") == " Then run it.")
        #expect(fit("Why?", before: "It works!") == " Why?")
        #expect(fit("Next one.", before: "He said \"Stop.\"") == " Next one.")
        #expect(fit("Next one.", before: "(Done.)") == " Next one.")
    }

    @Test func emptyFieldAndNewLineStartFresh() {
        #expect(fit("Hello there.", before: "") == "Hello there.")
        #expect(fit("Hello there.", before: "   ") == "Hello there.")
        #expect(fit("Hello there.", before: "First line\n") == "Hello there.")
        #expect(fit("Hello there.", before: "First line\n  ") == "Hello there.")
    }

    @Test func listMarkersStartASentence() {
        #expect(fit("Add tests", before: "Todo:\n- ") == "Add tests")
        #expect(fit("Add tests", before: "Todo:\n2) ") == "Add tests")
        #expect(fit("Add tests", before: "# ") == "Add tests")
    }

    @Test func noLeadingSpaceAfterWhitespaceOrOpeners() {
        #expect(fit("This works", before: "Note (") == "this works")
        #expect(fit("Fine.", before: "Hello ") == "fine.")
        #expect(fit("Docs", before: "~/projects/") == "docs")
        #expect(fit("hello", before: "He said \"") == "hello")
    }

    @Test func leadingSpaceAfterClosingPunctuation() {
        #expect(fit("Then this.", before: "See (above)") == " then this.")
        #expect(fit("Right.", before: "word\"") == " right.")
        #expect(fit("Okay.", before: "Done;") == " okay.")
    }

    @Test func textStartingWithPunctuationGetsNoLeadingSpace() {
        #expect(fit(", and then", before: "First") == ", and then")
        #expect(fit(".", before: "End") == ".")
        #expect(fit("\nNew paragraph.", before: "End") == "\nNew paragraph.")
        #expect(fit("\"Quoted\" text.", before: "He said") == " \"Quoted\" text.")
    }

    @Test func keepsIAndContractions() {
        #expect(fit("I think so.", before: "Well,") == " I think so.")
        #expect(fit("I'm done.", before: "Well,") == " I'm done.")
        #expect(fit("I\u{2019}ll check.", before: "Sure,") == " I\u{2019}ll check.")
        #expect(fit("It works.", before: "Now") == " it works.")
    }

    @Test func keepsAcronymsIdentifiersAndMixedCase() {
        #expect(fit("API keys rotate.", before: "and the") == " API keys rotate.")
        #expect(fit("GitHub is down.", before: "and") == " GitHub is down.")
        #expect(fit("Next.js builds.", before: "and") == " Next.js builds.")
        #expect(fit("S3 is slow.", before: "and") == " S3 is slow.")
        #expect(fit("PRs are open.", before: "and") == " PRs are open.")
        #expect(fit("A good idea.", before: "that is") == " a good idea.")
    }

    @Test func keepsProtectedTerms() {
        let terms: Set<String> = ["Conductor", "Claude Code", "Groq"]
        #expect(fit("Conductor crashed.", before: "and", terms: terms) == " Conductor crashed.")
        #expect(fit("Groq, again.", before: "and", terms: terms) == " Groq, again.")
        #expect(fit("Claude Code fixed it.", before: "then", terms: terms) == " Claude Code fixed it.")
        #expect(fit("Claude said no.", before: "then", terms: terms) == " claude said no.")
        #expect(fit("Slack is down.", before: "and", terms: terms) == " slack is down.")
    }

    @Test func trailingSpaceBeforeAWord() {
        #expect(fit("Quick", before: "A", after: "fox") == " quick ")
        #expect(fit("Quick", before: "A", after: "42 foxes") == " quick ")
        #expect(fit("Quick", before: "A", after: " fox") == " quick")
        #expect(fit("Quick", before: "A", after: ", fox") == " quick")
        #expect(fit("Quick ", before: "A", after: "fox") == " quick ")
    }

    @Test func dropsFinalPeriodWhenTheSentenceContinues() {
        #expect(fit("Hello world.", before: "", after: "and more") == "Hello world ")
        #expect(fit("Hello world.", before: "", after: " and more") == "Hello world")
        #expect(fit("Hello world.", before: "", after: "And more") == "Hello world. ")
        #expect(fit("Hello world.", before: "", after: "\nand more") == "Hello world.")
        #expect(fit("Wait...", before: "", after: "and more") == "Wait... ")
        #expect(fit("Really?", before: "", after: "and more") == "Really? ")
    }

    @Test func noAXContextUsesTheSameWindowHeuristic() {
        #expect(fit("Run it.", before: nil, assume: true) == " Run it.")
        #expect(fit("Run it.", before: nil, assume: false) == "Run it.")
        #expect(fit(" Run it.", before: nil, assume: true) == " Run it.")
        #expect(fit(", then run it.", before: nil, assume: true) == ", then run it.")
        #expect(fit("Run it.", before: nil, after: "and", assume: true) == " Run it ")
    }

    @Test func emptyTextIsUnchanged() {
        #expect(fit("", before: "Hello", after: "world") == "")
    }

    @Test func sentenceEndDetection() {
        #expect(SmartSpacing.endsSentence(""))
        #expect(SmartSpacing.endsSentence("Done.  "))
        #expect(SmartSpacing.endsSentence("1."))
        #expect(!SmartSpacing.endsSentence("Note:"))
        #expect(!SmartSpacing.endsSentence("see (above)"))
        #expect(!SmartSpacing.endsSentence("version 2)"))
    }

    @Test func fitsFastEnoughForTheInsertBudget() {
        let terms = Set((0..<500).map { "Term\($0) Phrase" })
        let before = String(repeating: "word ", count: 40)
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            for _ in 0..<1_000 {
                _ = SmartSpacing.fit("Hello there, this is a test.", before: before, after: "next",
                                     protectedTerms: terms, assumePrecedingWord: false)
            }
        }
        #expect(elapsed < .seconds(1))
    }
}
