import Foundation

/// A capture permission as the app reads it: the microphone from AVFoundation, System Audio Recording from TCC
/// (SPEC 14.6). `unknown` is System Audio Recording when TCC cannot say; the "Test both sides" result decides then.
public enum MeetingAppPermission: Sendable, Equatable {
    case granted, denied, notAsked, unknown
}

/// The one start path every entry point uses (SPEC 14.1, 14.3): the shortcut, the menu, the Hub, a voice command,
/// an offer card and the calendar all ask `decide`, and only a `.start` records anything. Pure, so the app's
/// `MeetingCoordinator` stays glue.
public enum MeetingAppStart {
    /// What a start request does.
    public enum Decision: Sendable, Equatable {
        /// Notes are already being taken: nothing starts. A voice start says "Already taking notes".
        case alreadyLive
        /// Setup is not complete (it may have changed since an offer showed): the Hub opens on the setup card.
        case openSetup
        case start(Plan)
    }

    /// How a new meeting starts.
    public struct Plan: Sendable, Equatable {
        /// The automatic title until the summary names the meeting (`titleSource` stays `auto`).
        public var title: String
        /// The meeting window opens for menu, Hub and calendar starts only (`MeetingStartSource.opensWindow`).
        public var opensWindow: Bool
        public var consent: Consent

        public init(title: String, opensWindow: Bool, consent: Consent) {
            self.title = title
            self.opensWindow = opensWindow
            self.consent = consent
        }
    }

    /// The consent reminder for this start (SPEC 14.3).
    public enum Consent: Sendable, Equatable {
        /// The consent card, with Undo for shortcut and voice starts (`MeetingStartSource.offersUndo`).
        case card(canUndo: Bool)
        /// "Remind me every time" is off: the meeting window shows the consent banner for the first minute.
        case banner
    }

    /// Undo on the consent card stays for this long after a shortcut or voice start.
    public static let undoWindow: TimeInterval = 15
    /// With reminders off, the consent banner shows for this long after the start.
    public static let consentBannerDuration: TimeInterval = 60

    /// Setup is complete once consent was acknowledged, both sides were heard once, and both permissions are on
    /// (SPEC 14.3, 14.6). System Audio Recording that TCC cannot report counts once the test heard both sides.
    public static func setupComplete(_ settings: NotetakerSettings, microphone: MeetingAppPermission,
                                     systemAudio: MeetingAppPermission) -> Bool {
        guard setupDoneBefore(settings), microphone == .granted else { return false }
        return systemAudio == .granted || systemAudio == .unknown
    }

    /// Setup was completed once: consent acknowledged and both sides heard. A permission turned off since leaves
    /// setup incomplete, but offers stay on and their Take notes opens the setup card on that permission.
    public static func setupDoneBefore(_ settings: NotetakerSettings) -> Bool {
        settings.consentAcknowledged && settings.bothSidesVerifiedAt != nil
    }

    /// The start path's answer to a request from `source`, for the call app when one is known.
    public static func decide(source: MeetingStartSource, app: CallApp?, live: Bool, setupComplete: Bool,
                              settings: NotetakerSettings) -> Decision {
        if live { return .alreadyLive }
        guard setupComplete else { return .openSetup }
        let consent: Consent = settings.remindEveryTime ? .card(canUndo: source.offersUndo) : .banner
        return .start(Plan(title: title(for: app), opensWindow: source.opensWindow, consent: consent))
    }

    /// "Zoom call" for a call app, else "Meeting".
    public static func title(for app: CallApp?) -> String {
        guard let name = app?.name.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            return genericTitle
        }
        return "\(name) call"
    }

    /// The title of a meeting started with no call app.
    public static let genericTitle = "Meeting"

    /// A meeting started with no app that binds one later takes the app's title while its title is still the
    /// automatic one it started with; nil keeps the title.
    public static func titleAfterBinding(_ app: CallApp, current: String, source: MeetingTitleSource) -> String? {
        guard source == .auto, current == genericTitle else { return nil }
        let named = title(for: app)
        return named == current ? nil : named
    }

    /// Whether Undo on the consent card still discards the meeting: shortcut and voice starts, in their first 15 s.
    public static func undoAllowed(source: MeetingStartSource, startedAt: Date, now: Date) -> Bool {
        source.offersUndo && now.timeIntervalSince(startedAt) <= undoWindow
    }

    /// Whether the consent banner still shows `now` (reminders off, first minute of the meeting).
    public static func showsConsentBanner(remindEveryTime: Bool, startedAt: Date, now: Date) -> Bool {
        !remindEveryTime && now.timeIntervalSince(startedAt) < consentBannerDuration
    }
}
