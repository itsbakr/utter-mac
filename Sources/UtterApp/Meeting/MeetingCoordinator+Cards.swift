import AppKit
import UtterCore
import UtterUI

/// The Notetaker's cards (SPEC 14.2 to 14.5): which card each detector event and stop shows, and what each button
/// does. Every answer to an offer or the setup nudge reaches the detector first, even when the start path then
/// refuses, so that app's call is never offered twice. While Take notes on an offer starts notes, the other offers
/// stay off the screen, and come back only if the start fails.
extension MeetingCoordinator {
    /// Shows a card and remembers its kind (and its meeting, for Started by mistake? and the slept card).
    @discardableResult
    func showCard(_ kind: MeetingCardKind, meeting: MeetingID? = nil) -> UUID {
        let card = MeetingCardState(kind: kind)
        if let meeting { cardMeetings[card.id] = meeting }
        guard !cardBook.parkIfStarting(card.id, kind) else { return card.id }
        cardBook.add(card.id, kind)
        cards.show(card)
        return card.id
    }

    /// Turns a card into another kind where it stands, with that kind's countdown (Call ended? into Back in {App},
    /// and back).
    func replaceCard(_ id: UUID, with kind: MeetingCardKind) {
        cardBook.add(id, kind)
        cards.show(MeetingCardState(id: id, kind: kind))
    }

    func dismissCard(_ id: UUID) {
        cardBook.remove(id)
        cardMeetings[id] = nil
        cards.dismiss(id)
    }

    /// A card's button, or its countdown's end (`MeetingCardController.onAction`). The card has closed by then,
    /// except after Copy message.
    func cardAction(_ id: UUID, _ action: MeetingCardAction) {
        if case .hovering = action { return }
        guard let kind = cardBook.kind(id) else { return }
        let meetingID = cardMeetings[id]
        if action != .copyMessage {
            cardBook.remove(id)
            cardMeetings[id] = nil
        }
        let now = Date()
        switch MeetingAppCardEffect.of(action, on: kind) {
        case .answer(let bundleID, let answer):
            if let bundleID { feed(.answered(bundleID: bundleID, answer, at: now)) }
        case .start(let app):
            if starting || stopTask != nil || macSleeping {
                showCard(kind)
                return
            }
            guard !quitting else { return }
            feed(.answered(bundleID: app.bundleID, .took, at: now))
            for parked in cardBook.parkOffers() { cards.dismiss(parked) }
            start(source: .detected, app: app) { [weak self] started in self?.offersAfterStart(started: started) }
        case .neverOffer(let bundleID):
            feed(.answered(bundleID: bundleID, .never, at: now))
            if !notetaker.neverOfferBundleIDs.contains(bundleID) {
                settingsStore.settings.notetaker.neverOfferBundleIDs.append(bundleID)
            }
            detectLog.info("never offer: \(bundleID, privacy: .public)")
        case .setUp(let bundleID):
            if let bundleID { feed(.answered(bundleID: bundleID, .setUp, at: now)) }
            WindowRouter.shared?.open(.notetaker(nil))
        case .copyConsentMessage:
            copyConsentMessage()
            if case .consent(let message, let canUndo, _) = kind {
                let copied = MeetingCardKind.consent(message: message, canUndo: canUndo, copied: true)
                cardBook.add(id, copied)
                cards.update(MeetingCardState(id: id, kind: copied))
            }
        case .closeConsent:
            if live?.consentCard == id { live?.consentCard = nil }
        case .undoStart:
            guard let live, live.consentCard == id,
                  MeetingAppStart.undoAllowed(source: live.source, startedAt: live.startedAt, now: now) else { return }
            Task {
                guard self.live === live else { return }
                await stop(reason: .undo)
            }
        case .keepGoingAfterCallEnded:
            feed(.keepGoing(at: now))
        case .keepGoingAfterSilence:
            if live?.silenceCard == id { live?.silenceCard = nil }
            handleSafety(.keepGoing(at: now))
        case .stop:
            let reason: MeetingStopReason = if case .callEnded = kind { .callEnded } else { .silence }
            guard let recording = live else { return }
            Task {
                guard live === recording else { return }
                await stop(reason: reason)
            }
        case .sameCall:
            break
        case .newNote(let app):
            // The call this note was for ended: it stops as Call ended? would, and the new call gets its own note.
            guard let id = live?.id else { return }
            Task {
                guard live?.id == id || live == nil else { return }
                await stop(reason: .callEnded)
                start(source: .detected, app: app)
            }
        case .keep:
            break
        case .discard:
            if let meetingID { Task { await confirmMistakenDiscard(meetingID) } }
        case .resume:
            resumeSlept()
        case .nothing:
            if case .sleptStopped = kind, slept?.card == id { finishSlept(reoffer: action == .expired) }
        }
    }

    /// The start from Take notes ended: the offers set aside come back when it failed, and go when notes started
    /// (the detector withdraws their calls).
    private func offersAfterStart(started: Bool) {
        for card in cardBook.startEnded(started: started) {
            cards.show(MeetingCardState(id: card.id, kind: card.kind))
        }
    }

    /// "Started by mistake?" for a stopped meeting.
    func showMistakenStart(_ id: MeetingID) {
        guard cardMeetings.values.contains(id) == false else { return }
        showCard(.mistakenStart, meeting: id)
    }

    private func confirmMistakenDiscard(_ id: MeetingID) async {
        guard live?.id != id, slept?.id != id else { return }
        let alert = NSAlert()
        alert.messageText = "Discard these notes?"
        alert.informativeText = "The notes, transcript, summary, answers and audio will be deleted from this Mac."
        alert.addButton(withTitle: "Keep")
        alert.addButton(withTitle: "Discard").hasDestructiveAction = true
        let response = if let window = NSApp.keyWindow, window.isVisible, window.attachedSheet == nil {
            await alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
        guard response == .alertSecondButtonReturn, live?.id != id, slept?.id != id else { return }
        await discard(id)
    }

    // MARK: - Cap warning (SPEC 14.4)

    /// Keep going on the cap warning, from the window's banner or the pill notice: an hour more.
    func keepGoingPastCap() {
        guard live != nil else { return }
        model.live?.capWarningMinutes = nil
        if model.notice?.action == .keepGoing { model.notice = nil }
        handleSafety(.extendCap(at: Date()))
        if let id = live?.id { model.touch(id) }
    }

    /// A click on a Notetaker notice in the pill.
    func noticeTapped(_ notice: MeetingPillNotice) {
        switch notice.action {
        case .none: break
        case .keepGoing: keepGoingPastCap()
        case .openNotes: openNotes()
        }
        if model.notice?.id == notice.id { model.notice = nil }
    }
}
