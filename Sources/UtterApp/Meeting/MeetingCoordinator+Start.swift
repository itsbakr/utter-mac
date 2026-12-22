import AppKit
import CoreAudio
import UtterCore
import UtterUI

/// Starting notes (SPEC 14.1, 14.3, 14.7): the one start path every entry point uses (the chord, the menus, the
/// Hub, a voice command, an offer card), resuming after sleep, pause and mute, and the recorder's updates.
extension MeetingCoordinator {
    /// The start path (SPEC 14.1, 14.3). A live meeting already: nothing starts. Setup incomplete (it can have
    /// changed since an offer showed): the Hub opens on the setup card. Otherwise the meeting row, the folder, the
    /// recorder and the pipeline start, the detector and the safety stops hear of it, and the consent card or banner
    /// follows. Nothing records before this runs; no rule calls it on its own. `done` hears whether notes started.
    func start(source: MeetingStartSource, app: CallApp?, then done: (@MainActor (Bool) -> Void)? = nil) {
        guard !starting, stopTask == nil, !quitting, !macSleeping else {
            done?(false)
            return
        }
        guard let services else {
            show(MeetingPillNotice(symbol: "exclamationmark.triangle.fill", tone: .danger,
                                   message: model.available == false ? "Notes are unavailable: the meetings database didn't open"
                                       : "Notes are still loading. Try again in a moment",
                                   problem: true))
            startFailed(app)
            done?(false)
            return
        }
        if slept != nil { finishSlept() }
        refreshPermissions()
        let settings = notetaker
        let decision = MeetingAppStart.decide(source: source, app: app, live: live != nil,
                                              setupComplete: model.setupComplete(settings), settings: settings)
        switch decision {
        case .alreadyLive:
            if source.opensWindow { openNotes() }
            done?(false)
        case .openSetup:
            WindowRouter.shared?.open(.notetaker(nil))
            done?(false)
        case .start(let plan):
            starting = true
            startTask = Task {
                let started = await begin(plan, source: source, app: app, services: services)
                done?(started)
                await completeStart()
            }
        }
    }

    private func startFailed(_ app: CallApp?) {
        feed(.startFailed(bundleID: app?.bundleID, at: Date()))
    }

    private func completeStart() async {
        starting = false
        startTask = nil
        if let reason = deferredStop {
            deferredStop = nil
            await stop(reason: reason)
        }
    }

    /// True when notes started.
    private func begin(_ plan: MeetingAppStart.Plan, source: MeetingStartSource, app: CallApp?,
                       services: MeetingServices) async -> Bool {
        let url = services.store.files.base
        let available = await Task.detached(priority: .utility) { MeetingStorage.availableBytes(at: url) }.value
        guard deferredStop == nil else {
            startFailed(app)
            return false
        }
        let space = MeetingStorage.startCheck(availableBytes: available, wantMinutes: notetaker.lengthCapMinutes)
        if space == .full {
            show(MeetingPillNotice(symbol: "externaldrive.badge.exclamationmark", tone: .danger,
                                   message: "Free at least 1 GB of space to start notes", problem: true))
            startFailed(app)
            return false
        }
        let now = Date()
        let record = MeetingRecord(title: plan.title, startedAt: now, source: source, app: app)
        do {
            try await services.store.insertMeeting(record)
        } catch {
            log.error("meeting not created: \(MeetingPipeline.code(error), privacy: .public)")
            show(MeetingPillNotice(symbol: "exclamationmark.triangle.fill", tone: .danger,
                                   message: "Notes couldn't start", problem: true))
            startFailed(app)
            return false
        }
        if deferredStop != nil {
            startFailed(app)
            try? await services.store.deleteMeeting(record.id)
            model.touchList()
            return false
        }
        guard let live = await startRecording(record.id, services: services, resumeAtSample: 0,
                                              windowVisible: plan.opensWindow, source: source, startedAt: now) else {
            try? await services.store.deleteMeeting(record.id)
            model.touchList()
            show(MeetingPillNotice(symbol: "exclamationmark.triangle.fill", tone: .danger,
                                   message: "Notes couldn't start", problem: true))
            startFailed(app)
            return false
        }
        model.live = MeetingModel.Live(id: record.id, title: record.title, startedAt: now, source: source, app: app)
        if case .low(let minutes) = space {
            show(MeetingPillNotice(symbol: "externaldrive.badge.exclamationmark", tone: .warn,
                                   message: "Disk space may run low after about \(minutes) min of notes",
                                   problem: true, action: .openNotes))
        }
        feed(.meetingStarted(bound: app, at: now))
        handleSafety(.started(at: now))
        switch plan.consent {
        case .card(let canUndo):
            showConsent(canUndo: canUndo, for: live)
        case .banner:
            model.live?.consentBannerUntil = now.addingTimeInterval(MeetingAppStart.consentBannerDuration)
        }
        if plan.opensWindow { openWindow(record.id) }
        MainMenu.refreshNotes(live: true, chord: notetaker.activeShortcut)
        model.touch(record.id)
        log.info("meeting started: \(source.rawValue, privacy: .public), app \(app?.bundleID ?? "none", privacy: .public)")
        return true
    }

