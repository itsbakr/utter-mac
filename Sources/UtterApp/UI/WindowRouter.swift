import AppKit
import Observation
import SwiftUI
import UtterCore
import UtterUI

/// Opens the Hub on a page (SPEC 10.5) and the onboarding window, creating each when needed and releasing it when
/// it closes (SPEC 10.3, memory budget). The Dock icon shows while either is open (`DockPresence`).
@MainActor
final class WindowRouter: NSObject, NSWindowDelegate {
    /// The app has one router. The pill and the main menu reach it here, since they are made without one.
    private(set) static weak var shared: WindowRouter?
    private static let onboardingHolder = "onboarding"

    let model: AppModel
    let actions: AppActions
    let settings: SettingsStore
    let history: HistoryStore
    let lexicon: LexiconStore
    let frontmost = FrontmostAppTracker()

    /// The Hub window (Home, Insights, History, Library, Settings), made the first time it opens.
    private(set) lazy var hub = HubWindowController(context: HubContext(
        model: model, actions: actions, settings: settings, history: history, lexicon: lexicon, scratchpad: scratchpad,
        frontmost: frontmost, insertAtCaret: { [weak self] in self?.insertAtCaret($0) }))

    private let scratchpad: ScratchpadStore
    private var onboarding: NSWindow?

    init(model: AppModel, actions: AppActions, settings: SettingsStore, history: HistoryStore, lexicon: LexiconStore,
         scratchpad: ScratchpadStore) {
        self.model = model
        self.actions = actions
        self.settings = settings
        self.history = history
        self.lexicon = lexicon
        self.scratchpad = scratchpad
        super.init()
        Self.shared = self
    }

    /// Opens the Hub on `route`; nil keeps the page it was on (Home the first time).
    func open(_ route: HubRoute? = nil) { hub.open(route) }

    /// A meeting's window (SPEC 14.16), at `jump` in its transcript when given; while the meetings database is not
    /// open, the Notetaker page with the meeting revealed.
    func openMeeting(_ id: MeetingID, jump: Int? = nil) {
        if let meetings = MeetingCoordinator.shared, meetings.store != nil {
            meetings.openWindow(id, jump: jump)
        } else {
            open(.notetaker(id))
        }
    }

    /// First launch: microphone, Accessibility, the Groq key and a practice field. Its links open Hub pages.
    func showOnboarding() {
        DockPresence.shared.show(Self.onboardingHolder)
        if let onboarding {
            NSApp.activate()
            onboarding.makeKeyAndOrderFront(nil)
            return
        }
        let view = OnboardingView(model: model, actions: actions, settings: settings,
                                  open: { [weak self] route in self?.open(route) },
                                  onFinish: { [weak self] in self?.onboarding?.close() })
        let controller = NSHostingController(rootView: view)
        controller.sizingOptions = [.minSize]
        let window = NSWindow(contentViewController: controller)
        window.title = "Welcome to \(AppIdentity.name)"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.setContentSize(NSSize(width: 600, height: 520))
        // This frame preference predates the display name change.
        let autosave = "Utter.onboarding"
        if !window.setFrameUsingName(autosave) { window.center() }
        window.setFrameAutosaveName(autosave)
        onboarding = window
        // From an accessory app, activate on the next turn so the menu bar follows the policy change.
        DispatchQueue.main.async {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        }
    }

    /// Hands focus back to the app that was in front before Yapnip, then inserts there.
    func insertAtCaret(_ id: TakeID) {
        guard frontmost.activateLast() else {
            actions.insertAtCaret(id)
            return
        }
        Task { [actions] in
            try? await Task.sleep(for: .milliseconds(350))
            actions.insertAtCaret(id)
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === onboarding else { return }
        onboarding = nil
        // Release the SwiftUI tree after AppKit has finished closing the window.
        Task { @MainActor in window.contentViewController = nil }
        let frontmost = frontmost
        DockPresence.shared.hide(Self.onboardingHolder) { frontmost.activateLast() }
    }
}

/// Remembers the last app in front that is not Yapnip: "Add the last app" in Styles and Privacy, insert at caret
/// from Home and History, Insert into the app from a note, and focus handed back when the Dock icon goes away.
@MainActor
@Observable
final class FrontmostAppTracker {
    struct App: Equatable {
        var bundleID: String
        var name: String
        var pid: pid_t
    }

    private(set) var last: App?
    @ObservationIgnored private var observer: NSObjectProtocol?

    init() {
        if let app = NSWorkspace.shared.frontmostApplication { note(app) }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                if let app { self?.note(app) }
            }
        }
    }

    private func note(_ app: NSRunningApplication) {
        // Background agents such as UserNotificationCenter also activate; only apps with windows count.
        guard app.activationPolicy == .regular, app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              let bundleID = app.bundleIdentifier
        else { return }
        last = App(bundleID: bundleID, name: app.localizedName ?? bundleID, pid: app.processIdentifier)
    }

    /// Returns false when that app is gone.
    func activateLast() -> Bool {
        guard let last, let app = NSRunningApplication(processIdentifier: last.pid), !app.isTerminated else { return false }
        NSApp.yieldActivation(to: app)
        return app.activate()
    }
}

/// Display names for bundle IDs, looked up once through Launch Services.
@MainActor
enum AppNames {
    private static var cache: [String: String] = [:]

    static func name(for bundleID: String) -> String {
        if let name = cache[bundleID] { return name }
        let name = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            .map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") }
            ?? bundleID
        cache[bundleID] = name
        return name
    }
}
