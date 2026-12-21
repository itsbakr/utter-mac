import Foundation

/// The stops that need no call app (SPEC 14.4): the length cap with its warning, and the long silence. Any
/// meeting has them, a manual one too. Times count recorded time: a pause stops the clock, so a paused meeting
/// never reaches its cap or its silence limit. A pure value like `CallDetector`: inputs carry their time, and the
/// app sends a tick at `nextDeadline`.
public struct MeetingSafety: Sendable {
    public struct Config: Sendable, Equatable {
        /// `lengthCapMinutes` of recorded time.
        public var lengthCap: TimeInterval
        /// The banner and pill notice come this long before the cap.
        public var capWarningLead: TimeInterval = 300
        /// Keep going on the cap warning adds this much.
        public var capExtension: TimeInterval = 3_600
        /// `stopAfterSilenceMinutes` without voice on either track.
        public var silenceLimit: TimeInterval
        /// Keep going on Still taking notes?: no such card again for this long.
        public var snooze: TimeInterval = 600

        public init(settings: NotetakerSettings) {
            lengthCap = TimeInterval(max(1, settings.lengthCapMinutes)) * 60
            silenceLimit = TimeInterval(max(1, settings.stopAfterSilenceMinutes)) * 60
        }

        public init(lengthCap: TimeInterval, silenceLimit: TimeInterval, capWarningLead: TimeInterval = 300,
                    capExtension: TimeInterval = 3_600, snooze: TimeInterval = 600) {
            self.lengthCap = lengthCap
            self.silenceLimit = silenceLimit
            self.capWarningLead = capWarningLead
            self.capExtension = capExtension
            self.snooze = snooze
        }
    }

    public enum Input: Sendable, Equatable {
        /// Recording began: the clocks start at zero.
        case started(at: Date)
        /// Voice on either track.
        case voiced(at: Date)
        case paused(at: Date)
        case resumed(at: Date)
        /// Keep going on Still taking notes?.
        case keepGoing(at: Date)
        /// Keep going on the cap warning.
        case extendCap(at: Date)
        /// Settings changed during the meeting; the cap keeps its extensions.
        case config(Config)
        case tick(Date)
    }

    public enum Event: Sendable, Equatable {
        /// The banner and pill notice: "Notes stop in 5 min."
        case capWarning(minutesLeft: Int)
        /// Stop and keep everything.
        case capReached
        /// Show Still taking notes? with its countdown.
        case stillTakingNotes(silentMinutes: Int)
    }

    private var config: Config
    private var now = Date.distantPast
    private var started = false
    /// Recorded seconds before the current running stretch, and when that stretch began (nil while paused).
    private var recordedBefore: TimeInterval = 0
    private var runningSince: Date?
    private var lastVoice: TimeInterval = 0
    private var extensions: TimeInterval = 0
    /// The cap a warning was given for, and the cap that was reached.
    private var warnedCap: TimeInterval?
    private var reachedCap: TimeInterval?
    private var silenceShown = false
    private var snoozeUntil: TimeInterval = 0

    public init(config: Config) {
        self.config = config
    }

    /// At stop: "Started by mistake?" when under 30 s was voiced on both tracks together, or when the transcript
    /// completed within 2 min of stop with under 20 words (`words` is nil otherwise).
    public static func isMistakenStart(voicedMs: Int, words: Int?) -> Bool {
        voicedMs < 30_000 || (words.map { $0 < 20 } ?? false)
    }

    public mutating func handle(_ input: Input) -> (events: [Event], nextDeadline: Date?) {
        switch input {
        case let .started(at):
            advance(to: at)
            started = true
            recordedBefore = 0
            runningSince = now
            lastVoice = 0
            extensions = 0
            warnedCap = nil
            reachedCap = nil
            silenceShown = false
            snoozeUntil = 0
        case let .voiced(at):
            advance(to: at)
            lastVoice = max(lastVoice, recorded(at: max(at, runningSince ?? at)))
            silenceShown = false
        case let .paused(at):
            advance(to: at)
            if let runningSince {
                recordedBefore += now.timeIntervalSince(runningSince)
                self.runningSince = nil
            }
        case let .resumed(at):
            advance(to: at)
            if started, runningSince == nil { runningSince = now }
        case let .keepGoing(at):
            advance(to: at)
            silenceShown = false
            snoozeUntil = recorded(at: now) + config.snooze
        case let .extendCap(at):
            advance(to: at)
            extensions += config.capExtension
        case let .config(config):
            self.config = config
        case let .tick(date):
            advance(to: date)
        }
        guard started else { return ([], nil) }
        return evaluate()
    }

    private mutating func advance(to date: Date) {
        if date > now { now = date }
    }

    /// Recorded seconds at `date`, for a date in the current running stretch.
    private func recorded(at date: Date) -> TimeInterval {
        recordedBefore + (runningSince.map { max(0, date.timeIntervalSince($0)) } ?? 0)
    }

    /// The wall-clock moment recorded time reaches `target`; nil while paused.
    private func date(whenRecorded target: TimeInterval) -> Date? {
        runningSince?.addingTimeInterval(target - recordedBefore)
    }

    /// Whether recorded time reached `target`, judged on the same date `nextDeadline` gives, so a tick at the
    /// deadline always fires.
    private func reached(_ target: TimeInterval, next: inout Date?) -> Bool {
        if recordedBefore >= target { return true }
        guard let date = date(whenRecorded: target) else { return false }
        if now >= date { return true }
        if next.map({ date < $0 }) ?? true { next = date }
        return false
    }

    private mutating func evaluate() -> (events: [Event], nextDeadline: Date?) {
        var events: [Event] = []
        var next: Date?
        let cap = config.lengthCap + extensions
        if reachedCap != cap, reached(cap, next: &next) {
            reachedCap = cap
            events.append(.capReached)
        } else if reachedCap != cap, warnedCap != cap, reached(cap - config.capWarningLead, next: &next) {
            warnedCap = cap
            // Half a second of slack, so the tick at the warning reads 5 rather than 6 after rounding.
            let left = cap - recorded(at: now)
            events.append(.capWarning(minutesLeft: max(1, Int(((left - 0.5) / 60).rounded(.up)))))
        }
        if !silenceShown, reached(max(lastVoice + config.silenceLimit, snoozeUntil), next: &next) {
            silenceShown = true
            let silent = recorded(at: now) - lastVoice
            events.append(.stillTakingNotes(silentMinutes: max(1, Int((silent + 0.5) / 60))))
        }
        return (events, next)
    }
}
