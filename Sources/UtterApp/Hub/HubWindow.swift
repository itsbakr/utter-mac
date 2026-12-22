import AppKit
import SwiftUI
import UtterCore
import UtterUI

/// Keeps the Dock icon while any window that needs it is open (the Hub, Onboarding). `LSUIElement` stays true in
/// Info.plist: the app switches to `.regular` while a holder is open and back to `.accessory` when the last one
/// closes, then hands focus back to the app that was in front before. Minimized windows still hold it.
@MainActor
final class DockPresence {
    static let shared = DockPresence()

    private var holders: Set<String> = []

    func show(_ holder: String) {
        holders.insert(holder)
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
    }

    /// `handBack` reactivates the previous app; when it returns false (that app is gone) macOS picks one.
    func hide(_ holder: String, handBack: () -> Bool) {
        guard holders.remove(holder) != nil, holders.isEmpty else { return }
        NSApp.setActivationPolicy(.accessory)
        _ = handBack()
    }
}

/// The Hub window (DESIGN 4, 7): one resizable window, 1180 x 780 by default and 1040 x 700 at least, with the
/// SwiftUI toolbar bridged into the window toolbar. It is created when opened and released when closed, so the
/// Hub costs nothing while closed; the navigation state survives in `HubContext.hub`.
///
/// Restoration: the frame is saved by name; the last page is kept for the session; a Hub open when Yapnip quit
/// reopens at the next launch unless the user closes windows when quitting (System Settings > Desktop & Dock).
@MainActor
final class HubWindowController: NSObject, NSWindowDelegate {
    // Keep the existing frame preference when upgrading to Yapnip.
    static let autosaveName = "Utter.Hub"
    static let dockHolder = "hub"
    private static let openAtQuitKey = "hub.openAtQuit"

    let context: HubContext
    private let dock: DockPresence
    private var window: NSWindow?
    private var refreshTask: Task<Void, Never>?
    /// A phase observation is registered; it outlives a close until the phase next changes.
    private var observingPhase = false
    private var observers: [NSObjectProtocol] = []

    init(context: HubContext, dock: DockPresence = .shared) {
        self.context = context
        self.dock = dock
        super.init()
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                UserDefaults.standard.set(self?.window != nil, forKey: Self.openAtQuitKey)
            }
        })
    }

    var isOpen: Bool { window != nil }

    /// Opens the Hub on `route`, or on the last page when nil.
    func open(_ route: HubRoute? = nil) {
        if let route { context.hub.open(route) }
        dock.show(Self.dockHolder)
        if let window {
            if window.isMiniaturized { window.deminiaturize(nil) }
            activateThenFront(window)
            return
        }
        let window = makeWindow()
        self.window = window
        observePhase()
        observeDayChanges()
        activateThenFront(window)
    }

    func close() {
        window?.performClose(nil)
    }

    /// Reopens the Hub at launch when it was open at quit, as macOS restores windows.
    func restoreIfNeeded() {
        let keepsWindows = UserDefaults.standard.object(forKey: "NSQuitAlwaysKeepsWindows") as? Bool ?? false
        guard keepsWindows, UserDefaults.standard.bool(forKey: Self.openAtQuitKey) else { return }
        open()
    }

    private func makeWindow() -> NSWindow {
        let controller = NSHostingController(rootView: HubRootView(context: context))
        controller.sizingOptions = []
        // Page titles, subtitles, toolbar items and search fields land in the window toolbar
        controller.sceneBridgingOptions = [.title, .toolbars]
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: HubLayout.defaultWindow),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.contentViewController = controller
        window.title = AppIdentity.name
        window.toolbarStyle = .unified
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.delegate = self
        window.setContentSize(HubLayout.defaultWindow)
        window.contentMinSize = HubLayout.minimumWindow
        if !window.setFrameUsingName(Self.autosaveName) { window.center() }
        window.setFrameAutosaveName(Self.autosaveName)
        return window
    }

    /// From an accessory app, activating in the same turn as the policy change can leave the menu bar on the
    /// previous app: activate on the next turn, then order the window front.
    private func activateThenFront(_ window: NSWindow) {
        DispatchQueue.main.async {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === window else { return }
        window = nil
        // Recording new note keys from Settings or Scratchpad ends with the window, so the shortcut comes back
        if let scratchpad = ScratchpadController.shared, scratchpad.shortcutStatus == .recording {
            scratchpad.recordShortcut(false)
        }
        refreshTask?.cancel()
        refreshTask = nil
        for observer in dayObservers { NotificationCenter.default.removeObserver(observer) }
        dayObservers = []
        // Release the SwiftUI tree after AppKit has finished closing the window.
        Task { @MainActor in closing.contentViewController = nil }
        let frontmost = context.frontmost
        dock.hide(Self.dockHolder) { frontmost.activateLast() }
    }

    // MARK: Live refresh

    /// When a take settles, the open page reloads after 600 ms; nothing runs while a take records or while the
    /// Hub is closed.
    private func observePhase() {
        // A reopen keeps the registration made before the close, so there is only ever one
        guard window != nil, !observingPhase else { return }
        observingPhase = true
        withObservationTracking {
            _ = context.model.phase
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.observingPhase = false
                guard self.window != nil else { return }
                self.phaseChanged()
                self.observePhase()
            }
        }
    }

    private func phaseChanged() {
        switch context.model.phase {
        case .idle, .notice: scheduleRefresh()
        default: refreshTask?.cancel()
        }
    }

    private func scheduleRefresh() {
        refreshTask?.cancel()
        refreshTask = Task { [hub = context.hub] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            hub.refresh()
        }
    }

    private var dayObservers: [NSObjectProtocol] = []

    /// "Today" moves at local midnight and with the time zone, which is re-read first.
    private func observeDayChanges() {
        for name in [Notification.Name.NSCalendarDayChanged, .NSSystemTimeZoneDidChange] {
            dayObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                if note.name == .NSSystemTimeZoneDidChange { NSTimeZone.resetSystemTimeZone() }
                MainActor.assumeIsolated { self?.context.hub.refresh() }
            })
        }
    }
}
