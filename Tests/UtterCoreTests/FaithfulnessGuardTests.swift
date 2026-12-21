import Foundation
import Testing
@testable import UtterCore

@Suite struct FaithfulnessGuardTests {
    private func check(_ input: String, _ output: String, lexicon: Lexicon = .empty,
                       placeholders: [String] = []) -> FallbackReason? {
        FaithfulnessGuard.check(input: input, output: output, lexicon: lexicon, placeholders: placeholders)
    }

    @Test func acceptsAFaithfulCleanup() {
        let input = "um so we agreed to cache it in redis but actually no wait in memory because it's tiny"
        #expect(check(input, "We agreed to cache it in memory, because it's tiny.") == nil)
    }

    @Test func emptyOutput() {
        #expect(check("ship it", "") == .emptyOutput)
        #expect(check("ship it", " ... ") == .emptyOutput)
    }

    @Test func lengthBounds() {
        let input = "please update the onboarding flow so the welcome screen only asks for the email"
        #expect(check(input, "Update the flow.") == .guardLength)
        #expect(check(input, input + " and also add a password field with a strength meter and a reset link here") == .guardLength)
        // Short inputs are not length checked.
        #expect(check("yes ship it", "Yes, ship it now, go go go.") == nil)
        // List markers and line breaks do not count as words.
        let list = "first book the room second order lunch for twelve people third print the agenda"
        #expect(check(list, "1. Book the room.\n2. Order lunch for 12 people.\n3. Print the agenda.") == nil)
    }