    /// The recorder and pipeline of a new or resumed meeting, live once the files exist; nil when they cannot be
    /// created. The meeting is held from the transcriber before its first chunk can be queued when the transcript
    /// waits for the end of the meeting (SPEC 14.9).
    func startRecording(_ id: MeetingID, services: MeetingServices, resumeAtSample: Int, windowVisible: Bool,
                        source: MeetingStartSource, startedAt: Date, safety: MeetingSafety? = nil) async -> LiveMeeting? {
        let settings = notetaker
        let recorder = MeetingRecorder(meetingID: id, files: services.store.files, microphoneUID: settings.microphoneUID,
                                       systemAudio: true, resumeAtSample: resumeAtSample)
        let pipeline = MeetingPipeline(meetingID: id, store: services.store, transcriber: services.transcriber,
                                       windowVisible: windowVisible)
        let live = LiveMeeting(id: id, source: source, startedAt: startedAt, recorder: recorder, pipeline: pipeline,
                               safety: safety ?? MeetingSafety(config: MeetingSafety.Config(settings: settings)))
        self.live = live
        await services.transcriber.update(options: transcriberOptions())
        let events = recorder.events
        live.drain = Task { await pipeline.run(events) }
        do {
            // Opening the files syncs on the recorder's queue.
            try await Task.detached(priority: .userInitiated) { try recorder.start() }.value
        } catch {
            if error is MeetingCaptureStartError {
                log.error("meeting recorder already started")
            } else {
                log.error("meeting files not created: \(String(describing: type(of: error)), privacy: .public)")
            }
            self.live = nil
            _ = await recorder.stop()
            await live.drain?.value
            updateTranscriberOptions()
            return nil
        }
        if let host = openTakeHostTime { recorder.dictation(started: host) }
        let updates = pipeline.updates
        live.tasks.append(Task { [weak self] in
            for await update in updates { self?.pipelineUpdate(update, meeting: id) }
        })
        let levels = recorder.levels
        let meter = model.meter
        meter.levels = .silent
        let resumeMs = MeetingAppRecovery.endMs(samples: resumeAtSample)
        meter.elapsed = Double(resumeMs) / 1_000
        model.liveMinutes = resumeMs / 60_000
        live.tasks.append(Task { [weak self] in
            for await level in levels {
                guard self?.live?.id == id else { return }
                meter.levels = level
            }
        })
        return live
    }

    // MARK: - Pause and mute (SPEC 14.7)

    func setPaused(_ paused: Bool) {
        guard let live, !live.stopping, live.paused != paused else { return }
        live.paused = paused
        model.live?.paused = paused
        if paused { live.recorder.pause() } else { live.recorder.resume() }
        handleSafety(paused ? .paused(at: Date()) : .resumed(at: Date()))
        let id = live.id
        if paused { scheduleEngineWake(id) }
        if let store {
            Task {
                guard self.live === live, !live.stopping else { return }
                do {
                    try await store.setState(paused ? .paused : .recording, meetingID: id)
                    scheduleEngineWake(id)
                } catch {
                    if Self.isGone(error), self.live === live { await stop(reason: .gone) }
                }
            }
        }
        model.touch(id)
    }

