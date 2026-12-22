import AppKit
import SwiftUI
import UtterCore
import UtterUI

/// The Notetaker's cards (SPEC 14.2 to 14.5): one at a time in a non-activating panel at the top right of the screen
/// with the mouse, 12 pt below the menu bar and from the screen's edge, built like the pill's panel (never key, on
/// every Space, `sharingType = .none`, so it stays out of screen shares). `MeetingCardQueue` decides which card shows;
/// this class draws it, runs its countdown in real time, pauses it while the pointer is over the card, adjusts timing for VoiceOver, asks VoiceOver to announce each card that shows, and reports the buttons. While a dictation take
/// listens the panel hides and every card waits with its countdown where it was.
@MainActor
final class MeetingCardController {
    /// A button, or `.expired` when a countdown ran out (`MeetingCardCopy.expiry(for:)` says what that means). The
    /// card has closed by then, except after Copy message: the consent card stays, `update` marks it copied, and it
    /// closes 3 s later with `.expired`. Hover is handled here and never reported.
    var onAction: ((UUID, MeetingCardAction) -> Void)?

    /// Set by the app for every dictation take, meeting or not: true when a take begins or locks, false when it
    /// stops, is cancelled or is discarded as a tap.
    var dictationListening = false {
        didSet {
            guard dictationListening != oldValue else { return }
            change { $0.hold(dictationListening) }
        }
    }

    /// The card on screen; nil while a take listens.
    var visible: MeetingCardState? { queue.visible }

    private var queue = MeetingCardQueue()
    private var panel: MeetingCardPanel?
    private var hosting: MeetingCardHostingView?
    /// Chosen when the panel appears, so cards that follow each other never jump between screens.
    private var screen: NSScreen?
    private var shownID: UUID?
    /// The pointer is over the card, from the panel's tracking area.
    private var pointerInside = false
    private var ticker: Task<Void, Never>?
    /// Time asleep does not count: a card that showed when the Mac slept shows on waking with the time it had left.
    private var lastTick: SuspendingClock.Instant?
    private let clock = SuspendingClock()
    private var announcer = MeetingCardAnnouncer()
    private var announcementTask: Task<Void, Never>?
    /// VoiceOver turning on or off, which pauses or resumes the countdown.
    private var voiceOverObservation: NSKeyValueObservation?

    /// The consent card closes this long after Copy message.
    private static let closeAfterCopy: TimeInterval = 3
    /// Countdowns redraw this often while one runs.
    private static let tickInterval: Duration = .milliseconds(100)
    /// The card's distance from the menu bar and from the screen's right edge.
    private static let edge: CGFloat = 12

    init() {
        queue.voiceOver(running: NSWorkspace.shared.isVoiceOverEnabled)
        // KVO may report on any thread: the handler only hops to the main actor.
        voiceOverObservation = NSWorkspace.shared.observe(\.isVoiceOverEnabled) { @Sendable [weak self] _, _ in
            Task { @MainActor in self?.voiceOverChanged() }
        }
    }

    /// Shows a card; the same ID replaces it, a higher priority goes first. A card without a countdown gets its
    /// kind's (`MeetingCardCopy.countdown(for:)`).
    func show(_ card: MeetingCardState) {
        var card = card
        if card.countdown == nil { card.countdown = MeetingCardCopy.countdown(for: card.kind) }
        change { $0.show(Self.closingAfterCopy(card)) }
    }

    /// A new kind for a card that shows or waits, such as the consent card's `copied`; its countdown keeps running.
    func update(_ card: MeetingCardState) {
        change { $0.update(Self.closingAfterCopy(card)) }
    }

    func dismiss(_ id: UUID) {
        change { $0.dismiss(id) }
    }

    func dismissAll() {
        change { queue in
            let voiceOver = queue.voiceOverRunning
            queue = MeetingCardQueue()
            queue.hold(dictationListening)
            queue.voiceOver(running: voiceOver)
        }
    }

    // MARK: Changes

    /// Every change: the time that passed is spent on the card that was showing, then the queue changes, then the
    /// panel follows, and only then are expiries reported, so a handler that shows or dismisses a card sees the
    /// panel as it is.
    private func change(_ mutate: (inout MeetingCardQueue) -> Void) {
        let expired = elapse()
        mutate(&queue)
        render()
        report(expired)
    }

    private func elapse() -> [UUID] {
        let now = clock.now
        defer { lastTick = now }
        guard let last = lastTick else { return [] }
        return queue.advance(by: (now - last) / .seconds(1))
    }

    private func report(_ expired: [UUID]) {
        for id in expired { onAction?(id, .expired) }
    }

    /// The consent card marked copied closes 3 s later, through a countdown the card does not draw.
    private static func closingAfterCopy(_ card: MeetingCardState) -> MeetingCardState {
        guard case .consent(_, _, true) = card.kind, card.countdown == nil else { return card }
        var card = card
        card.countdown = MeetingCountdown(total: closeAfterCopy, remaining: closeAfterCopy)
        return card
    }

    private func handle(_ id: UUID, _ action: MeetingCardAction) {
        switch action {
        case .hovering:
            // SwiftUI hover is unreliable in a panel that never becomes key; the tracking area reports it.
            return
        case .copyMessage:
            // The card stays and reads "Copied" once the app marks it with `update`.
            onAction?(id, action)
        default:
            change { $0.dismiss(id) }
            onAction?(id, action)
        }
    }

