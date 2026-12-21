import AppKit
import UtterCore
import UtterUI

/// Call detection and the safety stops (SPEC 14.2, 14.4): `CallDetector` and `MeetingSafety` are plain values on
/// the main actor. The detector hears every `CallMonitor` snapshot with the running apps and their names, the app
/// in front, voice from the recording at most once a second per track, page and meeting window reads for its
/// `probe` and `probeWindow` events (a nil read is dropped, and an app has at most one read in flight), the
/// user's answers, meeting starts and stops, the policy on every settings or permission change, and a tick at
/// each `nextDeadline`. The permissions are read again whenever a process starts using the mic or the output, since
/// every offer begins there. The detection log carries bundle IDs, counts and end rules, never process names, page
/// text or window titles (SPEC 14.18).
extension MeetingCoordinator {
    func startDetection() {
        callMonitor.start()
        let snapshots = callMonitor.snapshots
        tasks.append(Task { [weak self] in
            for await snapshot in snapshots {
                guard let self else { return }
                self.readSnapshot(snapshot)
            }
        })
        feed(.frontmost(bundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier, at: Date()))
        updatePolicy()
    }

    func readSnapshot(_ snapshot: AudioProcessSnapshot) {
        guard lastSnapshot.map({ $0.at <= snapshot.at }) ?? true else { return }
        let audioStarted = MeetingAppDetection.audioStarted(previous: lastSnapshot, current: snapshot)
        lastSnapshot = snapshot
        if audioStarted { refreshPermissions() }
        feed(.snapshot(snapshot, running: Self.runningApps()))
        updateSleptCard()
    }

    /// Bundle ID to localized name for every running app ("" when it has none).
    static func runningApps() -> [String: String] {
        var running: [String: String] = [:]
        for app in NSWorkspace.shared.runningApplications {
            guard let id = app.bundleIdentifier else { continue }
            running[id] = app.localizedName ?? ""
        }
        return running
    }

