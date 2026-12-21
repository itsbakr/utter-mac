import Foundation

/// Constants of the Insights figures (SPEC 9.10).
public enum Insights {
    /// A take shorter than this shows no per-take pace ("Too short").
    public static let minimumPaceSeconds: Double = 10
    /// Takes in the rolling pace, newest first.
    public static let rollingPaceTakes = 20
    /// Weeks in the heatmap once history is long enough.
    public static let heatmapWeeks = 13
    /// Words of a college essay, for the paper fan on Words dictated.
    public static let essayWords = 650
}

public enum InsightsRange: Sendable, Hashable, Codable {
    /// The last `n` local days, today included.
    case days(Int)
    case allTime

    public static let week = InsightsRange.days(7)
    public static let month = InsightsRange.days(30)
}

/// Totals of one local day.
public struct DayTotals: Sendable, Equatable, Codable {
    public var day: LocalDay
    /// Delivered takes (inserted or copied), dictation and Command Mode.
    public var takes: Int
    /// Final words of delivered dictation takes.
    public var words: Int
    public var audioSeconds: Double
    public var voicedSeconds: Double
    public var noSpeechTakes: Int

    public init(day: LocalDay, takes: Int = 0, words: Int = 0, audioSeconds: Double = 0, voicedSeconds: Double = 0,
                noSpeechTakes: Int = 0) {
        self.day = day
        self.takes = takes
        self.words = words
        self.audioSeconds = audioSeconds
        self.voicedSeconds = voicedSeconds
        self.noSpeechTakes = noSpeechTakes
    }

    public var isActive: Bool { takes > 0 }
    /// The take count every screen shows: delivered and no-speech takes, as History and Insights count them.
    public var shownTakes: Int { takes + noSpeechTakes }

    public func timeSaved(typingWPM: Int) -> TimeSaved {
        TimeSaved(words: words, audioSeconds: audioSeconds, typingWPM: typingWPM)
    }
}

/// Typing the words at the user's typing speed against saying them.
public struct TimeSaved: Sendable, Equatable, Codable {
    public var typingMinutes: Double
    public var talkingMinutes: Double

    public init(words: Int, audioSeconds: Double, typingWPM: Int) {
        typingMinutes = typingWPM > 0 ? Double(words) / Double(typingWPM) : 0
        talkingMinutes = audioSeconds / 60
    }

    public var savedMinutes: Double { max(0, typingMinutes - talkingMinutes) }
}

public struct DayValue: Sendable, Equatable, Codable {
    public var day: LocalDay
    public var value: Double

    public init(day: LocalDay, value: Double) {
        self.day = day
        self.value = value
    }
}

/// Speaking pace: spoken words (the Whisper text, else the final text) over voiced minutes.
public struct PaceSummary: Sendable, Equatable, Codable {
    /// Over the range.
    public var wordsPerMinute: Double?
    /// Over the newest `Insights.rollingPaceTakes` takes, whatever the range.
    public var rollingWordsPerMinute: Double?
    /// Per active day of the range.
    public var byDay: [DayValue]
    /// `wordsPerMinute` over the typing speed ("3.1x typing at 40 wpm").
    public var typingRatio: Double?

    public init(wordsPerMinute: Double? = nil, rollingWordsPerMinute: Double? = nil, byDay: [DayValue] = [],
                typingRatio: Double? = nil) {
        self.wordsPerMinute = wordsPerMinute
        self.rollingWordsPerMinute = rollingWordsPerMinute
        self.byDay = byDay
        self.typingRatio = typingRatio
    }
}

/// Word changes from the Whisper text to the final text.
public struct CorrectionCounts: Sendable, Equatable, Codable {
    public var takes = 0
    public var rawWords = 0
    public var removed = 0
    public var changed = 0
    public var added = 0
    public var fillers = 0

    public init() {}

    public var corrected: Int { removed + changed + added }
    /// Words cut as a share of the words spoken; nil with no measured words.
    public var removedShare: Double? { rawWords > 0 ? Double(removed) / Double(rawWords) : nil }
    /// Corrections that were not fillers: restarts, rewording, spelling.
    public var otherCorrections: Int { max(0, corrected - fillers) }

