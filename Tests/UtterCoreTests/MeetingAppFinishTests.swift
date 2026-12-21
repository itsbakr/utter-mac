import Foundation
import Testing
@testable import UtterCore

// When a stopped meeting moves on (SPEC 14.9, 14.11, 14.12, 14.15): finish now or at caughtUp, archive only settled
// PCM, launch recovery's summaries from states and job keys, meetings whose caughtUp was missed, enhanced notes left
// unfinished, and the words check of a caughtUp that came early.

private let origin = Date(timeIntervalSinceReferenceDate: 800_000_000)

private func meeting(_ number: Int, _ state: MeetingState, audio: MeetingAudioState = .pcm) -> MeetingRecord {
    let id = MeetingID(uuidString: String(format: "6E1D0C9A-2222-4F00-8000-%012d", number))!
    return MeetingRecord(id: id, title: "Planning", startedAt: origin, state: state, source: .menu, audioState: audio)
}

@Suite struct MeetingAppFinishTests {
    @Test func stopFinishesNowOnlyWhenNothingIsPending() {
        #expect(MeetingAppFinish.atStop(pendingChunks: 0) == .finishNow)
        #expect(MeetingAppFinish.atStop(pendingChunks: 3) == .waitForTranscript)
    }

    @Test func caughtUpFinishesOnlyAStoppedMeetingOnce() {
        #expect(MeetingAppFinish.finishesOnCaughtUp(state: .transcribing, finishing: false))
        #expect(MeetingAppFinish.finishesOnCaughtUp(state: .interrupted, finishing: false))
        #expect(MeetingAppFinish.finishesOnCaughtUp(state: .summarizing, finishing: false))
        // A written summary is not redone when a retried gap comes back; Update summary offers it
        #expect(!MeetingAppFinish.finishesOnCaughtUp(state: .ready, finishing: false))
        #expect(!MeetingAppFinish.finishesOnCaughtUp(state: .failed, finishing: false))
        #expect(!MeetingAppFinish.finishesOnCaughtUp(state: .recording, finishing: false))
        #expect(!MeetingAppFinish.finishesOnCaughtUp(state: .paused, finishing: false))
        #expect(!MeetingAppFinish.finishesOnCaughtUp(state: .transcribing, finishing: true))
        // A meeting deleted meanwhile still gets its caughtUp
        #expect(!MeetingAppFinish.finishesOnCaughtUp(state: nil, finishing: false))
    }

    @Test func archiveWaitsForASettledMeetingOnPCM() {
        #expect(MeetingAppFinish.shouldArchive(meeting(1, .ready), pendingChunks: nil, retention: .days7))
        #expect(MeetingAppFinish.shouldArchive(meeting(1, .summarizing), pendingChunks: 0, retention: .keep))
        #expect(!MeetingAppFinish.shouldArchive(meeting(1, .ready), pendingChunks: 2, retention: .days7))
        #expect(!MeetingAppFinish.shouldArchive(meeting(1, .recording), pendingChunks: nil, retention: .days7))
        #expect(!MeetingAppFinish.shouldArchive(meeting(1, .ready, audio: .m4a), pendingChunks: nil, retention: .days7))
        // A gap's Retry reads the PCM
        #expect(!MeetingAppFinish.shouldArchive(meeting(1, .ready), pendingChunks: nil, gaps: 1, retention: .days7))
        // Audio deleted once transcribed: the purge removes it, so no time goes into encoding it
        #expect(!MeetingAppFinish.shouldArchive(meeting(1, .ready), pendingChunks: nil, retention: .afterTranscript))
    }

    @Test func summaryJobKeysNameTheirMeeting() {
        let id = meeting(1, .ready).id
        #expect(MeetingAppFinish.summaryJobMeeting("\(id.uuidString)/part/3") == id)
        #expect(MeetingAppFinish.summaryJobMeeting("\(id.uuidString)/summary") == id)
        #expect(MeetingAppFinish.summaryJobMeeting("\(id.uuidString)/title") == id)
        #expect(MeetingAppFinish.summaryJobMeeting("\(id.uuidString)/group/0") == id)
        #expect(MeetingAppFinish.summaryJobMeeting("\(id.uuidString)/ask/\(UUID().uuidString)") == nil)
        #expect(MeetingAppFinish.summaryJobMeeting("\(id.uuidString)/enhance/L1-0a1b2c3d") == nil)
        #expect(MeetingAppFinish.summaryJobMeeting("not-a-meeting/summary") == nil)
    }

    @Test func launchFinishesUnfinishedMeetingsOnceAndSkipsGoneOrLiveOnes() {
        let transcribing = meeting(1, .transcribing)
        let summarizing = meeting(2, .summarizing)
        let ready = meeting(3, .ready)
        let live = meeting(4, .recording)
        let cutShort = meeting(5, .interrupted)
        let gone = MeetingID()
        let keys = ["\(ready.id.uuidString)/summary", "\(summarizing.id.uuidString)/part/0",
                    "\(gone.uuidString)/title", "\(live.id.uuidString)/part/1"]
        let order = MeetingAppFinish.meetingsToFinish(meetings: [transcribing, summarizing, ready, live, cutShort],
                                                      jobKeys: keys)
        #expect(order == [transcribing.id, summarizing.id, cutShort.id, ready.id])
    }

