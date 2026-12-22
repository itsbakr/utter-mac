import AppKit
import CoreAudio
import os
import UtterCore
import UtterUI

/// The Notetaker's stores and engines (SPEC 14.7, 14.9, 14.12 to 14.14): one of each for the app's lifetime, made at
/// launch off the main thread (opening the store runs SQLite), so backlogs and summaries resume without a meeting.
/// Every meeting call shares dictation's `GroqClient` and `QuotaTracker`, and one `LLMScheduler` serves the summary,
/// My thoughts and Ask, so they all count against the same per-model minute and day.
struct MeetingServices: Sendable {
    let store: MeetingStore
    let transcriber: MeetingTranscriber
    let scheduler: LLMScheduler
    let summary: SummaryEngine
    let enhancer: NoteEnhancer
    let ask: AskEngine
    let reader: MeetingPCMReader

    /// Throws `MeetingStoreError.open` when the database cannot open.
    static func open(groq: GroqClient, quota: QuotaTracker, limits: QuotaLimits,
                     options: MeetingTranscriberOptions, local: AppleSpeechTranscriber) throws -> MeetingServices {
        let store = try MeetingStore()
        let reader = MeetingPCMReader(files: store.files)
        let transcriber = MeetingTranscriber(store: store, whisper: groq, quota: quota, reader: reader,
                                             budget: WhisperBudget(limits: limits), local: local, options: options)
        let scheduler = LLMScheduler(chat: groq, quota: quota, jobs: store, limits: limits)
        return MeetingServices(store: store, transcriber: transcriber, scheduler: scheduler,
                               summary: SummaryEngine(store: store, scheduler: scheduler),
                               enhancer: NoteEnhancer(store: store, scheduler: scheduler),
                               ask: AskEngine(store: store, scheduler: scheduler), reader: reader)
    }
}

/// The meeting being recorded (SPEC 14.4, 14.7): its recorder, the pipeline draining the recorder's events, and its
/// safety stops. Main actor only.
@MainActor
final class LiveMeeting {
    let id: MeetingID
    let source: MeetingStartSource
    let startedAt: Date
    let recorder: MeetingRecorder
    let pipeline: MeetingPipeline
    var safety: MeetingSafety
    var safetyTimer: Task<Void, Never>?
    /// The pipeline's run over `recorder.events`; it ends once the recorder stopped and the last chunks are queued.
    var drain: Task<Void, Never>?
    var tasks: [Task<Void, Never>] = []
    var paused = false
    var micMuted = false
    var stopping = false
    var previouslyVoicedMs = 0
    var captureNotice: UUID?
    var consentCard: UUID?
    /// When the Still taking notes? card shows, so a voice can take it away.
    var silenceCard: UUID?

    init(id: MeetingID, source: MeetingStartSource, startedAt: Date, recorder: MeetingRecorder,
         pipeline: MeetingPipeline, safety: MeetingSafety) {
        self.id = id
        self.source = source
        self.startedAt = startedAt
        self.recorder = recorder
        self.pipeline = pipeline
        self.safety = safety
    }
}

/// A meeting the Mac's sleep stopped (SPEC 14.4): Resume continues it in the same note with the same safety clocks;
/// Done, or no answer, finishes it as any stop does.
struct SleptMeeting {
    var id: MeetingID
    var source: MeetingStartSource
    var startedAt: Date
    var safety: MeetingSafety
    var card: UUID?
    var title: String
    var app: CallApp?
    var voicedMs: Int
}

/// Runs the Notetaker (SPEC 14.1 to 14.18): the one start path every entry point uses, stop, pause and mute, the
/// chord and voice commands, consent, the cards, sleep and wake, crash recovery at launch, quitting during a
/// meeting, the retention purge, call detection and the safety stops, and the windows. The stores, engines and
/// recorder do the work; this class wires them and keeps `MeetingModel` current. Main actor. Logs carry bundle
/// IDs, end rules, counts and error codes only, never titles, names, notes or transcript text (SPEC 14.18).
@MainActor
final class MeetingCoordinator {
    /// The app has one coordinator; the main menu and the pill reach it here.
    private(set) static weak var shared: MeetingCoordinator?