    mutating func add(_ counts: TakeCounts) {
        takes += 1
        rawWords += counts.rawWords
        removed += counts.removedWords
        changed += counts.changedWords
        added += counts.addedWords
        fillers += counts.fillerWords
    }
}

public struct CorrectionSummary: Sendable, Equatable, Codable {
    public var all = CorrectionCounts()
    /// Takes whose cleanup answer was used.
    public var byCleanup = CorrectionCounts()
    /// Takes that kept the rules text (cleanup skipped or fell back).
    public var byRules = CorrectionCounts()
    /// Delivered dictation takes in the range with words to measure; `all.takes` of them were measured (the
    /// rest lost their text before counts were stored). A take that was only "press enter" has none.
    public var eligibleTakes = 0
    /// Dictionary entries applied in the measured takes: the dictionary's share of `all`, unlike
    /// `InsightsReport.dictionaryFixes`, which counts every delivered take.
    public var dictionary = 0

    public init() {}
}

public struct CleanupSummary: Sendable, Equatable, Codable {
    /// Delivered dictation takes whose cleanup answer was used.
    public var used = 0
    public var skipped: [SkipReason: Int] = [:]
    public var fallbacks: [FallbackReason: Int] = [:]

    public init() {}

    public var skippedTotal: Int { skipped.values.reduce(0, +) }
    public var fallbackTotal: Int { fallbacks.values.reduce(0, +) }
}

public struct StreakSummary: Sendable, Equatable, Codable {
    /// Consecutive active days ending today, or ending yesterday while today has no take yet.
    public var current = 0
    /// Longest run of consecutive active days, all time.
    public var best = 0
    public var todayActive = false
    /// Active days in the range.
    public var activeDays = 0
    /// The day of the range with the most words (the earliest on a tie).
    public var bestDay: DayTotals?
    /// Words per active day of the range.
    public var dailyAverageWords: Double = 0
    /// The last 7 days, oldest first, today last.
    public var lastSevenDays: [Bool] = []
    /// The first day with a delivered take ("Day one").
    public var firstDay: LocalDay?

    public init() {}
}

public struct HeatmapDay: Sendable, Equatable, Codable {
    public var day: LocalDay
    public var words: Int
    public var takes: Int
    /// 0 for no takes, else 1 to 4 by mid-rank among the active days of the window.
    public var level: Int
    public var isToday: Bool
    public var isFuture: Bool
    public var isBeforeFirstDay: Bool
    public var isBestDay: Bool

    public init(day: LocalDay, words: Int = 0, takes: Int = 0, level: Int = 0, isToday: Bool = false,
                isFuture: Bool = false, isBeforeFirstDay: Bool = false, isBestDay: Bool = false) {
        self.day = day
        self.words = words
        self.takes = takes
        self.level = level
        self.isToday = isToday
        self.isFuture = isFuture
        self.isBeforeFirstDay = isBeforeFirstDay
        self.isBestDay = isBestDay
    }
}

/// Whole weeks ending with the current one: the weeks since day one while history is short, at most
/// `Insights.heatmapWeeks`.
public struct Heatmap: Sendable, Equatable, Codable {
    public var weeks: Int
    /// 1 is Sunday, from the calendar.
    public var firstWeekday: Int
    public var days: [HeatmapDay]

    public init(weeks: Int = 0, firstWeekday: Int = 1, days: [HeatmapDay] = []) {
        self.weeks = weeks
        self.firstWeekday = firstWeekday
        self.days = days
    }
}

public struct CategoryUsage: Sendable, Equatable, Codable, Identifiable {
    public var category: AppCategory
    public var takes: Int
    public var words: Int
    /// Share of the range's words, 0 to 1.
    public var share: Double

    public var id: AppCategory { category }

    public init(category: AppCategory, takes: Int, words: Int, share: Double) {
        self.category = category
        self.takes = takes
        self.words = words
        self.share = share
    }
}