    @Test func theWordsCheckCountsOnlyWithinTwoMinutesOfStop() {
        #expect(MeetingAppFinish.checksWords(stoppedAt: origin, now: origin.addingTimeInterval(120)))
        #expect(!MeetingAppFinish.checksWords(stoppedAt: origin, now: origin.addingTimeInterval(121)))
    }

    @Test func aCaughtUpWithChunksStillQueuedLeavesTheWordsForTheNextOne() {
        #expect(MeetingAppFinish.wordsCheck(stoppedAt: origin, now: origin.addingTimeInterval(5), pendingChunks: 0) == .now)
        // A pass that read the queue just before Stop queued the last chunks sends its caughtUp early.
        #expect(MeetingAppFinish.wordsCheck(stoppedAt: origin, now: origin.addingTimeInterval(5), pendingChunks: 2) == .later)
        #expect(MeetingAppFinish.wordsCheck(stoppedAt: origin, now: origin.addingTimeInterval(121), pendingChunks: 0) == .never)
        #expect(MeetingAppFinish.wordsCheck(stoppedAt: origin, now: origin.addingTimeInterval(121), pendingChunks: 2) == .never)
    }

    @Test func resumingFinishesSummariesAndTranscriptsWhoseCaughtUpNeverCame() {
        let summarizing = meeting(1, .summarizing)
        let missed = meeting(2, .transcribing)
        let waiting = meeting(3, .transcribing)
        let cutShort = meeting(4, .interrupted)
        let ready = meeting(5, .ready)
        let live = meeting(6, .recording)
        let finishing = meeting(7, .summarizing)
        let slept = meeting(8, .transcribing)
        let order = MeetingAppFinish.meetingsToResume(
            meetings: [summarizing, missed, waiting, cutShort, ready, live, finishing, slept], backlogs: [waiting.id: 2],
            excluding: [finishing.id, slept.id])
        #expect(order == [summarizing.id, missed.id, cutShort.id])
    }

    @Test func enhanceKeysNameTheirMeetingAndFirstLine() {
        let id = meeting(1, .ready).id
        #expect(MeetingAppFinish.enhanceJob("\(id.uuidString)/enhance/L3-1f2e3d4c")?.lineID == "L3")
        #expect(MeetingAppFinish.enhanceJob("\(id.uuidString)/enhance/U1-0a1b2c3d")?.meetingID == id)
        #expect(MeetingAppFinish.enhanceJob("\(id.uuidString)/summary") == nil)
        #expect(MeetingAppFinish.enhanceJob("\(id.uuidString)/enhance/") == nil)
        #expect(MeetingAppFinish.enhanceJob("not-a-meeting/enhance/L1-0a1b2c3d") == nil)
    }

    @Test func theEnhancerTakesLinesThatAreNotHeadingsOrLabels() {
        #expect(MeetingAppFinish.enhancesLine("- Ana sends the deck"))
        #expect(MeetingAppFinish.enhancesLine("Budget"))
        #expect(!MeetingAppFinish.enhancesLine("# Pricing"))
        #expect(!MeetingAppFinish.enhancesLine("Pricing:"))
        #expect(!MeetingAppFinish.enhancesLine("Tiers for the launch:"))
        #expect(MeetingAppFinish.enhancesLine("Tiers we agreed on for the summer launch:"))
        #expect(!MeetingAppFinish.enhancesLine("  - "))
        #expect(MeetingAppFinish.enhancesLine(Array(repeating: "word", count: 39).joined(separator: " ")))
        #expect(!MeetingAppFinish.enhancesLine(Array(repeating: "word", count: 40).joined(separator: " ")))
    }

    @Test func enhancementsLeftUnfinishedAreFoundAgain() {
        let body = "# Pricing\nAna sends the deck\nBen owns the budget"
        let deck = MeetingTextMatch.lineHash("Ana sends the deck")
        let budget = MeetingTextMatch.lineHash("Ben owns the budget")
        func status(_ number: Int, _ state: MeetingState, _ enhanced: [String: String], keys: [String] = [])
            -> MeetingEnhanceStatus {
            let id = meeting(number, state).id
            let notes = NoteLineStamps.update(nil, body: body, meetingID: id, nowMs: 60_000, at: origin)
            return MeetingEnhanceStatus(meetingID: id, state: state, notes: notes, enhanced: enhanced,
                                        jobKeys: keys.map { "\(id.uuidString)/enhance/\($0)" })
        }
        // The heading is no item; both other lines are enhanced for their text.
        let done = status(1, .ready, ["L2": deck, "L3": budget])
        let missing = status(2, .ready, ["L2": deck])
        let edited = status(3, .failed, ["L2": deck, "L3": MeetingTextMatch.lineHash("Ben owned the budget")])
        let topics = status(4, .ready, ["L2": deck, "L3": budget], keys: ["U1-0a1b2c3d"])
        let topicsDone = status(5, .ready, ["L2": deck, "L3": budget, "U1": "x"], keys: ["U2-0a1b2c3d"])
        // A line's old work key says nothing once every line has its enhancement.
        let oldKey = status(6, .ready, ["L2": deck, "L3": budget], keys: ["L3-0a1b2c3d"])
        let summarizing = status(7, .summarizing, [:])
        let transcribing = status(8, .transcribing, [:])
        let finishing = status(9, .ready, [:])
        let order = MeetingAppFinish.meetingsToEnhance(
            [done, missing, edited, topics, topicsDone, oldKey, summarizing, transcribing, finishing],
            excluding: [finishing.meetingID])
        #expect(order == [missing.meetingID, edited.meetingID, topics.meetingID])
    }
}
