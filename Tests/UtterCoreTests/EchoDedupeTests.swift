import Foundation
import Testing
@testable import UtterCore

@Suite struct EchoDedupeTests {
    private let meetingID = MeetingID()

    private func line(_ id: Int64, _ track: Track, _ startMs: Int, _ endMs: Int, _ text: String,
                      hidden: SegmentHidden? = nil) -> TranscriptSegment {
        TranscriptSegment(id: id, meetingID: meetingID, chunkID: ChunkID(), track: track, startMs: startMs, endMs: endMs,
                          text: text, hidden: hidden)
    }

    /// Ben's line on Them; the mic heard part of it through the speakers.
    private var ben: TranscriptSegment {
        line(1, .them, 10_000, 15_000, "We should move the launch review to Thursday afternoon so Ana can join us.")
    }

    @Test func longLinesAreEchoAtSixtyPercent() {
        let copy = line(2, .me, 10_100, 14_000, "Move the launch review to Friday morning please.")      // 5 of 8 words
        #expect(EchoDedupe.echoIDs(new: [copy], neighbours: [ben]) == [2])
        let own = line(3, .me, 10_100, 14_000, "Move the launch plan for Friday morning please.")         // 3 of 8
        #expect(EchoDedupe.echoIDs(new: [own], neighbours: [ben]).isEmpty)
    }

    @Test func sixOrSevenWordsNeedEightyPercent() {
        let copy = line(2, .me, 10_200, 13_000, "Move the launch review to Monday.")       // 5 of 6
        #expect(EchoDedupe.echoIDs(new: [copy], neighbours: [ben]) == [2])
        let own = line(3, .me, 10_200, 13_000, "Move the budget review to Monday.")        // 4 of 6: enough at 60%, not 80%
        #expect(EchoDedupe.echoIDs(new: [own], neighbours: [ben]).isEmpty)
    }

    @Test func shorterLinesNeedNearlyAllTheirWords() {
        let copy = line(2, .me, 11_000, 12_500, "So Ana can join.")
        #expect(EchoDedupe.echoIDs(new: [copy], neighbours: [ben]) == [2])
        let own = line(3, .me, 11_000, 12_500, "So Cleo can join.")
        #expect(EchoDedupe.echoIDs(new: [own], neighbours: [ben]).isEmpty)
    }

    @Test func oneAndTwoWordScrapsOnlyAtTheSameMoment() {
        let scrap = line(2, .me, 12_000, 12_600, "launch review")
        #expect(EchoDedupe.echoIDs(new: [scrap], neighbours: [ben]) == [2])
        let later = line(3, .me, 15_400, 16_000, "launch review")
        #expect(EchoDedupe.echoIDs(new: [later], neighbours: [ben]).isEmpty)
    }

    /// Word times split lines where a track's turns ran together, so lines are shorter: a copy split in two still
    /// matches the line it copies, and short replies of the user's own at that moment stay.
    @Test func shorterLinesFromWordTimesStillPair() {
        let question = line(1, .them, 40_000, 46_000, "Can we sort them by genre this year, with fiction on one side?")
        let firstHalf = line(2, .me, 40_100, 43_000, "Can we sort them by genre this year,")
        let secondHalf = line(3, .me, 44_400, 46_100, "with fiction on one side?")
        #expect(EchoDedupe.echoIDs(new: [firstHalf, secondHalf], neighbours: [question]) == [2, 3])
        for text in ["Yes.", "Sure.", "Okay, sure."] {
            let reply = line(4, .me, 46_200, 46_600, text)
            #expect(EchoDedupe.echoIDs(new: [reply], neighbours: [question]).isEmpty, "\(text)")
        }
        // A short line of the user's own that shares a word with Ben's line is not a copy either.
        let own = line(5, .me, 46_300, 47_400, "Fiction first.")
        #expect(EchoDedupe.echoIDs(new: [own], neighbours: [question]).isEmpty)
    }

    @Test func acknowledgementsAreNeverHidden() {
        let them = line(1, .them, 0, 2_000, "Yes, thank you, okay.")
        for text in ["Yes, thank you.", "Okay.", "yeah yeah right", "Sure, thanks, bye."] {
            #expect(EchoDedupe.echoIDs(new: [line(2, .me, 100, 1_900, text)], neighbours: [them]).isEmpty, "\(text)")
        }
    }

