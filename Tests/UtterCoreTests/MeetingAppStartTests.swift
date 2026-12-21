import Foundation
import Testing
@testable import UtterCore

// The one start path (SPEC 14.1, 14.3): every entry point asks MeetingAppStart, which refuses while notes are
// taken, sends an incomplete setup to the setup card, and picks the consent reminder and the window for a start.

private let origin = Date(timeIntervalSinceReferenceDate: 800_000_000)
private let zoom = CallApp(bundleID: "us.zoom.xos", name: "Zoom")

private func settings(consent: Bool = true, verified: Bool = true, remind: Bool = true) -> NotetakerSettings {
    var settings = NotetakerSettings()
    settings.consentAcknowledged = consent
    settings.bothSidesVerifiedAt = verified ? origin : nil
    settings.remindEveryTime = remind
    return settings
}

@Suite struct MeetingAppStartTests {
    @Test func setupNeedsConsentTheTestAndBothPermissions() {
        #expect(MeetingAppStart.setupComplete(settings(), microphone: .granted, systemAudio: .granted))
        #expect(!MeetingAppStart.setupComplete(settings(consent: false), microphone: .granted, systemAudio: .granted))
        #expect(!MeetingAppStart.setupComplete(settings(verified: false), microphone: .granted, systemAudio: .granted))
        #expect(!MeetingAppStart.setupComplete(settings(), microphone: .notAsked, systemAudio: .granted))
        #expect(!MeetingAppStart.setupComplete(settings(), microphone: .granted, systemAudio: .denied))
        #expect(!MeetingAppStart.setupComplete(settings(), microphone: .granted, systemAudio: .notAsked))
        // TCC that cannot say: the passed test stands for System Audio Recording
        #expect(MeetingAppStart.setupComplete(settings(), microphone: .granted, systemAudio: .unknown))
    }

    /// A permission turned off after setup: offers stay on, and their Take notes opens the setup card on it.
    @Test func setupDoneBeforeKeepsOffersOnWhenAPermissionIsLost() {
        #expect(MeetingAppStart.setupDoneBefore(settings()))
        #expect(!MeetingAppStart.setupDoneBefore(settings(consent: false)))
        #expect(!MeetingAppStart.setupDoneBefore(settings(verified: false)))
        let policy = CallDetector.Policy(settings: settings(), setupComplete: false)
        #expect(policy.setupDoneBefore && !policy.setupComplete)
        #expect(!CallDetector.Policy(settings: settings(verified: false), setupComplete: false).setupDoneBefore)
        #expect(MeetingAppStart.decide(source: .detected, app: zoom, live: false, setupComplete: false,
                                       settings: settings()) == .openSetup)
    }

    @Test func aLiveMeetingIgnoresEveryStart() {
        for source in MeetingStartSource.allCases {
            #expect(MeetingAppStart.decide(source: source, app: zoom, live: true, setupComplete: true,
                                           settings: settings()) == .alreadyLive)
        }
    }

    @Test func incompleteSetupOpensTheSetupCard() {
        #expect(MeetingAppStart.decide(source: .detected, app: zoom, live: false, setupComplete: false,
                                       settings: settings()) == .openSetup)
    }

    @Test func remindersShowTheCardWithUndoForShortcutAndVoiceOnly() {
        for source in MeetingStartSource.allCases {
            let decision = MeetingAppStart.decide(source: source, app: nil, live: false, setupComplete: true,
                                                  settings: settings())
            let undo = source == .shortcut || source == .voice
            let window = source == .menu || source == .hub || source == .calendar
            #expect(decision == .start(.init(title: "Meeting", opensWindow: window, consent: .card(canUndo: undo))))
        }
    }

    @Test func remindersOffLeaveTheBanner() {
        let decision = MeetingAppStart.decide(source: .detected, app: zoom, live: false, setupComplete: true,
                                              settings: settings(remind: false))
        #expect(decision == .start(.init(title: "Zoom call", opensWindow: false, consent: .banner)))
    }

    @Test func titlesNameTheAppAndFollowABindingOnlyWhileGeneric() {
        #expect(MeetingAppStart.title(for: zoom) == "Zoom call")
        #expect(MeetingAppStart.title(for: CallApp(bundleID: "x", name: "  ")) == "Meeting")
        #expect(MeetingAppStart.titleAfterBinding(zoom, current: "Meeting", source: .auto) == "Zoom call")
        #expect(MeetingAppStart.titleAfterBinding(zoom, current: "Meeting", source: .user) == nil)
        #expect(MeetingAppStart.titleAfterBinding(zoom, current: "Pricing review", source: .auto) == nil)
    }

    @Test func undoLastsFifteenSecondsForShortcutAndVoice() {
        #expect(MeetingAppStart.undoAllowed(source: .shortcut, startedAt: origin, now: origin.addingTimeInterval(15)))
        #expect(!MeetingAppStart.undoAllowed(source: .voice, startedAt: origin, now: origin.addingTimeInterval(15.5)))
        #expect(!MeetingAppStart.undoAllowed(source: .menu, startedAt: origin, now: origin))
    }

    @Test func theConsentBannerShowsForTheFirstMinuteWithRemindersOff() {
        #expect(MeetingAppStart.showsConsentBanner(remindEveryTime: false, startedAt: origin,
                                                   now: origin.addingTimeInterval(59)))
        #expect(!MeetingAppStart.showsConsentBanner(remindEveryTime: false, startedAt: origin,
                                                    now: origin.addingTimeInterval(60)))
        #expect(!MeetingAppStart.showsConsentBanner(remindEveryTime: true, startedAt: origin, now: origin))
    }
}
