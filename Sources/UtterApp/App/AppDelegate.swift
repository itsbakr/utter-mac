import AppKit
import UtterCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var coordinator: DictationCoordinator?
    private var terminationPending = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.make()
        Task {
            guard await Self.quitOtherInstances(), await Self.prepareLibrary() else {
                NSApp.terminate(nil)
                return
            }
            let coordinator = DictationCoordinator()
            self.coordinator = coordinator
            // The Notetaker shares dictation's settings, dictionary, Groq client and quota (SPEC 14). It is wired
            // before the hotkey starts, so the chord and every take reach it; it launches once dictation runs.
            let meeting = MeetingCoordinator(settings: coordinator.settingsStore, lexicon: coordinator.lexiconStore,
                                             appModel: coordinator.model, quota: coordinator.quota,
                                             groq: coordinator.groq)
            coordinator.meeting = meeting
            coordinator.start()
            meeting.launch()
        }
    }

    private static func prepareLibrary() async -> Bool {
        do {
            return try await LibraryMigration.prepare {
                let alert = NSAlert()
                alert.messageText = "Copy your Utter library to Yapnip?"
                alert.informativeText = "Copy recognized dictations, meetings, recordings and other saved files, or start with an empty library. "
                    + "Pending transcriptions and summaries can resume and send audio or text to Groq.\n\nYour original files stay in place. Yapnip’s retention settings won’t remove them."
                alert.addButton(withTitle: "Copy Library")
                alert.addButton(withTitle: "Start Fresh")
                alert.addButton(withTitle: "Quit").keyEquivalent = "\u{1b}"
                NSApp.activate()
                switch alert.runModal() {
                case .alertFirstButtonReturn: return .copy
                case .alertSecondButtonReturn: return .startFresh
                default: return .quit
                }
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Yapnip couldn’t prepare the library"
            alert.informativeText = "Your original files haven’t changed. Quit and check free space and folder permissions before retrying, or start with an empty library and skip importing."
            alert.addButton(withTitle: "Quit")
            alert.addButton(withTitle: "Start Fresh")
            NSApp.activate()
            guard alert.runModal() == .alertSecondButtonReturn else { return false }
            do {
                try LibraryMigration.startFresh()
                return true
            } catch {
                NSAlert(error: error).runModal()
                return false
            }
        }
    }

    /// A second copy at another path (dist/ next to ~/Applications) shares the permission grants and would
    /// install a second event tap. Never copy a live library or force-quit an app with unsaved notes.
    private static func quitOtherInstances() async -> Bool {
        let me = ProcessInfo.processInfo.processIdentifier
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: AppIdentity.bundleID)
            .filter { $0.processIdentifier != me }
        guard !others.isEmpty else { return true }
        for other in others { other.terminate() }
        let deadline = Date().addingTimeInterval(4)
        while others.contains(where: { !$0.isTerminated }), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard others.contains(where: { !$0.isTerminated }) else { return true }
        let alert = NSAlert()
        alert.messageText = "Another copy is still running"
        alert.informativeText = "Save your work and quit the other copy of Yapnip or the previous Utter preview, then open Yapnip again."
        alert.addButton(withTitle: "Quit")
        NSApp.activate()
        alert.runModal()
        return false
    }

    /// A click on the Dock icon, shown while the Hub, Onboarding or a note is open, brings the Hub back when no
    /// window is visible (all minimized or hidden).
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { coordinator?.router?.open() }
        return true
    }

    /// Closing the Hub keeps Yapnip running in the menu bar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Quit first stops a meeting being recorded and queues its last chunks, waiting at most 2 s (SPEC 14.7); then
    /// it waits up to 1.5 s for the clipboard restore, use counts and the quota ledger to be written.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !terminationPending else { return .terminateLater }
        guard let coordinator else { return .terminateNow }
        terminationPending = true
        let meeting = coordinator.meeting
        Task {
            if let meeting {
                let draftsSaved = await Self.wait(atMost: MeetingAppTiming.quitWait, fallback: false) {
                    await meeting.saveDraftsBeforeQuit()
                }
                guard draftsSaved else {
                    meeting.show(MeetingPillNotice(symbol: "exclamationmark.triangle.fill", tone: .warn,
                                                   message: "My thoughts are still unsaved. Yapnip stayed open",
                                                   problem: true, action: .openNotes))
                    terminationPending = false
                    NSApp.reply(toApplicationShouldTerminate: false)
                    return
                }
            }
            self.coordinator = nil
            if let meeting {
                await Self.wait(atMost: MeetingAppTiming.quitWait, fallback: ()) { await meeting.prepareToQuit() }
            }
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await coordinator.shutdown() }
                group.addTask { try? await Task.sleep(for: .seconds(1.5)) }
                await group.next()
                group.cancelAll()
            }
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// Returns the work's result or the fallback at the deadline. In-flight writes can still complete.
    private static func wait<Result: Sendable>(atMost seconds: TimeInterval, fallback: Result,
                                              for work: @escaping @MainActor () async -> Result) async -> Result {
        let (ended, signal) = AsyncStream<Result>.makeStream(bufferingPolicy: .bufferingOldest(1))
        Task { @MainActor in
            signal.yield(await work())
        }
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            signal.yield(fallback)
        }
        var first = ended.makeAsyncIterator()
        let result = await first.next() ?? fallback
        timeout.cancel()
        signal.finish()
        return result
    }
}