    @Test func onlyWithinOneAndAHalfSecondsAndBeforeTheSpeakersTail() {
        let words = "Move the launch review to Thursday afternoon please."
        #expect(EchoDedupe.echoIDs(new: [line(2, .me, 15_300, 18_000, words)], neighbours: [ben]) == [2])
        // Said 1.2 s after Ben finished: a read-back, the user's own words.
        #expect(EchoDedupe.echoIDs(new: [line(3, .me, 16_200, 19_000, words)], neighbours: [ben]).isEmpty)
        #expect(EchoDedupe.echoIDs(new: [line(4, .me, 17_000, 19_000, words)], neighbours: [ben]).isEmpty)
        // Ended more than 1.5 s before Ben started.
        #expect(EchoDedupe.echoIDs(new: [line(5, .me, 4_000, 8_400, words)], neighbours: [ben]).isEmpty)
    }

    @Test func aCopyAcrossTwoOfTheirLines() {
        let first = line(1, .them, 0, 2_000, "The budget is fine.")
        let second = line(2, .them, 2_100, 4_500, "And then launch can move.")
        let copy = line(3, .me, 300, 4_400, "The budget is fine and the launch can move forward.")
        #expect(EchoDedupe.echoIDs(new: [copy], neighbours: [first, second]) == [3])
        #expect(EchoDedupe.echoIDs(new: [copy], neighbours: [first]).isEmpty)
    }

    @Test func theirCopyOfTheUsersWordsIsHiddenInstead() {
        let mine = line(1, .me, 20_000, 23_000, "Let's ship the beta build on Monday morning.")
        let back = line(2, .them, 20_400, 23_500, "Let's ship the beta build on Monday morning.")
        let lag: [EchoDedupe.Pair: Int] = [.init(me: 1, them: 2): 400]
        #expect(EchoDedupe.echoIDs(new: [back], neighbours: [mine], lagMs: lag) == [2])
        #expect(EchoDedupe.echoIDs(new: [mine], neighbours: [back], lagMs: lag) == [2])
        // A timestamp lead cannot establish that the call audio was the echo.
        #expect(EchoDedupe.echoIDs(new: [back], neighbours: [mine], headphones: false) == [1])
        #expect(EchoDedupe.echoIDs(new: [back], neighbours: [mine]) == [1])
        let close = line(3, .them, 20_100, 23_100, "Let's ship the beta build on Monday morning.")
        #expect(EchoDedupe.echoIDs(new: [close], neighbours: [mine]) == [1])
    }

    @Test func headphonesKeepAReadBackButCanStillHearFarEndEcho() {
        let mine = line(1, .me, 20_000, 23_000, "Let's ship the beta build on Monday morning.")
        let readBack = line(2, .them, 23_100, 26_300, mine.text)
        #expect(EchoDedupe.echoIDs(new: [readBack], neighbours: [mine], headphones: true).isEmpty)
        #expect(EchoDedupe.echoIDs(new: [mine], neighbours: [readBack], headphones: true).isEmpty)

        let overlapping = line(3, .them, 20_400, 23_500, mine.text)
        #expect(EchoDedupe.echoIDs(new: [overlapping], neighbours: [mine], headphones: true).isEmpty)
        #expect(EchoDedupe.echoIDs(new: [overlapping], neighbours: [mine], headphones: true,
                                  lagMs: [.init(me: 1, them: 3): 400]) == [3])
    }

    @Test func whicheverArrivedSecondTheCopyIsHidden() {
        let copy = line(2, .me, 10_100, 14_000, "Move the launch review to Friday morning please.")
        // The You line was saved first; Ben's line arrives now.
        #expect(EchoDedupe.echoIDs(new: [ben], neighbours: [copy]) == [2])
        // Pairs that were both saved before are not judged again.
        let other = line(3, .them, 30_000, 31_000, "Something else entirely here today.")
        #expect(EchoDedupe.echoIDs(new: [other], neighbours: [ben, copy]).isEmpty)
    }

    @Test func hiddenLinesAreNeitherCopiesNorOriginals() {
        let copy = line(2, .me, 10_100, 14_000, "Move the launch review to Friday morning please.", hidden: .deleted)
        #expect(EchoDedupe.echoIDs(new: [copy], neighbours: [ben]).isEmpty)
        let hiddenBen = line(1, .them, 10_000, 15_000, ben.text, hidden: .hallucination)
        let live = line(3, .me, 10_100, 14_000, "Move the launch review to Friday morning please.")
        #expect(EchoDedupe.echoIDs(new: [live], neighbours: [hiddenBen]).isEmpty)
        // Unsaved lines have no ID to hide.
        var unsaved = live
        unsaved.id = nil
        #expect(EchoDedupe.echoIDs(new: [unsaved], neighbours: [ben]).isEmpty)
    }
}