    private func pointer(inside: Bool) {
        guard inside != pointerInside else { return }
        pointerInside = inside
        guard let id = queue.visible?.id else { return }
        change { $0.hover(id, inside) }
    }

    private func voiceOverChanged() {
        let running = NSWorkspace.shared.isVoiceOverEnabled
        guard running != queue.voiceOverRunning else { return }
        announcer = MeetingCardAnnouncer()
        change { $0.voiceOver(running: running) }
    }

    // MARK: Panel

    private func render() {
        guard let card = queue.visible else {
            _ = announcer.announcement(for: nil)
            hide()
            return
        }
        let panel = self.panel ?? makePanel()
        let appearing = !panel.isVisible
        if appearing { screen = Self.mouseScreen() }
        if card.id != shownID {
            shownID = card.id
            // A card that takes the place of another under a resting pointer starts paused, as the pointer is on it.
            if pointerInside { queue.hover(card.id, true) }
        }
        hosting?.rootView = MeetingCardPanelContent(state: queue.drawn ?? card, actions: actions)
        place(panel)
        if appearing {
            panel.orderFrontRegardless()
            // The pointer may already rest where the card appears; the tracking area only reports movement.
            hosting?.updateTrackingAreas()
        }
        if queue.voiceOverRunning, announcementTask == nil {
            announcementTask = Task { [weak self] in
                guard let self else { return }
                self.announcementTask = nil
                guard self.queue.voiceOverRunning,
                      let words = self.announcer.announcement(for: self.queue.drawn) else { return }
                self.announce(words)
            }
        }
        runTicker()
    }

    /// The panel never takes focus, so VoiceOver hears a card only through an announcement.
    private func announce(_ words: String) {
        NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested,
                             userInfo: [.announcement: words, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    private func hide() {
        ticker?.cancel()
        ticker = nil
        shownID = nil
        pointerInside = false
        panel?.orderOut(nil)
    }

    /// Ticks while the visible card's countdown runs, and stops when none does.
    private func runTicker() {
        guard queue.countdownRunning else {
            ticker?.cancel()
            ticker = nil
            return
        }
        guard ticker == nil else { return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.tickInterval)
                guard !Task.isCancelled, let self else { return }
                self.change { _ in }
            }
        }
    }

    private func place(_ panel: NSPanel) {
        // A screen unplugged under the card gives its place to the one with the mouse.
        if let chosen = screen, !NSScreen.screens.contains(chosen) { screen = Self.mouseScreen() }
        guard let hosting, let screen = screen ?? NSScreen.main else { return }
        let size = hosting.fittingSize
        let visible = screen.visibleFrame
        let insets = MeetingCardView.panelInsets
        let maxX = visible.maxX - Self.edge + insets.trailing
        let maxY = visible.maxY - Self.edge + insets.top
        panel.setFrame(NSRect(x: (maxX - size.width).rounded(), y: (maxY - size.height).rounded(),
                              width: size.width, height: size.height), display: true)
    }

    private lazy var actions = MeetingCardActions { [weak self] id, action in self?.handle(id, action) }

    private func makePanel() -> MeetingCardPanel {
        let panel = MeetingCardPanel(contentRect: NSRect(x: 0, y: 0, width: MeetingCardView.width, height: 120),
                                     styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: true)
        // isFloatingPanel resets the level to .floating, so it goes first.
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.hidesOnDeactivate = false
        panel.sharingType = .none
        panel.becomesKeyOnlyIfNeeded = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none

        let placeholder = MeetingCardState(kind: .mistakenStart)
        let hosting = MeetingCardHostingView(rootView: MeetingCardPanelContent(state: placeholder, actions: actions))
        hosting.sizingOptions = [.intrinsicContentSize]
        // Reported on the next turn: the tracking area also reports during layout, inside `place`.
        hosting.onPointer = { [weak self] inside in
            Task { @MainActor in self?.pointer(inside: inside) }
        }
        panel.contentView = hosting
        self.panel = panel
        self.hosting = hosting
        return panel
    }

    /// The screen with the mouse, else the main screen.
    private static func mouseScreen() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
    }
}

/// The card in the Hub's theme, following the system appearance.
private struct MeetingCardPanelContent: View {
    let state: MeetingCardState
    let actions: MeetingCardActions

    var body: some View {
        MeetingCardView(state: state, actions: actions).hubTheme()
    }
}

private final class MeetingCardPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Accepts the first click so the buttons work without activating Yapnip, and reports the pointer over the card
/// (not its shadow margin) through a tracking area.
private final class MeetingCardHostingView: NSHostingView<MeetingCardPanelContent> {
    var onPointer: ((Bool) -> Void)?
    private var area: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let insets = MeetingCardView.panelInsets
        let rect = NSRect(x: insets.leading, y: isFlipped ? insets.top : insets.bottom,
                          width: max(0, bounds.width - insets.leading - insets.trailing),
                          height: max(0, bounds.height - insets.top - insets.bottom))
        // A new area knows nothing of a pointer already inside it: say so, or leaving it would never be reported.
        // Removing the old area sends no exit either, so the pointer's place is reported either way.
        let pointer = window.map { convert($0.mouseLocationOutsideOfEventStream, from: nil) }
        let inside = pointer.map(rect.contains) ?? false
        var options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeAlways]
        if inside { options.insert(.assumeInside) }
        onPointer?(inside)
        let area = NSTrackingArea(rect: rect, options: options, owner: self, userInfo: nil)
        addTrackingArea(area)
        self.area = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onPointer?(true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onPointer?(false)
    }
}
