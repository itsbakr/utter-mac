import Foundation

/// When to offer to take notes, which app a meeting belongs to, and when its call seems over (SPEC 14.2, 14.4).
/// A pure value: the app feeds it what `CallMonitor` and `CallProbe` read, voice from the recorder, the user's
/// answers, meeting starts and stops, sleep and wake, settings, and a tick at `nextDeadline`; it answers with events
/// and never starts anything itself. Every input carries its time, and time never runs backwards inside it.
///
/// Offers come once per call. A call app is in a call while it holds the mic and plays sound together, a browser
/// while it holds the mic with a call sign on its page (read only while it can change an offer, a binding or an
/// end), and a call joined with the mic off is found by its sound. An app's next call is new after 120 s off the mic
/// (15 s after notes stopped; off the mic and the output for a call found with the mic off), after 30 s off the mic
/// and the output, or once its page or Zoom's meeting window shows another meeting. A meeting started with no app
/// binds an app that passes an offer test, a call that began around the start first; only a bound app can end a
/// call: rules A to D (`EndRule`).
public struct CallDetector: Sendable {
    // MARK: Types

    /// What Settings > Notetaker and setup allow (SPEC 14.2, 14.3).
    public struct Policy: Sendable, Equatable {
        /// "Offer to take notes when a call starts" (`offerWhenCallStarts`).
        public var offersOn: Bool
        /// Consent acknowledged, both sides verified, permissions granted (`MeetingAppStart.setupComplete`).
        public var setupComplete: Bool
        /// Setup was completed once (`MeetingAppStart.setupDoneBefore`). Offers need it or `setupComplete`; until
        /// then the one-time setup nudge shows instead. A permission lost after setup leaves the offers on, and Take
        /// notes then opens the setup card on that permission (SPEC 14.1).
        public var setupDoneBefore: Bool
        /// `setupNudgeShown`.
        public var nudgeShown: Bool
        /// Apps picked with "Never offer for {App}".
        public var neverOffer: Set<String>

        public init(offersOn: Bool = true, setupComplete: Bool = false, setupDoneBefore: Bool = false,
                    nudgeShown: Bool = false, neverOffer: Set<String> = []) {
            self.offersOn = offersOn
            self.setupComplete = setupComplete
            self.setupDoneBefore = setupDoneBefore
            self.nudgeShown = nudgeShown
            self.neverOffer = neverOffer
        }

        /// The policy from the settings; `setupComplete` comes from the live permission states as well.
        public init(settings: NotetakerSettings, setupComplete: Bool) {
            self.init(offersOn: settings.offerWhenCallStarts, setupComplete: setupComplete,
                      setupDoneBefore: MeetingAppStart.setupDoneBefore(settings), nudgeShown: settings.setupNudgeShown,
                      neverOffer: Set(settings.neverOfferBundleIDs))
        }

        /// Offers, rather than the setup nudge.
        var offers: Bool { setupComplete || setupDoneBefore }
    }

    /// The detection timings, in seconds (SPEC 14.2, 14.4).
    public struct Config: Sendable, Equatable {
        /// A call app on the mic and the output together, a browser on the mic with a call sign: this long,
        /// continuously, before an offer.
        public var callHold: TimeInterval
        /// Seconds of sound before a call joined with the mic off is offered.
        public var micOffHold: TimeInterval
        /// An unanswered offer or nudge goes after this long off the mic (the mic and the output for a mic-off
        /// offer).
        public var withdrawAfter: TimeInterval
        /// Off the mic this long, the app's next call is new.
        public var newCallAfter: TimeInterval
        /// The same after notes stopped.
        public var newCallAfterStop: TimeInterval
        /// Rule A: the bound app off the mic this long, and no voice on either track for `quietSilence`.
        public var quietOffMic: TimeInterval
        public var quietSilence: TimeInterval
        /// Rule B: off the mic and the output this long.
        public var closedAfter: TimeInterval
        /// Rule C: off the mic this long, and no voice on the Them track for `awayThemSilence`.
        public var awayOffMic: TimeInterval
        public var awayThemSilence: TimeInterval
        /// Rule D: gone readings this far apart, the newest at most `windowReadingMaxAge` old.
        public var windowGoneAfter: TimeInterval
        public var windowReadingMaxAge: TimeInterval
        /// Keep going: no Call ended card for this long.
        public var keepGoingSnooze: TimeInterval
        /// A browser on the mic with no call sign yet is read at once, then after this long, and twice as long after
        /// each read up to `pageProbeMaxInterval`.
        public var pageProbeInterval: TimeInterval
        /// A frontmost browser playing sound with the mic off is read this often, at most `soundProbeLimit` times
        /// per output run; Zoom's meeting window likewise.
        public var soundProbeInterval: TimeInterval
        public var soundProbeLimit: Int
        /// Zoom's meeting window is read this often while a Zoom-bound meeting records, and while it is checked for a
        /// new meeting (`newMeetingProbeLimit`).
        public var windowProbeInterval: TimeInterval
        /// And this often while Zoom holds the mic after a stop that came while rule D held.
        public var windowRecheckInterval: TimeInterval
        /// Off the mic and the output this long, the app's next call is new: a call plays the other side the whole
        /// time, even while the user is muted.
        public var newCallAfterIdle: TimeInterval
        /// The longest wait between two page reads in one mic run.
        public var pageProbeMaxInterval: TimeInterval
        /// Late binding: a call that began after the meeting started, or at most this long before it, is the
        /// meeting's call before any that was already going.
        public var recentCallLead: TimeInterval
        /// Late binding waits this long after the start before it binds a call that was already going, so a call
        /// joined right after the start wins.
        public var staleBindDelay: TimeInterval
        /// A bound call that began this long after notes started (an in-person meeting that took a call) shows Call
        /// ended? with no countdown (`callEndedCountsDown`).
        public var lateCallAfter: TimeInterval
        /// After a call was offered or answered, Zoom's meeting window is read at most this many times when its mic
        /// run ends, to see it gone, and in its next mic run, to see it back with people: another meeting, a new call.
        public var newMeetingProbeLimit: Int

