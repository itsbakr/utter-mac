import Foundation
import Testing
import UtterCore
@testable import UtterUI

// The Notetaker cards' words, and which card shows when (SPEC 14.2 to 14.5). The cards themselves are drawn by
// yapnip-render; the queue is a value, so time passes only through `advance(by:)`.

private let zoom = CallApp(bundleID: "us.zoom.xos", name: "Zoom")
private let chrome = CallApp(bundleID: "com.google.Chrome", name: "Google Chrome")

private func countdown(_ total: TimeInterval, left: TimeInterval? = nil) -> MeetingCountdown {
    MeetingCountdown(total: total, remaining: left ?? total)
}

private func card(_ kind: MeetingCardKind, _ seconds: TimeInterval? = nil) -> MeetingCardState {
    MeetingCardState(kind: kind, countdown: seconds.map { countdown($0) })
}

private func titles(_ copy: MeetingCardCopy) -> [String] { copy.buttons.map(\.title) }

@Suite struct MeetingCardTests {
    // MARK: Copy

    @Test func offersWithTheMicOnAndOff() {
        let on = MeetingCardCopy.copy(for: .offer(zoom, micOff: false), countdown: countdown(12, left: 4))
        #expect(on.title == "Take notes?")
        #expect(on.message == "Zoom is using your mic.")
        #expect(on.buttons == [.init(action: .start, title: "Take notes", primary: true),
                               .init(action: .notThisCall, title: "Not this call"),
                               .init(action: .neverOffer(bundleID: "us.zoom.xos"), title: "Never offer for Zoom")])

        let off = MeetingCardCopy.copy(for: .offer(chrome, micOff: true), countdown: nil)
        #expect(off.title == "Take notes?")
        #expect(off.message == "You're in a call in Google Chrome with your mic off.")
        #expect(titles(off) == ["Take notes", "Not this call", "Never offer for Google Chrome"])
        #expect(off.buttons.last?.action == .neverOffer(bundleID: "com.google.Chrome"))
    }

    @Test func theSetupNudge() {
        for app in [zoom, nil] {
            let copy = MeetingCardCopy.copy(for: .setupNudge(app), countdown: countdown(12))
            #expect(copy.title == "Yapnip can take notes in calls")
            #expect(copy.message == "Set up Notetaker once, then start notes from here.")
            #expect(copy.buttons == [.init(action: .setUp, title: "Set up", primary: true),
                                     .init(action: .notNow, title: "Not now")])
        }
    }

    @Test func theConsentCardBeforeAndAfterCopyAndWithUndo() {
        let plain = MeetingCardCopy.copy(for: .consent(message: "Heads up", canUndo: false, copied: false), countdown: nil)
        #expect(plain.title == "Notes are on")
        #expect(plain.message == "Let everyone know you're taking notes.")
        #expect(plain.buttons == [.init(action: .copyMessage, title: "Copy message", primary: true),
                                  .init(action: .gotIt, title: "Got it")])

        let undo = MeetingCardCopy.copy(for: .consent(message: "Heads up", canUndo: true, copied: false), countdown: nil)
        #expect(titles(undo) == ["Copy message", "Got it", "Undo"])
        #expect(undo.buttons.last == .init(action: .undoStart, title: "Undo"))

        let copied = MeetingCardCopy.copy(for: .consent(message: "Heads up", canUndo: true, copied: true),
                                          countdown: countdown(3))
        #expect(titles(copied) == ["Copied", "Got it", "Undo"])
        #expect(copied.buttons.first?.action == .copyMessage)
    }

    @Test func callEndedCountsDownInWholeSeconds() {
        let full = MeetingCardCopy.copy(for: .callEnded(zoom), countdown: countdown(30))
        #expect(full.title == "Call ended?")
        #expect(full.message == "Stopping notes in 30 s.")
        #expect(full.buttons == [.init(action: .stopNow, title: "Stop now", primary: true),
                                 .init(action: .keepGoing, title: "Keep going")])
        #expect(MeetingCardCopy.copy(for: .callEnded(zoom), countdown: countdown(30, left: 12.2)).message
            == "Stopping notes in 13 s.")
        #expect(MeetingCardCopy.copy(for: .callEnded(zoom), countdown: countdown(30, left: 0.01)).message
            == "Stopping notes in 1 s.")
        #expect(MeetingCardCopy.copy(for: .callEnded(zoom), countdown: nil).message == "Stopping notes in 30 s.")
    }

    @Test func backInTheAppAsksSameCallOrANewNote() {
        let copy = MeetingCardCopy.copy(for: .callReturned(zoom), countdown: countdown(30, left: 17))
        #expect(copy.title == "Back in Zoom")
        #expect(copy.message == "Same call, or a new one?")
        #expect(copy.buttons == [.init(action: .sameCall, title: "Same call", primary: true),
                                 .init(action: .newNote, title: "New note")])
        #expect(MeetingCardCopy.copy(for: .callReturned(chrome), countdown: nil).title == "Back in Google Chrome")
        // It stands where Call ended? stood, and its countdown keeps the note going.
        #expect(MeetingCardKind.callReturned(zoom).priority == MeetingCardKind.callEnded(zoom).priority)
        #expect(MeetingCardCopy.countdown(for: .callReturned(zoom)) == MeetingCardCopy.countdown(for: .callEnded(zoom)))
        #expect(MeetingCardCopy.expiry(for: .callReturned(zoom)) == .sameCall)
    }

    @Test func stillTakingNotesSaysHowLongItWasQuiet() {
        let copy = MeetingCardCopy.copy(for: .stillTakingNotes(silentMinutes: 15), countdown: countdown(30, left: 21))
        #expect(copy.title == "Still taking notes?")
        #expect(copy.message == "No one has spoken for 15 min. Stopping in 21 s.")
        #expect(titles(copy) == ["Stop now", "Keep going"])
        #expect(copy.buttons.first?.primary == true)
    }

    @Test func mistakenStartAndTheSleptCard() {
        let mistake = MeetingCardCopy.copy(for: .mistakenStart, countdown: countdown(30))
        #expect(mistake.title == "Started by mistake?")
        #expect(mistake.message == "These notes have almost nothing in them.")
        #expect(mistake.buttons == [.init(action: .keep, title: "Keep", primary: true),
                                    .init(action: .discard, title: "Discard")])

        let slept = MeetingCardCopy.copy(for: .sleptStopped(meetingTitle: "Garden plan with Ana"), countdown: countdown(60))
        #expect(slept.title == "Notes stopped when your Mac slept")
        #expect(slept.message == "Garden plan with Ana is saved. Resume in the same note?")
        #expect(slept.buttons == [.init(action: .resume, title: "Resume", primary: true),
                                  .init(action: .done, title: "Done")])
    }

    @Test func everyCardHasOnePrimaryButtonFirst() {
        let kinds: [MeetingCardKind] = [.offer(zoom, micOff: false), .offer(zoom, micOff: true), .setupNudge(nil),
                                        .consent(message: "Heads up", canUndo: true, copied: false), .callEnded(zoom),
                                        .callReturned(zoom), .stillTakingNotes(silentMinutes: 15), .mistakenStart,
                                        .sleptStopped(meetingTitle: "Garden plan")]
        for kind in kinds {
            let copy = MeetingCardCopy.copy(for: kind, countdown: MeetingCardCopy.countdown(for: kind))
            #expect(copy.buttons.filter(\.primary).count == 1, "\(kind)")
            #expect(copy.buttons.first?.primary == true, "\(kind)")
        }
    }

    @Test func countdownsAndWhatTheirExpiryMeans() {
        #expect(MeetingCardCopy.countdown(for: .offer(zoom, micOff: false)) == countdown(12))
        #expect(MeetingCardCopy.countdown(for: .setupNudge(nil)) == countdown(12))
        #expect(MeetingCardCopy.countdown(for: .consent(message: "", canUndo: false, copied: false)) == nil)
        #expect(MeetingCardCopy.countdown(for: .callEnded(zoom)) == countdown(30))
        #expect(MeetingCardCopy.countdown(for: .callReturned(zoom)) == countdown(30))
        #expect(MeetingCardCopy.countdown(for: .stillTakingNotes(silentMinutes: 15)) == countdown(30))
        #expect(MeetingCardCopy.countdown(for: .mistakenStart) == countdown(30))
        #expect(MeetingCardCopy.countdown(for: .sleptStopped(meetingTitle: "Garden plan")) == countdown(60))

        // An offer that runs out is no answer, never Not this call.
        #expect(MeetingCardCopy.expiry(for: .offer(zoom, micOff: true)) == .expired)
        #expect(MeetingCardCopy.expiry(for: .offer(zoom, micOff: false)) == .expired)
        #expect(MeetingCardCopy.expiry(for: .setupNudge(zoom)) == .notNow)
        #expect(MeetingCardCopy.expiry(for: .consent(message: "", canUndo: false, copied: true)) == .gotIt)
        #expect(MeetingCardCopy.expiry(for: .callEnded(zoom)) == .stopNow)
        #expect(MeetingCardCopy.expiry(for: .callReturned(zoom)) == .sameCall)
        #expect(MeetingCardCopy.expiry(for: .stillTakingNotes(silentMinutes: 15)) == .stopNow)
        #expect(MeetingCardCopy.expiry(for: .mistakenStart) == .keep)
        #expect(MeetingCardCopy.expiry(for: .sleptStopped(meetingTitle: "Garden plan")) == .done)
    }

    // MARK: Queue

    @Test func aHigherCardGoesFirstAndALowerOneWaits() {
        var queue = MeetingCardQueue()
        let offer = card(.offer(zoom, micOff: false), 12)
        let ended = card(.callEnded(zoom), 30)
        let nudge = card(.setupNudge(nil), 12)
        queue.show(offer)
        #expect(queue.visible == offer)
        queue.show(ended)
        #expect(queue.visible == ended)
        #expect(queue.waiting == [offer])
        queue.show(nudge)
        #expect(queue.visible == ended)
        #expect(queue.waiting == [offer, nudge])
        queue.dismiss(ended.id)
        #expect(queue.visible == offer)
        queue.dismiss(offer.id)
        #expect(queue.visible == nudge)
        queue.dismiss(nudge.id)
        #expect(queue.visible == nil && queue.waiting.isEmpty)
    }

    @Test func aNewCallsOfferGoesAboveTheSleptCardAndStartedByMistake() {
        var queue = MeetingCardQueue()
        let slept = card(.sleptStopped(meetingTitle: "Garden plan"), 60)
        let mistake = card(.mistakenStart, 30)
        let offer = card(.offer(zoom, micOff: false), 12)
        queue.show(slept)
        queue.show(mistake)
        #expect(queue.visible == mistake)
        queue.show(offer)
        #expect(queue.visible == offer)
        #expect(queue.waiting.map(\.id) == [mistake.id, slept.id])
        // It still waits for the cards of a meeting being recorded.
        for kind: MeetingCardKind in [.consent(message: "Heads up", canUndo: false, copied: false), .callEnded(zoom),
                                      .callReturned(zoom), .stillTakingNotes(silentMinutes: 15)] {
            var other = MeetingCardQueue()
            let first = card(kind, MeetingCardCopy.countdown(for: kind)?.total)
            other.show(first)
            other.show(offer)
            #expect(other.visible == first, "\(kind)")
            #expect(other.waiting == [offer], "\(kind)")
        }
    }

    @Test func anEqualCardWaitsItsTurn() {
        var queue = MeetingCardQueue()
        let ended = card(.callEnded(zoom), 30)
        let silent = card(.stillTakingNotes(silentMinutes: 15), 30)
        queue.show(ended)
        queue.show(silent)
        #expect(queue.visible == ended)
        #expect(queue.waiting == [silent])
    }

    @Test func aPreemptedCardWaitsWithItsCountdownPaused() {
        var queue = MeetingCardQueue()
        let offer = card(.offer(zoom, micOff: false), 12)
        let ended = card(.callEnded(zoom), 30)
        queue.show(offer)
        #expect(queue.advance(by: 4).isEmpty)
        queue.show(ended)
        #expect(queue.advance(by: 10).isEmpty)
        #expect(queue.visible?.countdown?.remaining == 20)
        #expect(queue.waiting.first?.countdown?.remaining == 8)
        queue.dismiss(ended.id)
        #expect(queue.visible?.id == offer.id)
        #expect(queue.visible?.countdown == countdown(12, left: 8))
    }

    @Test func hoverPausesTheCountdown() {
        var queue = MeetingCardQueue()
        let offer = card(.offer(zoom, micOff: false), 12)
        queue.show(offer)
        _ = queue.advance(by: 2)
        queue.hover(offer.id, true)
        #expect(queue.visible?.countdown?.paused == true)
        #expect(queue.advance(by: 30).isEmpty)
        #expect(queue.visible?.countdown?.remaining == 10)
        queue.hover(offer.id, false)
        #expect(queue.visible?.countdown?.paused == false)
        #expect(queue.advance(by: 9.5).isEmpty)
        #expect(queue.advance(by: 0.5) == [offer.id])
    }

    @Test func hoverOnAWaitingCardChangesNothing() {
        var queue = MeetingCardQueue()
        let ended = card(.callEnded(zoom), 30)
        let offer = card(.offer(zoom, micOff: false), 12)
        queue.show(ended)
        queue.show(offer)
        queue.hover(offer.id, true)
        #expect(queue.waiting.first?.countdown?.paused == false)
        #expect(queue.visible?.countdown?.paused == false)
    }

    @Test func aCardExpiresWhenItsCountdownRunsOutAndTheNextShows() {
        var queue = MeetingCardQueue()
        let ended = card(.callEnded(zoom), 30)
        let offer = card(.offer(zoom, micOff: false), 12)
        queue.show(ended)
        queue.show(offer)
        #expect(queue.advance(by: 29.9).isEmpty)
        #expect(queue.advance(by: 0.1) == [ended.id])
        #expect(queue.visible == offer)
        #expect(queue.advance(by: 11.9).isEmpty)
        #expect(queue.advance(by: 0.1) == [offer.id])
        #expect(queue.visible == nil)
    }

    @Test func aCardWithNoCountdownNeverExpires() {
        var queue = MeetingCardQueue()
        let consent = card(.consent(message: "Heads up", canUndo: false, copied: false))
        queue.show(consent)
        #expect(queue.advance(by: 3_600).isEmpty)
        #expect(queue.visible == consent)
    }

    @Test func showingTheSameIDReplacesTheCardWhereItIs() {
        var queue = MeetingCardQueue()
        let ended = card(.callEnded(zoom), 30)
        let offer = card(.offer(zoom, micOff: false), 12)
        queue.show(ended)
        queue.show(offer)
        var renewed = offer
        renewed.kind = .offer(chrome, micOff: true)
        queue.show(renewed)
        #expect(queue.visible == ended)
        #expect(queue.waiting == [renewed])
    }

    @Test func anUpdateKeepsTheCountdownAndGivesOneToACardWithout() {
        var queue = MeetingCardQueue()
        let consent = card(.consent(message: "Heads up", canUndo: true, copied: false))
        queue.show(consent)
        queue.hover(consent.id, true)
        var copied = consent
        copied.kind = .consent(message: "Heads up", canUndo: true, copied: true)
        copied.countdown = countdown(3)
        queue.update(copied)
        // The pointer is still on the card, so its new countdown starts paused.
        #expect(queue.visible?.kind == copied.kind)
        #expect(queue.visible?.countdown == MeetingCountdown(total: 3, remaining: 3, paused: true))
        queue.hover(consent.id, false)
        _ = queue.advance(by: 1)
        var later = copied
        later.kind = .consent(message: "Heads up", canUndo: false, copied: true)
        queue.update(later)
        #expect(queue.visible?.kind == later.kind)
        #expect(queue.visible?.countdown?.remaining == 2)
        #expect(queue.advance(by: 2) == [consent.id])
        // An update for a card that is gone brings nothing back.
        queue.update(later)
        #expect(queue.visible == nil && queue.waiting.isEmpty)
    }

    @Test func dismissingAWaitingCardLeavesTheVisibleOne() {
        var queue = MeetingCardQueue()
        let ended = card(.callEnded(zoom), 30)
        let offer = card(.offer(zoom, micOff: false), 12)
        queue.show(ended)
        queue.show(offer)
        queue.dismiss(offer.id)
        queue.dismiss(UUID())
        #expect(queue.visible == ended)
        #expect(queue.waiting.isEmpty)
    }

    // MARK: Hold

    @Test func aCardShownDuringAHoldAppearsAfterItWithItsFullCountdown() {
        var queue = MeetingCardQueue()
        queue.hold(true)
        let offer = card(.offer(zoom, micOff: false), 12)
        queue.show(offer)
        #expect(queue.visible == nil)
        #expect(queue.advance(by: 20).isEmpty)
        queue.hold(false)
        #expect(queue.visible == offer)
        #expect(queue.visible?.countdown?.remaining == 12)
    }

    @Test func aHoldInTheMiddleOfACountdownPausesIt() {
        var queue = MeetingCardQueue()
        let ended = card(.callEnded(zoom), 30)
        queue.show(ended)
        _ = queue.advance(by: 10)
        queue.hold(true)
        #expect(queue.visible == nil)
        #expect(queue.held)
        #expect(queue.advance(by: 25).isEmpty)
        queue.hold(false)
        #expect(queue.visible?.id == ended.id)
        #expect(queue.visible?.countdown?.remaining == 20)
    }

    @Test func noExpiryFiresWhileHeld() {
        var queue = MeetingCardQueue()
        let offer = card(.offer(zoom, micOff: false), 12)
        queue.show(offer)
        _ = queue.advance(by: 11.5)
        queue.hold(true)
        #expect(queue.advance(by: 600).isEmpty)
        #expect(queue.waiting.map(\.id) == [offer.id])
        queue.hold(false)
        #expect(queue.advance(by: 0.5) == [offer.id])
    }

    @Test func waitingCardsKeepTheirPriorityOrderThroughAHold() {
        var queue = MeetingCardQueue()
        let offer = card(.offer(zoom, micOff: false), 12)
        let consent = card(.consent(message: "Heads up", canUndo: false, copied: false))
        let nudge = card(.setupNudge(nil), 12)
        let mistake = card(.mistakenStart, 30)
        let slept = card(.sleptStopped(meetingTitle: "Garden plan"), 60)
        queue.show(offer)
        queue.hold(true)
        queue.show(nudge)
        queue.show(consent)
        queue.show(slept)
        queue.show(mistake)
        #expect(queue.visible == nil)
        #expect(queue.waiting.map(\.id) == [consent.id, offer.id, mistake.id, slept.id, nudge.id])
        queue.hold(false)
        #expect(queue.visible?.id == consent.id)
        #expect(queue.waiting.map(\.id) == [offer.id, mistake.id, slept.id, nudge.id])
    }

    @Test func theCardHeldFirstShowsFirstAmongItsPriority() {
        var queue = MeetingCardQueue()
        let first = card(.callEnded(zoom), 30)
        let second = card(.stillTakingNotes(silentMinutes: 15), 30)
        queue.show(first)
        queue.hold(true)
        queue.show(second)
        queue.hold(false)
        #expect(queue.visible?.id == first.id)
        #expect(queue.waiting.map(\.id) == [second.id])
    }

    @Test func aHoldEndsTheHover() {
        var queue = MeetingCardQueue()
        let offer = card(.offer(zoom, micOff: false), 12)
        queue.show(offer)
        queue.hover(offer.id, true)
        queue.hold(true)
        queue.hold(false)
        #expect(queue.visible?.countdown?.paused == false)
    }

    @Test func lateCallEndWaitsForTheUserAndEndedSleepFavorsDone() {
        let ended = MeetingCardKind.callEnded(zoom, countsDown: false)
        #expect(MeetingCardCopy.countdown(for: ended) == nil)
        let copy = MeetingCardCopy.copy(for: ended, countdown: nil)
        #expect(copy.message == "The call in Zoom seems to be over.")
        #expect(copy.buttons.map(\.action) == [.stopNow, .keepGoing])
        let slept = MeetingCardKind.sleptStopped(meetingTitle: "Standup", callEnded: true)
        let sleptCopy = MeetingCardCopy.copy(for: slept, countdown: nil)
        #expect(sleptCopy.message == "Standup is saved. The call has ended.")
        #expect(sleptCopy.buttons.map(\.action) == [.done, .resume])
    }

    // MARK: VoiceOver

    @Test func voiceOverPausesOffersAndDoublesStopCards() {
        var queue = MeetingCardQueue()
        let ended = card(.callEnded(zoom), 30)
        queue.show(ended)
        _ = queue.advance(by: 5)
        #expect(queue.countdownRunning)
        queue.voiceOver(running: true)
        #expect(queue.countdownRunning)
        #expect(queue.drawn?.countdown?.remaining == 50)
        #expect(queue.drawn?.countdown?.paused == false)
        #expect(queue.advance(by: 49).isEmpty)
        #expect(queue.drawn?.countdown?.remaining == 1)
        #expect(queue.advance(by: 1) == [ended.id])
        // A call offer waits.
        let offer = card(.offer(zoom, micOff: false), 12)
        queue.dismiss(ended.id)
        queue.show(offer)
        #expect(queue.advance(by: 60).isEmpty)
        #expect(queue.visible == offer)
        queue.voiceOver(running: false)
        #expect(queue.countdownRunning)
        #expect(queue.drawn == queue.visible)
        #expect(queue.advance(by: 12) == [offer.id])
    }

    @Test func voiceOverHearsEachCardOnceWhenItShows() {
        var announcer = MeetingCardAnnouncer()
        let offer = card(.offer(zoom, micOff: false), 12)
        var later = offer
        later.countdown = countdown(12, left: 3)
        let ended = card(.callEnded(zoom), 30)
        var returned = ended
        returned.kind = .callReturned(zoom)
        let consent = card(.consent(message: "Heads up", canUndo: false, copied: false))
        var copied = consent
        copied.kind = .consent(message: "Heads up", canUndo: false, copied: true)
        let shown: [MeetingCardState?] = [offer, later, ended, returned, nil, returned, consent, copied,
                                          card(.stillTakingNotes(silentMinutes: 15), 30),
                                          card(.sleptStopped(meetingTitle: "Garden plan with Ana"), 60),
                                          card(.setupNudge(nil), 12), card(.mistakenStart, 30)]
        var heard: [String?] = []
        for card in shown { heard.append(announcer.announcement(for: card)) }
        #expect(heard == [
            "Take notes? Zoom is using your mic.",
            // A countdown tick or a redraw says nothing.
            nil,
            "Call ended? Stopping notes in 30 s.",
            // Back in Zoom takes the same card's place and speaks.
            "Back in Zoom. Same call, or a new one? Continuing this note in 30 s.",
            // Gone during a take, then back: heard again.
            nil,
            "Back in Zoom. Same call, or a new one? Continuing this note in 30 s.",
            "Notes are on. Let everyone know you're taking notes.",
            // Copy message changes a button, not what the card says.
            nil,
            "Still taking notes? No one has spoken for 15 min. Stopping in 30 s.",
            "Notes stopped when your Mac slept. Garden plan with Ana is saved. Resume in the same note?",
            "Yapnip can take notes in calls. Set up Notetaker once, then start notes from here.",
            "Started by mistake? These notes have almost nothing in them.",
        ])
    }
}