    /// The app in front, sleep and wake.
    func observeWorkspace() {
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(center.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                     object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let bundleID = app?.bundleIdentifier
            MainActor.assumeIsolated { self?.feed(.frontmost(bundleID: bundleID, at: Date())) }
        })
        let watchesPower = sleepMonitor.start(
            onSleep: { [weak self] in await self?.prepareForSleep() },
            onWake: { [weak self] in self?.didWake() }
        )
        if !watchesPower {
            workspaceObservers.append(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil,
                                                         queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.willSleep() }
            })
            workspaceObservers.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil,
                                                         queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.didWake() }
            })
            log.error("system sleep acknowledgement unavailable")
        }
    }

    /// One input to the detector, then its events and the next tick.
    func feed(_ input: CallDetector.Input) {
        let output = detector.handle(input)
        for event in output.events { detectorEvent(event) }
        scheduleDetectorTick(output.nextDeadline)
    }

    /// The policy from the settings and the live permissions, sent when it changed.
    func updatePolicy() {
        let policy = CallDetector.Policy(settings: notetaker, setupComplete: model.setupComplete(notetaker))
        guard policy != lastPolicy else { return }
        lastPolicy = policy
        feed(.policy(policy))
    }

    private func scheduleDetectorTick(_ deadline: Date?) {
        detectorTimer?.cancel()
        detectorTimer = nil
        guard let deadline else { return }
        detectorTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
            guard !Task.isCancelled, let self else { return }
            self.detectorTimer = nil
            self.feed(.tick(Date()))
        }
    }

    private func detectorEvent(_ event: CallDetector.Event) {
        switch event {
        case .probe(let bundleID):
            readPage(bundleID)
        case .probeWindow(let bundleID):
            readMeetingWindow(bundleID)
        case .offer(let app, let micOff):
            let line = MeetingAppDetection.offerLog(app, micOff: micOff, snapshot: lastSnapshot)
            detectLog.info("\(line, privacy: .public)")
            showCard(.offer(app, micOff: micOff))
        case .nudge(let app):
            detectLog.info("setup nudge: \(app.bundleID, privacy: .public)")
            showCard(.setupNudge(app))
            settingsStore.settings.notetaker.setupNudgeShown = true
        case .withdraw(let bundleID):
            let ids = cardBook.offers(for: bundleID)
            if !ids.isEmpty { detectLog.info("offer withdrawn: \(bundleID, privacy: .public)") }
            for id in ids { dismissCard(id) }
        case .bind(let app):
            detectLog.info("meeting bound: \(app.bundleID, privacy: .public)")
            bind(app)
        case .callEnded(let app, let rule):
            detectLog.info("call ended: \(app.bundleID, privacy: .public), rule \(rule.rawValue, privacy: .public)")
            guard let live, !live.stopping else { return }
            let kind = MeetingCardKind.callEnded(app, countsDown: detector.callEndedCountsDown)
            // Back in {App} asked about the same call: it asks again as Call ended?.
            if let returned = cardBook.returned(for: app.bundleID).first {
                replaceCard(returned, with: kind)
                return
            }
            guard !cardBook.hasCallEnded else { return }
            showCard(kind)
        case .callBack(let bundleID):
            let plan = cardBook.callBack(bundleID, visible: cards.visible?.id)
            if !plan.isEmpty { detectLog.info("call back: \(bundleID, privacy: .public)") }
            for step in plan {
                switch step {
                case .ask(let id, let app): replaceCard(id, with: .callReturned(app))
                case .close(let id): dismissCard(id)
                }
            }
        }
    }

    /// The live meeting belongs to `app` now: its row, and the automatic title while it is still "Meeting".
    private func bind(_ app: CallApp) {
        guard let live, !live.stopping, let store else { return }
        let id = live.id
        model.live?.app = app
        Task {
            do {
                let record = try await store.modifyMeeting(id) { record in
                    record.app = app
                    if let title = MeetingAppStart.titleAfterBinding(app, current: record.title,
                                                                     source: record.titleSource) {
                        record.title = title
                    }
                }
                if model.live?.id == id { model.live?.title = record.title }
                model.touch(id)
            } catch {
                if Self.isGone(error), self.live === live { await stop(reason: .gone) }
            }
        }
    }

    // MARK: - Probes

    private func readPage(_ bundleID: String) {
        guard probes.begin(bundleID) else { return }
        let probe = callProbe
        Task { [weak self] in
            let page = await probe.page(of: bundleID)
            guard let self else { return }
            self.probes.end(bundleID)
            if let page { self.feed(.page(page)) }
        }
    }

    private func readMeetingWindow(_ bundleID: String) {
        guard probes.begin(bundleID) else { return }
        let probe = callProbe
        let at = Date()
        // The tile search is the costly part: only while the people it finds can change something.
        let people = detector.needsPeople(bundleID: bundleID)
        // Meeting windows are remembered for one meeting at a time.
        let recording = live
        Task { [weak self] in
            let reading = await probe.meetingWindow(of: bundleID, people: people, meeting: recording?.id)
            guard let self else { return }
            self.probes.end(bundleID)
            if let reading, self.live === recording {
                self.feed(.callWindow(bundleID: bundleID, present: reading.present, people: reading.people, at: at))
            }
        }
    }

    // MARK: - Safety stops (SPEC 14.4)

    /// One input to the live meeting's safety stops, then their events and the next tick.
    func handleSafety(_ input: MeetingSafety.Input) {
        guard let live, !live.stopping else { return }
        let output = live.safety.handle(input)
        for event in output.events { safetyEvent(event, live: live) }
        scheduleSafetyTick(output.nextDeadline, live: live)
    }

    private func scheduleSafetyTick(_ deadline: Date?, live: LiveMeeting) {
        live.safetyTimer?.cancel()
        live.safetyTimer = nil
        guard let deadline else { return }
        live.safetyTimer = Task { [weak self, weak live] in
            try? await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
            guard !Task.isCancelled, let self, let live, self.live === live else { return }
            live.safetyTimer = nil
            self.handleSafety(.tick(Date()))
        }
    }

    private func safetyEvent(_ event: MeetingSafety.Event, live: LiveMeeting) {
        switch event {
        case .capWarning(let minutes):
            model.live?.capWarningMinutes = minutes
            show(MeetingPillNotice(symbol: "timer", tone: .warn, message: "Notes stop in \(minutes) min: click to keep going",
                                   action: .keepGoing, duration: 10))
            model.touch(live.id)
            log.info("meeting cap warning: \(minutes, privacy: .public) min")
        case .capReached:
            Task {
                guard self.live === live else { return }
                await stop(reason: .cap)
            }
        case .stillTakingNotes(let minutes):
            guard live.silenceCard == nil else { return }
            live.silenceCard = showCard(.stillTakingNotes(silentMinutes: minutes))
        }
    }
}
