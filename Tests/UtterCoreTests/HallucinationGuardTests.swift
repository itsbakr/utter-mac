import Foundation
import Testing
@testable import UtterCore

@Suite struct HallucinationGuardTests {
    private let glossary = "Supabase, Conductor, Claude Code, Groq."

    private func filter(_ text: String, voiced: TimeInterval = 3, prompt: String? = nil, tail: String? = nil) -> String {
        HallucinationGuard.filter(text, voicedSeconds: voiced, glossaryPrompt: prompt, previousTail: tail)
    }

    @Test func punctuationOnlyBecomesEmpty() {
        #expect(filter(" .") == "")
        #expect(HallucinationGuard.filter(" . ", voicedSeconds: 0, whisperPrompt: nil) == "")
    }

    @Test func creditsAreRemoved() {
        #expect(filter("Fix the login bug. Thanks for watching!") == "Fix the login bug.")
        #expect(filter("Subtitles by the Amara.org community") == "")
        #expect(filter("Thank you for watching. Please subscribe.") == "")
        #expect(filter("Transcribed by ESO. Ship it today.") == "Ship it today.")
        // A sentence that merely contains the words is real dictation.
        #expect(filter("Thanks for watching the kids while I fixed the deploy pipeline last night.")
                == "Thanks for watching the kids while I fixed the deploy pipeline last night.")
    }

    @Test func loneDoubtfulPhraseNeedsVoice() {
        #expect(filter("Thank you.", voiced: 0.2) == "")
        #expect(filter("Thank you.", voiced: 1.0) == "Thank you.")
        #expect(filter("Bye bye!", voiced: 0.1) == "")
        #expect(filter("Thank you, Sarah.", voiced: 0.2) == "Thank you, Sarah.")
    }

    @Test func promptEchoIsDropped() {
        #expect(filter("Supabase, Conductor, Claude Code.", prompt: glossary) == "")
        #expect(filter("Supabase, Conductor, Claude Code, Groq.", voiced: 5, prompt: glossary) == "")
        #expect(filter("Groq, Supabase and Conductor stuff.", prompt: glossary) == "")
        // One clearly voiced term is a real answer.
        #expect(filter("Supabase.", voiced: 2, prompt: glossary) == "Supabase.")
        #expect(filter("Supabase.", voiced: 0.5, prompt: glossary) == "")
        #expect(filter("Claude Code fixed the Supabase migration in Conductor this morning.", prompt: glossary)
                == "Claude Code fixed the Supabase migration in Conductor this morning.")
    }

    /// Dictation keeps the rule that drops a short text made mostly of glossary words; meeting lines after a chunk's
    /// first turn it off and still drop the whole prompt read back.
    @Test func glossaryShareRuleIsOnUnlessTurnedOff() {
        let names = "Ana, Ben, Cleo."
        #expect(filter("Ana and Ben.", voiced: 0.8, prompt: names) == "")
        #expect(HallucinationGuard.filter("Ana and Ben.", voicedSeconds: 0.8, whisperPrompt: names) == "")
        #expect(HallucinationGuard.filter("Ana and Ben.", voicedSeconds: 0.8, glossaryPrompt: names, previousTail: nil,
                                          termShare: false) == "Ana and Ben.")
        #expect(HallucinationGuard.filter("Ben?", voicedSeconds: 0.4, glossaryPrompt: names, previousTail: nil,
                                          termShare: false) == "Ben?")
        #expect(HallucinationGuard.filter("Ana, Ben, Cleo.", voicedSeconds: 0.8, glossaryPrompt: names, previousTail: nil,
                                          termShare: false) == "")
    }

    @Test func echoedPreviousTailIsRemoved() {
        let tail = "and then we should move the cron job to the edge"
        #expect(filter("move the cron job to the edge and redeploy it", tail: tail) == "and redeploy it")
        #expect(filter("Move the cron job to the edge.", voiced: 3, tail: tail) == "")
        #expect(filter("the edge is fine", tail: tail) == "the edge is fine")
    }

    @Test func repetitionLoopsCollapse() {
        #expect(filter("I think I think I think I think we should go.") == "I think we should go.")
        #expect(filter("No, no, no, no, no.") == "No.")
        #expect(filter("very very very good") == "very very very good")
        #expect(filter("Thank you. Thank you. Thank you. Thank you. Thank you.") == "Thank you.")
    }

    @Test func guardIsFast() {
        let text = String(repeating: "We moved the queue worker to the edge and it is fine now. ", count: 20)
        _ = filter(text, prompt: glossary)
        let start = ContinuousClock.now
        _ = filter(text, prompt: glossary, tail: "it is fine now")
        #expect(ContinuousClock.now - start < .milliseconds(20))
    }
}
