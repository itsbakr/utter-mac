import Foundation
import Testing
@testable import UtterCore

struct CleanupFixture: Decodable, Sendable, CustomTestStringConvertible {
    let input: String
    let expected: String
    let why: String
    var testDescription: String { why }
}

private struct CleanupFixtureFile: Decodable { let cases: [CleanupFixture] }

private func cleanupFixtures() -> [CleanupFixture] {
    (try? Fixtures.decode(CleanupFixtureFile.self, "cleanup_fixtures.json").cases) ?? []
}

@Suite struct RulesPassTests {
    private func run(_ text: String, lexicon: Lexicon = .empty, pressEnter: Bool = true) -> RulesResult {
        RulesPass.run(text, lexicon: lexicon, pressEnterEnabled: pressEnter)
    }

    @Test func fixturesLoad() {
        #expect(cleanupFixtures().count >= 15)
    }

    @Test(arguments: cleanupFixtures())
    func cleanupFixture(_ fixture: CleanupFixture) {
        #expect(run(fixture.input).text == fixture.expected)
    }

    @Test func whitespaceAndUnicodeAreNormalized() {
        #expect(run("  Hello \t  world  \n\n\n\n next  ").text == "Hello world\n\nnext")
        #expect(run("Cafe\u{0301} time").text == "Caf\u{00E9} time")
    }

    @Test func fillersSetTheFlagAndKeepRealWords() {
        let result = run("So, um, we should, uh, ship it.")
        #expect(result.text == "So we should ship it.")
        #expect(result.flags.contains(.fillersOrHedges))
        #expect(run("The ER team umpires the umbrella match.").text == "The ER team umpires the umbrella match.")
        #expect(run("Uh.").text.isEmpty)
        #expect(run("Can we sync at 2, uh, scratch that, at 3?").text == "Can we sync at 2 scratch that, at 3?")
    }

    @Test func doubledFunctionWordsCollapse() {
        #expect(run("I I think the the API is is fine and and fast.").text == "I think the API is fine and fast.")
        #expect(run("The the build").text == "The build")
        #expect(run("I knew that that would work, we had had issues.").text == "I knew that that would work, we had had issues.")
    }

    @Test func dashesBecomeCommas() {
        #expect(run("Ship it \u{2014} then tell Sarah.").text == "Ship it, then tell Sarah.")
        #expect(run("It works\u{2013}mostly.").text == "It works, mostly.")
        #expect(run("Use the kebab-case name.").text == "Use the kebab-case name.")
    }

    @Test func heardAsVariantsAndDistinctiveTermsAreReplaced() {
        let lexicon = Fixtures.devLexicon
        let result = run("I pushed the super base migration and asked clawed code about next.js and useeffect.",
                         lexicon: lexicon)
        #expect(result.text == "I pushed the Supabase migration and asked Claude Code about Next.js and useEffect.")
        #expect(result.dictionaryUsed.count == 4)
        // Single plain words are only case-corrected through heard-as variants and the LLM glossary.
        #expect(run("Cut me some slack, conductor.", lexicon: lexicon).text == "Cut me some slack, conductor.")
    }

    @Test func pressEnterVariants() {
        let comma = run("Fix the failing test, press enter.")
        #expect(comma.text == "Fix the failing test.")
        #expect(comma.pressEnter && !comma.pressEnterOnly)

        #expect(run("fix the failing test press enter").text == "fix the failing test")
        #expect(run("Run the build and then hit return.").text == "Run the build.")
        #expect(run("Commit it. Press Return!").text == "Commit it.")
        #expect(run("Deploy it, hit enter").pressEnter)

        let twice = run("Tell them to press enter twice.")
        #expect(twice.text == "Tell them to press enter twice." && !twice.pressEnter)
        let infinitive = run("Tell them to press enter.")
        #expect(infinitive.text == "Tell them to press enter." && !infinitive.pressEnter)

        let only = run("Press enter.")
        #expect(only.pressEnterOnly && only.pressEnter && only.text.isEmpty)

        let off = run("Fix the failing test, press enter.", pressEnter: false)
        #expect(off.text == "Fix the failing test, press enter." && !off.pressEnter)
    }

    @Test func ellipses() {
        #expect(run("Wait... let me check...").text == "Wait, let me check.")
        #expect(run("So… we're done…").text == "So, we're done.")
        #expect(run("...and then it broke.").text == "and then it broke.")
    }

    @Test func markerFlags() {
        #expect(run("It's kind of slow.").flags.contains(.fillersOrHedges))
        #expect(run("Okay so the build passed.").flags.contains(.fillersOrHedges))
        #expect(run("It looks like the build passed.").flags.isEmpty)
        #expect(run("Send it Tuesday, no wait, Wednesday.").flags.contains(.correction))
        #expect(run("Scratch that, keep the name.").flags.contains(.correction))
        #expect(run("Email maya dot chen at acme dot io.").flags.contains(.spokenFormatting))
        let newLine = run("Hi James new line thanks")
        #expect(newLine.flags.contains(.spokenFormatting) && newLine.hadSpokenNewLine)
        let groq = Lexicon(entries: [DictionaryEntry(term: "Groq")])
        #expect(run("The grok calls time out.", lexicon: groq).flags.contains(.glossaryNearMiss))
        #expect(!run("The Groq calls time out.", lexicon: groq).flags.contains(.glossaryNearMiss))
        // A heard-as variant is replaced first, so it is no longer a near miss.
        #expect(!run("The grok calls time out.", lexicon: Fixtures.devLexicon).flags.contains(.glossaryNearMiss))
    }

    @Test func wordCountIgnoresPunctuation() {
        #expect(run("Ship it , now - please !").wordCount == 4)
    }

    @Test func finalPassFixesSpellingDashesAndSpaces() {
        let text = RulesPass.finalPass("  We use next.js  \u{2014} it's fast.\nAsk clawed code. ", lexicon: Fixtures.devLexicon)
        #expect(text == "We use Next.js, it's fast.\nAsk Claude Code.")
    }

    @Test func thousandWordsStayFast() {
        let sentence = "Um, so I think the the super base migration should, uh, run before we deploy to Vercel. "
        let text = String(repeating: sentence, count: 63)   // about 1,000 words
        _ = run(text, lexicon: Fixtures.devLexicon)          // warm the caches
        let start = ContinuousClock.now
        let result = run(text, lexicon: Fixtures.devLexicon)
        let elapsed = ContinuousClock.now - start
        #expect(result.wordCount > 800)
        // SPEC 5.6 budgets 5 ms in release; debug builds are several times slower.
        #expect(elapsed < .milliseconds(60))
    }
}
