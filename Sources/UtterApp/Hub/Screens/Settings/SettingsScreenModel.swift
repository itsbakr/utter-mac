import AppKit
import AVFoundation
import Carbon.HIToolbox
import Observation
import UtterCore
import UtterUI

/// The Settings screen's state and services: the Groq key status, the chord being recorded, live permissions,
/// counts for Privacy, the newest take for the practice field, and everything with a side effect. Stored
/// settings are written straight to `SettingsStore`, which saves on change and which the coordinator observes.
@MainActor
@Observable
final class SettingsScreenModel {
    var keyStatus: GroqKeyStatus = .none
    /// The chord listening for new keys; nil when none is.
    private(set) var recording: ShortcutSlot?
    /// Keys refused by the last recording, by slot.
    private(set) var rejections: [ShortcutSlot: String] = [:]
    private(set) var takeCount = 0
    private(set) var noteCount = 0
    private(set) var practice: PracticeResult?
    private(set) var deleteMessage: String?
    private(set) var loginStatus = LaunchAtLogin.status
    private(set) var checkedAt = Date()
    let probe = PermissionProbe()
    /// Settings > Notetaker (SPEC 14.15): the meetings kept, their audio on disk and the Groq budget.
    private(set) var meetingCount = 0
    private(set) var meetingAudioBytes: Int64 = 0
    private(set) var meetingBudget = MeetingBudgetState.empty
    private(set) var meetingDeleteMessage: String?

    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var resignObserver: NSObjectProtocol?
    @ObservationIgnored private var sounds: Sounds?

    // MARK: Loading

    /// Counts and the newest take; called on appear and on the Hub's refresh token.
    func reload(_ context: HubContext) async {
        loginStatus = LaunchAtLogin.status
        takeCount = await context.history.count()
        if let controller = ScratchpadController.shared {
            noteCount = controller.noteCount
        } else {
            let scratchpad = context.scratchpad
            noteCount = await Task.detached { scratchpad.load().count }.value
        }
        if let record = await context.history.latest(statuses: [.inserted, .copied, .noSpeech, .failed]) {
            let words = record.finalText.map { $0.split(whereSeparator: \.isWhitespace).count } ?? 0
            practice = PracticeResult(audioSeconds: record.audioSeconds, words: words, status: record.status,
                                      latencyMs: record.timings.totalMs)
        } else {
            practice = nil
        }
    }

    /// The Notetaker pane's counts and budget: on entering it, every 15 s while it shows, and after a delete.
    func reloadNotetaker(_ context: HubContext) async {
        guard let meetings = context.meetings, let store = meetings.store else { return }
        meetingCount = (try? await store.meetingCount()) ?? meetingCount
        let files = store.files
        meetingAudioBytes = await Task.detached(priority: .utility) { MeetingAudioArchive.audioBytes(files: files) }.value
        meetingBudget = await meetings.budget()
        await meetings.refreshSpeechStatus()
    }

    /// System Audio Recording and the microphone every 1.5 s while the Notetaker pane shows, so a change in System
    /// Settings lands without a click (SPEC 14.6); the task ends when the pane goes away.
    func pollNotetaker(_ context: HubContext) async {
        context.actions.refreshInputDevices()
        var polls = 0
        while !Task.isCancelled {
            if polls % 10 == 0 { await reloadNotetaker(context) }
            context.meetings?.refreshPermissions()
            polls += 1
            try? await Task.sleep(for: .seconds(MeetingAppTiming.permissionPoll))
        }
    }

    /// Permissions every second while the Permissions pane shows; the task ends when it goes away.
    func pollPermissions(_ context: HubContext) async {
        while !Task.isCancelled {
            probe.refresh()
            checkedAt = Date()
            try? await Task.sleep(for: .seconds(1))
        }
    }

    // MARK: Page data

