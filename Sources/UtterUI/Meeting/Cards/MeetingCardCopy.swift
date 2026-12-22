import Foundation
import UtterCore

/// The words on a Notetaker card (SPEC 14.2 to 14.5): its title, its message and its buttons in the order they
/// show, the primary one first. Countdown seconds round up, so a card never reads "0 s" while it still shows.
public struct MeetingCardCopy: Sendable, Equatable {
    public struct Button: Sendable, Equatable {
        public var action: MeetingCardAction
        public var title: String
        /// The prominent button: what the card proposes.
        public var primary: Bool

        public init(action: MeetingCardAction, title: String, primary: Bool = false) {
            self.action = action
            self.title = title
            self.primary = primary
        }
    }

    public var title: String
    public var message: String
    public var buttons: [Button]

    public init(title: String, message: String, buttons: [Button]) {
        self.title = title
        self.message = message
        self.buttons = buttons
    }

    public static func copy(for kind: MeetingCardKind, countdown: MeetingCountdown?) -> MeetingCardCopy {
        switch kind {
        case let .offer(app, micOff):
            MeetingCardCopy(
                title: "Take notes?",
                message: micOff ? "You're in a call in \(app.name) with your mic off." : "\(app.name) is using your mic.",
                buttons: [Button(action: .start, title: "Take notes", primary: true),
                          Button(action: .notThisCall, title: "Not this call"),
                          Button(action: .neverOffer(bundleID: app.bundleID), title: "Never offer for \(app.name)")])
        case .setupNudge:
            MeetingCardCopy(
                title: "\(AppIdentity.name) can take notes in calls",
                message: "Set up Notetaker once, then start notes from here.",
                buttons: [Button(action: .setUp, title: "Set up", primary: true), Button(action: .notNow, title: "Not now")])
        case let .consent(_, canUndo, copied):
            MeetingCardCopy(
                title: "Notes are on",
                message: "Let everyone know you're taking notes.",
                buttons: [Button(action: .copyMessage, title: copied ? "Copied" : "Copy message", primary: true),
                          Button(action: .gotIt, title: "Got it")]
                    + (canUndo ? [Button(action: .undoStart, title: "Undo")] : []))
        case let .callEnded(app, countsDown):
            MeetingCardCopy(
                title: "Call ended?",
                message: countsDown ? "Stopping notes in \(seconds(countdown, kind)) s."
                    : "The call in \(app.name) seems to be over.",
                buttons: [Button(action: .stopNow, title: "Stop now", primary: true),
                          Button(action: .keepGoing, title: "Keep going")])
        case let .callReturned(app):
            MeetingCardCopy(
                title: "Back in \(app.name)",
                message: "Same call, or a new one?",
                buttons: [Button(action: .sameCall, title: "Same call", primary: true),
                          Button(action: .newNote, title: "New note")])
        case let .stillTakingNotes(minutes):
            MeetingCardCopy(
                title: "Still taking notes?",
                message: "\(silence(minutes)) Stopping in \(seconds(countdown, kind)) s.",
                buttons: [Button(action: .stopNow, title: "Stop now", primary: true),
                          Button(action: .keepGoing, title: "Keep going")])
        case .mistakenStart:
            MeetingCardCopy(
                title: "Started by mistake?",
                message: "These notes have almost nothing in them.",
                buttons: [Button(action: .keep, title: "Keep", primary: true), Button(action: .discard, title: "Discard")])
        case let .sleptStopped(meetingTitle, callEnded):
            MeetingCardCopy(
                title: "Notes stopped when your Mac slept",
                message: callEnded ? "\(meetingTitle) is saved. The call has ended."
                    : "\(meetingTitle) is saved. Resume in the same note?",
                buttons: callEnded
                    ? [Button(action: .done, title: "Done", primary: true), Button(action: .resume, title: "Resume")]
                    : [Button(action: .resume, title: "Resume", primary: true), Button(action: .done, title: "Done")])
        }
    }

    /// Each card's countdown (SPEC 14.5): 12 s for an offer and the setup nudge, 30 s for Call ended?, Back in
    /// {App}, Still taking notes? and Started by mistake?, 60 s for the slept card. The consent card has none; it
    /// closes 3 s after Copy message.
    public static func countdown(for kind: MeetingCardKind) -> MeetingCountdown? {
        let total: TimeInterval
        switch kind {
        case .offer, .setupNudge: total = 12
        case .callEnded(_, true), .callReturned, .stillTakingNotes, .mistakenStart: total = 30
        case .callEnded(_, false): return nil
        case .sleptStopped: total = 60
        case .consent: return nil
        }
        return MeetingCountdown(total: total, remaining: total)
    }

    /// What a card's expiry means: an offer that runs out stays `expired`, which is no answer and never a decline
    /// (the detector may offer the call again); the nudge is Not now, Call ended? and Still taking notes? stop, Back
    /// in {App} is Same call so nothing is lost, Started by mistake? keeps the notes, the slept card is Done, and the
    /// consent card closing after Copy message is Got it.
    public static func expiry(for kind: MeetingCardKind) -> MeetingCardAction {
        switch kind {
        case .offer: .expired
        case .setupNudge: .notNow
        case .consent: .gotIt
        case .callEnded(_, true), .stillTakingNotes: .stopNow
        case .callEnded(_, false): .keepGoing
        case .callReturned: .sameCall
        case .mistakenStart: .keep
        case .sleptStopped: .done
        }
    }

    /// VoiceOver doubles the time to decide on a stop card and pauses call offers.
    static func voiceOverTimeScale(for kind: MeetingCardKind) -> TimeInterval {
        switch kind {
        case .callEnded, .callReturned, .stillTakingNotes: 2
        default: 1
        }
    }

    public static func announcement(for kind: MeetingCardKind, countdown: MeetingCountdown? = nil) -> String {
        let copy = copy(for: kind, countdown: countdown)
        let message = if case .callReturned = kind, let countdown {
            "\(copy.message) Continuing this note in \(seconds(countdown, kind)) s."
        } else {
            copy.message
        }
        guard !message.isEmpty else { return copy.title }
        let ends = copy.title.last.map { ".?!".contains($0) } ?? false
        return "\(copy.title)\(ends ? "" : ".") \(message)"
    }

    private static func silence(_ minutes: Int) -> String {
        "No one has spoken for \(max(1, minutes)) min."
    }

    private static func seconds(_ countdown: MeetingCountdown?, _ kind: MeetingCardKind) -> Int {
        let remaining = countdown?.remaining ?? Self.countdown(for: kind)?.total ?? 0
        return max(1, Int(remaining.rounded(.up)))
    }
}
