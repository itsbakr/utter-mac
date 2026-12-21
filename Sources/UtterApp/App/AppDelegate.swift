import AppKit
import UtterCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var coordinator: DictationCoordinator?
    private var terminationPending = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.make()
        Task {
            await Self.quitOtherInstances()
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

    /// A second copy at another path (dist/ next to ~/Applications) shares the permission grants and would
    /// install a second event tap, so every take would record, upload and paste twice. The newest launch wins:
    /// the others are asked to quit, and forced after 4 s.
    private static func quitOtherInstances() async {
        let me = ProcessInfo.processInfo.processIdentifier
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: AppIdentity.bundleID)
            .filter { $0.processIdentifier != me }
        guard !others.isEmpty else { return }
        for other in others { other.terminate() }
        let deadline = Date().addingTimeInterval(4)
        while others.contains(where: { !$0.isTerminated }), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        for other in others where !other.isTerminated { other.forceTerminate() }
    }

    /// A click on the Dock icon, shown while the Hub, Onboarding or a note is open, brings the Hub back when no
    /// window is visible (all minimized or hidden).
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { coordinator?.router?.open() }
        return true
    }

    /// Closing the Hub keeps Utter running in the menu bar.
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
                                                   message: "My thoughts are still unsaved. Utter stayed open",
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