    func data(_ context: HubContext) -> SettingsPageData {
        let model = context.model
        let settings = context.settings.settings
        let side: String? = context.triggerSide
        let last = context.frontmost.last.map { LastApp(bundleID: $0.bundleID, name: $0.name) }
        return SettingsPageData(
            now: Date(), loginNote: loginNote(settings), microphone: microphone(model, settings),
            restingBarClicks: context.actions is HandsFreeStarter, triggerKey: "⌥", triggerSide: side,
            shortcuts: shortcuts(settings), practice: practice,
            groqKey: GroqKeyState(hasKey: model.hasGroqKey, keychainDenied: model.keychainDenied, status: keyStatus,
                                  canImportFromEnv: Self.isDebug),
            quota: HomeQuota(summary: model.quota, limits: settings.limits),
            denylist: denylist(settings), lastApp: last, takeCount: takeCount, noteCount: noteCount,
            suggestSpellings: settings.suggestSpellingsEnabled, deleteMessage: deleteMessage,
            permissions: permissions(context, side: side), notetaker: notetaker(context))
    }

    /// Settings > Notetaker's live values (SPEC 14.3, 14.6, 14.15).
    private func notetaker(_ context: HubContext) -> NotetakerSettingsData {
        let meeting = context.meeting
        let settings = context.settings.settings.notetaker
        let systemAudio = MeetingAppSetup.permissionState(meeting.systemAudio,
                                                          verified: settings.bothSidesVerifiedAt != nil)
        let neverOffer = settings.neverOfferBundleIDs.map { id in
            let installed = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) != nil
            return DenylistApp(bundleID: id, name: installed ? AppNames.name(for: id) : MeetingAppCatalog.name(for: id, running: [:]),
                               isInstalled: installed, isBuiltIn: false)
        }
        return NotetakerSettingsData(
            setup: meeting.setupState(settings), systemAudio: systemAudio,
            microphone: MicrophoneChoices(status: context.model.inputs, selectedUID: settings.microphoneUID,
                                          savedName: settings.microphoneName),
            neverOfferApps: neverOffer, budget: meetingBudget, meetingCount: meetingCount, audioBytes: meetingAudioBytes,
            deleteMessage: meetingDeleteMessage, speechStatus: meeting.speechStatus)
    }

    private static var isDebug: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }

    private func loginNote(_ settings: UtterCore.Settings) -> SettingsLoginNote? {
        guard settings.launchAtLogin else { return nil }
        if !LaunchAtLogin.isInstalledCopy { return .notInstalled }
        return loginStatus == .requiresApproval ? .needsApproval : nil
    }

    private func microphone(_ model: AppModel, _ settings: UtterCore.Settings) -> MicrophoneChoices {
        MicrophoneChoices(status: model.inputs, selectedUID: settings.inputDeviceUID, savedName: settings.inputDeviceName)
    }

    private func shortcuts(_ settings: UtterCore.Settings) -> [ShortcutSlot: ShortcutState] {
        var out: [ShortcutSlot: ShortcutState] = [
            .pasteLast: ShortcutState(keys: Self.keys(settings.pasteLastChord), isOn: settings.pasteLastEnabled,
                                      recording: recording == .pasteLast, problem: rejections[.pasteLast]),
            .copyLast: ShortcutState(keys: Self.keys(settings.copyLastChord), isOn: settings.copyLastEnabled,
                                     recording: recording == .copyLast, problem: rejections[.copyLast]),
            .undoCleanup: ShortcutState(keys: Self.keys(settings.undoCleanupChord), isOn: settings.undoCleanupEnabled,
                                        recording: recording == .undoCleanup, problem: rejections[.undoCleanup]),
            .toggleMeeting: ShortcutState(keys: Self.keys(settings.notetaker.shortcut), isOn: settings.notetaker.shortcutEnabled,
                                          recording: recording == .toggleMeeting, problem: rejections[.toggleMeeting]),
        ]
        if let scratchpad = ScratchpadController.shared {
            let prefs = scratchpad.preferences
            var problem = scratchpad.shortcutRejection
            if case .failed(let reason) = scratchpad.shortcutStatus { problem = problem ?? reason }
            out[.newNote] = ShortcutState(keys: ScratchpadShortcuts.keys(prefs.newNoteChord), isOn: prefs.newNoteEnabled,
                                          recording: scratchpad.shortcutStatus == .recording, problem: problem)
        }
        return out
    }

    private func denylist(_ settings: UtterCore.Settings) -> [DenylistApp] {
        let builtIn = Set(UtterCore.Settings.defaultDenylist)
        return settings.denylistBundleIDs.map { id in
            let installed = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) != nil
            return DenylistApp(bundleID: id, name: AppNames.name(for: id), isInstalled: installed, isBuiltIn: builtIn.contains(id))
        }
    }

    private func permissions(_ context: HubContext, side: String?) -> PermissionsData {
        let model = context.model
        let mic: PermissionState = switch probe.microphone {
        case .authorized: .allowed
        case .notDetermined: .askable
        default: .needed
        }
        let hotkeyRunning = model.hotkeyStatus == .running
        let input: PermissionState = probe.inputMonitoring ? .allowed
            : model.hotkeyStatus == .needsInputMonitoring ? .needed : .notNeeded
        let problem: String? = switch model.hotkeyStatus {
        case .running: nil
        case .needsAccessibility: "The trigger key needs Accessibility."
        case .needsInputMonitoring: "The trigger key needs Input Monitoring as well."
        case .failed(let reason): "The key listener did not start: \(reason)."
        }
        return PermissionsData(
            microphone: mic, accessibility: probe.accessibility ? .allowed : .needed, inputMonitoring: input,
            microphoneName: model.inputDeviceName ?? "No microphone found",
            lastApp: context.frontmost.last.map { LastApp(bundleID: $0.bundleID, name: $0.name) },
            hotkeyRunning: hotkeyRunning, hotkeyProblem: problem, triggerKey: "⌥", triggerSide: side,
            secureInputHolder: model.secureInputHolder, hasGroqKey: model.hasGroqKey, keychainDenied: model.keychainDenied,
            checkedAt: checkedAt)
    }

    /// ["⌃", "⌥", "V"]: one cap per key, modifiers in the macOS order.
    static func keys(_ chord: KeyChord) -> [String] {
        var keys: [String] = []
        if chord.modifiers.contains(.control) { keys.append("⌃") }
        if chord.modifiers.contains(.option) { keys.append("⌥") }
        if chord.modifiers.contains(.shift) { keys.append("⇧") }
        if chord.modifiers.contains(.command) { keys.append("⌘") }
        keys.append(KeyChord.keyNames[chord.keyCode] ?? "Key \(chord.keyCode)")
        return keys
    }

    // MARK: Actions

    func actions(_ context: HubContext) -> SettingsActions {
        SettingsActions(
            setLaunchAtLogin: { [weak self] on in
                context.settings.settings.launchAtLogin = on
                LaunchAtLogin.setEnabled(on)
                self?.loginStatus = LaunchAtLogin.status
            },
            openLoginItems: { LaunchAtLogin.openLoginItemsSettings() },
            setPaused: { context.actions.setPaused($0) },
            playSound: { [weak self] in self?.play(context) },
            selectMicrophone: { uid in
                context.settings.update { settings in
                    settings.inputDeviceUID = uid
                    if let uid { settings.inputDeviceName = context.model.inputs.devices.first { $0.uid == uid }?.name }
                }
            },
            refreshMicrophones: { context.actions.refreshInputDevices() },
            hidePill: { interval in
                if let interval { context.actions.hidePill(for: interval) } else { context.settings.settings.pillHiddenUntil = nil }
            },
            setShortcutEnabled: { slot, on in Self.setEnabled(slot, on, context) },
            recordShortcut: { [weak self] slot in self?.record(slot, context) },
            saveKey: { [weak self] key in self?.keyStatus = context.actions.saveGroqKey(key) ? .saved : .saveFailed },
            testKey: { [weak self] key in self?.test(key, context) },
            removeKey: { [weak self] in
                context.actions.deleteGroqKey()
                self?.keyStatus = .removed
            },
            importKeyFromEnv: { [weak self] in
                self?.keyStatus = context.actions.importDevKeyFromEnv() ? .imported : .importFailed
            },
            openKeyPage: { NSWorkspace.shared.open(URL(string: "https://console.groq.com/keys")!) },
            addDenylistApp: { id in
                let id = id.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !id.isEmpty, !context.settings.settings.denylistBundleIDs.contains(id) else { return }
                context.settings.settings.denylistBundleIDs.append(id)
            },
            removeDenylistApp: { id in context.settings.settings.denylistBundleIDs.removeAll { $0 == id } },
            restoreDenylist: { context.settings.settings.denylistBundleIDs = UtterCore.Settings.defaultDenylist },
            setSuggestSpellings: { context.settings.settings.suggestSpellingsEnabled = $0 },
            deleteAllHistory: { [weak self] in Task { await self?.deleteHistory(context) } },
            deleteAllNotes: { [weak self] in self?.deleteNotes(context) },
            openGroqDataControls: { NSWorkspace.shared.open(URL(string: "https://console.groq.com/docs/your-data")!) },
            requestPermission: { [weak self] permission in self?.request(permission, context) },
            openSystemSettings: { permission in
                switch permission {
                case .microphone: Permissions.openSettings(.microphone)
                case .accessibility: Permissions.openSettings(.accessibility)
                case .inputMonitoring: Permissions.openSettings(.inputMonitoring)
                }
            },
            checkPermissions: { [weak self] in
                self?.probe.refresh()
                self?.checkedAt = Date()
                context.actions.requestPermissions()
            },
            selectMeetingMicrophone: { uid in
                context.settings.update { settings in
                    settings.notetaker.microphoneUID = uid
                    settings.notetaker.microphoneName = uid.flatMap { uid in
                        context.model.inputs.devices.first { $0.uid == uid }?.name
                    }
                }
            },
            installSpeechModel: { context.meetings?.installSpeechModel() },
            notetakerSetupAction: { context.meetings?.setupAction($0) },
            deleteAllMeetings: { [weak self] in Task { await self?.deleteMeetings(context) } })
    }

    private func play(_ context: HubContext) {
        let sounds = sounds ?? Sounds(settings: context.settings)
        self.sounds = sounds
        sounds.play(.start)
    }

    private func test(_ key: String?, _ context: HubContext) {
        keyStatus = .testing
        Task { [weak self] in
            let valid = await context.actions.testGroqKey(key)
            self?.keyStatus = valid ? .valid : .invalid
        }
    }

    private func request(_ permission: SettingsPermission, _ context: HubContext) {
        switch permission {
        case .microphone:
            Task { [weak self] in
                _ = await Permissions.requestMicrophoneOrOpenSettings()
                self?.probe.refresh()
                context.actions.requestPermissions()
            }
        case .accessibility:
            Permissions.requestAccessibility()
            context.actions.requestPermissions()
        case .inputMonitoring:
            _ = Permissions.requestInputMonitoring()
            context.actions.requestPermissions()
        }
    }

    /// Takes, their text and audio, and the Teach Yapnip decisions (dictated words). A take still recording keeps
    /// its PCM file.
    private func deleteHistory(_ context: HubContext) async {
        do {
            try await context.history.deleteAll()
            try? LearnedStore().deleteAll()
            let busy = context.model.phase.isRecording || context.model.phase.isProcessing
            let files = (try? FileManager.default.contentsOfDirectory(at: AppPaths.audio, includingPropertiesForKeys: nil)) ?? []
            for file in files where !(busy && file.pathExtension == "pcm") {
                try? FileManager.default.removeItem(at: file)
            }
            deleteMessage = "History deleted"
        } catch {
            deleteMessage = "Could not delete history"
        }
        context.actions.refreshToday()
        context.hub.refresh()
    }

    /// Delete all meetings (SPEC 14.15): every meeting but the one being recorded, with its folder.
    private func deleteMeetings(_ context: HubContext) async {
        let deleted = await context.meetings?.deleteAllMeetings() ?? false
        meetingDeleteMessage = deleted ? "Meetings deleted" : "Could not delete meetings"
        await reloadNotetaker(context)
        context.hub.refresh()
    }

    private func deleteNotes(_ context: HubContext) {
        do {
            if let scratchpad = ScratchpadController.shared { try scratchpad.deleteAll() } else { try context.scratchpad.deleteAll() }
            deleteMessage = "Notes deleted"
        } catch {
            deleteMessage = "Could not delete notes"
        }
        context.hub.refresh()
    }

    // MARK: Chords

    private static func setEnabled(_ slot: ShortcutSlot, _ on: Bool, _ context: HubContext) {
        switch slot {
        case .pasteLast: context.settings.settings.pasteLastEnabled = on
        case .copyLast: context.settings.settings.copyLastEnabled = on
        case .undoCleanup: context.settings.settings.undoCleanupEnabled = on
        case .newNote: ScratchpadController.shared?.setShortcutEnabled(on)
        case .toggleMeeting: context.settings.settings.notetaker.shortcutEnabled = on
        }
    }

    /// Click on the keycaps: listen for the next key with Control, Option or Command. Escape alone cancels; a
    /// second click, or another window or app coming to the front, keeps the current keys. Yapnip's own chords are
    /// paused meanwhile, so pressing one is refused here instead of running. The new note keys are recorded by
    /// `ScratchpadController`.
    private func record(_ slot: ShortcutSlot, _ context: HubContext) {
        rejections[slot] = nil
        if slot == .newNote {
            let wasRecording = ScratchpadController.shared?.shortcutStatus == .recording
            stopRecording()
            if !wasRecording { ScratchpadController.shared?.recordShortcut(true) }
            return
        }
        if recording == slot {
            stopRecording()
            return
        }
        stopRecording()
        recording = slot
        ScratchpadController.shared?.pauseChords(true)
        let window = NSApp.keyWindow
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak window] event in
            guard ScratchpadShortcuts.recorderTakes(event, in: window) else { return event }
            MainActor.assumeIsolated { self?.received(event, slot: slot, context: context) }
            return nil
        }
        // Keys typed in a note or another app go there, and Yapnip's chords come back
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification,
                                                                object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopRecording() }
        }
    }

    private func received(_ event: NSEvent, slot: ShortcutSlot, context: HubContext) {
        let modifiers = KeyCodes.modifiers(event.modifierFlags)
        if event.keyCode == UInt16(kVK_Escape), modifiers.isEmpty {
            stopRecording()
            return
        }
        guard !event.isARepeat else { return }
        guard !modifiers.isDisjoint(with: [.control, .option, .command]) else {
            NSSound.beep()
            return
        }
        let chord = KeyChord(keyCode: event.keyCode, modifiers: modifiers)
        stopRecording()
        if let problem = ScratchpadShortcuts.systemProblem(chord) {
            rejections[slot] = problem
            return
        }
        if let taken = Self.conflict(chord, slot: slot, settings: context.settings.settings) {
            rejections[slot] = "\(Self.keys(chord).joined()) already \(taken). Pick other keys."
            return
        }
        context.settings.update { settings in
            switch slot {
            case .pasteLast:
                settings.pasteLastChord = chord
                settings.pasteLastEnabled = true
            case .copyLast:
                settings.copyLastChord = chord
                settings.copyLastEnabled = true
            case .undoCleanup:
                settings.undoCleanupChord = chord
                settings.undoCleanupEnabled = true
            case .toggleMeeting:
                settings.notetaker.shortcut = chord
                settings.notetaker.shortcutEnabled = true
            case .newNote:
                break
            }
        }
    }

    /// What another anywhere chord already does with these keys.
    private static func conflict(_ chord: KeyChord, slot: ShortcutSlot, settings: UtterCore.Settings) -> String? {
        if slot != .pasteLast, settings.pasteLastEnabled, settings.pasteLastChord == chord { return "pastes the last take" }
        if slot != .copyLast, settings.copyLastEnabled, settings.copyLastChord == chord { return "copies the last take" }
        if slot != .undoCleanup, settings.undoCleanupEnabled, settings.undoCleanupChord == chord { return "undoes cleanup" }
        if slot != .toggleMeeting, settings.notetaker.shortcutEnabled, settings.notetaker.shortcut == chord {
            return "starts and stops notes"
        }
        if let prefs = ScratchpadController.shared?.preferences, prefs.newNoteEnabled, prefs.newNoteChord == chord {
            return "opens a new note"
        }
        return nil
    }

    /// Ends both recorders, this model's and the new note one, and brings back the chords they paused. Called when
    /// the pane or page changes, so leaving never strands either.
    func stopRecording() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            ScratchpadController.shared?.pauseChords(false)
        }
        monitor = nil
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        recording = nil
        if let scratchpad = ScratchpadController.shared, scratchpad.shortcutStatus == .recording {
            scratchpad.recordShortcut(false)
        }
    }
}