        public init(callHold: TimeInterval = 3, micOffHold: TimeInterval = 10, withdrawAfter: TimeInterval = 4,
                    newCallAfter: TimeInterval = 120, newCallAfterStop: TimeInterval = 15, quietOffMic: TimeInterval = 4,
                    quietSilence: TimeInterval = 30, closedAfter: TimeInterval = 15, awayOffMic: TimeInterval = 300,
                    awayThemSilence: TimeInterval = 60, windowGoneAfter: TimeInterval = 8,
                    windowReadingMaxAge: TimeInterval = 10, keepGoingSnooze: TimeInterval = 600,
                    pageProbeInterval: TimeInterval = 5, soundProbeInterval: TimeInterval = 10, soundProbeLimit: Int = 6,
                    windowProbeInterval: TimeInterval = 5, windowRecheckInterval: TimeInterval = 10,
                    newCallAfterIdle: TimeInterval = 30, pageProbeMaxInterval: TimeInterval = 60,
                    recentCallLead: TimeInterval = 60, staleBindDelay: TimeInterval = 30, lateCallAfter: TimeInterval = 300,
                    newMeetingProbeLimit: Int = 3) {
            self.callHold = callHold
            self.micOffHold = micOffHold
            self.withdrawAfter = withdrawAfter
            self.newCallAfter = newCallAfter
            self.newCallAfterStop = newCallAfterStop
            self.quietOffMic = quietOffMic
            self.quietSilence = quietSilence
            self.closedAfter = closedAfter
            self.awayOffMic = awayOffMic
            self.awayThemSilence = awayThemSilence
            self.windowGoneAfter = windowGoneAfter
            self.windowReadingMaxAge = windowReadingMaxAge
            self.keepGoingSnooze = keepGoingSnooze
            self.pageProbeInterval = pageProbeInterval
            self.soundProbeInterval = soundProbeInterval
            self.soundProbeLimit = soundProbeLimit
            self.windowProbeInterval = windowProbeInterval
            self.windowRecheckInterval = windowRecheckInterval
            self.newCallAfterIdle = newCallAfterIdle
            self.pageProbeMaxInterval = pageProbeMaxInterval
            self.recentCallLead = recentCallLead
            self.staleBindDelay = staleBindDelay
            self.lateCallAfter = lateCallAfter
            self.newMeetingProbeLimit = newMeetingProbeLimit
        }
    }

    /// The user's answer to an offer or the setup nudge. Every answer but `expired` ends offers for that app in this
    /// call.
    public enum Answer: Sendable, Equatable {
        /// Take notes; `meetingStarted` follows (or `startFailed`).
        case took
        /// Not this call, or the card was dismissed.
        case notThisCall
        /// The offer's countdown ran out with no answer: not a decline (SPEC 14.2). It counts as a withdrawal, and
        /// the call is offered once more when the app's output starts after it (the other side is heard once the
        /// user is let in from a lobby) or at its next mic run.
        case expired
        /// Never offer for {App}; the policy update follows.
        case never
        /// Set up, on the nudge.
        case setUp
        /// Not now, or the nudge's countdown ran out.
        case notNow
    }

    /// Why a call seems over (SPEC 14.4): A quiet, B closed, C away, D window gone. The raw value is what the
    /// detection log records.
    public enum EndRule: String, Sendable, Equatable {
        /// The bound app off the mic 4 s and no voice on either track for 30 s.
        case quiet
        /// The bound app off the mic and the output 15 s.
        case closed
        /// The bound app off the mic 5 min and nothing voiced on the Them track for the last 60 s.
        case away
        /// Zoom's meeting window, once seen with people, gone 8 s, even with Zoom on the mic.
        case windowGone
    }

    public enum Input: Sendable, Equatable {
        /// The HAL process list (`CallMonitor`), with every running app's bundle ID and localized name.
        case snapshot(AudioProcessSnapshot, running: [String: String])
        /// The app in front; an app installed from a Chromium browser counts as that browser.
        case frontmost(bundleID: String?, at: Date)
        /// A `CallProbe.page(of:)` reading; nil readings are not fed.
        case page(BrowserPageInfo)
        /// A `CallProbe.meetingWindow(of:)` reading; nil readings are not fed.
        case callWindow(bundleID: String, present: Bool, people: Bool, at: Date)
        /// The recorder's VAD, per track: rule A counts voice on either track, rule C only voice on Them.
        case voiced(Track, at: Date)
        /// Notes started from any source; `bound` is the offered app for a detected start, else nil.
        case meetingStarted(bound: CallApp?, at: Date)
        /// Notes stopped, for any reason.
        case meetingStopped(at: Date)
        /// A start for the app (`bundleID`, nil for a start with none) that failed or was stopped before it began:
        /// the `meetingStarted` sent for it, if any, is undone (nothing counts as offered by it), and the app whose
        /// Take notes asked for it can be offered again in this call. Never for a start the start path refused.
        case startFailed(bundleID: String?, at: Date)
        case reofferAfterSleep(bundleID: String, at: Date)
        case answered(bundleID: String, Answer, at: Date)
        /// Keep going on the Call ended card.
        case keepGoing(at: Date)
        /// The Mac is going to sleep (`willSleepNotification`).
        case sleep(at: Date)
        /// The Mac woke (`didWakeNotification`): what the next snapshot finds off the mic or the output went off when
        /// the Mac slept.
        case wake(at: Date)
        case policy(Policy)
        /// Sent at `nextDeadline`.
        case tick(Date)
    }

    public enum Event: Sendable, Equatable {
        /// Read the app's page (`CallProbe.page(of:)`) and feed it back as `page`.
        case probe(bundleID: String)
        /// Read the app's meeting window (`CallProbe.meetingWindow(of:)`, the people count only when `needsPeople`)
        /// and feed it back as `callWindow`.
        case probeWindow(bundleID: String)
        /// Show Take notes?; `micOff` when the call was found by its sound with nothing of the app on the mic.
        case offer(CallApp, micOff: Bool)
        /// Show the one-time setup nudge.
        case nudge(CallApp)
        /// Remove the app's offer or nudge card.
        case withdraw(bundleID: String)
        /// The live meeting belongs to this app now.
        case bind(CallApp)
        /// Show Call ended? (with its countdown while `callEndedCountsDown`); the rule is for the log.
        case callEnded(CallApp, EndRule)
        /// No end rule holds any longer: remove the Call ended card, recording continues.
        case callBack(bundleID: String)
    }

