import Foundation
import Testing
@testable import UtterCore

@Suite struct LexiconTests {
    /// 500 entries with realistic term lengths; every 50th is starred.
    private func bigLexicon() -> Lexicon {
        let stems = ["Supa", "Conduct", "Vercel", "Tail", "Grok", "Chat", "Pane", "Hook", "Edge", "Queue"]
        return Lexicon(entries: (0..<500).map { i in
            DictionaryEntry(term: "\(stems[i % stems.count])Term\(i)", starred: i % 50 == 0, useCount: i % 7,
                            lastUsed: Date(timeIntervalSince1970: Double(i) * 60))
        })
    }

    @Test func whisperPromptFitsWithWholeTermsStarredFirst() throws {
        let lexicon = bigLexicon()
        let prompt = try #require(lexicon.whisperPrompt())
        #expect(prompt.unicodeScalars.count <= GroqEndpoint.whisperGlossaryMaxCharacters)
        #expect(prompt.unicodeScalars.count > GroqEndpoint.whisperGlossaryMaxCharacters - 20)
        #expect(prompt.hasSuffix("."))
        let terms = HallucinationGuard.glossaryTerms(prompt)
        let known = Set(lexicon.entries.map(\.term))
        #expect(terms.allSatisfy(known.contains))
        let starred = lexicon.entries.filter(\.starred).map(\.term)
        #expect(Array(terms.prefix(starred.count)).sorted() == starred.sorted())
        // After the starred terms, the most corrected come first, in file order.
        #expect(terms[starred.count] == "PaneTerm6")
        #expect(terms[starred.count + 1] == "TailTerm13")
    }

    @Test func whisperPromptFormatAndEmpty() {
        #expect(Lexicon.empty.whisperPrompt() == nil)
        let lexicon = Lexicon(entries: [DictionaryEntry(term: "Groq"), DictionaryEntry(term: "Supabase", starred: true)])
        #expect(lexicon.whisperPrompt() == "Supabase, Groq.")
        #expect(lexicon.whisperPrompt(maxCharacters: 10) == "Supabase.")
    }

    @Test func glossaryCapsTermsAndTokens() {
        let lexicon = bigLexicon()
        let text = lexicon.entries.map(\.term).joined(separator: " ")
        let glossary = lexicon.glossary(for: text)
        #expect(glossary.count <= 40)
        #expect(PromptBuilder.estimateTokens(glossary.joined(separator: ", ")) <= 80)
        let starred = Set(lexicon.entries.filter(\.starred).map(\.term))
        #expect(Set(glossary.prefix(starred.count)) == starred)
    }

    @Test func glossaryHasStarredPresentAndNearTerms() {
        let lexicon = Fixtures.devLexicon
        let glossary = lexicon.glossary(for: "the grok calls and next.js routes are slow")
        #expect(glossary.first == "Supabase")          // starred, even when absent
        #expect(glossary.contains("Groq"))             // near miss
        #expect(glossary.contains("Next.js"))          // present
        #expect(!glossary.contains("Tailwind"))        // absent
    }

    @Test func nearMisses() {
        let lexicon = Fixtures.devLexicon
        func misses(_ text: String) -> [String] { lexicon.nearMisses(in: text).map(\.term) }
        #expect(misses("The Grok calls time out.") == ["Groq"])
        #expect(misses("ask clawed code to retry") == ["Claude Code"])
        #expect(misses("I pushed the super base migration").contains("Supabase"))
        #expect(misses("fix the tail wind config") == ["Tailwind"])
        #expect(misses("wire up the use effect hook") == ["useEffect"])
        #expect(misses("the guide is at docs.superbase.com/guides/auth") == ["Supabase"])
        #expect(misses("The Groq calls and Claude Code are fine.").isEmpty)
        #expect(misses("The build passed on the first try.").isEmpty)
    }

    @Test func nearMissCoversTheAccentSwapOfPAndB() {
        let lexicon = Lexicon(entries: [DictionaryEntry(term: "prod")])
        #expect(lexicon.nearMisses(in: "push it to the broad branch").map(\.term) == ["prod"])
    }