    let model: MeetingModel
    let settingsStore: SettingsStore
    let lexiconStore: LexiconStore
    let appModel: AppModel
    let quota: QuotaTracker
    let groq: GroqClient
    let cards = MeetingCardController()
    let callMonitor = CallMonitor()
    let sleepMonitor = MeetingSleepMonitor()
    let callProbe = CallProbe()
    let player = MeetingAudioPlayer()
    let localSpeech = AppleSpeechTranscriber()
    let log = Logger(subsystem: AppIdentity.bundleID, category: "meeting")
    let detectLog = Logger(subsystem: AppIdentity.bundleID, category: "meeting.detect")

    private(set) var services: MeetingServices?
    var live: LiveMeeting?
    /// A start is on its way, so a second one is refused until it lands.
    var starting = false
    var startTask: Task<Void, Never>?
    var deferredStop: MeetingStopReason?
    var stopTask: Task<Void, Never>?
    var macSleeping = false
    var quitting = false
    var pendingHubDelete: MeetingID?
    var hubDeletes: [MeetingID: Task<Void, Never>] = [:]
    var stoppedWrites: [MeetingID: Task<Void, Never>] = [:]
    var engineWake: Task<Void, Never>?
    var headphoneRoutes: [MeetingID: Bool] = [:]
    /// Meetings whose summary `finish` runs.
    var finishing: Set<MeetingID> = []
    /// Stopped meetings whose "Started by mistake?" check may still read the words: stop time and voiced time.
    var stoppedRecently: [MeetingID: (at: Date, voicedMs: Int)] = [:]
    var slept: SleptMeeting?
    var resumingID: MeetingID?
    var detector: CallDetector
    var detectorTimer: Task<Void, Never>?
    var probes = MeetingAppProbeGate()
    var cardBook = MeetingAppCardBook()
    /// The meeting a Started by mistake? card is about.
    var cardMeetings: [UUID: MeetingID] = [:]
    var windows: [MeetingID: MeetingWindowController] = [:]
    /// Whisper's meeting context per meeting: the title and renamed speakers (SPEC 14.9).
    var contexts: [MeetingID: String] = [:]
    /// The 5 s coalescing of `SummaryEngine.transcriptAdvanced` per meeting (SPEC 14.12).
    var advances: [MeetingID: MeetingAppDebounce] = [:]
    var appliedNotetaker: NotetakerSettings
    var lastPolicy: CallDetector.Policy?
    var tasks: [Task<Void, Never>] = []
    var transcriberRun: Task<Void, Never>?
    var workspaceObservers: [NSObjectProtocol] = []
    var hadKey: Bool
    /// The previous process snapshot, for detecting the start of audio and logging aggregate counts.
    var lastSnapshot: AudioProcessSnapshot?
    /// The 30-day pending audio warning shows once per launch.
    var pendingAudioWarned = false
    /// The host time a dictation take began, while one is open: a meeting started meanwhile marks it too.
    var openTakeHostTime: UInt64?

    /// Shown once ever: the call app hears a take dictated while unmuted (SPEC 14.1).
    private static let dictationHintKey = "meeting.dictationHintShown"

    init(settings: SettingsStore, lexicon: LexiconStore, appModel: AppModel, quota: QuotaTracker, groq: GroqClient) {
        settingsStore = settings
        lexiconStore = lexicon
        self.appModel = appModel
        model = appModel.meeting
        self.quota = quota
        self.groq = groq
        let notetaker = settings.settings.notetaker
        appliedNotetaker = notetaker
        hadKey = appModel.hasGroqKey
        detector = CallDetector(policy: CallDetector.Policy(settings: notetaker, setupComplete: false))
        Self.shared = self
    }

    var store: MeetingStore? { services?.store }
    var notetaker: NotetakerSettings { settingsStore.settings.notetaker }

    // MARK: - Launch and quit

