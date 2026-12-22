import Foundation

/// Offline Groq-only estimates for `yapnip-cli meeting budget` (SPEC 14.10). The fixed routes omit on-device
/// transcription, balancing, pauses, retries and extra billing for uploads under Groq's minimum duration.
public struct MeetingCliBudget: Sendable, Equatable {
    public static let typicalMeShare = 0.4
    public static let typicalThemShare = 0.55
    /// A heavy dictation hour bills about this much turbo (NOTETAKER.md 3.1).
    public static let heavyDictationHourSeconds = 1_400.0
    /// A heavy dictation day, 120 takes of 46 s, bills about this much turbo (NOTETAKER.md 3.1).
    public static let heavyDictationDaySeconds = 5_500.0
    /// Turbo requests a minute a long dictation adds (NOTETAKER.md 3.3).
    public static let dictationRequestsPerMinute = 6

    public var minutes: Int
    public var meShare: Double
    public var themShare: Double
    public var dictationHourSeconds: Double
    private var budget: WhisperBudget
    public var limits: QuotaLimits {
        get { budget.limits }
        set { budget.limits = newValue }
    }
    public var reserve: WhisperBudget.Reserve {
        get { budget.reserve }
        set { budget.reserve = newValue }
    }
    public var chunker: MeetingChunkerConfig

    public init(minutes: Int, meShare: Double = typicalMeShare, themShare: Double = typicalThemShare,
                dictationHourSeconds: Double = heavyDictationHourSeconds, limits: QuotaLimits = .freePlan,
                reserve: WhisperBudget.Reserve? = nil, chunker: MeetingChunkerConfig = .init()) {
        self.minutes = minutes
        self.meShare = meShare
        self.themShare = themShare
        self.dictationHourSeconds = dictationHourSeconds
        budget = WhisperBudget(limits: limits, reserve: reserve)
        self.chunker = chunker
    }

    public init(_ options: MeetingCliBudgetOptions) {
        self.init(minutes: options.minutes, meShare: options.meShare, themShare: options.themShare,
                  dictationHourSeconds: options.dictationHourSeconds)
    }

    // MARK: - Per meeting

    /// Billed seconds, typical and worst.
    public struct Load: Sendable, Equatable {
        public var typical: Double
        public var worst: Double

        public init(typical: Double, worst: Double) {
            self.typical = typical
            self.worst = worst
        }
    }

    public struct Requests: Sendable, Equatable {
        public var typical: Int
        public var worst: Int

        public init(typical: Int, worst: Int) {
            self.typical = typical
            self.worst = worst
        }
    }

    /// You on turbo for the whole meeting.
    public var me: Load { Load(typical: meetingSeconds * meShare, worst: meetingSeconds) }
    /// Them on v3 for the whole meeting.
    public var them: Load { Load(typical: meetingSeconds * themShare, worst: meetingSeconds) }

    /// Count a partial final chunk separately on each track.
    public func requests(for track: Track, windowVisible: Bool = false) -> Requests {
        let audio = track == .me ? me : them
        return Requests(typical: chunks(audio.typical, windowVisible: windowVisible),
                        worst: chunks(audio.worst, windowVisible: windowVisible))
    }

    public var requests: Requests { totalRequests(windowVisible: false) }
    public var visibleRequests: Requests { totalRequests(windowVisible: true) }

    private func totalRequests(windowVisible: Bool) -> Requests {
        let you = requests(for: .me, windowVisible: windowVisible)
        let other = requests(for: .them, windowVisible: windowVisible)
        return Requests(typical: you.typical + other.typical, worst: you.worst + other.worst)
    }

    // MARK: - Peak rolling hour

    public enum Routing: String, Sendable, CaseIterable {
        /// You on turbo and Them on v3.
        case split
        case bothOnV3
        case bothOnTurbo
    }

    /// One model's billed seconds in the meeting's busiest rolling hour.
    public struct HourLoad: Sendable, Equatable {
        public var model: WhisperModel
        public var typical: Double
        public var worst: Double
        /// The heavy dictation hour, on turbo only.
        public var dictation: Double