    public struct Output: Sendable, Equatable {
        public var events: [Event]
        /// When to send the next `tick`; nil when nothing is waiting on time.
        public var nextDeadline: Date?

        public init(events: [Event] = [], nextDeadline: Date? = nil) {
            self.events = events
            self.nextDeadline = nextDeadline
        }
    }

    // MARK: State

    private let config: Config
    private var policy: Policy
    private var now = Date.distantPast
    private var running: [String: String] = [:]
    private var processes: [AudioProcessInfo] = []
    /// WebKit processes whose host is unknown, taken for their mic run by the first candidate whose page showed a
    /// call sign.
    private var claims: [Int32: String] = [:]
    /// avconferenced, kept by the FaceTime or Phone call a meeting was bound to while it runs audio, so the call never
    /// moves to the other app when FaceTime or Phone opens or quits during it.
    private var daemonClaims: [Int32: String] = [:]
    private var apps: [String: AppTrack] = [:]
    private var frontmost: String?
    private var meeting: MeetingTrack?
    private var nudgeSent = false
    /// Zoom held the mic at a stop that came while rule D held: its window seen again with people offers again.
    private var windowRecheck = false
    private var nextWindowRecheck: Date?
    /// When the Mac went to sleep, until it woke; then the time the next snapshot dates what it finds off to.
    private var sleptAt: Date?
    private var wokeFrom: Date?

    public init(policy: Policy, config: Config = .init()) {
        self.policy = policy
        self.config = config
    }

    // MARK: Queries

    /// Whether a meeting window reading for this app needs the people count, Zoom's video tile search and the costly
    /// part of a reading (`CallProbe.meetingWindow(of:)`): until a meeting bound to the app has seen people in its
    /// window, while its window is rechecked after a stop that came while rule D held, for the mic-off test, and when
    /// its window may be back with another meeting. Any other reading needs only whether the window is there.
    public func needsPeople(bundleID: String) -> Bool {
        guard MeetingAppCatalog.hasCallWindow(bundleID) else { return false }
        if let meeting, meeting.bound?.bundleID == bundleID { return !meeting.window.seenWithPeople }
        guard let app = apps[bundleID] else { return false }
        if windowRecheck, meeting == nil, app.onMic { return true }
        if !app.onMic, app.onSound, !app.windowSeen { return true }
        return app.onMic && app.meetingWindowGone
    }

    /// Whether the app is in a call as the end rules see it: on the mic, or on the output for a call found with the
    /// mic off. For the slept card: notes stopped at sleep with their call still going after the wake.
    public func isInCall(bundleID: String) -> Bool {
        guard let app = apps[bundleID] else { return false }
        return app.onMic || (app.micOffCall && app.onSound)
    }

    /// Whether Call ended? for the live meeting counts down to Stop (SPEC 14.4). False when the meeting bound a call
    /// that began more than `lateCallAfter` after notes started, as when an in-person meeting takes a call: the card
    /// then waits for an answer, so the end of that call never stops the notes on its own.
    public var callEndedCountsDown: Bool { !(meeting?.lateCall ?? false) }

    // MARK: Input

    public mutating func handle(_ input: Input) -> Output {
        var events: [Event] = []
        switch input {
        case let .snapshot(snapshot, running):
            guard sleptAt == nil else { break }
            advance(to: snapshot.at)
            self.running = running
            processes = snapshot.processes
            let onMic = Set(snapshot.processes.filter(\.isRunningInput).map(\.pid))
            let inAudio = Set(snapshot.processes.filter { $0.isRunningInput || $0.isRunningOutput }.map(\.pid))
            claims = claims.filter { onMic.contains($0.key) }
            daemonClaims = daemonClaims.filter { inAudio.contains($0.key) }
            attribute(offAt: wokeFrom)
            wokeFrom = nil
        case let .frontmost(bundleID, at):
            advance(to: at)
            bringToFront(bundleID.map { MeetingAppCatalog.browser(forInstalledApp: $0) ?? $0 })
        case let .page(page):
            advance(to: page.readAt)
            read(page)
        case let .callWindow(bundleID, present, people, at):
            advance(to: at)
            readWindow(of: bundleID, present: present, people: people, at: at)
        case let .voiced(track, at):
            advance(to: at)
            meeting?.heard(track, at: at)
        case let .meetingStarted(bound, at):
            advance(to: at)
            events = start(bound: bound)
        case let .meetingStopped(at):
            advance(to: at)
            stop()
        case let .startFailed(bundleID, at):
            advance(to: at)
            startFailed(bundleID)
        case let .reofferAfterSleep(bundleID, at):
            advance(to: at)
            if meeting == nil, isInCall(bundleID: bundleID) { rearmOffer(bundleID) }
        case let .answered(bundleID, answer, at):
            advance(to: at)
            answered(bundleID, answer)
        case let .keepGoing(at):
            advance(to: at)
            keepGoing()
        case let .sleep(at):
            advance(to: at)
            sleptAt = now
        case let .wake(at):
            advance(to: at)
            if let sleptAt { wokeFrom = sleptAt }
            sleptAt = nil
        case let .policy(policy):
            events = apply(policy)
        case let .tick(date):
            advance(to: date)
        }
        // Sleep advances the clock. Wait for the first wake snapshot before acting on audio that may have ended.
        if sleptAt != nil || wokeFrom != nil { return Output(events: events, nextDeadline: nil) }
        return settle(after: events)
    }

    private mutating func advance(to date: Date) {
        if date > now { now = date }
    }