public struct AppUsage: Sendable, Equatable, Codable, Identifiable {
    /// Bundle ID, plus the host for a browser ("com.google.Chrome|claude.ai").
    public var id: String
    public var bundleID: String?
    public var name: String
    /// Browser host when known.
    public var host: String?
    public var category: AppCategory
    /// The style most takes used.
    public var style: AppStyle?
    public var takes: Int
    public var words: Int
    public var share: Double

    public init(id: String, bundleID: String?, name: String, host: String?, category: AppCategory, style: AppStyle?,
                takes: Int, words: Int, share: Double) {
        self.id = id
        self.bundleID = bundleID
        self.name = name
        self.host = host
        self.category = category
        self.style = style
        self.takes = takes
        self.words = words
        self.share = share
    }
}

/// Audio length buckets of the latency figures.
public enum TakeLengthBucket: String, Sendable, Codable, CaseIterable {
    case under15s, from15to40s, from40to90s, over90s

    public init(audioSeconds: Double) {
        switch audioSeconds {
        case ..<15: self = .under15s
        case ..<40: self = .from15to40s
        case ..<90: self = .from40to90s
        default: self = .over90s
        }
    }

    public var displayName: String {
        switch self {
        case .under15s: "Under 15 s"
        case .from15to40s: "15 to 40 s"
        case .from40to90s: "40 to 90 s"
        case .over90s: "Over 90 s"
        }
    }
}

/// Median milliseconds per stage over takes that ran it.
public struct StageMedians: Sendable, Equatable, Codable {
    public var finalize: Double?
    public var encode: Double?
    public var whisper: Double?
    public var rules: Double?
    public var cleanup: Double?
    public var guardAndFormat: Double?
    public var insert: Double?
    /// Total minus Whisper and cleanup, per take.
    public var other: Double?
    public var total: Double?

    public init() {}
}

public struct BucketLatency: Sendable, Equatable, Codable {
    public var bucket: TakeLengthBucket
    public var total: LatencyPercentiles
    public var stages: StageMedians

    public init(bucket: TakeLengthBucket, total: LatencyPercentiles, stages: StageMedians) {
        self.bucket = bucket
        self.total = total
        self.stages = stages
    }
}

extension LatencyPercentiles: Codable {
    private enum Key: String, CodingKey { case p50Ms, p90Ms, count }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        self.init(p50Ms: try c.decode(Double.self, forKey: .p50Ms), p90Ms: try c.decode(Double.self, forKey: .p90Ms),
                  count: try c.decode(Int.self, forKey: .count))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(p50Ms, forKey: .p50Ms)
        try c.encode(p90Ms, forKey: .p90Ms)
        try c.encode(count, forKey: .count)
    }
}

public struct LatencySummary: Sendable, Equatable, Codable {
    /// Key up to text, delivered takes with a measured total.
    public var total: LatencyPercentiles?
    public var byBucket: [BucketLatency] = []
    public var stages = StageMedians()
    /// Median total per active day of the range.
    public var dailyMedians: [DayValue] = []

    public init() {}

    /// True when the longest bucket's cleanup median is over half its total median: "Long takes wait on cleanup".
    public var longTakesWaitOnCleanup: Bool {
        guard let long = byBucket.first(where: { $0.bucket == .over90s }), let cleanup = long.stages.cleanup,
              let total = long.stages.total, total > 0 else { return false }
        return cleanup > total / 2
    }
}

public struct InsightsReport: Sendable, Equatable, Codable {
    public var range: InsightsRange
    public var firstDay: LocalDay
    public var today: LocalDay
    public var typingWPM: Int

    /// Delivered takes (inserted or copied), dictation and Command Mode.
    public var takes = 0
    public var dictationTakes = 0
    public var commandTakes = 0
    public var noSpeechTakes = 0
    /// Failed and cancelled takes.
    public var failedTakes = 0
    /// Final words of delivered dictation takes.
    public var words = 0
    /// Spoken words: the Whisper text's words where measured, else the final words.
    public var spokenWords = 0
    public var audioSeconds: Double = 0
    public var voicedSeconds: Double = 0