        public init(model: WhisperModel, typical: Double, worst: Double, dictation: Double) {
            self.model = model
            self.typical = typical
            self.worst = worst
            self.dictation = dictation
        }

        public var typicalWithDictation: Double { typical + dictation }
        public var worstWithDictation: Double { worst + dictation }
    }

    public enum Verdict: Sendable, Equatable {
        /// Every model has room for a heavy dictation hour and keeps dictation's reserve in the worst case.
        case fits
        /// The worst case leaves the model less than the reserve kept for dictation (on v3, its 429 fallback).
        case intoReserve(WhisperModel)
        /// The worst case with a heavy dictation hour is over Groq's hourly limit on the model.
        case over(WhisperModel)
    }

    /// Turbo, then v3.
    public func hour(_ routing: Routing) -> [HourLoad] {
        let window = min(meetingSeconds, 3_600)
        let you = Load(typical: window * meShare, worst: window)
        let other = Load(typical: window * themShare, worst: window)
        let both = Load(typical: you.typical + other.typical, worst: you.worst + other.worst)
        let none = Load(typical: 0, worst: 0)
        let (turbo, v3): (Load, Load) = switch routing {
        case .split: (you, other)
        case .bothOnV3: (none, both)
        case .bothOnTurbo: (both, none)
        }
        return [HourLoad(model: .turbo, typical: turbo.typical, worst: turbo.worst, dictation: dictationHourSeconds),
                HourLoad(model: .v3, typical: v3.typical, worst: v3.worst, dictation: 0)]
    }

    public func verdict(_ routing: Routing) -> Verdict {
        let loads = hour(routing)
        let limit = Double(limits.whisperAudioSecondsPerHour)
        if let over = loads.first(where: { $0.worstWithDictation > limit + Self.tolerance }) { return .over(over.model) }
        for load in loads.reversed() where load.worst > limit - reserveSeconds(load.model) + Self.tolerance {
            return .intoReserve(load.model)
        }
        return .fits
    }

    /// The rolling hour's seconds `WhisperBudget` keeps for dictation on `model`.
    public func reserveSeconds(_ model: WhisperModel) -> Double {
        model == .turbo ? reserve.turboHourSeconds : reserve.v3HourSeconds
    }

    // MARK: - Minutes and days

    /// Requests a minute of one track speaking without pause at the target used while the meeting window shows.
    public var requestsPerMinutePerTrack: Int {
        chunks(60, windowVisible: true)
    }

    /// The default routing's busiest minute: You and a long dictation on turbo, Them on v3.
    public var peakRequestsPerMinute: (turbo: Int, v3: Int) {
        (requestsPerMinutePerTrack + Self.dictationRequestsPerMinute, requestsPerMinutePerTrack)
    }

    /// Audio alone, ignoring request caps and hourly limits. The heavy dictation scenario alone would take
    /// 120 requests on turbo, above the free plan's daily limit.
    public var hoursBeforeDailyCap: (v3: Load, turbo: Load) {
        let day = Double(limits.whisperAudioSecondsPerDay)
        let turboLeft = max(0, day - Self.heavyDictationDaySeconds)
        return (Load(typical: day / (3_600 * themShare), worst: day / 3_600),
                Load(typical: turboLeft / (3_600 * meShare), worst: turboLeft / 3_600))
    }

    /// Them's requests an hour in the typical case.
    public var themRequestsPerHour: Int { chunks(3_600 * themShare) }

    /// Each model leaves a share of its requests for dictation. The remaining balance also depends on prior use.
    public var dailyMeetingRequests: Int { max(0, limits.whisperRequestsPerDay - reserve.requestsPerDay) }

    // MARK: - Report

