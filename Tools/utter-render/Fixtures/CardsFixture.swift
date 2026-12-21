import AppKit
import SwiftUI
import UtterCore
import UtterUI

/// The Notetaker's cards from the fixture: Take notes? (with the mic on and off), the setup nudge, consent (plain,
/// with Undo, and after Copy message), Call ended?, Back in Zoom, Still taking notes?, Started by mistake? and Notes
/// stopped when your Mac slept. Each render is the card's panel at its own size over a desktop slice, so its shadow
/// and edge read against a wallpaper. Countdowns are part way through, as a user would see them; the meeting is made
/// up.
extension RenderFixture {
    func cardJobs(sidebar: HubSidebarData) -> [RenderJob] {
        let zoom = CallApp(bundleID: "us.zoom.xos", name: "Zoom")
        let chrome = CallApp(bundleID: "com.google.Chrome", name: "Google Chrome")
        let faceTime = CallApp(bundleID: "com.apple.FaceTime", name: "FaceTime")
        let message = NotetakerSettings.defaultConsentMessage
        let cards: [(String, MeetingCardKind, TimeInterval?)] = [
            ("card-offer", .offer(zoom, micOff: false), 9),
            ("card-offer-mic-off", .offer(chrome, micOff: true), 7),
            ("card-setup-nudge", .setupNudge(faceTime), 10),
            ("card-consent", .consent(message: message, canUndo: false, copied: false), nil),
            ("card-consent-undo", .consent(message: message, canUndo: true, copied: false), nil),
            ("card-consent-copied", .consent(message: message, canUndo: true, copied: true), nil),
            ("card-call-ended", .callEnded(zoom), 24),
            ("card-call-ended-late", .callEnded(zoom, countsDown: false), nil),
            ("card-call-returned", .callReturned(zoom), 27),
            ("card-still-taking-notes", .stillTakingNotes(silentMinutes: 15), 21),
            ("card-mistaken-start", .mistakenStart, 26),
            ("card-slept", .sleptStopped(meetingTitle: "Gallery setup"), 48),
            ("card-slept-call-ended", .sleptStopped(meetingTitle: "Gallery setup", callEnded: true), 48),
        ]
        return cards.map { name, kind, remaining in
            let countdown = MeetingCardCopy.countdown(for: kind).map {
                MeetingCountdown(total: $0.total, remaining: remaining ?? $0.total)
            }
            let state = MeetingCardState(kind: kind, countdown: countdown)
            return RenderJob(name: name, size: Self.cardPanelSize(state), section: nil, sidebar: sidebar,
                             view: AnyView(CardsFixtureDesktop(state: state)))
        }
    }

    /// The panel's size for a card, as the app's panel takes it from the card's fitting size.
    private static func cardPanelSize(_ state: MeetingCardState) -> CGSize {
        let probe = NSHostingView(rootView: MeetingCardView(state: state, actions: MeetingCardActions())
            .environment(\.hubRenderMode, true).hubTheme())
        let size = probe.fittingSize
        return CGSize(width: size.width.rounded(.up), height: size.height.rounded(.up))
    }
}

/// A card's panel over the desktop wallpaper used behind pill previews (DESIGN 2.9).
private struct CardsFixtureDesktop: View {
    @Environment(\.hubPalette) private var p
    let state: MeetingCardState

    var body: some View {
        MeetingCardView(state: state, actions: MeetingCardActions())
            .background(PillWallpaper.gradient(dark: p.isDark))
    }
}