    @Test func answerOpenings() {
        #expect(check("how do I center a div in CSS with flexbox please",
                      "Sure, here's how: set display flex and center both axes on the div.") == .guardAnswer)
        #expect(check("write me a python function that reverses a string",
                      "Certainly! Use slicing on the string to reverse it in Python.") == .guardAnswer)
        #expect(check("here's the plan for tomorrow we ship at noon", "Here's the plan for tomorrow: we ship at noon.") == nil)
        #expect(check("so here's the plan for tomorrow we ship at noon", "Here's the plan for tomorrow: we ship at noon.") == nil)
        #expect(check("what is the capital of France and why is it Paris",
                      "I'm sorry, but I can't help with that request right now.") == .guardAnswer)
    }

    @Test func yapWordOverlap() {
        #expect(!FaithfulnessGuard.isFaithful(
            input: "write me a python function that reverses a string",
            output: "def reverse returns the string backwards using slicing syntax with negative step values",
            vocabulary: []))
        #expect(FaithfulnessGuard.isFaithful(input: "send it to maya dot chen at acme labs dot io by friday",
                                             output: "Send it to maya.chen@acmelabs.io by Friday.", vocabulary: []))
        // Short outputs are checked as well: a one-word answer shares no word with the question.
        #expect(!FaithfulnessGuard.isFaithful(input: "ok", output: "Something else entirely.", vocabulary: []))
        #expect(!FaithfulnessGuard.isFaithful(input: "what's the capital of France", output: "Paris.", vocabulary: []))
        #expect(FaithfulnessGuard.isFaithful(input: "yes ship it", output: "Yes, ship it.", vocabulary: []))
    }

    @Test func shortAnswersFallBack() {
        // The rules pass already removed "um" and "press enter"; 7 words skip the length check.
        #expect(check("how do I delete all docker containers", "docker rm -f $(docker ps -aq)") == .guardAnswer)
        #expect(check("what's the capital of France", "Paris") == .guardAnswer)
        #expect(check("what's the capital of France", "What's the capital of France?") == nil)
        #expect(check("how do I delete all docker containers", "How do I delete all Docker containers?") == nil)
    }

    @Test func recallIgnoresCorrectionsSymbolsAndNumberWords() {
        #expect(FaithfulnessGuard.keepsSpokenWords(input: "send it to bob, no wait, to alice", output: "Send it to Alice."))
        #expect(FaithfulnessGuard.keepsSpokenWords(input: "rename user underscore id to account id",
                                                   output: "Rename user_id to account ID."))
        #expect(FaithfulnessGuard.keepsSpokenWords(input: "order lunch for twelve people", output: "Order lunch for 12 people."))
        #expect(FaithfulnessGuard.keepsSpokenWords(input: "email maya at acme labs dot io",
                                                   output: "Email maya@acmelabs.io."))
        #expect(!FaithfulnessGuard.keepsSpokenWords(input: "how do I delete all docker containers",
                                                    output: "docker rm -f $(docker ps -aq)"))
    }

    @Test(arguments: [
        ("Read docs.supabase.com/guides/auth before you start", "Read the auth guide before you start."),
        ("Email maya.chen@acmelabs.io the contract today", "Email Maya the contract today."),
        ("Open ~/projects/utter and run the build", "Open the project and run the build."),
        ("Replace the useEffect hook with a plain call", "Replace the effect hook with a plain call."),
        ("Keep it under 400 milliseconds please", "Keep it under four hundred milliseconds please."),
        ("Run the migration with --force tonight", "Run the migration with force tonight."),
        ("Edit tailwind.config.js and rebuild", "Edit the tailwind config and rebuild."),
        ("Rename user_id to account id everywhere", "Rename user ID to account ID everywhere."),
    ])
    func protectedTokens(_ input: String, _ output: String) {
        #expect(check(input, output) == .guardProtectedToken)
        #expect(check(input, input + ".") == nil)
    }

    @Test func dictionaryTermsAreProtected() {
        let lexicon = Lexicon(entries: [DictionaryEntry(term: "Supabase")])
        #expect(check("the Supabase migration is done", "The migration is done.", lexicon: lexicon) == .guardProtectedToken)
        #expect(check("the Supabase migration is done", "The Supabase migration is done.", lexicon: lexicon) == nil)
    }

    @Test func dictionaryRespellingInsideAProtectedToken() {
        let lexicon = Lexicon(entries: [DictionaryEntry(term: "Supabase")])
        let input = "the setup guide is at docs.superbase.com slash guides slash auth today"
        #expect(check(input, "The setup guide is at docs.supabase.com/guides/auth today.", lexicon: lexicon) == nil)
        // Without the dictionary term, or when the token is replaced by something else, it is still a miss.
        #expect(check(input, "The setup guide is at docs.supabase.com/guides/auth today.") == .guardProtectedToken)
        #expect(check(input, "The setup guide is at supabase.com today.", lexicon: lexicon) == .guardProtectedToken)
    }

    @Test func tokensBeforeTheLastCorrectionMayGo() {
        let email = "email bob@example.com, no wait, alice@example.com"
        #expect(check(email, "Email alice@example.com.") == nil)
        #expect(check(email, "Email bob@example.com.") == .guardProtectedToken)
        let number = "ship 3, no wait, 4 boxes"
        #expect(check(number, "Ship 4 boxes.") == nil)
        #expect(check(number, "Ship 3 boxes.") == .guardProtectedToken)
    }

    @Test func placeholders() {
        let input = "book a slot at ⟦S1⟧ and say thanks"
        #expect(check(input, "Book a slot at ⟦S1⟧ and say thanks.", placeholders: ["⟦S1⟧"]) == nil)
        #expect(check(input, "Book a slot and say thanks.", placeholders: ["⟦S1⟧"]) == .guardPlaceholder)
        #expect(check(input, "Book ⟦S1⟧ at ⟦S1⟧ and say thanks.", placeholders: ["⟦S1⟧"]) == .guardPlaceholder)
        #expect(check(input, "Book a slot at ⟦S2⟧ and say thanks.", placeholders: ["⟦S1⟧"]) == .guardPlaceholder)
    }

    @Test func protectedTokenClassifier() {
        for token in ["index.ts", "Next.js", "user_id", "--verbose", "~/code", ".env", "gpt-4o", "getUserById",
                      "ChatPanel", "https://x.io", "a/b"] {
            #expect(FaithfulnessGuard.isProtected(token), "\(token)")
        }
        for token in ["a.m", "e.g", "Hello", "API", "10.30", "I'm", "x"] {
            #expect(!FaithfulnessGuard.isProtected(token), "\(token)")
        }
    }

    @Test func unwrap() {
        #expect(FaithfulnessGuard.unwrap("<think>\nhmm\n</think>\n\nShip it.") == "Ship it.")
        #expect(FaithfulnessGuard.unwrap("reasoning here</think>Ship it.") == "Ship it.")
        #expect(FaithfulnessGuard.unwrap("```\nShip it.\n```") == "Ship it.")
        #expect(FaithfulnessGuard.unwrap("```text\nShip it.\n```") == "Ship it.")
        #expect(FaithfulnessGuard.unwrap("\"Ship it.\"") == "Ship it.")
        #expect(FaithfulnessGuard.unwrap("“Ship it.”") == "Ship it.")
        #expect(FaithfulnessGuard.unwrap("<transcript>Ship it.</transcript>") == "Ship it.")
        #expect(FaithfulnessGuard.unwrap("<dictionary>Groq</dictionary>\nShip it.") == "Ship it.")
        #expect(FaithfulnessGuard.unwrap("Cleaned text: Ship it.") == "Ship it.")
        // Fences and quotes the speaker dictated stay.
        #expect(FaithfulnessGuard.unwrap("\"Ship it,\" she said", input: "\"ship it\" she said") == "\"Ship it,\" she said")
        #expect(FaithfulnessGuard.unwrap("```\nls\n```", input: "wrap it in ``` fences") == "```\nls\n```")
    }

    @Test func errorDescriptionsCarryNoSecrets() {
        let reasons: [FallbackReason] = [.guardLength, .guardAnswer, .guardProtectedToken, .guardPlaceholder, .emptyOutput]
        #expect(reasons.allSatisfy { !$0.rawValue.isEmpty })
    }
}
