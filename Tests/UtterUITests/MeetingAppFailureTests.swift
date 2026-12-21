import Foundation
import Testing
import UtterCore
@testable import UtterUI

/// The one sentence a failed summary or question shows (SPEC 14.12, 14.13), and the log's code, which carries kinds
/// and statuses but never the text an error holds.
@Suite struct MeetingAppFailureTests {
    /// Nothing to say: cancelled work, an empty question and a meeting deleted meanwhile.
    @Test func quietFailures() {
        let quiet: [any Error] = [CancellationError(), GroqError.cancelled, MeetingStoreError.notFound]
        for error in quiet {
            #expect(MeetingAppFailure.summary(error) == nil)
            #expect(MeetingAppFailure.ask(error) == nil)
        }
        #expect(MeetingAppFailure.summary(SummaryError.nothingToSummarize) == nil)
        #expect(MeetingAppFailure.ask(AskError.emptyQuestion) == nil)
    }

    /// A summary failure says what happens next.
    @Test func summarySentences() {
        #expect(MeetingAppFailure.summary(SummaryError.malformed) == "No summary could be read from Groq's answers. Try again.")
        #expect(MeetingAppFailure.summary(GroqError.offline) == "You're offline. The summary is written when the network is back.")
        #expect(MeetingAppFailure.summary(GroqError.transport("reset")) == MeetingAppFailure.summary(GroqError.offline))
        #expect(MeetingAppFailure.summary(GroqError.missingKey) == "Add your Groq key in Settings to write the summary.")
        #expect(MeetingAppFailure.summary(GroqError.unauthorized) == "Groq refused the key. Check it in Settings, then try again.")
        let busy = "Groq is busy. The summary is tried again shortly."
        #expect(MeetingAppFailure.summary(GroqError.rateLimited(retryAfter: 30)) == busy)
        #expect(MeetingAppFailure.summary(GroqError.timeout) == busy)
        #expect(MeetingAppFailure.summary(GroqError.server(status: 503)) == busy)
        #expect(MeetingAppFailure.summary(LLMSchedulerError.dailyBudget(model: GroqEndpoint.meetingChatModels[0]))
                == "Today's Groq budget for notes is used up. The summary is written after it resets.")
        #expect(MeetingAppFailure.summary(GroqError.decoding) == "The summary could not be written. Try again.")
    }

    /// A question's failure says when to ask again.
    @Test func askSentences() {
        #expect(MeetingAppFailure.ask(AskError.noTranscript) == "There's no transcript to ask about yet.")
        #expect(MeetingAppFailure.ask(GroqError.offline) == "You're offline. Ask again when the network is back.")
        #expect(MeetingAppFailure.ask(GroqError.missingKey) == "Add your Groq key in Settings to ask.")
        #expect(MeetingAppFailure.ask(GroqError.unauthorized) == "Groq refused the key. Check it in Settings.")
        #expect(MeetingAppFailure.ask(GroqError.rateLimited(retryAfter: nil)) == "Groq is busy. Ask again in a minute.")
        #expect(MeetingAppFailure.ask(LLMSchedulerError.dailyBudget(model: GroqEndpoint.meetingChatModels[0]))
                == "Today's Groq budget for notes is used up. Ask again after it resets.")
        #expect(MeetingAppFailure.ask(LLMSchedulerError.tooLarge(tokens: 9_000)) == "This question wasn't answered. Ask again.")
    }

    /// The log's code keeps statuses and drops the text an error carries.
    @Test func codesHoldNoText() {
        #expect(MeetingAppFailure.code(GroqError.server(status: 502)) == "server 502")
        #expect(MeetingAppFailure.code(GroqError.badRequest(status: 400, message: "Ana's pricing notes")) == "bad request 400")
        #expect(MeetingAppFailure.code(GroqError.transport("Ben's laptop")) == "transport")
        #expect(MeetingAppFailure.code(GroqError.rateLimited(retryAfter: 12)) == "rate limited")
        #expect(MeetingAppFailure.code(LLMSchedulerError.modelNotAllowed("qwen/qwen3-32b")) == "model not allowed")
        #expect(MeetingAppFailure.code(LLMSchedulerError.dailyBudget(model: "openai/gpt-oss-20b")) == "daily budget")
        #expect(MeetingAppFailure.code(MeetingStoreError.sqlite(5)) == "sqlite 5")
        #expect(MeetingAppFailure.code(MeetingStoreError.notFound) == "not found")
        #expect(MeetingAppFailure.code(SummaryError.malformed) == "malformed")
        #expect(MeetingAppFailure.code(AskError.noTranscript) == "noTranscript")
        #expect(MeetingAppFailure.code(CancellationError()) == "CancellationError")
    }
}
