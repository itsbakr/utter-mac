import Foundation
import Testing
@testable import UtterCore

@Suite struct TranscriptJoinerTests {
    @Test func removesTheLongestDuplicatedRun() {
        #expect(TranscriptJoiner.join(["We should move the cron job", "the cron job to the edge."])
                == "We should move the cron job to the edge.")
        #expect(TranscriptJoiner.join(["Then deploy it to the edge.", "The edge, and then tell Omar."])
                == "Then deploy it to the edge. and then tell Omar.")
    }

    @Test func singleWordOnlyWhenLong() {
        #expect(TranscriptJoiner.join(["Push the preview", "preview build now."]) == "Push the preview build now.")
        #expect(TranscriptJoiner.join(["Go to", "to the store."]) == "Go to to the store.")
    }

    @Test func noOverlapAndEmptyChunks() {
        #expect(TranscriptJoiner.join(["First part.", "", "  ", "Second part."]) == "First part. Second part.")
        #expect(TranscriptJoiner.join([]) == "")
        #expect(TranscriptJoiner.join(["repeat this", "repeat this"]) == "repeat this")
    }

    @Test func tailWords() {
        let text = (1...60).map { "w\($0)" }.joined(separator: " ")
        let tail = TranscriptJoiner.tail(of: text)
        #expect(tail.split(separator: " ").count == 40)
        #expect(tail.hasPrefix("w21 ") && tail.hasSuffix(" w60"))
        #expect(TranscriptJoiner.tail(of: "a  b\nc", words: 2) == "b c")
    }
}