    /// The tables as `yapnip-cli meeting budget` prints them.
    public var report: String {
        typealias T = MeetingCliText
        let limit = Double(limits.whisperAudioSecondsPerHour)
        let day = Double(limits.whisperAudioSecondsPerDay)
        let target = T.number(Double(chunker.targetVoicedMs) / 1_000)
        let visibleTarget = T.number(Double(chunker.visibleTargetVoicedMs) / 1_000)
        func share(_ value: Double, of limit: Double) -> String {
            limit > 0 ? T.percent(value / limit * 100) : "unavailable"
        }
        var lines = [
            "Groq-only estimate for a \(minutes) min meeting with fixed routes.",
            "This excludes on-device transcription and automatic balancing between models.",
            "Typical uploads after trimming are \(T.percent(meShare * 100)) for You and "
                + "\(T.percent(themShare * 100)) for Them. Worst case assumes continuous speech on both tracks.",
            "Chunks target \(target) s in the background and \(visibleTarget) s with the window visible.",
            "Pauses, retries and Groq's \(T.seconds(GroqEndpoint.whisperBilledMinimumSeconds)) billing minimum "
                + "per upload can raise usage.",
            "",
            T.row("Audio per meeting", ["typical", "worst"], width: 30, cell: 12),
            T.row("  You on turbo", [T.seconds(me.typical), T.seconds(me.worst)], width: 30, cell: 12),
            T.row("  Them on v3", [T.seconds(them.typical), T.seconds(them.worst)], width: 30, cell: 12),
            "",
            "Daily requests per model",
            "  Up to \(T.grouped(dailyMeetingRequests)) of \(T.grouped(limits.whisperRequestsPerDay)) for meetings "
                + "before any other usage. Dictation keeps \(reserve.requestsPerDay).",
            "",
            T.row("Requests per meeting", ["typical", "worst"], width: 30, cell: 12),
        ]
        for visible in [false, true] {
            let mode = visible ? "Visible" : "Background"
            for track in [Track.me, .them] {
                let count = requests(for: track, windowVisible: visible)
                let model = track == .me ? "turbo" : "v3"
                let cells = [count.typical, count.worst].map { T.grouped($0) + ($0 > dailyMeetingRequests ? " over" : "") }
                lines.append(T.row("  \(mode), \(model)", cells, width: 30, cell: 12))
            }
            let total = totalRequests(windowVisible: visible)
            lines.append(T.row("  \(mode), both tracks", [T.grouped(total.typical), T.grouped(total.worst)],
                               width: 30, cell: 12))
        }
        lines += [
            "",
            "Peak rolling hour per model out of \(T.seconds(limit)). Dictation adds \(T.seconds(dictationHourSeconds)) on turbo.",
            T.row("", ["typical", "with dictation", "worst", "with dictation"], width: 10, cell: 22),
        ]
        for routing in Routing.allCases {
            lines.append(Self.title(routing))
            for load in hour(routing) where load.worstWithDictation > 0 {
                let cells = [load.typical, load.typicalWithDictation, load.worst, load.worstWithDictation].map { value in
                    T.seconds(value) + "  " + share(value, of: limit) + (value > limit + Self.tolerance ? " over" : "")
                }
                lines.append(T.row("  " + Self.name(load.model), cells, width: 10, cell: 22))
            }
            lines.append("  " + sentence(verdict(routing)))
        }
        let peak = peakRequestsPerMinute
        let perMinute = limits.whisperRequestsPerMinute
        let days = hoursBeforeDailyCap
        lines += [
            "",
            "With the window visible, continuous speech takes \(requestsPerMinutePerTrack) requests per minute per track.",
            "A long dictation adds about \(Self.dictationRequestsPerMinute) requests per minute on turbo. The split "
                + "peaks at \(peak.turbo) of \(perMinute) on turbo and \(peak.v3) of \(perMinute) on v3.",
            "",
            "Daily audio only, \(T.seconds(day)) per model",
            "  This meeting uses \(share(me.typical, of: day)) of turbo and \(share(them.typical, of: day)) of v3 "
                + "in the typical case, \(share(me.worst, of: day)) of each in the worst case.",
            "  Ignoring request and hourly limits, v3 has \(T.number(days.v3.typical)) typical meeting hours "
                + "or \(T.number(days.v3.worst)) worst case.",
            "  After \(T.seconds(Self.heavyDictationDaySeconds)) of dictation, turbo has \(T.number(days.turbo.typical)) "
                + "typical meeting hours or \(T.number(days.turbo.worst)) worst case.",
            "  That heavy dictation scenario alone assumes 120 requests against a daily cap of "
                + "\(T.grouped(limits.whisperRequestsPerDay)) on turbo.",
            "",
            "After dictation reserves, the hourly audio available for meetings is at most "
                + "\(T.seconds(budget.meetingHourSeconds(.turbo))) on turbo and \(T.seconds(budget.meetingHourSeconds(.v3))) on v3.",
            "Turbo keeps \(T.seconds(reserve.turboDaySeconds)) per day for dictation. Each model keeps "
                + "\(reserve.requestsPerMinute) requests per minute for dictation.",
        ]
        return lines.joined(separator: "\n")
    }

