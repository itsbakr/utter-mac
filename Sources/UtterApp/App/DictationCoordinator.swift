import AppKit
import os
import UtterCore

/// Wires hotkey, recorder, context, pipeline, insertion, UI and history (SPEC 4.3). Main actor.
@MainActor
final class DictationCoordinator {
    let model = AppModel()
    let settingsStore: SettingsStore
    let lexiconStore: LexiconStore
    let history: HistoryStore
    let quota: QuotaTracker
    let groq: GroqClient
    let hotkey: EventTapMonitor
    let recorder: AudioCapture
    /// One shared provider: it remembers which apps already had the Electron accessibility switch set.
    let contextProvider = AXContextProvider()
    let inserter: PasteInserter
    let pipeline: DictationPipeline
    private let clipboard: ClipboardSnapshot

    private(set) var sounds: Sounds?
    private(set) var router: WindowRouter?
    private var statusMenu: StatusMenuController?
    private var pill: PillController?
    /// Notes, their editor windows, Polish and the new note shortcut (SPEC 10.6).
    private(set) var scratchpad: ScratchpadController?
    private var scheduler: RetryScheduler?
    private var dayObservers: [NSObjectProtocol] = []
    /// The Notetaker (SPEC 14): the chord, voice commands and every take's start and end reach it.
    var meeting: MeetingCoordinator?

    var takes: [TakeID: LiveTake] = [:]
    var recordingID: TakeID?
    /// Stopped takes still in the pipeline, oldest first.
    var processingOrder: [TakeID] = []
    private var busyCount = 0
    /// Insertions happen one at a time, in take order.
    private var insertQueue: [TakeID] = []
    private var insertWaiters: [TakeID: CheckedContinuation<Void, Never>] = [:]
    private var historyChain: Task<Void, Never>?
    private var loops: [Task<Void, Never>] = []
    private var appliedGesture: GestureConfig
    /// Paste last, copy last and undo cleanup are left out of the tap while a chord recorder listens for new keys
    /// (`ScratchpadController.pauseChords`).
    private var chordsPaused = false {
        didSet { applyGesture() }
    }
    private var appliedLimits: QuotaLimits
    private var appliedRetention: (audio: AudioRetention, text: TextRetention)
    /// Recovered text from an automatic retry that finished while a take was running; copied once idle.
    var deferredRecovery: (text: String, since: TimeInterval)?
    /// The last cleaned insertion, which Undo cleanup can replace with the light text (SPEC 7.7).
    var lastCleaned: CleanedInsertion?
    /// One undo at a time: a second press while one runs is ignored, so Cmd+Z is never posted twice.
    var undoCleanupRunning = false
    /// "Mic disconnected" notices of takes not confirmed yet: an Option shortcut never shows the pill.
    private var pendingMicNotices: [TakeID: Notice] = [:]
    /// The picked microphone's disconnect was already reported; cleared once it is back or no longer picked.
    private var micNoticeShown = false

    let log = Logger(subsystem: AppIdentity.bundleID, category: "coordinator")

    init() {
        try? AppPaths.ensureDirectories()
        let settingsStore = SettingsStore()
        let settings = settingsStore.settings
        self.settingsStore = settingsStore
        history = Self.openHistory()
        let quota = QuotaTracker(limits: settings.limits, fileURL: AppPaths.quota)
        self.quota = quota
        recorder = AudioCapture(hardCap: TimeInterval(settings.maxTakeSeconds) + 30)
        appliedGesture = settings.gestureConfig
        appliedLimits = settings.limits
        appliedRetention = (settings.audioRetention, settings.textRetention)

        let groq = GroqClient(apiKey: { KeychainStore.cachedGroqKey() })
        let lexiconStore = LexiconStore()
        let hotkey = EventTapMonitor()
        let clipboard = ClipboardSnapshot()
        self.groq = groq
        self.lexiconStore = lexiconStore
        self.hotkey = hotkey
        self.clipboard = clipboard

        let prompts = (try? PromptLibrary.load()) ?? .empty
        pipeline = DictationPipeline(cleaner: groq, quota: quota, prompts: prompts, clipboard: { clipboard.get() })
        inserter = PasteInserter(settings: { settingsStore.settings },
                                 protectedTerms: { Set(lexiconStore.snapshot.entries.map(\.term)) },
                                 activityCount: { hotkey.activityCount() })
        model.promptsMissing = !prompts.isUsable
        if !prompts.isUsable { log.error("cleanup prompts missing: rules text only") }
    }