    /// Muted, the Me track records silence and the meeting keeps going.
    func setMicMuted(_ muted: Bool) {
        guard let live, !live.stopping, live.micMuted != muted else { return }
        live.micMuted = muted
        model.live?.micMuted = muted
        live.recorder.setMicMuted(muted)
        model.touch(live.id)
    }

    // MARK: - Recorder updates

    /// Voice moves the detector's quiet clocks and the silence stop, and takes away Still taking notes?; health
    /// reaches the pill, the banners and the row; the recorded time drives every timer.
    func pipelineUpdate(_ update: MeetingPipelineUpdate, meeting id: MeetingID) {
        guard let live, live.id == id else { return }
        switch update {
        case .voiced(let track, let at):
            feed(.voiced(track, at: at))
            handleSafety(.voiced(at: at))
            if let card = live.silenceCard {
                live.silenceCard = nil
                dismissCard(card)
            }
        case .health(let health):
            let previous = model.live?.captureHealth
            model.live?.captureHealth = health
            model.live?.systemAudio = health.systemAudio
            model.live?.headphones = health.headphones
            log.info("""
                meeting capture: system audio \(health.systemAudio.rawValue, privacy: .public), mic \
                \(health.micRunning, privacy: .public), rebuilds \(health.rebuilds, privacy: .public)
                """)
            if let headphones = health.headphones, headphoneRoutes[id] != headphones {
                headphoneRoutes[id] = headphones
                updateTranscriberOptions()
            }
            showCaptureNotice(health, previous: previous, for: live)
            if let store {
                Task {
                    do {
                        _ = try await store.modifyMeeting(id) { record in
                            record.systemAudio = health.systemAudio
                            if let headphones = health.headphones { record.headphones = headphones }
                        }
                    } catch {
                        if Self.isGone(error), self.live === live { await stop(reason: .gone) }
                    }
                }
            }
            model.touch(id)
        case .recordedMs(let ms):
            model.meter.elapsed = Double(ms) / 1_000
            let minutes = ms / 60_000
            if model.liveMinutes != minutes { model.liveMinutes = minutes }
        case .gone:
            Task {
                guard self.live === live else { return }
                await stop(reason: .gone)
            }
        }
    }

    private func showCaptureNotice(_ health: MeetingCaptureHealth, previous: MeetingCaptureHealth?,
                                   for live: LiveMeeting) {
        let storage: String? = switch health.storage {
        case .filesRemoved: "The meeting’s audio files are missing"
        case .syncFailed: "\(AppIdentity.name) couldn’t confirm that the meeting audio reached your disk"
        case .finalSizeFailed: "\(AppIdentity.name) couldn’t finish saving the meeting’s audio files"
        case .writeFailing: "Some meeting audio couldn’t be saved"
        case let .low(minutes): "Disk space is low. About \(minutes) min of recording fits"
        case nil: nil
        }
        let mic: String? = switch health.mic {
        case .notAllowed: "Microphone access is off. Your voice isn’t being recorded"
        case .notRunning, .silent: "\(AppIdentity.name) isn’t hearing your microphone"
        case nil: nil
        }
        let system: String? = switch health.systemAudio {
        case .denied: "System Audio Recording is off. Only your microphone is recorded"
        case .silent: "\(AppIdentity.name) isn’t hearing the call audio"
        case .ok, .off: nil
        }
        let lostAudio = health.dropouts > (previous?.dropouts ?? 0) ? "Some meeting audio was missed" : nil
        let restored = health.restoredFiles > (previous?.restoredFiles ?? 0) ? "\(AppIdentity.name) restored the meeting’s audio files" : nil
        if storage == nil, mic == nil, system == nil, lostAudio == nil, restored == nil {
            if model.notice?.id == live.captureNotice { model.notice = nil }
            return
        }
        if let previous, health.mic == previous.mic, health.systemAudio == previous.systemAudio,
           MeetingAppPill.sameStorageProblem(health.storage, previous.storage), lostAudio == nil, restored == nil {
            return
        }
        guard let message = storage ?? mic ?? system ?? lostAudio ?? restored else { return }
        let notice = MeetingPillNotice(symbol: "waveform.badge.exclamationmark", tone: .warn,
                                       message: message, problem: true, action: .openNotes, duration: 8)
        live.captureNotice = notice.id
        show(notice)
    }