    /// Detection and the cards start at once; the store and engines open off the main thread, then crash recovery,
    /// the purge and the unfinished summaries run in that order (SPEC 14.7, 14.15).
    func launch() {
        cards.onAction = { [weak self] id, action in self?.cardAction(id, action) }
        refreshPermissions()
        observeSettings()
        observeKey()
        observeWorkspace()
        startDetection()
        MainMenu.refreshNotes(live: false, chord: notetaker.activeShortcut)
        let groq = groq
        let quota = quota
        let limits = settingsStore.settings.limits
        let localSpeech = localSpeech
        let options = transcriberOptions()
        tasks.append(Task { [weak self] in
            let opened = await Task.detached(priority: .userInitiated) { () -> Result<MeetingServices, Error> in
                Result { try MeetingServices.open(groq: groq, quota: quota, limits: limits,
                                                  options: options, local: localSpeech) }
            }.value
            self?.servicesOpened(opened)
        })
    }

    private func servicesOpened(_ result: Result<MeetingServices, Error>) {
        switch result {
        case .failure(let error):
            model.available = false
            let code: Int32 = if case MeetingStoreError.open(let code) = error { code } else { -1 }
            log.error("meeting store unavailable: \(code, privacy: .public)")
        case .success(let services):
            tasks.append(Task { [weak self] in
                // Meetings a crash left live are read before any start can add one.
                let cutShort = (try? await services.store.liveMeetings()) ?? []
                guard let self else { return }
                self.servicesReady(services)
                await self.recoverAtLaunch(cutShort)
                guard !Task.isCancelled, !self.quitting else { return }
                let transcriber = services.transcriber
                self.transcriberRun = Task.detached(priority: .utility) { await transcriber.run() }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(MeetingAppTiming.purgeInterval))
                    await self.hourly()
                }
            })
        }
    }

    /// The transcriber runs from here for the app's lifetime; its events and the summary's progress fan out.
    private func servicesReady(_ services: MeetingServices) {
        self.services = services
        model.available = true
        let transcriber = services.transcriber
        tasks.append(Task { [weak self] in
            for await event in transcriber.events { self?.transcriptEvent(event) }
        })
        let summary = services.summary
        tasks.append(Task { [weak self] in
            for await (id, stage) in summary.progress { self?.summaryStage(id, stage) }
        })
        let scheduler = services.scheduler
        tasks.append(Task { [weak self] in
            for await state in scheduler.changes {
                guard let model = self?.model, model.llmRunning != state.running else { continue }
                model.llmRunning = state.running
            }
        })
    }

    /// A failed draft save leaves the app open so the editor still holds the user's text.
    func saveDraftsBeforeQuit() async -> Bool {
        var saved = true
        for window in Array(windows.values) where window.model.hasUnsavedNotes {
            if !(await window.model.saveNotesNow()) { saved = false }
        }
        // An earlier window can be edited while another window's save is suspended.
        return saved && !windows.values.contains { $0.model.hasUnsavedNotes }
    }

    /// Quit (SPEC 14.7): a live meeting stops and its last chunks are queued, so nothing recorded is lost; the
    /// caller waits at most 2 s. The transcriber's requests are cancelled and their chunks go back to pending for
    /// the next launch.
    func prepareToQuit() async {
        quitting = true
        player.stop()
        cards.dismissAll()
        if let id = pendingHubDelete { commitHubDelete(id) }
        async let stop: Void = stopForQuit()
        for window in Array(windows.values) { _ = await window.model.saveNotesNow() }
        for deletion in Array(hubDeletes.values) { await deletion.value }
        await stop
        engineWake?.cancel()
        transcriberRun?.cancel()
        callMonitor.stop()
        sleepMonitor.stop()
        detectorTimer?.cancel()
        for task in tasks { task.cancel() }
    }

    private func stopForQuit() async {
        let pendingStart = startTask
        await stop(reason: .quit)
        await pendingStart?.value
    }

    @discardableResult
    func commitHubDelete(_ id: MeetingID) -> Task<Void, Never>? {
        guard pendingHubDelete == id else { return hubDeletes[id] }
        pendingHubDelete = nil
        if let task = hubDeletes[id] { return task }
        let task = Task {
            await discard(id)
            hubDeletes[id] = nil
        }
        hubDeletes[id] = task
        return task
    }

    // MARK: - Entry points

    /// The chord (SPEC 14.1): start notes, or stop the meeting being recorded.
    func toggle(source: MeetingStartSource) {
        if live != nil || starting {
            stopNotes()
        } else {
            start(source: source, app: nil)
        }
    }

    func stopNotes() {
        Task { await stop(reason: .user) }
    }

    /// Opens the live meeting's window, else the Hub's Notetaker page.
    func openNotes() {
        if let id = live?.id {
            openWindow(id)
        } else {
            WindowRouter.shared?.open(.notetaker(nil))
        }
    }

    /// "Yapnip, start notes" and the other voice commands (SPEC 14.1). The take inserted nothing.
    func voiceCommand(_ command: MeetingVoiceCommand) {
        switch MeetingAppVoiceCommand.action(command, live: live != nil || starting) {
        case .start: start(source: .voice, app: nil)
        case .stop: stopNotes()
        case .notice(let message): show(.info(message))
        }
    }

    /// The pill shows it between takes and clears it after its time; with the pill off or hidden, it clears here.
    func show(_ notice: MeetingPillNotice) {
        model.notice = notice
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(notice.duration + 10))
            if self?.model.notice?.id == notice.id { self?.model.notice = nil }
        }
    }

    // MARK: - Dictation (SPEC 14.1, 14.5)

    /// A take began or locked at `hostTime` (its key-down): cards wait, and while a meeting records, its Me audio
    /// from then on is marked dictated (SPEC 14.8).
    func dictation(started hostTime: UInt64) {
        cards.dictationListening = true
        openTakeHostTime = hostTime
        live?.recorder.dictation(started: hostTime)
    }

    /// A take stopped, was cancelled or was dropped as a tap. A stopped take's span runs 300 ms past the stop for the
    /// key's release and the end of the word.
    func dictation(ended end: MeetingAppDictation.End) {
        cards.dictationListening = false
        openTakeHostTime = nil
        guard let live else { return }
        let nanos = MeetingAppDictation.endNanos(end, at: AudioConvertHostTimeToNanos(AudioGetCurrentHostTime()))
        live.recorder.dictation(ended: AudioConvertNanosToHostTime(nanos))
        if end == .stop, model.live?.app != nil, !live.micMuted,
           !UserDefaults.standard.bool(forKey: Self.dictationHintKey) {
            UserDefaults.standard.set(true, forKey: Self.dictationHintKey)
            show(MeetingPillNotice(symbol: "speaker.wave.2.fill", tone: .info,
                                   message: "Your dictation is heard in the call if you're unmuted", duration: 6))
        }
    }

    // MARK: - Network, key and settings

    /// RetryScheduler's network monitor: the transcript and unfinished summaries go on.
    func networkBack() {
        guard let services else { return }
        Task { await services.transcriber.wake() }
        resumeSummaries()
    }

    private func observeKey() {
        withObservationTracking {
            _ = appModel.hasGroqKey
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                let has = self.appModel.hasGroqKey
                if has, !self.hadKey { self.networkBack() }
                self.hadKey = has
                self.observeKey()
            }
        }
    }

    private func observeSettings() {
        withObservationTracking {
            _ = settingsStore.settings.notetaker
            _ = settingsStore.settings.limits
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.settingsChanged()
                self?.observeSettings()
            }
        }
    }

    /// Every Notetaker setting change: the detector's policy, the safety stops, the transcriber's options and the
    /// menu's chord follow, and a retention change purges at once (SPEC 14.15).
    private func settingsChanged() {
        let new = notetaker
        let old = appliedNotetaker
        if let services {
            let limits = settingsStore.settings.limits
            Task {
                await services.transcriber.update(limits: limits)
                await services.scheduler.update(limits: limits)
            }
        }
        guard new != old else { return }
        appliedNotetaker = new
        updatePolicy()
        if live != nil { handleSafety(.config(MeetingSafety.Config(settings: new))) }
        updateTranscriberOptions()
        if let services { Task { await services.transcriber.wake() } }
        if MeetingAppRetention.purgeNeeded(old: old, new: new) { Task { await purge() } }
        MainMenu.refreshNotes(live: live != nil, chord: new.activeShortcut)
    }

    /// The setup rows' permissions, read without prompting.
    func refreshPermissions() {
        let microphone: MeetingAppPermission = switch Permissions.microphoneStatus {
        case .authorized: .granted
        case .notDetermined: .notAsked
        default: .denied
        }
        let systemAudio: MeetingAppPermission = switch AudioCapturePermission.status() {
        case .granted: .granted
        case .denied: .denied
        case .notAsked: .notAsked
        case .unknown: .unknown
        }
        if model.microphone != microphone { model.microphone = microphone }
        if model.systemAudio != systemAudio { model.systemAudio = systemAudio }
        updatePolicy()
    }

    // MARK: - Transcriber options (SPEC 14.9)

    func transcriberOptions() -> MeetingTranscriberOptions {
        let held: Set<MeetingID> = if let live, notetaker.transcriptMode == .afterMeeting { [live.id] } else { [] }
        var options = MeetingAppTranscript.options(settings: notetaker, glossary: lexiconStore.snapshot.whisperPrompt(),
                                                 context: contexts, held: held.union(stoppedWrites.keys))
        options.headphones = headphoneRoutes
        return options
    }

    func updateTranscriberOptions() {
        guard let services else { return }
        let options = transcriberOptions()
        Task { await services.transcriber.update(options: options) }
    }

    /// Reads the speakers of a meeting again (a rename) and refreshes its context.
    func refreshContext(_ id: MeetingID) {
        guard let store else { return }
        Task {
            do {
                guard let meeting = try await store.meeting(id) else { return dropContext(id) }
                try await seedContext(meeting, store: store)
                updateTranscriberOptions()
            } catch {
                log.error("meeting context not read: \(MeetingPipeline.code(error), privacy: .public)")
            }
        }
    }

    func seedContext(_ meeting: MeetingRecord, store: MeetingStore) async throws {
        let segments = try await store.segments(meetingID: meeting.id, includeHidden: false)
        let speakers = Array(Set(segments.compactMap(\.speaker))).sorted()
        contexts[meeting.id] = MeetingAppTranscript.context(
            title: meeting.titleSource == .auto ? nil : meeting.title, speakers: speakers
        )
        headphoneRoutes[meeting.id] = meeting.headphones
    }

    func dropContext(_ id: MeetingID) {
        contexts[id] = nil
        updateTranscriberOptions()
    }

    // MARK: - Windows (SPEC 14.16)

    /// Opens a meeting's window, or brings it to the front; `jump` opens its transcript at that time.
    func openWindow(_ id: MeetingID, jump: Int? = nil) {
        guard let services else { return NSSound.beep() }
        let controller = windows[id] ?? MeetingWindowController(id: id, coordinator: self, services: services)
        windows[id] = controller
        controller.show(jump: jump)
        updateChunkTargets()
    }

    func windowClosed(_ controller: MeetingWindowController) {
        let id = controller.id
        guard windows[id] === controller else { return }
        windows[id] = nil
        player.stop(id)
        updateChunkTargets()
    }

    // MARK: - Meeting gone

    /// A meeting deleted meanwhile (`MeetingStoreError.notFound`): its work stops quietly and its window closes,
    /// with no error shown (SPEC 14.15).
    func meetingGone(_ id: MeetingID) {
        windows[id]?.close()
        player.stop(id)
        headphoneRoutes[id] = nil
        dropContext(id)
        stoppedWrites.removeValue(forKey: id)?.cancel()
        finishing.remove(id)
        stoppedRecently[id] = nil
        advances[id] = nil
        model.stages[id] = nil
        model.summaryFailures[id] = nil
        model.backlogs[id] = nil
        model.captureProblems[id] = nil
        model.touch(id)
    }

    nonisolated static func isGone(_ error: Error) -> Bool {
        if case MeetingStoreError.notFound = error { return true }
        return false
    }
}