    public var pace = PaceSummary()
    public var timeSaved: TimeSaved
    public var corrections = CorrectionSummary()
    /// Dictionary entries applied by the rules pass, summed over takes.
    public var dictionaryFixes = 0
    public var snippetUses = 0
    public var cleanup = CleanupSummary()
    public var streak = StreakSummary()
    public var heatmap = Heatmap()
    public var categories: [CategoryUsage] = []
    public var apps: [AppUsage] = []
    public var latency = LatencySummary()
    /// Every day of the range, oldest first (from day one for all time), zero days included.
    public var daily: [DayTotals] = []

    public init(range: InsightsRange, firstDay: LocalDay, today: LocalDay, typingWPM: Int) {
        self.range = range
        self.firstDay = firstDay
        self.today = today
        self.typingWPM = typingWPM
        timeSaved = TimeSaved(words: 0, audioSeconds: 0, typingWPM: typingWPM)
    }

    /// College essays' worth of words, for the paper fan.
    public var essays: Double { Double(words) / Double(Insights.essayWords) }
}

/// One History row for lists and Home, read from columns only.
public struct TakeSummary: Sendable, Equatable, Identifiable {
    public var id: TakeID
    public var createdAt: Date
    public var day: LocalDay
    public var status: TakeStatus
    public var mode: DictationMode
    public var appBundleID: String?
    public var appName: String?
    public var domain: String?
    public var style: AppStyle
    /// Up to 200 characters of the final text, else of the Whisper text; nil once text retention dropped it.
    public var preview: String?
    public var audioSeconds: Double
    public var voicedSeconds: Double
    public var words: Int
    public var totalMs: Double?
    public var skipReason: SkipReason?
    public var fallbackReason: FallbackReason?
    public var counts: TakeCounts?

    public init(id: TakeID, createdAt: Date, day: LocalDay, status: TakeStatus, mode: DictationMode = .dictation,
                appBundleID: String? = nil, appName: String? = nil, domain: String? = nil, style: AppStyle = .general,
                preview: String? = nil, audioSeconds: Double = 0, voicedSeconds: Double = 0, words: Int = 0,
                totalMs: Double? = nil, skipReason: SkipReason? = nil, fallbackReason: FallbackReason? = nil,
                counts: TakeCounts? = nil) {
        self.id = id
        self.createdAt = createdAt
        self.day = day
        self.status = status
        self.mode = mode
        self.appBundleID = appBundleID
        self.appName = appName
        self.domain = domain
        self.style = style
        self.preview = preview
        self.audioSeconds = audioSeconds
        self.voicedSeconds = voicedSeconds
        self.words = words
        self.totalMs = totalMs
        self.skipReason = skipReason
        self.fallbackReason = fallbackReason
        self.counts = counts
    }

    /// The cleanup answer was used (no skip, no fallback).
    public var cleaned: Bool { skipReason == nil && fallbackReason == nil }

    /// Per-take speaking pace, nil for short takes.
    public var wordsPerMinute: Double? {
        TakeCounts.pace(words: counts?.rawWords ?? words, voicedSeconds: voicedSeconds, audioSeconds: audioSeconds)
    }
}

public struct HomeSnapshot: Sendable, Equatable {
    public var today: DayTotals
    /// Words per local hour of today, 24 entries.
    public var wordsByHour: [Int]
    /// Mean words over the 7 days before today (today excluded).
    public var sevenDayAverageWords: Double
    /// The last 14 days, oldest first, today last.
    public var lastFourteenDays: [DayTotals]
    public var streak: StreakSummary
    public var timeSavedToday: TimeSaved
    /// Today's takes, newest first.
    public var todayTakes: [TakeSummary]
    /// Newest takes of any day.
    public var recent: [TakeSummary]

    public init(today: DayTotals, wordsByHour: [Int], sevenDayAverageWords: Double, lastFourteenDays: [DayTotals],
                streak: StreakSummary, timeSavedToday: TimeSaved, todayTakes: [TakeSummary], recent: [TakeSummary]) {
        self.today = today
        self.wordsByHour = wordsByHour
        self.sevenDayAverageWords = sevenDayAverageWords
        self.lastFourteenDays = lastFourteenDays
        self.streak = streak
        self.timeSavedToday = timeSavedToday
        self.todayTakes = todayTakes
        self.recent = recent
    }
}
