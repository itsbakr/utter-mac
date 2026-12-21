import Foundation
import Testing
import UtterCore
@testable import UtterUI

/// The Notetaker's view values (SPEC 14.16): chip copy, setup completion, card order and the budget lines.
@Suite struct MeetingViewStateTests {
    @Test func statusChipsSayWhatIsHappening() {
        #expect(MeetingStatusChip.transcribing(minutesLeft: 12).label == "Transcribing, 12 min left")
        #expect(MeetingStatusChip.transcribing(minutesLeft: 0).label == "Transcribing")
        #expect(MeetingStatusChip.transcribing(minutesLeft: nil).label == "Transcribing")
        #expect(MeetingStatusChip.summaryReady.label == "Summary ready")
        #expect(MeetingStatusChip.transcriptPaused(resumesAt: nil).label == "Transcript paused")
        #expect(MeetingStatusChip.recording.isRecording && !MeetingStatusChip.paused.isRecording)
    }

    @Test func setupCompletesOnlyWhenBothSidesWereHeard() {
        var setup = NotetakerSetupState(systemAudio: .done, microphone: .done, consentAcknowledged: true)
        #expect(setup.state(of: .test) == .needsAction && !setup.isComplete)
        setup.testing = true
        #expect(setup.state(of: .test) == .checking)
        setup.test = NotetakerTestResult(you: .working, them: .blocked("No sound came through"))
        #expect(!setup.isComplete)
        setup.test.them = .working
        #expect(setup.isComplete)
        setup.consentAcknowledged = false
        #expect(setup.state(of: .consent) == .needsAction && !setup.isComplete)
    }

    @Test func cardsOfTheEndOfACallOutrankOffers() {
        let app = CallApp(bundleID: "us.zoom.xos", name: "Zoom")
        // An offer waits for the live meeting's cards, never for the cards of one that ended.
        let order: [MeetingCardKind] = [.callEnded(app), .consent(message: "Hi", canUndo: false, copied: false),
                                        .offer(app), .mistakenStart, .sleptStopped(meetingTitle: "Sync"),
                                        .setupNudge(nil)]
        #expect(order.map(\.priority) == order.map(\.priority).sorted(by: >))
        #expect(Set(order.map(\.priority)).count == order.count)
        #expect(MeetingCardKind.stillTakingNotes(silentMinutes: 15).priority == MeetingCardKind.callEnded(app).priority)
        #expect(MeetingCardKind.callReturned(app).priority == MeetingCardKind.callEnded(app).priority)
        // An offer is a mic offer unless it says otherwise; a mic-off offer ranks the same
        #expect(MeetingCardKind.offer(app) == .offer(app, micOff: false))
        #expect(MeetingCardKind.offer(app) != .offer(app, micOff: true))
        #expect(MeetingCardKind.offer(app, micOff: true).priority == MeetingCardKind.offer(app).priority)
        #expect(MeetingCountdown(total: 12, remaining: 3).fraction == 0.25)
        #expect(MeetingCountdown(total: 0, remaining: 3).fraction == 0)
    }

    @Test func budgetLinesNeverPassFull() {
        let speech = WhisperUsage(model: .v3, billedSecondsLastHour: 9_000)
        #expect(ModelBudget(speech: speech, limits: .freePlan, now: Date()).fraction == 1)
        var limits = QuotaLimits.freePlan
        limits.chatTokensPerDay = 0
        let notes = ChatModelUsage(model: GroqEndpoint.meetingLargeModel, tokensToday: 50)
        #expect(ModelBudget(chat: notes, limits: limits, now: Date()).fraction == 0)
    }

    @Test func savedAsksBecomeCards() {
        let ask = AskRecord(meetingID: UUID(), question: "Who owns the launch?", answer: "Sam does.",
                            citations: [Citation(ms: 61_000)], enough: true, sourcesChecked: false,
                            createdAt: Date(timeIntervalSince1970: 1_796_000_000))
        let card = MeetingAnswerCard(ask)
        #expect(card.markdown == "Sam does." && card.sourcesUnchecked && !card.notEnough && !card.isPending)
        #expect(MeetingAnswerCard(question: "Pending?", createdAt: ask.createdAt).isPending)
    }
}
