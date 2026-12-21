import AppKit
import SwiftUI
import UtterCore
import UtterUI

/// One meeting's window (SPEC 14.16): `MeetingWindowView` with My thoughts' text view, hosted like the note editor
/// (unified toolbar bridged from the view, hidden title, 760 x 680 by default and 600 x 520 at least), where the last
/// one closed or cascaded from the front one. The Dock icon shows while it is open. Closing it never stops the
/// recording; it saves My thoughts and lets the meeting's sound stop. Main actor.
@MainActor
final class MeetingWindowController: NSObject, NSWindowDelegate {
    static let frameKey = "meeting.windowFrame"

    let id: MeetingID
    let model: MeetingWindowModel
    private unowned let coordinator: MeetingCoordinator
    private var window: NSWindow?
    private var opening: Task<Void, Never>?
    private var savingBeforeClose = false
    private var playbackKeys: Any?
    private var pendingJump: Int?

    private var dockHolder: String { "meeting-\(id.uuidString)" }

    init(id: MeetingID, coordinator: MeetingCoordinator, services: MeetingServices) {
        self.id = id
        self.coordinator = coordinator
        model = MeetingWindowModel(id: id, coordinator: coordinator, services: services)
        super.init()
        model.onGone = { [weak self] in self?.close() }
    }

    /// On screen and not covered: the chunker's short target applies while this is true.
    var isVisible: Bool {
        guard let window else { return false }
        return window.isVisible && window.occlusionState.contains(.visible)
    }

    /// Loads the meeting, then shows the window in front; `jump` opens the transcript at that time.
    func show(jump: Int? = nil) {
        if let jump { pendingJump = jump }
        if let window {
            applyJump()
            bringFront(window)
            return
        }
        guard opening == nil else { return }
        opening = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            await self.model.start()
            guard !Task.isCancelled else { return }
            self.opening = nil
            guard self.model.loaded else { return self.close() }
            let window = self.makeWindow()
            self.window = window
            self.monitorPlaybackKeys()
            self.applyJump()
            DockPresence.shared.show(self.dockHolder)
            self.bringFront(window)
        }
    }

    func close() {
        opening?.cancel()
        opening = nil
        if let window {
            window.close()
        } else {
            model.stop()
            coordinator.windowClosed(self)
        }
    }

    /// The Summary tab once the meeting stops.
    func meetingStopped() {
        model.meetingStopped()
    }

    private func applyJump() {
        guard let jump = pendingJump else { return }
        pendingJump = nil
        model.actions.jumpTo(jump)
    }

    private func bringFront(_ window: NSWindow) {
        if window.isMiniaturized { window.deminiaturize(nil) }
        // From an accessory app, activate on the next turn so the menu bar follows the policy change.
        DispatchQueue.main.async { [weak self] in
            guard self?.window === window else { return }
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        }
    }

    private func monitorPlaybackKeys() {
        playbackKeys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.window, self.model.isPlaying,
                  event.characters == " ", !(self.window?.firstResponder is NSTextView),
                  event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return event }
            self.coordinator.player.stop(self.id)
            return nil
        }
    }

    private func makeWindow() -> NSWindow {
        let root = MeetingWindowRoot(model: model, meter: coordinator.model.meter)
        let hosting = NSHostingController(rootView: root)
        hosting.sizingOptions = []
        hosting.sceneBridgingOptions = [.title, .toolbars]
        let size = MeetingWindowLayout.defaultSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.contentViewController = hosting
        window.title = model.record?.title ?? MeetingAppStart.genericTitle
        window.titleVisibility = .hidden
        window.toolbarStyle = .unified
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.setContentSize(size)
        window.contentMinSize = MeetingWindowLayout.minimumSize
        place(window)
        return window
    }

    /// The first meeting window opens where the last one closed; more cascade from the front one.
    private func place(_ window: NSWindow) {
        let front = NSApp.windows.first { $0 !== window && $0.isVisible && $0.delegate is MeetingWindowController }
        if let front {
            let origin = NSPoint(x: front.frame.minX, y: front.frame.maxY)
            window.setFrameTopLeftPoint(window.cascadeTopLeft(from: origin))
        } else if let saved = UserDefaults.standard.string(forKey: Self.frameKey) {
            window.setFrame(NSRectFromString(saved), display: false)
            if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(window.frame) }) { window.center() }
        } else {
            window.center()
        }
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        coordinator.updateChunkTargets()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard model.hasUnsavedNotes else { return true }
        guard !savingBeforeClose else { return false }
        savingBeforeClose = true
        Task { [weak self] in
            guard let self else { return }
            let saved = await self.model.saveNotesNow()
            self.savingBeforeClose = false
            if saved, self.window === sender { sender.close() }
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === window else { return }
        UserDefaults.standard.set(NSStringFromRect(closing.frame), forKey: Self.frameKey)
        model.stop()
        window = nil
        if let playbackKeys { NSEvent.removeMonitor(playbackKeys) }
        playbackKeys = nil
        coordinator.windowClosed(self)
        // Release the SwiftUI tree after AppKit has finished closing the window.
        Task { @MainActor in closing.contentViewController = nil }
        let frontmost = WindowRouter.shared?.frontmost
        DockPresence.shared.hide(dockHolder) { frontmost?.activateLast() ?? false }
    }
}

/// Binds the window model to the UtterUI meeting window, with My thoughts' text view as its editor.
private struct MeetingWindowRoot: View {
    let model: MeetingWindowModel
    let meter: MeetingLiveMeter

    var body: some View {
        if let state = model.state() {
            MeetingWindowView(state: state, actions: model.actions, meter: meter) {
                MeetingNotesEditor(initialText: model.initialNotes, handle: model.notesText,
                                   focusOnOpen: state.tab == .thoughts && state.header.phase.isLive)
            }
            .hubTheme()
        } else {
            Color.clear.hubTheme()
        }
    }
}
