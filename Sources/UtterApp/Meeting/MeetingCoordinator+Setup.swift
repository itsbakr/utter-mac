import AppKit
import UtterCore
import UtterUI

/// Setup (SPEC 14.3, 14.6) for the Notetaker page's setup card and Settings > Notetaker, and the Groq budget both
/// show (SPEC 14.10, 14.14). Permission prompts come only from a click on Turn on; the screens poll
/// `refreshPermissions()` every 1.5 s while a setup row shows, so a change in System Settings lands on its own.
/// Outside them the permissions are read at launch, on wake, at every start and whenever a process starts using
/// audio, before any offer.
extension MeetingCoordinator {
    func setupAction(_ step: NotetakerSetupStep) {
        switch step {
        case .systemAudio: turnOnSystemAudio()
        case .microphone: turnOnMicrophone()
        case .consent:
            settingsStore.settings.notetaker.consentAcknowledged = true
            updatePolicy()
        case .test: runTest()
        }
    }

    /// Turn on asks TCC once; after a refusal, System Settings opens on System Audio Recording Only.
    private func turnOnSystemAudio() {
        refreshPermissions()
        switch model.systemAudio {
        case .granted:
            return
        case .denied:
            AudioCapturePermission.openSettings()
        case .notAsked, .unknown:
            guard !model.askingSystemAudio else { return }
            model.askingSystemAudio = true
            Task {
                let status = await AudioCapturePermission.request()
                model.askingSystemAudio = false
                refreshPermissions()
                if status == .denied { AudioCapturePermission.openSettings() }
            }
        }
    }

    private func turnOnMicrophone() {
        switch Permissions.microphoneStatus {
        case .authorized:
            refreshPermissions()
        case .notDetermined:
            guard !model.askingMicrophone else { return }
            model.askingMicrophone = true
            Task {
                _ = await Permissions.requestMicrophone()
                model.askingMicrophone = false
                refreshPermissions()
                appModel.microphoneAuthorized = Permissions.microphoneAuthorized
            }
        default:
            Permissions.openSettings(.microphone)
        }
    }

    /// "Test both sides": about 3 s with both meters live; a pass records the time, which completes setup.
    private func runTest() {
        guard !model.testing else { return }
        guard live == nil else {
            show(MeetingPillNotice.info("Stop notes first to test both sides"))
            return
        }
        model.testing = true
        model.testResult = NotetakerTestResult(you: .testing, them: .testing)
        let meter = model.setupMeter
        meter.levels = .silent
        meter.elapsed = 0
        let started = Date()
        let microphone = notetaker.microphoneUID
        Task {
            let result = await AudioCapturePermission.verifyBothSides(microphoneUID: microphone) { levels in
                Task { @MainActor in
                    meter.levels = levels
                    meter.elapsed = Date().timeIntervalSince(started)
                }
            }
            model.testing = false
            model.testResult = result
            meter.levels = .silent
            if result.passed { settingsStore.settings.notetaker.bothSidesVerifiedAt = Date() }
            refreshPermissions()
            log.info("setup test: you \(Self.label(result.you), privacy: .public), them \(Self.label(result.them), privacy: .public)")
        }
    }

    private static func label(_ side: NotetakerTestResult.Side) -> String {
        switch side {
        case .untested: "untested"
        case .testing: "testing"
        case .working: "working"
        case .blocked: "blocked"
        }
    }

    /// Checking availability never downloads assets. Only the Settings button can do that.
    func refreshSpeechStatus() async {
        guard model.speechStatus != .downloading else { return }
        let previous = model.speechStatus
        let status = await localSpeech.status()
        guard previous == model.speechStatus else { return }
        switch status {
        case .unsupported: model.speechStatus = .unsupported
        case .needsDownload:
            if previous != .downloadFailed { model.speechStatus = .needsDownload }
        case .installed:
            model.speechStatus = .installed
            if previous != .installed, notetaker.preferOnDevice { await services?.transcriber.wake() }
        }
    }

    func installSpeechModel() {
        guard model.speechStatus == .needsDownload || model.speechStatus == .downloadFailed else { return }
        model.speechStatus = .downloading
        Task {
            do {
                try await localSpeech.install()
                model.speechStatus = .installed
                if notetaker.preferOnDevice { await services?.transcriber.wake() }
            } catch {
                model.speechStatus = .downloadFailed
            }
        }
    }

    /// Routing can move either track to either model, so read each model's budget once.
    func budget() async -> MeetingBudgetState {
        let limits = settingsStore.settings.limits
        let v3 = await quota.whisperUsage(model: .v3)
        let turbo = await quota.whisperUsage(model: .turbo)
        var notes: [ChatModelUsage] = []
        for chatModel in GroqEndpoint.meetingChatModels { notes.append(await quota.chatUsage(model: chatModel)) }
        let now = Date()
        return MeetingAppBudget.state(v3: v3, turbo: turbo, notes: notes, limits: limits,
                                      waitingUntil: model.limitWaitUntil(now: now), now: now)
    }

    /// Delete all meetings (Settings > Notetaker): every one but the meeting being recorded.
    func deleteAllMeetings() async -> Bool {
        guard let store else { return false }
        let keep: Set<MeetingID> = live.map { [$0.id] } ?? []
        let ids = Array(windows.keys).filter { !keep.contains($0) }
        for id in ids { windows[id]?.close() }
        do {
            try await store.deleteAllMeetings(keeping: keep)
        } catch {
            log.error("meetings not deleted: \(MeetingPipeline.code(error), privacy: .public)")
            return false
        }
        for id in Array(contexts.keys) where !keep.contains(id) { dropContext(id) }
        if let slept, !keep.contains(slept.id) {
            if let card = slept.card { dismissCard(card) }
            self.slept = nil
        }
        finishing.subtract(finishing.filter { !keep.contains($0) })
        stoppedRecently = stoppedRecently.filter { keep.contains($0.key) }
        model.stages = model.stages.filter { keep.contains($0.key) }
        model.summaryFailures = model.summaryFailures.filter { keep.contains($0.key) }
        model.recovered = model.recovered.filter { keep.contains($0) }
        refreshBacklogs()
        model.touchList()
        log.info("all meetings deleted")
        return true
    }
}