    /// Mic and output per app from the last snapshot, starting and ending each app's runs at `now`; a run found
    /// ended after a wake ended when the Mac went to sleep (`offAt`).
    private mutating func attribute(offAt: Date? = nil) {
        var mic = Set<String>()
        var sound = Set<String>()
        // One iPhone call through the Mac, not a FaceTime call and a Phone call: avconferenced is Phone's while
        // callservicesd holds the mic in the same snapshot.
        let phoneCall = processes.contains { $0.isRunningInput && MeetingAppCatalog.isCallServices($0) }
        let boundCall = meeting?.bound.map(\.bundleID).flatMap { MeetingAppCatalog.usesConferenceDaemon($0) ? $0 : nil }
        for process in processes {
            var heldBy = MeetingAppCatalog.owners(of: process, running: running)
            if !heldBy.isEmpty, MeetingAppCatalog.isConferenceDaemon(process) {
                if let boundCall, process.isRunningInput || process.isRunningOutput { daemonClaims[process.pid] = boundCall }
                if let claim = daemonClaims[process.pid] {
                    heldBy = [claim]
                } else if phoneCall {
                    heldBy = [MeetingAppCatalog.phone]
                }
            } else if heldBy.count > 1, let claim = claims[process.pid], heldBy.contains(claim) {
                heldBy = [claim]
            }
            if process.isRunningInput { mic.formUnion(heldBy) }
            if process.isRunningOutput { sound.formUnion(heldBy) }
        }
        for id in Set(apps.keys).union(mic).union(sound) {
            var app = apps[id] ?? AppTrack(gap: config.newCallAfter)
            // The quiet stretch that ends now decides whether this is a new call.
            if app.call != .fresh || app.withdrawals > 0, app.quietLongEnough(at: now, idle: config.newCallAfterIdle) {
                app.newCall(gap: config.newCallAfter)
            }
            app.setMic(mic.contains(id), at: now, offAt: offAt)
            app.setSound(sound.contains(id), at: now, offAt: offAt)
            apps[id] = app
        }
    }

    /// The app in front. A browser that comes to the front with no call sign yet in its mic run is read again soon:
    /// switching to it is when a call tab comes in front.
    private mutating func bringToFront(_ id: String?) {
        guard id != frontmost else { return }
        frontmost = id
        guard let id, var app = apps[id], app.onMic, !app.signSeen else { return }
        app.restartPageProbes(after: config.pageProbeInterval)
        apps[id] = app
    }

    private mutating func read(_ page: BrowserPageInfo) {
        let id = page.bundleID
        guard var app = apps[id] else { return }
        let key = MeetingAppCatalog.meetingKey(page)
        if app.onMic {
            guard let since = app.micSince, page.readAt >= since else { return }
            // Another meeting than the one this call was offered or answered for: a new call.
            if let key, let known = app.meetingKey, key != known, app.offeredInCall {
                app.newCall(gap: config.newCallAfter)
            }
            guard !app.signSeen, MeetingAppCatalog.callSign(page) else {
                apps[id] = app
                return
            }
            app.signSeen = true
            app.nextPageProbe = nil
            if let key { app.meetingKey = key }
            apps[id] = app
            claimWebKit(for: id)
        } else if app.onSound {
            guard !app.strongSignSeen, let since = app.soundSince, page.readAt >= since,
                  MeetingAppCatalog.focusedStrongSign(page) else { return }
            app.strongSignSeen = true
            app.nextSoundProbe = nil
            if let key { app.meetingKey = key }
            apps[id] = app
        }
    }

    /// Unclaimed WebKit processes on the mic that `id` may own become its for their mic run; the other
    /// candidates leave the mic.
    private mutating func claimWebKit(for id: String) {
        var claimed = false
        for process in processes where process.isRunningInput && claims[process.pid] == nil {
            let owners = MeetingAppCatalog.owners(of: process, running: running)
            guard owners.count > 1, owners.contains(id) else { continue }
            claims[process.pid] = id
            claimed = true
        }
        if claimed { attribute() }
    }

    private mutating func readWindow(of id: String, present: Bool, people: Bool, at: Date) {
        if meeting?.bound?.bundleID == id, MeetingAppCatalog.hasCallWindow(id) {
            meeting?.window.read(present: present, people: people, at: at)
        }
        guard var app = apps[id] else { return }
        if !app.onMic, app.onSound, let since = app.soundSince, at >= since {
            app.windowSeen = present
            // A reading that skipped the people count (`needsPeople`) leaves what an earlier one saw.
            app.windowPeople = present && (people || app.windowPeople)
            if present { app.nextWindowCheck = nil }
        }
        if MeetingAppCatalog.hasCallWindow(id) {
            if !app.onMic, !present, let off = app.micOffSince, at >= off {
                app.meetingWindowGone = true
            } else if app.onMic, present, people, app.meetingWindowGone, let since = app.micSince, at >= since,
                      app.offeredInCall {
                // The last call's meeting window went after its mic run, and a window with people is back: another
                // meeting.
                app.newCall(gap: config.newCallAfter)
            }
        }
        if windowRecheck, meeting == nil, MeetingAppCatalog.hasCallWindow(id), app.onMic, present, people {
            // The window only looked gone, or a new meeting began.
            windowRecheck = false
            nextWindowRecheck = nil
            app.newCall(gap: config.newCallAfter)
        }
        apps[id] = app
    }

    private mutating func start(bound: CallApp?) -> [Event] {
        var events: [Event] = []
        for id in apps.keys.sorted() {
            guard var app = apps[id], case .open = app.call else { continue }
            // The bound app's own card goes too: a resume after sleep comes with no answer, and must not leave an
            // offer up for the call it records. After Take notes the answer came first and the card is closed.
            events.append(.withdraw(bundleID: id))
            app.call = .done
            apps[id] = app
        }
        windowRecheck = false
        nextWindowRecheck = nil
        var meeting = MeetingTrack(startedAt: now, startedWith: bound?.bundleID)
        if let bound {
            let app = apps[bound.bundleID]
            meeting.bind(bound, at: now, micOff: app?.offeredMicOff ?? false, onMic: app?.onMic ?? false, late: false)
        }
        self.meeting = meeting
        return events
    }

    private mutating func stop() {
        guard let meeting else { return }
        let boundID = meeting.bound?.bundleID
        let windowGone = boundID.map(MeetingAppCatalog.hasCallWindow) == true
            && (meeting.window.latched || meeting.window.goneHolds(at: now, config: config))
        for id in apps.keys.sorted() {
            guard var app = apps[id] else { continue }
            let isBound = id == boundID
            guard isBound || wasInCall(id, app, before: meeting.startedAt) else { continue }
            app.call = .done
            app.gap = config.newCallAfterStop
            app.micOffCall = isBound ? meeting.boundMicOff : !app.onMic
            app.expiredAt = nil
            // Its meeting window went before it left the mic: a window with people in its next mic run is another
            // meeting.
            if isBound, windowGone, !app.onMic { app.meetingWindowGone = true }
            apps[id] = app
        }
        if let boundID, windowGone, apps[boundID]?.onMic == true {
            windowRecheck = true
            nextWindowRecheck = nil
        }
        self.meeting = nil
    }

