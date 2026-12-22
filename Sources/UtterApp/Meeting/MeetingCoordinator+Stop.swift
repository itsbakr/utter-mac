import AppKit
import UtterCore
import UtterUI

/// Why notes stopped; the raw value is what the log records (SPEC 14.4, 14.18).
enum MeetingStopReason: String, Sendable {
    /// Stop notes: the chord, a menu, the pill, the window, the Hub or a voice command.
    case user
    /// Stop now on Call ended?, or its countdown ran out.
    case callEnded
    /// Stop now on Still taking notes?, or its countdown ran out.
    case silence
    /// The length cap.
    case cap
    /// The Mac went to sleep; the slept card offers Resume.
    case sleep
    /// Undo on the consent card: the meeting is discarded.
    case undo
    /// Yapnip quits; the transcript and summary go on at the next launch.
    case quit
    /// The meeting was deleted while it recorded.
    case gone
}

/// Stopping notes (SPEC 14.4, 14.7, 14.12): every stop ends the recorder and queues the last chunks, then the
/// meeting summarizes at once when nothing waits for Whisper, or once its transcript catches up. Sleep keeps the
/// meeting resumable; Undo and Discard delete it.
extension MeetingCoordinator {
    func stop(reason: MeetingStopReason) async {
        if starting {
            if deferredStop == nil || reason == .quit { deferredStop = reason }
            return
        }
        if let stopTask { return await stopTask.value }
        guard let live else { return }
        live.stopping = true
        let task = Task {
            await stopRecording(live, reason: reason)
            stopTask = nil
        }
        stopTask = task
        await task.value
    }

    private func stopRecording(_ live: LiveMeeting, reason: MeetingStopReason) async {
        let id = live.id
        let now = Date()
        live.safetyTimer?.cancel()
        engineWake?.cancel()
        engineWake = nil
        if reason == .sleep { _ = live.safety.handle(.paused(at: now)) }
        for card in cardBook.ids({ kind in
            switch kind {
            case .callEnded, .callReturned, .stillTakingNotes, .consent: true
            default: false
            }
        }) {
            dismissCard(card)
        }
        let result = await live.recorder.stop()
        await live.drain?.value
        for task in live.tasks { task.cancel() }
        let title = model.live?.title ?? MeetingAppStart.genericTitle
        let app = model.live?.app
        let voicedMs = live.previouslyVoicedMs + result.voicedMs.values.reduce(0, +)
        let sleepPause = reason == .sleep
            ? SleptMeeting(id: id, source: live.source, startedAt: live.startedAt, safety: live.safety,
                           card: nil, title: title, app: app, voicedMs: voicedMs)
            : nil
        log.info("meeting stopped: \(reason.rawValue, privacy: .public), \(result.recordedMs, privacy: .public) ms, \(voicedMs, privacy: .public) ms voiced")

        let write: StopWrite = if reason == .gone { .gone }
            else if reason == .undo { .saved }
            else { await persistStop(live, recordedMs: result.recordedMs, stoppedAt: now) }
        if write == .retry {
            // Keep the row live for launch recovery if SQLite still can't accept writes at quit.
            if reason != .quit {
                show(MeetingPillNotice(symbol: "externaldrive.badge.exclamationmark", tone: .danger,
                                       message: "Notes stopped. \(AppIdentity.name) will retry saving the recording",
                                       problem: true, action: .openNotes, duration: 8))
                stoppedWrites[id] = Task {
                    await retryStop(live, recordedMs: result.recordedMs, voicedMs: voicedMs, stoppedAt: now,
                                    sleepPause: sleepPause)
                }
            }
        }

        self.live = nil
        model.live = nil
        model.liveMinutes = 0
        model.meter.levels = .silent
        if model.notice?.action == .keepGoing || model.notice?.id == live.captureNotice { model.notice = nil }
        updateTranscriberOptions()
        MainMenu.refreshNotes(live: false, chord: notetaker.activeShortcut)
        feed(.meetingStopped(at: Date()))
        if let problem = result.storageProblem, reason != .undo, reason != .gone {
            model.captureProblems[id] = problem
            let message: String = switch problem {
            case .syncFailed: "\(AppIdentity.name) couldn’t confirm that the meeting audio reached your disk"
            case .finalSizeFailed: "\(AppIdentity.name) couldn’t finish saving the meeting’s audio files"
            default: "Some meeting audio couldn’t be saved. Check the notes window"
            }
            show(MeetingPillNotice(symbol: "externaldrive.badge.exclamationmark", tone: .danger,
                                   message: message, problem: true, duration: 10))
        }

        if write == .gone { return meetingGone(id) }
        if reason == .undo { return await discard(id) }
        guard write == .saved else { return }
        if reason == .quit {
            model.touch(id)
            windows[id]?.meetingStopped()
        } else {
            stoppedMeetingSaved(id, voicedMs: voicedMs, stoppedAt: now, sleepPause: sleepPause)
        }
    }

    private func stoppedMeetingSaved(_ id: MeetingID, voicedMs: Int, stoppedAt: Date, sleepPause: SleptMeeting?) {
        model.touch(id)
        windows[id]?.meetingStopped()
        if let sleepPause, slept == nil, live == nil, !starting, !quitting {
            slept = sleepPause
            updateSleptCard()
        } else {
            finishAfterStop(id, voicedMs: voicedMs, stoppedAt: stoppedAt)
        }
    }