    // MARK: - Resume after sleep (SPEC 14.4)

    /// Resume on the slept card: the same note records again after its audio, with the same safety clocks.
    func resumeSlept() {
        guard let slept, live == nil, !starting, !macSleeping, !quitting, let services else { return }
        resumingID = slept.id
        self.slept = nil
        if let card = slept.card { dismissCard(card) }
        starting = true
        startTask = Task {
            await resume(slept, services: services)
            resumingID = nil
            await completeStart()
        }
    }

    private func resume(_ slept: SleptMeeting, services: MeetingServices) async {
        let id = slept.id
        let meeting: MeetingRecord
        do {
            guard let saved = try await services.store.meeting(id) else { return meetingGone(id) }
            meeting = saved
        } catch {
            log.error("meeting not read for resume: \(MeetingPipeline.code(error), privacy: .public)")
            show(MeetingPillNotice(symbol: "exclamationmark.triangle.fill", tone: .danger,
                                   message: "Notes couldn't resume. Try again", problem: true))
            self.slept = slept
            self.slept?.card = nil
            updateSleptCard()
            return
        }
        try? await seedContext(meeting, store: services.store)
        let reader = services.reader
        let samples = await Task.detached(priority: .userInitiated) {
            Track.allCases.map { reader.sampleCount(id, $0) }.max() ?? 0
        }.value
        do {
            _ = try await services.store.modifyMeeting(id) { record in
                record.state = .recording
                record.endedAt = nil
            }
        } catch {
            if Self.isGone(error) { return meetingGone(id) }
            log.error("meeting not resumed: \(MeetingPipeline.code(error), privacy: .public)")
            return finishAfterStop(id, voicedMs: nil, stoppedAt: Date())
        }
        guard let recording = await startRecording(id, services: services, resumeAtSample: max(1, samples),
                                   windowVisible: windows[id]?.isVisible == true, source: slept.source,
                                   startedAt: slept.startedAt, safety: slept.safety) else {
            startFailed(meeting.app)
            _ = try? await services.store.modifyMeeting(id) { $0.state = .transcribing }
            return finishAfterStop(id, voicedMs: nil, stoppedAt: Date())
        }
        recording.previouslyVoicedMs = slept.voicedMs
        let now = Date()
        model.live = MeetingModel.Live(id: id, title: meeting.title, startedAt: slept.startedAt, source: slept.source,
                                       app: meeting.app, systemAudio: meeting.systemAudio, headphones: meeting.headphones)
        feed(.meetingStarted(bound: meeting.app, at: now))
        handleSafety(.resumed(at: now))
        notesUpdated(id)
        MainMenu.refreshNotes(live: true, chord: notetaker.activeShortcut)
        model.touch(id)
        log.info("meeting resumed after sleep")
    }

    // MARK: - Consent (SPEC 14.3)

    /// The consent card, with Undo for the first 15 s of a shortcut or voice start.
    private func showConsent(canUndo: Bool, for live: LiveMeeting) {
        let message = notetaker.consentMessage
        let id = showCard(.consent(message: message, canUndo: canUndo, copied: false))
        live.consentCard = id
        guard canUndo else { return }
        live.tasks.append(Task { [weak self] in
            try? await Task.sleep(for: .seconds(MeetingAppStart.undoWindow))
            guard !Task.isCancelled, let self, case .consent(let message, true, let copied)? = self.cardBook.kind(id)
            else { return }
            let kind = MeetingCardKind.consent(message: message, canUndo: false, copied: copied)
            self.cardBook.add(id, kind)
            self.cards.update(MeetingCardState(id: id, kind: kind))
        })
    }

    /// The consent message on the pasteboard, for the card and the window's banner.
    func copyConsentMessage() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(notetaker.consentMessage, forType: .string)
    }

    // MARK: - Dictation spans

    /// Convert the original tap event from host nanoseconds to the recorder's host ticks.
    static func takeStartHostTime(eventNanos: UInt64?) -> UInt64 {
        guard let eventNanos, eventNanos > 0 else { return AudioGetCurrentHostTime() }
        return AudioConvertNanosToHostTime(eventNanos)
    }
}