    /// At a stop, whether an app other than the bound one was in a call that began before the meeting, which then
    /// counts as offered: on the mic (with the output, for a call app), or only playing sound in a call it was seen
    /// in during this output run: a browser with a strong sign in its focused window, or Zoom with its meeting
    /// window seen with people. Other sound (a video, a voice message) is no call, so the app's next call is still
    /// offered. A call begun during the meeting is new, and is offered after the stop.
    private func wasInCall(_ id: String, _ app: AppTrack, before start: Date) -> Bool {
        guard Self.offerable(id), let began = callStart(id, app), began <= start else { return false }
        if app.onMic { return !MeetingAppCatalog.needsOutput(id) || app.onSound }
        if MeetingAppCatalog.isBrowser(id) { return app.strongSignSeen }
        return MeetingAppCatalog.hasCallWindow(id) && app.windowPeople
    }

    /// A start that never began: no meeting from it, and the app whose Take notes asked for it can be offered again.
    private mutating func startFailed(_ id: String?) {
        if let meeting, meeting.startedWith == id { self.meeting = nil }
        if let id { rearmOffer(id) }
    }

    private mutating func rearmOffer(_ id: String) {
        guard var app = apps[id], app.call == .done else { return }
        app.call = .fresh
        app.expiredAt = nil
        apps[id] = app
    }

    private mutating func answered(_ id: String, _ answer: Answer) {
        guard answer == .expired else {
            var app = apps[id] ?? AppTrack(gap: config.newCallAfter)
            app.call = .done
            app.expiredAt = nil
            apps[id] = app
            return
        }
        // A countdown that ran out is no decline: like a withdrawal, it allows one more offer in this call, which
        // waits for a new output or mic run (a lobby or a pre-join screen offers before the call).
        guard var app = apps[id], case .open = app.call else { return }
        app.withdrawals += 1
        if app.withdrawals >= 2 {
            app.call = .done
        } else {
            app.call = .fresh
            app.expiredAt = now
        }
        apps[id] = app
    }

    private mutating func keepGoing() {
        guard var meeting else { return }
        meeting.snoozeUntil = now.addingTimeInterval(config.keepGoingSnooze)
        meeting.cardShown = false
        let app = meeting.bound.flatMap { apps[$0.bundleID] }
        meeting.micSinceKeepGoing = app?.onMic ?? false
        meeting.activeSinceKeepGoing = app.map { $0.onMic || $0.onSound } ?? false
        meeting.window.rearm()
        self.meeting = meeting
    }

    private mutating func apply(_ new: Policy) -> [Event] {
        policy = new
        var events: [Event] = []
        for id in apps.keys.sorted() {
            guard var app = apps[id], case .open = app.call, !new.offersOn || new.neverOffer.contains(id) else { continue }
            events.append(.withdraw(bundleID: id))
            app.call = .done
            apps[id] = app
        }
        return events
    }

    // MARK: Decisions

    /// Runs the decisions until nothing more happens at `now`, so one input can withdraw, offer and probe at once.
    private mutating func settle(after early: [Event]) -> Output {
        var events = early
        var pass = Pass(now: now)
        for _ in 0..<8 {
            pass = Pass(now: now)
            withdrawOffers(&pass)
            if meeting != nil { followMeeting(&pass) } else { offer(&pass) }
            probe(&pass)
            events += pass.events
            if pass.events.isEmpty { break }
        }
        prune()
        return Output(events: events, nextDeadline: pass.next)
    }

    private mutating func withdrawOffers(_ pass: inout Pass) {
        for id in apps.keys.sorted() {
            guard var app = apps[id], case let .open(micOff) = app.call else { continue }
            let left: Date?
            if micOff {
                left = app.onMic || app.onSound ? nil : max(app.micOffSince ?? .distantPast, app.soundOffSince ?? .distantPast)
            } else {
                left = app.onMic ? nil : app.micOffSince ?? .distantPast
            }
            guard let left, pass.reached(left.addingTimeInterval(config.withdrawAfter)) else { continue }
            pass.events.append(.withdraw(bundleID: id))
            app.withdrawals += 1
            // The first withdraw in a call lets the app be offered once more.
            app.call = app.withdrawals >= 2 ? .done : .fresh
            apps[id] = app
        }
    }

    private mutating func offer(_ pass: inout Pass) {
        for id in apps.keys.sorted() {
            guard var app = apps[id], app.call == .fresh, allowsOffer(id), let micOff = offerTest(id, app, &pass),
                  rearmed(app, &pass) else { continue }
            let callApp = CallApp(bundleID: id, name: MeetingAppCatalog.name(for: id, running: running))
            if policy.offers {
                pass.events.append(.offer(callApp, micOff: micOff))
            } else {
                pass.events.append(.nudge(callApp))
                nudgeSent = true
            }
            app.call = .open(micOff: micOff)
            app.offeredMicOff = micOff
            app.micOffCall = micOff
            app.expiredAt = nil
            apps[id] = app
        }
    }

    /// After an offer ran out unanswered, the call is offered again only once an output run or a mic run that began
    /// after it has lasted `callHold`.
    private func rearmed(_ app: AppTrack, _ pass: inout Pass) -> Bool {
        guard let expiredAt = app.expiredAt else { return true }
        let runs = [app.onSound ? app.soundSince : nil, app.onMic ? app.micSince : nil].compactMap { $0 }
        guard let run = runs.filter({ $0 >= expiredAt }).min() else { return false }
        return pass.reached(run.addingTimeInterval(config.callHold))
    }