    private enum StopWrite { case saved, retry, gone }

    private func persistStop(_ live: LiveMeeting, recordedMs: Int, stoppedAt: Date) async -> StopWrite {
        guard let store, await live.pipeline.retryFinalWrites() else { return .retry }
        do {
            _ = try await store.modifyMeeting(live.id) { record in
                record.endedAt = stoppedAt
                record.recordedMs = max(record.recordedMs, recordedMs)
                record.state = .transcribing
            }
            return .saved
        } catch {
            if Self.isGone(error) { return .gone }
            log.error("meeting end not saved: \(MeetingPipeline.code(error), privacy: .public)")
            return .retry
        }
    }

    private func retryStop(_ live: LiveMeeting, recordedMs: Int, voicedMs: Int, stoppedAt: Date,
                           sleepPause: SleptMeeting?) async {
        let id = live.id
        var delay = Duration.milliseconds(250)
        while !Task.isCancelled, !quitting {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, !quitting else { return }
            switch await persistStop(live, recordedMs: recordedMs, stoppedAt: stoppedAt) {
            case .gone:
                return meetingGone(id)
            case .saved:
                stoppedWrites[id] = nil
                updateTranscriberOptions()
                stoppedMeetingSaved(id, voicedMs: voicedMs, stoppedAt: stoppedAt, sleepPause: sleepPause)
                return
            case .retry:
                delay = min(delay * 2, .seconds(30))
            }
        }
    }

    /// After the last chunks are queued: summarize now when nothing is pending, else at `caughtUp`. "Started by
    /// mistake?" shows at once when under 30 s was voiced, or when the transcript, complete within 2 minutes of
    /// Stop, has under 20 words. `voicedMs` is nil for a meeting whose voice was not measured (a resume that failed).
    func finishAfterStop(_ id: MeetingID, voicedMs: Int?, stoppedAt: Date) {
        guard let services else { return }
        Task {
            guard let pending = try? await services.transcriber.backlog(meetingID: id).chunks else {
                refreshBacklogs()
                return
            }
            let atStop = MeetingAppFinish.atStop(pendingChunks: pending)
            if atStop == .finishNow { finish(id) }
            refreshBacklogs()
            guard let voicedMs else { return }
            if MeetingSafety.isMistakenStart(voicedMs: voicedMs, words: nil) {
                showMistakenStart(id)
            } else if atStop == .finishNow {
                checkWords(id, voicedMs: voicedMs)
            } else {
                stoppedRecently[id] = (stoppedAt, voicedMs)
            }
        }
    }

    /// Done on the slept card, its countdown, or a new start: the slept meeting finishes as any stop does.
    func finishSlept(reoffer: Bool = false) {
        guard let slept else { return }
        self.slept = nil
        if let card = slept.card { dismissCard(card) }
        let now = Date()
        if reoffer, let app = slept.app, detector.isInCall(bundleID: app.bundleID) {
            feed(.reofferAfterSleep(bundleID: app.bundleID, at: now))
        }
        finishAfterStop(slept.id, voicedMs: nil, stoppedAt: now)
    }

    func updateSleptCard() {
        guard !macSleeping, let slept else { return }
        let ended = slept.app.map { !detector.isInCall(bundleID: $0.bundleID) } ?? false
        let kind = MeetingCardKind.sleptStopped(meetingTitle: slept.title, callEnded: ended)
        if let card = slept.card {
            if cardBook.kind(card) != kind {
                cardBook.add(card, kind)
                cards.update(MeetingCardState(id: card, kind: kind))
            }
        } else {
            self.slept?.card = showCard(kind, meeting: slept.id)
        }
    }

    /// Undo on the consent card and Discard on Started by mistake?: the row, its lines and the folder go.
    func discard(_ id: MeetingID) async {
        guard let store else { return }
        do {
            try await store.deleteMeeting(id)
        } catch {
            if !Self.isGone(error) {
                log.error("meeting not discarded: \(MeetingPipeline.code(error), privacy: .public)")
                show(MeetingPillNotice(symbol: "exclamationmark.triangle.fill", tone: .danger,
                                       message: "The meeting couldn’t be deleted. Try again", problem: true))
                model.touch(id)
                return
            }
        }
        meetingGone(id)
        model.touchList()
        log.info("meeting discarded")
    }

    // MARK: - Sleep and wake (SPEC 14.4)

    /// Sleep stops the meeting and keeps it resumable: its safety clocks wait in `slept` for Resume.
    func willSleep() {
        Task { await prepareForSleep() }
    }

    /// The power observer waits for this flush, up to its two-second acknowledgement deadline.
    func prepareForSleep() async {
        if !macSleeping {
            macSleeping = true
            feed(.sleep(at: Date()))
        }
        let pendingStart = startTask
        await stop(reason: .sleep)
        await pendingStart?.value
    }

    func didWake() {
        macSleeping = false
        feed(.wake(at: Date()))
        let monitor = callMonitor
        Task {
            let snapshot = await Task.detached(priority: .utility) { monitor.snapshotNow() }.value
            readSnapshot(snapshot)
            refreshPermissions()
            if let services { await services.transcriber.wake() }
        }
    }
}