    private static func title(_ routing: Routing) -> String {
        switch routing {
        case .split: "Split, You on turbo and Them on v3"
        case .bothOnV3: "Both tracks on v3"
        case .bothOnTurbo: "Both tracks on turbo"
        }
    }

    private func sentence(_ verdict: Verdict) -> String {
        switch verdict {
        case .fits:
            "The worst case fits within the hourly audio limits and preserves dictation's reserve."
        case .intoReserve(let model):
            "The worst case leaves \(Self.name(model)) less than the "
                + "\(MeetingCliText.seconds(reserveSeconds(model))) reserved for dictation."
        case .over(let model):
            "The worst case exceeds the hourly audio limit on \(Self.name(model))."
        }
    }

    // MARK: - Arithmetic and text

    private var meetingSeconds: Double { Double(minutes) * 60 }

    /// Products of decimal shares are a hair off whole numbers; anything this close counts as equal.
    private static let tolerance = 1e-6

    /// Requests for `seconds` of upload: one per chunk of the target size, a part chunk counted whole.
    private func chunks(_ seconds: Double, windowVisible: Bool = false) -> Int {
        let target = windowVisible ? chunker.visibleTargetVoicedMs : chunker.targetVoicedMs
        let chunk = Double(max(1, target)) / 1_000
        return Int((seconds / chunk - Self.tolerance).rounded(.up))
    }

    private static func name(_ model: WhisperModel) -> String { model == .turbo ? "turbo" : "v3" }
}

/// Number and table text shared by the `yapnip-cli meeting` reports: fixed English formats, whatever the locale.
enum MeetingCliText {
    /// "1,440 s".
    static func seconds(_ value: Double) -> String { grouped(Int(value.rounded())) + " s" }

    /// "20%", "27.5%": one decimal unless the value is whole.
    static func percent(_ value: Double) -> String { number(value) + "%" }

    /// "8", "14.5": one decimal unless the value is whole.
    static func number(_ value: Double) -> String {
        let tenths = (value * 10).rounded()
        return tenths.truncatingRemainder(dividingBy: 10) == 0 ? grouped(Int(tenths / 10))
            : String(format: "%.1f", tenths / 10)
    }

    /// "1,440": thousands separated with commas.
    static func grouped(_ value: Int) -> String {
        let digits = String(value.magnitude)
        var out = ""
        for (index, digit) in digits.enumerated() {
            if index > 0, (digits.count - index) % 3 == 0 { out.append(",") }
            out.append(digit)
        }
        return (value < 0 ? "-" : "") + out
    }

    /// `label` in a column of `width`, then each cell in a column of `cell` (the last one unpadded).
    static func row(_ label: String, _ cells: [String], width: Int, cell: Int) -> String {
        pad(label, width) + cells.enumerated().map { index, text in index == cells.count - 1 ? text : pad(text, cell) }
            .joined()
    }

    /// Pretty JSON with sorted keys, slashes left as they are.
    static func json(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    /// `text` padded with spaces to `width`, or followed by one space when it is that long already.
    static func pad(_ text: String, _ width: Int) -> String {
        text.padding(toLength: max(width, text.count + 1), withPad: " ", startingAt: 0)
    }
}