    /// Late binding, then the end rules of the bound app (SPEC 14.4).
    private mutating func followMeeting(_ pass: inout Pass) {
        guard var meeting else { return }
        if meeting.bound == nil, let found = lateBinding(meeting, &pass) {
            let late = found.began > meeting.startedAt.addingTimeInterval(config.lateCallAfter)
            meeting.bind(found.app, at: now, micOff: found.micOff, onMic: apps[found.app.bundleID]?.onMic ?? false,
                         late: late)
            pass.events.append(.bind(found.app))
        }
        guard let bound = meeting.bound else {
            self.meeting = meeting
            return
        }
        let app = apps[bound.bundleID] ?? AppTrack(gap: config.newCallAfter)
        if app.onMic {
            meeting.boundMicSeen = true
            meeting.micSinceKeepGoing = true
        }
        if app.onMic || app.onSound { meeting.activeSinceKeepGoing = true }
        let snoozed = meeting.snoozeUntil.map { !pass.reached($0) } ?? false
        let hasWindow = MeetingAppCatalog.hasCallWindow(bound.bundleID)
        if hasWindow, !snoozed, !meeting.window.latched, meeting.window.goneHolds(at: now, config: config) {
            meeting.window.latched = true
        }
        let rule = holdingRule(meeting, app, &pass)
        if meeting.cardShown {
            if rule == nil {
                pass.events.append(.callBack(bundleID: bound.bundleID))
                meeting.cardShown = false
            }
        } else if let rule, !snoozed {
            pass.events.append(.callEnded(bound, rule))
            meeting.cardShown = true
        }
        if hasWindow, meeting.nextWindowProbe.map({ pass.reached($0) }) ?? true {
            pass.events.append(.probeWindow(bundleID: bound.bundleID))
            meeting.nextWindowProbe = now.addingTimeInterval(config.windowProbeInterval)
        }
        self.meeting = meeting
    }

    /// The app a meeting started with none binds (SPEC 14.2), of those that pass an offer test: a call that began
    /// after the start or at most `recentCallLead` before it, the frontmost first; else, from `staleBindDelay` after
    /// the start, a call that was already going, the frontmost first. Bundle ID order breaks ties. Returns the app,
    /// whether its test was a mic-off one, and when its call began.
    private func lateBinding(_ meeting: MeetingTrack, _ pass: inout Pass) -> (app: CallApp, micOff: Bool, began: Date)? {
        var best: (rank: Int, id: String, micOff: Bool, began: Date)?
        for id in apps.keys.sorted() where Self.offerable(id) {
            guard let app = apps[id], let micOff = offerTest(id, app, &pass), let began = callStart(id, app) else { continue }
            let recent = began >= meeting.startedAt.addingTimeInterval(-config.recentCallLead)
            let rank = (recent ? 0 : 2) + (frontmost == id ? 0 : 1)
            if best.map({ rank < $0.rank }) ?? true { best = (rank, id, micOff, began) }
        }
        guard let best else { return nil }
        if best.rank >= 2, !pass.reached(meeting.startedAt.addingTimeInterval(config.staleBindDelay)) { return nil }
        let app = CallApp(bundleID: best.id, name: MeetingAppCatalog.name(for: best.id, running: running))
        return (app, best.micOff, best.began)
    }

    /// The first of D, B, C and A that holds, for the event and the log. Times count from the binding (or the
    /// start), never earlier; after Keep going, A and B wait until the app was on the mic or the output again.
    private func holdingRule(_ meeting: MeetingTrack, _ app: AppTrack, _ pass: inout Pass) -> EndRule? {
        let since = meeting.boundAt ?? meeting.startedAt
        let micOff = max(app.micOffSince ?? since, since)
        let back = meeting.activeSinceKeepGoing
        let closed = back && !app.onMic && !app.onSound
            && pass.reached(max(micOff, app.soundOffSince ?? since, since).addingTimeInterval(config.closedAfter))
        let themQuiet = max(meeting.lastThemVoiced ?? since, since)
        let away = meeting.boundMicSeen && meeting.micSinceKeepGoing && !app.onMic
            && pass.reached(max(micOff.addingTimeInterval(config.awayOffMic), themQuiet.addingTimeInterval(config.awayThemSilence)))
        let quiet = max(meeting.lastVoiced ?? since, since)
        let silent = back && meeting.boundMicSeen && !app.onMic
            && pass.reached(max(micOff.addingTimeInterval(config.quietOffMic), quiet.addingTimeInterval(config.quietSilence)))
        if meeting.window.latched { return .windowGone }
        if closed { return .closed }
        if away { return .away }
        if silent { return .quiet }
        return nil
    }

    /// The offer tests (SPEC 14.2); `micOff` for the two found by sound. Late binding uses them too.
    private func offerTest(_ id: String, _ app: AppTrack, _ pass: inout Pass) -> Bool? {
        if MeetingAppCatalog.isBrowser(id) {
            if app.onMic {
                guard app.signSeen, let since = app.micSince, pass.reached(since.addingTimeInterval(config.callHold)) else { return nil }
                return false
            }
            guard app.onSound, frontmost == id, app.strongSignSeen, app.soundAfterMicRun, let since = app.soundSince,
                  pass.reached(since.addingTimeInterval(config.micOffHold)) else { return nil }
            return true
        }
        guard MeetingAppCatalog.isCallApp(id) else { return nil }
        if app.onMic {
            // A call plays the other side the whole time; the mic alone is a voice message, a clip or a mic test.
            guard !MeetingAppCatalog.needsOutput(id) || app.onSound, let since = callStart(id, app),
                  pass.reached(since.addingTimeInterval(config.callHold)) else { return nil }
            return false
        }
        guard MeetingAppCatalog.hasCallWindow(id), app.onSound, app.windowSeen, app.soundAfterMicRun,
              let since = app.soundSince, pass.reached(since.addingTimeInterval(config.micOffHold)) else { return nil }
        return true
    }

    /// When the app's current call began as its offer test sees it: the mic run (joined by the output, for a call
    /// app), else the output run. Nil while it is on neither.
    private func callStart(_ id: String, _ app: AppTrack) -> Date? {
        if app.onMic {
            if MeetingAppCatalog.needsOutput(id), app.onSound, let mic = app.micSince, let sound = app.soundSince {
                return max(mic, sound)
            }
            return app.micSince
        }
        return app.onSound ? app.soundSince : nil
    }