    private static func openHistory() -> HistoryStore {
        if let store = try? HistoryStore(url: AppPaths.history) { return store }
        Logger(subsystem: AppIdentity.bundleID, category: "coordinator").error("history database unavailable, using a temporary one")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(AppIdentity.name)-\(UUID().uuidString).sqlite")
        // A fresh file in the temporary directory always opens.
        return try! HistoryStore(url: url)
    }

    // MARK: - Launch and quit

    func start() {
        // Snapshot leftover recordings before the hotkey can start a new take.
        let orphans = AppPaths.pcmFiles()
        lexiconStore.load()
        #if DEBUG
        DevDictionary.importIfNeeded(into: lexiconStore, log: log)
        KeychainStore.importDevKeyIfMissing()
        #endif
        lexiconStore.startWatching { _ in }
        model.hasGroqKey = KeychainStore.hasGroqKey()
        refreshPermissions()

        // One note store: the editor windows and the Hub's Scratchpad page share it.
        let notes = ScratchpadStore()
        let router = WindowRouter(model: model, actions: self, settings: settingsStore, history: history,
                                  lexicon: lexiconStore, scratchpad: notes)
        let scratchpad = ScratchpadController(store: notes, settings: settingsStore, lexicon: lexiconStore,
                                              frontmost: router.frontmost, model: model, cleaner: groq, quota: quota,
                                              inserter: inserter, notify: { [weak self] in self?.show($0) })
        self.scratchpad = scratchpad
        scratchpad.pauseTapChords = { [weak self] in self?.chordsPaused = $0 }
        let statusMenu = StatusMenuController(model: model, actions: self, router: router)
        statusMenu.install()
        self.router = router
        self.statusMenu = statusMenu
        loadGroqKey()
        pill = PillController(model: model, actions: self, settings: settingsStore)
        scratchpad.start()
        sounds = Sounds(settings: settingsStore)

        let actions = hotkey.actions
        let events = recorder.events
        loops.append(Task { [weak self] in
            for await event in actions { self?.handle(event.action, eventNanos: event.eventNanos) }
        })
        loops.append(Task { [weak self] in
            for await event in events { self?.handle(event) }
        })
        loops.append(Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                await self?.periodicCheck()
            }
        })

        // First on the history chain, so no row of a new take can be marked interrupted.
        let log = log
        writeHistory { store in
            let interrupted = await store.markInterrupted()
            if !interrupted.isEmpty { log.notice("marked \(interrupted.count, privacy: .public) interrupted takes") }
        }
        applyInputPreference()
        recorder.prepare()
        let recorder = recorder
        hotkey.setVoicedProbe { recorder.hasVoicedAudio }
        startHotkey()
        observeSettings()

        let scheduler = RetryScheduler(coordinator: self)
        scheduler.start(orphans: orphans)
        self.scheduler = scheduler
        Task { model.quota = await quota.summary() }
        refreshToday()
        observeDayChanges()

        let settings = settingsStore.settings
        if !settings.onboardingCompleted {
            router.showOnboarding()
        } else {
            LaunchAtLogin.setEnabled(settings.launchAtLogin)
            router.hub.restoreIfNeeded()
        }
        log.info("started: hotkey \(String(describing: self.model.hotkeyStatus), privacy: .public)")
    }

    /// Quit: give back a pending clipboard, write use counts and the quota ledger. A take still recording
    /// keeps its `.pcm`, which launch recovery turns into a failed row for retry.
    func shutdown() async {
        hotkey.stop()
        scheduler?.stop()
        for loop in loops { loop.cancel() }
        inserter.flushPendingRestore()
        lexiconStore.flush()
        lexiconStore.stopWatching()
        await quota.flush()
        await historyChain?.value
    }

    /// The one Keychain read, right after the status item appears and off the main actor, so an access prompt
    /// never blocks a key-down. Requests only ever use the cached result.
    private func loadGroqKey() {
        let model = model
        Task {
            let denied = await Task.detached(priority: .userInitiated) { () -> Bool in
                KeychainStore.loadCache()
                return KeychainStore.isUnavailable
            }.value
            model.keychainDenied = denied
        }
    }

    // MARK: - Permissions, hotkey and settings

    func refreshPermissions() {
        model.accessibilityTrusted = Permissions.accessibilityTrusted
        let micWasAuthorized = model.microphoneAuthorized
        model.microphoneAuthorized = Permissions.microphoneAuthorized
        if model.microphoneAuthorized, !micWasAuthorized { recorder.prepare() }
    }

    func startHotkey() {
        model.hotkeyStatus = hotkey.start(config: gestureConfig)
    }

    /// Every 2 s: permissions, a tap that needs (re)starting, Secure Event Input and the quota line (SPEC 8.2).
    private func periodicCheck() async {
        refreshPermissions()
        if model.hotkeyStatus != .running || !model.accessibilityTrusted { startHotkey() }
        let diagnostics = hotkey.diagnostics()
        if diagnostics.secureInputOn, !diagnostics.flagsChangedSeenUnderSecureInput {
            model.secureInputHolder = SecureInput.holderName() ?? "another app"
        } else {
            model.secureInputHolder = nil
        }
        let summary = await quota.summary()
        if summary != model.quota { model.quota = summary }
    }

    private func observeSettings() {
        withObservationTracking {
            _ = settingsStore.settings
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.settingsChanged()
                self?.observeSettings()
            }
        }
    }

    private func settingsChanged() {
        let settings = settingsStore.settings
        applyGesture()
        if settings.limits != appliedLimits {
            appliedLimits = settings.limits
            let limits = appliedLimits
            Task { await quota.update(limits: limits) }
        }
        if settings.audioRetention != appliedRetention.audio || settings.textRetention != appliedRetention.text {
            appliedRetention = (settings.audioRetention, settings.textRetention)
            scheduler?.purgeNow()
        }
        applyInputPreference()
    }

    /// The settings' gestures and chords, without the chords while a recorder listens.
    private var gestureConfig: GestureConfig {
        var config = settingsStore.settings.gestureConfig
        if chordsPaused {
            config.pasteLast = nil
            config.copyLast = nil
            config.undoCleanup = nil
            config.toggleMeeting = nil
        }
        return config
    }

    private func applyGesture() {
        let config = gestureConfig
        guard config != appliedGesture else { return }
        appliedGesture = config
        hotkey.update(config: config)
    }

    /// The picked microphone and the built-in preference, from the next take (SPEC 5.12). A no-op when unchanged.
    private func applyInputPreference() {
        let settings = settingsStore.settings
        recorder.setInputPreference(selectedUID: settings.inputDeviceUID, preferBuiltIn: settings.preferBuiltInMic)
    }

    /// The device list changed: the model follows, and the picked microphone's name is remembered for the time it
    /// is unplugged.
    func refreshInputs() {
        let status = recorder.inputStatus
        if model.inputs != status { model.inputs = status }
        if status.choice.reason != .selectedMissing { micNoticeShown = false }
        let settings = settingsStore.settings
        if let uid = settings.inputDeviceUID, let picked = status.devices.first(where: { $0.uid == uid }),
           settings.inputDeviceName != picked.name {
            settingsStore.settings.inputDeviceName = picked.name
        }
    }

    // MARK: - Gesture actions

    private func handle(_ action: GestureAction, eventNanos: UInt64?) {
        switch action {
        case .begin(let id, let mode): begin(id, mode: mode, locked: false, eventNanos: eventNanos)
        case .confirm(let id): confirm(id)
        case .modeChanged(let id, let mode): changeMode(id, to: mode)
        case .discardTap(let id): discardTap(id)
        case .lock(let id, let mode):
            begin(id, mode: mode, locked: true, eventNanos: eventNanos)
            confirm(id)
            sounds?.play(.lock)
        case .stop(let id, let reason): stop(id, reason: reason)
        case .cancel(let id, let reason): cancel(id, reason: reason)
        case .capWarning(let id):
            sounds?.play(.capWarning)
            overlay(Notice(kind: .capWarning, message: "1 min left", duration: 3), on: id)
        case .releaseMic: recorder.stopEngine()
        case .cancelProcessing: cancelProcessing()
        case .pasteLast: pasteLast()
        case .copyLast: copyLast()
        case .undoCleanup: performUndoCleanup()
        case .toggleMeeting: meeting?.toggle(source: .shortcut)
        case .secureInputPaused:
            let holder = SecureInput.holderName() ?? "another app"
            show(Notice(kind: .secureInputCopied, message: "Secure input is on in \(holder): dictation paused"))
        }
    }

    private func begin(_ id: TakeID, mode: DictationMode, locked: Bool, eventNanos: UInt64?) {
        let settings = settingsStore.settings
        let lexicon = lexiconStore.snapshot
        if lexicon.snippets.contains(where: { $0.expansion.contains("{clipboard}") }) {
            clipboard.set(ClipboardRestore.userString())
        }
        let progressive = makeProgressive(mode: mode, settings: settings, lexicon: lexicon)
        var onCommit: (@Sendable (String) -> Void)?
        if let progressive { onCommit = { text in Task { await progressive.commit(text) } } }
        let session = TranscriptionSession(takeID: id, transcriber: groq, quota: quota, config: settings.pipelineConfig,
                                           glossaryPrompt: lexicon.whisperPrompt(), onCommit: onCommit)
        let take = LiveTake(id: id, mode: mode, locked: locked, settings: settings, lexicon: lexicon, session: session,
                            progressive: progressive)
        takes[id] = take
        recordingID = id
        // Cards wait while any take runs, and a meeting marks the take's span on its Me track (SPEC 14.5, 14.8).
        meeting?.dictation(started: MeetingCoordinator.takeStartHostTime(eventNanos: eventNanos))
        if locked || startsMicAtKeyDown(settings) { startMic(take) }
        groq.prewarmIfIdle()
        captureContext(for: take, mode: mode)
        model.selectionLength = nil
        refreshPhase()
    }

    /// Dictation with cleanup and the progressive setting on: finished sentences are cleaned while recording.
    private func makeProgressive(mode: DictationMode, settings: Settings, lexicon: Lexicon) -> ProgressiveCleanup? {
        let config = settings.pipelineConfig
        guard mode == .dictation, config.progressiveCleanup, config.cleanupEnabled,
              pipeline.supportsProgressive else { return nil }
        return ProgressiveCleanup(pipeline: pipeline, lexicon: lexicon, config: config)
    }

    /// Starting at key-down keeps the first syllable, but an Option shortcut then opens the mic too. A Bluetooth
    /// input would switch the headset to its call profile on every Option chord, and a denied mic would show
    /// its notice, so those wait for the minimum hold. What counts is the device takes record from: with
    /// AirPods as the default and the built-in mic preferred, the mic starts at key-down again (SPEC 5.12).
    private func startsMicAtKeyDown(_ settings: Settings) -> Bool {
        !settings.startMicAfterHold && model.microphoneAuthorized && !recorder.effectiveInputIsBluetooth
    }

    private func startMic(_ take: LiveTake) {
        guard !take.micRequested else { return }
        take.micRequested = true
        recorder.begin(take: take.id, pcmURL: AppPaths.pcm(for: take.id))
    }

    private func captureContext(for take: LiveTake, mode: DictationMode) {
        let provider = contextProvider
        let settings = take.settings
        let id = take.id
        let task = Task { await provider.capture(takeID: id, mode: mode, settings: settings) }
        take.contextTask = task
        Task { [weak self] in
            let context = await task.value
            self?.contextArrived(context, for: take, from: task)
        }
    }

    private func contextArrived(_ context: DictationContext, for take: LiveTake, from task: Task<DictationContext, Never>) {
        guard take.contextTask == task, takes[take.id] != nil else { return }
        take.context = context
        take.apply(context)
        if let progressive = take.progressive {
            let style = context.style
            Task { await progressive.setStyle(style) }
        }
        requestAXTreeIfNeeded(take)
        if take.mode == .command, recordingID == take.id { model.selectionLength = context.caret?.selectionLength }
        guard let blocked = context.blockedReason, recordingID == take.id, take.blocked == nil else { return }
        take.blocked = blocked
        hotkey.send(.externalCancel)
        show(blockedNotice(blocked, context), for: take.id)
    }

    /// After the minimum hold, an Electron app whose focus came back empty or not a text field is asked to
    /// build its AX tree, for the caret context of later takes. Never on a bare key-down (Option shortcuts).
    private func requestAXTreeIfNeeded(_ take: LiveTake) {
        guard take.confirmed, let context = take.context, context.blockedReason == nil,
              context.caret?.isEditable != true else { return }
        let provider = contextProvider
        let target = context.target
        Task { await provider.enableManualAccessibility(for: target) }
    }

    private func confirm(_ id: TakeID) {
        guard let take = takes[id] else { return }
        take.confirmed = true
        requestAXTreeIfNeeded(take)
        startMic(take)
        if !take.locked {
            take.phase = .listening(take.mode)
            if take.micStarted { sounds?.play(.start) } else { take.startSoundPending = true }
        }
        model.recordingStartedAt = Date()
        persist(take)
        refreshPhase()
        if let notice = pendingMicNotices.removeValue(forKey: id) { showMicNotice(notice, on: id, atStart: true) }
    }

    private func changeMode(_ id: TakeID, to mode: DictationMode) {
        guard let take = takes[id] else { return }
        take.mode = mode
        take.record.mode = mode
        take.phase = .armed(mode)
        if mode == .command, let progressive = take.progressive { Task { await progressive.cancel() } }
        // The key-down capture skipped the selection, which only Command Mode reads.
        if mode == .command { captureContext(for: take, mode: .command) }
        refreshPhase()
    }

    private func discardTap(_ id: TakeID) {
        pendingMicNotices[id] = nil
        guard let take = takes.removeValue(forKey: id) else { return }
        if recordingID == id {
            recordingID = nil
            meeting?.dictation(ended: .discardedTap)
        }
        if take.micRequested { recorder.discardKeepingEngine() }
        let session = take.session
        let progressive = take.progressive
        Task {
            await session.cancel()
            await progressive?.cancel()
        }
        if take.confirmed { deleteRow(id) }
        resetRecordingUI()
        refreshPhase()
    }

    private func stop(_ id: TakeID, reason: StopReason) {
        guard let take = takes[id] else { return }
        take.keyUpUptime = ProcessInfo.processInfo.systemUptime
        take.progressive?.freeze()
        if recordingID == id {
            recordingID = nil
            meeting?.dictation(ended: .stop)
        }
        sounds?.play(.stop)
        Task { await quota.recordTake() }
        busyCount += 1
        if busyCount == 1 { hotkey.send(.pipelineBusy(true)) }
        take.phase = .transcribing(take.mode)
        take.record.status = .processing
        persist(take)
        processingOrder.append(id)
        insertQueue.append(id)
        resetRecordingUI()
        refreshPhase()
        log.info("stop: \(reason.rawValue, privacy: .public)")
        take.task = Task { [weak self] in
            guard let self else { return }
            let notice = await self.process(take)
            self.finishProcessing(take, notice: notice)
        }
    }

    private func cancel(_ id: TakeID, reason: CancelReason) {
        pendingMicNotices[id] = nil
        guard let take = takes.removeValue(forKey: id) else { return }
        if recordingID == id {
            recordingID = nil
            meeting?.dictation(ended: .cancel)
        }
        let seconds = recorder.currentDuration
        let session = take.session
        let progressive = take.progressive
        Task {
            await session.cancel()
            await progressive?.cancel()
        }
        resetRecordingUI()

        let silentReason = reason == .chord || reason == .mouse
        let quiet = take.blocked != nil || take.micFailure != nil || (silentReason && seconds < 1.5)
        let keep = !quiet && seconds >= 1.5
        if take.micRequested {
            let recorder = recorder
            Task { [weak self] in
                let recorded = await recorder.abort(keepAudio: keep)
                if keep, let recorded { self?.archiveAudio(of: take, pcmURL: recorded.pcmURL, as: .flac) }
            }
        }
        if quiet {
            if take.confirmed { deleteRow(id) }
            refreshPhase()
            return
        }
        sounds?.play(.cancel)
        if keep {
            take.record.status = .cancelled
            take.record.audioSeconds = seconds
            persist(take)
        } else if take.confirmed {
            // No audio and no text: a row would only make Paste last pick an empty take.
            deleteRow(id)
        }
        show(Notice(kind: .cancelled, message: "Cancelled", undoTakeID: keep ? id : nil, duration: 5))
    }

    private func cancelProcessing() {
        for id in processingOrder {
            guard let take = takes[id] else { continue }
            take.cancelledByUser = true
            take.task?.cancel()
            let session = take.session
            let progressive = take.progressive
            Task {
                await session.cancel()
                await progressive?.cancel()
            }
        }
    }

    private func resetRecordingUI() {
        guard recordingID == nil else { return }
        model.level = 0
        model.recordingStartedAt = nil
        model.selectionLength = nil
    }

    // MARK: - Recorder events

    private func handle(_ event: RecorderEvent) {
        switch event {
        case .started(let id):
            guard let take = takes[id] else { return }
            take.micStarted = true
            if take.startSoundPending {
                take.startSoundPending = false
                sounds?.play(.start)
            }
        case .level(let level):
            if recordingID != nil { model.level = level }
        case .chunkReady(let id, let chunk):
            guard let take = takes[id] else { return }
            take.chunksSubmitted += 1
            let previous = take.submitChain
            let session = take.session
            take.submitChain = Task {
                await previous?.value
                await session.submit(chunk)
            }
        case .silentInput(let id, let device):
            overlay(Notice(kind: .noAudioInput, message: "No audio from \(device ?? "the microphone"). Mic muted?"), on: id)
        case .failed(let id, let message):
            guard let take = takes[id], recordingID == id else { return }
            take.micFailure = message
            hotkey.send(.externalCancel)
            show(Notice(kind: .needsPermission, message: message), for: id)
        case .deviceSwitched(let id, let name):
            refreshInputs()
            let notice = Notice(kind: .micSwitched, message: "Mic disconnected, using \(name)", duration: 3)
            guard let id, let take = takes[id], recordingID == id else { return }
            // Before `.started` the take is just opening the fallback; after it, the device went away mid-take.
            if take.confirmed {
                showMicNotice(notice, on: id, atStart: !take.micStarted)
            } else {
                pendingMicNotices[id] = notice
            }
        case .inputsChanged:
            refreshInputs()
        }
    }

    /// A take that opens the fallback for a missing picked microphone says so once per disconnect; a device lost
    /// in the middle of a take always says so.
    private func showMicNotice(_ notice: Notice, on id: TakeID, atStart: Bool) {
        if atStart, model.inputs.choice.reason == .selectedMissing {
            guard !micNoticeShown else { return }
            micNoticeShown = true
        }
        overlay(notice, on: id)
    }

    // MARK: - Phase and notices

    /// The recording take wins, then the newest take in the pipeline; otherwise a notice runs out or the pill idles.
    func refreshPhase() {
        if let id = recordingID, let take = takes[id] {
            model.phase = take.phase
        } else if let take = processingOrder.last.flatMap({ takes[$0] }) {
            model.phase = take.phase
        } else if case .notice = model.phase {
            return
        } else {
            model.phase = .idle
        }
    }

    /// Shows a notice unless another take is recording (its pill must not be replaced).
    func show(_ notice: Notice, for id: TakeID? = nil) {
        if let recording = recordingID, recording != id { return }
        model.phase = .notice(notice)
    }

    /// A notice over the recording pill for a few seconds, then back to the recording state.
    private func overlay(_ notice: Notice, on id: TakeID) {
        guard recordingID == id else { return }
        model.phase = .notice(notice)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(notice.duration))
            guard let self, case .notice(let shown) = self.model.phase, shown.id == notice.id,
                  self.recordingID == id else { return }
            self.refreshPhase()
        }
    }

    func blockedNotice(_ kind: NoticeKind, _ context: DictationContext) -> Notice {
        kind == .passwordField
            ? Notice(kind: .passwordField, message: "Password field, dictation off")
            : Notice(kind: .appDenylisted, message: "\(AppIdentity.name) is off in \(context.target.name ?? "this app")")
    }

    // MARK: - Pipeline bookkeeping

    private func finishProcessing(_ take: LiveTake, notice: Notice?) {
        if let progressive = take.progressive { Task { await progressive.cancel() } }
        processingOrder.removeAll { $0 == take.id }
        leaveInsertQueue(take.id)
        takes.removeValue(forKey: take.id)
        busyCount = max(0, busyCount - 1)
        if busyCount == 0 { hotkey.send(.pipelineBusy(false)) }
        if let notice {
            show(notice)
            if notice.kind.playsSound { sounds?.play(.notice) }
        } else {
            refreshPhase()
        }
        Task { model.quota = await quota.summary() }
        refreshToday()
        deliverDeferredRecovery()
    }

    // MARK: - Today

    /// The local "today" for the menu (SPEC 9.10), read once queued history writes have landed.
    func refreshToday() {
        let history = history
        Task {
            await historySettled()
            let today = await history.today()
            if model.today != today { model.today = today }
        }
    }

    /// "Today" moves at local midnight, with the time zone and the clock, and after sleep. The history store's
    /// calendar follows the system time zone, which is re-read first.
    private func observeDayChanges() {
        for name in [Notification.Name.NSCalendarDayChanged, .NSSystemTimeZoneDidChange, .NSSystemClockDidChange] {
            dayObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                if note.name == .NSSystemTimeZoneDidChange { NSTimeZone.resetSystemTimeZone() }
                MainActor.assumeIsolated { self?.refreshToday() }
            })
        }
        dayObservers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshToday() }
        })
    }

    func setStage(_ phase: DictationPhase, for take: LiveTake) {
        guard takes[take.id] === take, processingOrder.contains(take.id) else { return }
        take.phase = phase
        refreshPhase()
    }

    func waitForInsertTurn(_ id: TakeID) async {
        guard insertQueue.contains(id), insertQueue.first != id else { return }
        await withCheckedContinuation { insertWaiters[id] = $0 }
    }

    func leaveInsertQueue(_ id: TakeID) {
        guard insertQueue.contains(id) else { return }
        insertQueue.removeAll { $0 == id }
        if let next = insertQueue.first, let waiter = insertWaiters.removeValue(forKey: next) { waiter.resume() }
    }

    // MARK: - History and audio

    /// History writes run one after another, so a later state never lands before an earlier one.
    func writeHistory(_ operation: @escaping @Sendable (HistoryStore) async throws -> Void) {
        let previous = historyChain
        let store = history
        historyChain = Task {
            await previous?.value
            try? await operation(store)
        }
    }

    /// Waits for every history write queued so far.
    func historySettled() async {
        await historyChain?.value
    }

    func persist(_ take: LiveTake) {
        save(take.record)
    }

    /// Every row is written through here, so "Don't keep text" applies the moment a take is settled. The store
    /// measures the word counts before it drops the text, so Insights keep them (SPEC 9.9).
    func save(_ record: HistoryRecord) {
        let retention = settingsStore.settings.textRetention
        writeHistory { try await $0.upsert(record, textRetention: retention) }
    }

    func deleteRow(_ id: TakeID) {
        writeHistory { try await $0.delete(id: id) }
    }

    /// Off the critical path: AAC for successful takes, FLAC for failed or cancelled ones (kept for retry).
    /// With audio retention `none`, the audio of successful takes is deleted instead.
    func archiveAudio(of take: LiveTake, pcmURL: URL, as format: AudioArchiveFormat) {
        let id = take.id
        let drop = format == .aac && take.settings.audioRetention == AudioRetention.none
        Task { [weak self] in
            let file = await Task.detached(priority: .utility) { () -> String? in
                if drop {
                    try? FileManager.default.removeItem(at: pcmURL)
                    return nil
                }
                return (try? AudioCodec.archive(pcmAt: pcmURL, as: format))?.lastPathComponent
            }.value
            guard let file else { return }
            self?.writeHistory { store in
                guard var record = await store.record(id: id) else { return }
                record.audioFile = file
                try await store.upsert(record)
            }
        }
    }

    static func deletePCM(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: - Notes (SPEC 14.1)

    func startNotes() {
        meeting?.start(source: .menu, app: nil)
    }

    func stopNotes() {
        meeting?.stopNotes()
    }

    func openNotes() {
        meeting?.openNotes()
    }

    func setNotesPaused(_ paused: Bool) {
        meeting?.setPaused(paused)
    }

    func setNotesMicMuted(_ muted: Bool) {
        meeting?.setMicMuted(muted)
    }
}

extension NoticeKind {
    /// Notices that get the notice sound. Informational ones and the quiet cleanup fallback stay silent.
    var playsSound: Bool {
        switch self {
        case .failed, .offlineSaved, .speechRateLimited, .missingKey, .needsPermission, .commandFailed,
             .secureInputCopied, .noTextField: true
        default: false
        }
    }
}