    @Test func replacementsAreWholeWordLongestFirstAndCaseInsensitive() {
        let claude = DictionaryEntry(term: "Claude", heardAs: ["cloud"])
        let code = DictionaryEntry(term: "Claude Code", heardAs: ["cloud code"])
        let groq = DictionaryEntry(term: "Groq", heardAs: ["grok"])
        let lexicon = Lexicon(entries: [claude, code, groq])
        let result = lexicon.applyReplacements("Ask Cloud  Code, then cloud. Grok it, grokking stays.")
        #expect(result.text == "Ask Claude Code, then Claude. Groq it, grokking stays.")
        #expect(Set(result.used) == [claude.id, code.id, groq.id])
        #expect(lexicon.applyReplacements("Claude Code is right").used.isEmpty)
    }

    @Test func accentPairsAreReplacedOnlyAsPhrases() {
        let lexicon = Lexicon(entries: [
            DictionaryEntry(term: "pull request", heardAs: ["board request"]),
            DictionaryEntry(term: "prod branch", heardAs: ["broad branch"]),
            DictionaryEntry(term: "prod", heardAs: ["broad", "Bing"]),
            DictionaryEntry(term: "Pipedream", heardAs: ["Vibe Dream"]),
        ])
        let text = "Board request is up. Merge the broad branch, then the board meets on broad terms. Bing Sara. Vibe Dream runs it."
        #expect(lexicon.applyReplacements(text).text
                == "Pull request is up. Merge the prod branch, then the board meets on broad terms. Bing Sara. Pipedream runs it.")
        // A lowercase term keeps a sentence start's capital, but mid-sentence casing is normalized.
        #expect(lexicon.applyReplacements("Prod branch is green").used.isEmpty)
        #expect(lexicon.applyReplacements("open a Pull Request").text == "open a pull request")
    }

    @Test func termsInHostNamesAreLowercase() {
        let lexicon = Lexicon(entries: [DictionaryEntry(term: "Supabase", heardAs: ["Superbase", "subabase"])])
        #expect(lexicon.applyReplacements("the guide is at docs.superbase.com slash auth").text
                == "the guide is at docs.supabase.com slash auth")
        #expect(lexicon.applyReplacements("see subabase.io and Superbase.ts").text == "see supabase.io and Supabase.ts")
    }

    @Test func distinctiveTerms() {
        #expect(isDistinctiveTerm("Claude Code"))
        #expect(isDistinctiveTerm("useEffect"))
        #expect(isDistinctiveTerm("Next.js"))
        #expect(isDistinctiveTerm("MLX"))
        #expect(!isDistinctiveTerm("Slack"))
        #expect(!isDistinctiveTerm("npm"))
    }

    @Test func bundledSeedHasTheTwentyTwoStarterTerms() {
        let seed = Lexicon.bundledSeed()
        #expect(seed.entries.count == 22)
        let terms = Set(seed.entries.map(\.term))
        #expect(terms.count == seed.entries.count)
        #expect(terms.isSuperset(of: ["Groq", "GitHub", "Apple Speech", "AirPods", "FaceTime", "SwiftUI", "Markdown"]))
    }

    @Test func phoneticKeysAndDistance() {
        #expect(Phonetic.key("claude code") == Phonetic.key("clawed code"))
        #expect(Phonetic.key("Groq") == Phonetic.key("grok"))
        #expect(Phonetic.key("prod") == Phonetic.key("broad"))
        #expect(Phonetic.key("Vercel") == Phonetic.key("versel"))
        #expect(Phonetic.distance(Phonetic.normalized("kitten"), Phonetic.normalized("sitting"), max: 3) == 3)
        #expect(Phonetic.distance(Phonetic.normalized("kitten"), Phonetic.normalized("sitting"), max: 2) == nil)
    }

    @Test func fiveHundredEntriesStayFast() {
        let lexicon = bigLexicon()
        let text = String(repeating: "We moved the supa term one handler into the edge queue and chat pane. ", count: 15)
        _ = lexicon.nearMisses(in: text)
        let start = ContinuousClock.now
        _ = RulesPass.run(text, lexicon: lexicon, pressEnterEnabled: true)
        #expect(ContinuousClock.now - start < .milliseconds(100))
    }
}