    /// Accessibility reads, only while their answer can change an offer, a binding or an end.
    private mutating func probe(_ pass: inout Pass) {
        var windowReads = Set<String>()
        for id in apps.keys.sorted() {
            guard var app = apps[id] else { continue }
            let useful = meeting.map { $0.bound == nil } ?? (app.call == .fresh && allowsOffer(id))
            // A call that was offered or answered can be followed by another meeting in the same app: a new call.
            let nextMeeting = meeting == nil && app.call == .done && allowsOffer(id)
            let browser = MeetingAppCatalog.isBrowser(id)
            let hasWindow = MeetingAppCatalog.hasCallWindow(id)
            // A browser on the mic with no call sign yet, backing off; one whose call was done, once per mic run.
            if browser, app.onMic, !app.signSeen, useful || (nextMeeting && app.meetingKey != nil && app.pageProbes == 0) {
                if app.nextPageProbe.map({ pass.reached($0) }) ?? true {
                    pass.events.append(.probe(bundleID: id))
                    app.pageProbes += 1
                    app.lastPageProbe = now
                    app.nextPageProbe = now.addingTimeInterval(pageProbeDelay(after: app.pageProbes))
                }
            } else {
                app.nextPageProbe = nil
            }
            if useful, browser, frontmost == id, app.onSound, !app.onMic, !app.strongSignSeen, app.soundAfterMicRun,
               app.soundProbes < config.soundProbeLimit {
                if app.nextSoundProbe.map({ pass.reached($0) }) ?? true {
                    pass.events.append(.probe(bundleID: id))
                    app.soundProbes += 1
                    app.nextSoundProbe = now.addingTimeInterval(config.soundProbeInterval)
                }
            } else {
                app.nextSoundProbe = nil
            }
            if useful, hasWindow, app.onSound, !app.onMic, !app.windowSeen, app.soundAfterMicRun,
               app.windowChecks < config.soundProbeLimit {
                if app.nextWindowCheck.map({ pass.reached($0) }) ?? true {
                    pass.events.append(.probeWindow(bundleID: id))
                    windowReads.insert(id)
                    app.windowChecks += 1
                    app.nextWindowCheck = now.addingTimeInterval(config.soundProbeInterval)
                }
            } else {
                app.nextWindowCheck = nil
            }
            // Zoom whose call was done: its meeting window gone after the mic run, then back with people in the next.
            let windowWanted = app.onMic ? app.meetingWindowGone : (!app.meetingWindowGone && app.micOffSince != nil)
            if nextMeeting, hasWindow, windowWanted, app.newMeetingChecks < config.newMeetingProbeLimit {
                if !windowReads.contains(id), app.nextNewMeetingCheck.map({ pass.reached($0) }) ?? true {
                    pass.events.append(.probeWindow(bundleID: id))
                    windowReads.insert(id)
                    app.newMeetingChecks += 1
                    app.nextNewMeetingCheck = now.addingTimeInterval(config.windowProbeInterval)
                }
            } else {
                app.nextNewMeetingCheck = nil
            }
            apps[id] = app
        }
        guard windowRecheck else { return }
        guard let zoom = apps.keys.sorted().first(where: MeetingAppCatalog.hasCallWindow), apps[zoom]?.onMic == true else {
            windowRecheck = false
            nextWindowRecheck = nil
            return
        }
        guard meeting == nil, allowsOffer(zoom) else {
            nextWindowRecheck = nil
            return
        }
        if nextWindowRecheck.map({ pass.reached($0) }) ?? true {
            if !windowReads.contains(zoom) { pass.events.append(.probeWindow(bundleID: zoom)) }
            nextWindowRecheck = now.addingTimeInterval(config.windowRecheckInterval)
        }
    }

    /// The wait after the `reads`-th page read of a mic run: `pageProbeInterval`, doubling, at most
    /// `pageProbeMaxInterval` (5, 10, 20 and 40 s, then every 60 s).
    private func pageProbeDelay(after reads: Int) -> TimeInterval {
        let doublings = min(max(0, reads - 1), 16)
        return min(config.pageProbeInterval * Double(1 << doublings), config.pageProbeMaxInterval)
    }

    /// Settings allow an offer for the app, or the one-time nudge while setup is incomplete.
    private func allowsOffer(_ id: String) -> Bool {
        policy.offersOn && !policy.neverOffer.contains(id) && (policy.offers || (!policy.nudgeShown && !nudgeSent))
    }

    private static func offerable(_ id: String) -> Bool {
        MeetingAppCatalog.isCallApp(id) || MeetingAppCatalog.isBrowser(id)
    }

    /// Forgets apps with nothing left to remember: idle, and no call in progress.
    private mutating func prune() {
        let bound = meeting?.bound?.bundleID
        apps = apps.filter { id, app in
            app.onMic || app.onSound || app.call != .fresh || app.withdrawals > 0 || id == bound
        }
    }
}

// MARK: - Tracks

/// One app's mic and output runs, probes and offers in its current call.
private struct AppTrack: Sendable, Equatable {
    enum Call: Sendable, Equatable {
        /// No offer yet in this call (or one more after a first withdraw or expiry).
        case fresh
        /// An offer or the nudge shows.
        case open(micOff: Bool)
        /// Offered, answered or suppressed: nothing until a new call.
        case done
    }

    var onMic = false
    var onSound = false
    var micSince: Date?
    var micOffSince: Date?
    var soundSince: Date?
    var soundOffSince: Date?

    /// A call sign seen in this mic run, and the page reads made in it while none was.
    var signSeen = false
    var pageProbes = 0
    var lastPageProbe: Date?
    var nextPageProbe: Date?
    /// The mic-off test: a strong sign in the focused window in this output run, the reads made in it.
    var strongSignSeen = false
    var soundProbes = 0
    var nextSoundProbe: Date?
    /// Zoom with the mic off: the latest meeting window reading of this output run said present, and one said
    /// present with people since the window was last seen gone.
    var windowSeen = false
    var windowPeople = false
    var windowChecks = 0
    var nextWindowCheck: Date?
    /// Zoom: its meeting window was seen gone after its last mic run ended, and the reads made for another meeting
    /// since the mic last went on or off.
    var meetingWindowGone = false
    var newMeetingChecks = 0
    var nextNewMeetingCheck: Date?
    /// A hash of the meeting the last strong sign of this call showed (`MeetingAppCatalog.meetingKey`).
    var meetingKey: Int?

    var call: Call = .fresh
    var withdrawals = 0
    /// The offer of this call ran out at this time; the next waits for a new run.
    var expiredAt: Date?
    /// Off the mic this long (off both for a call found with the mic off), the next call is new.
    var gap: TimeInterval
    var micOffCall = false
    var offeredMicOff = false

    init(gap: TimeInterval) {
        self.gap = gap
    }

    /// Offered or answered in this call, with no offer showing now.
    var offeredInCall: Bool {
        call == .done || (call == .fresh && withdrawals > 0)
    }

    /// Since when the app has been quiet for its call: off the mic, or off the mic and the output for a call found
    /// with the mic off. Nil while it is not.
    var quietSince: Date? {
        if onMic { return nil }
        if micOffCall {
            if onSound { return nil }
            return max(micOffSince ?? .distantPast, soundOffSince ?? .distantPast)
        }
        return micOffSince ?? .distantPast
    }

    /// Whether the quiet stretch so far makes the next call new: `quietSince` at least `gap` ago, or off the mic and
    /// the output at least `idle`.
    func quietLongEnough(at date: Date, idle: TimeInterval) -> Bool {
        if let quiet = quietSince, date >= quiet.addingTimeInterval(gap) { return true }
        guard !onMic, !onSound else { return false }
        return date >= max(micOffSince ?? .distantPast, soundOffSince ?? .distantPast).addingTimeInterval(idle)
    }

    /// The sound of this output run began once the last mic run had ended, so it is no leftover of a call that was
    /// on the mic (a mic-off call needs that).
    var soundAfterMicRun: Bool {
        guard let sound = soundSince, let micOff = micOffSince else { return true }
        return sound >= micOff
    }

    mutating func newCall(gap: TimeInterval) {
        call = .fresh
        withdrawals = 0
        expiredAt = nil
        self.gap = gap
        micOffCall = false
        offeredMicOff = false
        meetingKey = nil
        meetingWindowGone = false
    }

    /// A mic run starts or ends at `date`; one found ended after a wake ended at `offAt`, never before it began.
    mutating func setMic(_ on: Bool, at date: Date, offAt: Date? = nil) {
        guard on != onMic else { return }
        onMic = on
        if on {
            micSince = date
            micOffSince = nil
        } else {
            micOffSince = max(offAt ?? date, micSince ?? .distantPast)
            micSince = nil
            meetingWindowGone = false
        }
        signSeen = false
        pageProbes = 0
        lastPageProbe = nil
        nextPageProbe = nil
        newMeetingChecks = 0
        nextNewMeetingCheck = nil
    }

    mutating func setSound(_ on: Bool, at date: Date, offAt: Date? = nil) {
        guard on != onSound else { return }
        onSound = on
        if on {
            soundSince = date
            soundOffSince = nil
        } else {
            soundOffSince = max(offAt ?? date, soundSince ?? .distantPast)
            soundSince = nil
        }
        strongSignSeen = false
        soundProbes = 0
        nextSoundProbe = nil
        windowSeen = false
        windowPeople = false
        windowChecks = 0
        nextWindowCheck = nil
    }

    /// The page reads of this mic run start over from the shortest wait, counted from the last read.
    mutating func restartPageProbes(after interval: TimeInterval) {
        guard pageProbes > 1, let last = lastPageProbe else { return }
        pageProbes = 1
        nextPageProbe = last.addingTimeInterval(interval)
    }
}

/// The live meeting as the end rules see it.
private struct MeetingTrack: Sendable, Equatable {
    var startedAt: Date
    /// The app `meetingStarted` named, nil for a start with none.
    var startedWith: String?
    var bound: CallApp?
    var boundAt: Date?
    /// Bound by a mic-off test or a mic-off offer: its next call needs it off the mic and the output.
    var boundMicOff = false
    /// The bound app held the mic during this meeting; rules A and C need it.
    var boundMicSeen = false
    /// The bound call began long after the start (`Config.lateCallAfter`): Call ended? has no countdown.
    var lateCall = false
    var lastVoiced: Date?
    var lastThemVoiced: Date?
    var window = WindowTrack()
    var nextWindowProbe: Date?
    var snoozeUntil: Date?
    /// After Keep going, rule C waits until the app was back on the mic, and rules A and B until it was on the mic
    /// or the output.
    var micSinceKeepGoing = true
    var activeSinceKeepGoing = true
    var cardShown = false

    init(startedAt: Date, startedWith: String?) {
        self.startedAt = startedAt
        self.startedWith = startedWith
    }

    mutating func bind(_ app: CallApp, at date: Date, micOff: Bool, onMic: Bool, late: Bool) {
        bound = app
        boundAt = date
        boundMicOff = micOff
        boundMicSeen = onMic
        lateCall = late
        nextWindowProbe = nil
    }

    mutating func heard(_ track: Track, at date: Date) {
        lastVoiced = max(lastVoiced ?? date, date)
        if track == .them { lastThemVoiced = max(lastThemVoiced ?? date, date) }
    }
}

/// Rule D's readings of the bound app's meeting window.
private struct WindowTrack: Sendable, Equatable {
    var lastReadingAt: Date?
    var seenWithPeople = false
    /// Seen present since Keep going (true until the first Keep going).
    var armed = true
    var firstGoneAt: Date?
    var lastGoneAt: Date?
    /// Rule D held, and no present reading came since.
    var latched = false

    mutating func read(present: Bool, people: Bool, at date: Date) {
        if let lastReadingAt, date < lastReadingAt { return }
        lastReadingAt = date
        if present {
            if people { seenWithPeople = true }
            armed = true
            firstGoneAt = nil
            lastGoneAt = nil
            latched = false
        } else {
            if firstGoneAt == nil { firstGoneAt = date }
            lastGoneAt = date
        }
    }

    /// Gone readings at least `windowGoneAfter` apart with no present reading between, the newest fresh.
    func goneHolds(at now: Date, config: CallDetector.Config) -> Bool {
        guard armed, seenWithPeople, let first = firstGoneAt, let last = lastGoneAt else { return false }
        return last >= first.addingTimeInterval(config.windowGoneAfter) && now <= last.addingTimeInterval(config.windowReadingMaxAge)
    }

    /// Keep going: the gone readings so far no longer count, and the window must be seen again.
    mutating func rearm() {
        armed = false
        firstGoneAt = nil
        lastGoneAt = nil
        latched = false
    }
}

/// One run of the decisions at `now`: the events it made and the earliest future time it waited on.
private struct Pass {
    let now: Date
    var events: [CallDetector.Event] = []
    var next: Date?

    init(now: Date) {
        self.now = now
    }

    /// Whether `date` has come; a later date is remembered as a candidate for the next deadline.
    mutating func reached(_ date: Date) -> Bool {
        if now >= date { return true }
        if next.map({ date < $0 }) ?? true { next = date }
        return false
    }
}
