import Foundation

/// One history row as Insights read it: columns only, never `record_json` (SPEC 9.10).
struct InsightRow: Sendable {
    var createdAt: Double
    var day: LocalDay
    var status: TakeStatus
    var mode: DictationMode
    var bundleID: String?
    var appName: String?
    var domain: String?
    var style: AppStyle
    var audioSeconds: Double
    var voicedSeconds: Double
    var words: Int
    var counts: TakeCounts?
    var skipReason: SkipReason?
    var fallbackReason: FallbackReason?
    var timings = StageTimings()
    var dictionaryUses = 0
    var snippetUses = 0

    var delivered: Bool { status == .inserted || status == .copied }
    var deliveredDictation: Bool { delivered && mode == .dictation }
    var spokenWords: Int { counts?.rawWords ?? words }
}

/// Builds `InsightsReport` and the pieces Home shares with it. Pure, so every rule is tested on synthetic rows.
enum InsightsAggregator {
    static func firstDay(of range: InsightsRange, today: LocalDay, dayOne: LocalDay?) -> LocalDay {
        switch range {
        case .days(let n): today.adding(days: -(max(1, n) - 1))
        case .allTime: min(dayOne ?? today, today)
        }
    }

    /// `rows` are the takes of the range (any status); `allDays` the delivered totals of every day, for streaks
    /// and the heatmap; `rolling` the newest takes' spoken words and voiced seconds.
    static func report(rows: [InsightRow], allDays: [LocalDay: DayTotals], rolling: [(words: Int, voiced: Double)],
                       range: InsightsRange, today: LocalDay, typingWPM: Int, firstWeekday: Int) -> InsightsReport {
        let dayOne = allDays.filter { $0.value.isActive }.keys.min()
        let start = firstDay(of: range, today: today, dayOne: dayOne)
        var report = InsightsReport(range: range, firstDay: start, today: today, typingWPM: typingWPM)
        var paceWords = 0
        var paceVoiced = 0.0
        var paceByDay: [LocalDay: (words: Int, voiced: Double)] = [:]
        var daily: [LocalDay: DayTotals] = [:]

        for row in rows {
            switch row.status {
            case .noSpeech: report.noSpeechTakes += 1
            case .failed, .cancelled: report.failedTakes += 1
            default: break
            }
            guard row.delivered else { continue }
            report.takes += 1
            report.dictionaryFixes += row.dictionaryUses
            report.snippetUses += row.snippetUses
            daily[row.day, default: DayTotals(day: row.day)].takes += 1
            guard row.mode == .dictation else {
                report.commandTakes += 1
                continue
            }
            report.dictationTakes += 1
            report.words += row.words
            report.spokenWords += row.spokenWords
            report.audioSeconds += row.audioSeconds
            report.voicedSeconds += row.voicedSeconds
            daily[row.day]?.words += row.words
            daily[row.day]?.audioSeconds += row.audioSeconds
            daily[row.day]?.voicedSeconds += row.voicedSeconds
            if row.voicedSeconds > 0 {
                paceWords += row.spokenWords
                paceVoiced += row.voicedSeconds
                paceByDay[row.day, default: (0, 0)].words += row.spokenWords
                paceByDay[row.day, default: (0, 0)].voiced += row.voicedSeconds
            }
            if row.counts != nil || row.words > 0 { report.corrections.eligibleTakes += 1 }
            if let counts = row.counts {
                report.corrections.all.add(counts)
                report.corrections.dictionary += row.dictionaryUses
                if row.skipReason == nil, row.fallbackReason == nil {
                    report.corrections.byCleanup.add(counts)
                } else {
                    report.corrections.byRules.add(counts)
                }
            }
            if let reason = row.skipReason {
                report.cleanup.skipped[reason, default: 0] += 1
            } else if let reason = row.fallbackReason {
                report.cleanup.fallbacks[reason, default: 0] += 1
            } else {
                report.cleanup.used += 1
            }
        }

        report.pace.wordsPerMinute = pace(words: paceWords, voiced: paceVoiced)
        report.pace.byDay = paceByDay.keys.sorted().compactMap { day in
            paceByDay[day].flatMap { pace(words: $0.words, voiced: $0.voiced) }.map { DayValue(day: day, value: $0) }
        }
        report.pace.rollingWordsPerMinute = pace(words: rolling.reduce(0) { $0 + $1.words },
                                                 voiced: rolling.reduce(0) { $0 + $1.voiced })
        if let wpm = report.pace.wordsPerMinute, typingWPM > 0 { report.pace.typingRatio = wpm / Double(typingWPM) }
        report.timeSaved = TimeSaved(words: report.words, audioSeconds: report.audioSeconds, typingWPM: typingWPM)
        report.daily = LocalDay.span(start, today).map { daily[$0] ?? DayTotals(day: $0) }
        report.streak = streak(allDays: allDays, today: today, rangeStart: start)
        report.heatmap = heatmap(allDays: allDays, today: today, firstWeekday: firstWeekday)
        (report.categories, report.apps) = usage(rows.filter(\.delivered))
        report.latency = latency(rows.filter(\.delivered))
        return report
    }

    static func pace(words: Int, voiced: Double) -> Double? {
        voiced > 0 && words > 0 ? Double(words) * 60 / voiced : nil
    }

    // MARK: - Streak and heatmap

    static func streak(allDays: [LocalDay: DayTotals], today: LocalDay, rangeStart: LocalDay) -> StreakSummary {
        let active = Set(allDays.filter { $0.value.isActive && $0.key <= today }.keys)
        var summary = StreakSummary()
        summary.todayActive = active.contains(today)
        summary.firstDay = active.min()
        var day = summary.todayActive ? today : today.adding(days: -1)
        while active.contains(day) {
            summary.current += 1
            day = day.adding(days: -1)
        }
        var run = 0
        var previous: LocalDay?
        for day in active.sorted() {
            run = previous.map { $0.adding(days: 1) == day } == true ? run + 1 : 1
            summary.best = max(summary.best, run)
            previous = day
        }
        let inRange = active.filter { $0 >= rangeStart }.sorted().compactMap { allDays[$0] }
        summary.activeDays = inRange.count
        summary.bestDay = inRange.reduce(nil) { best, day in
            guard let best else { return day }
            return day.words > best.words ? day : best
        }
        if !inRange.isEmpty {
            summary.dailyAverageWords = Double(inRange.reduce(0) { $0 + $1.words }) / Double(inRange.count)
        }
        summary.lastSevenDays = (-6...0).map { active.contains(today.adding(days: $0)) }
        return summary
    }

    static func heatmap(allDays: [LocalDay: DayTotals], today: LocalDay, firstWeekday: Int,
                        maxWeeks: Int = Insights.heatmapWeeks) -> Heatmap {
        let thisWeek = today.weekStart(firstWeekday: firstWeekday)
        let dayOne = allDays.filter { $0.value.isActive }.keys.min()
        var start = thisWeek.adding(days: -7 * (max(1, maxWeeks) - 1))
        if let dayOne { start = max(start, dayOne.weekStart(firstWeekday: firstWeekday)) }
        let days = LocalDay.span(start, thisWeek.adding(days: 6))
        let active = days.compactMap { day in allDays[day].flatMap { $0.isActive && day <= today ? $0 : nil } }
        let values = active.map(\.words).sorted()
        let best = active.reduce(nil as DayTotals?) { best, day in
            guard let best else { return day }
            return day.words > best.words ? day : best
        }
        let cells = days.map { day -> HeatmapDay in
            let totals = day <= today ? allDays[day] : nil
            let isActive = totals?.isActive ?? false
            return HeatmapDay(day: day, words: totals?.words ?? 0, takes: totals?.takes ?? 0,
                              level: isActive ? level(totals?.words ?? 0, among: values) : 0,
                              isToday: day == today, isFuture: day > today,
                              isBeforeFirstDay: dayOne.map { day < $0 } ?? true,
                              isBestDay: isActive && best?.day == day)
        }
        return Heatmap(weeks: start.days(to: thisWeek) / 7 + 1, firstWeekday: firstWeekday, days: cells)
    }

    /// 1 to 4 by mid-rank among `sorted` (the active days' words): the quietest quarter is 1, the busiest 4,
    /// and a single active day sits in the middle.
    static func level(_ value: Int, among sorted: [Int]) -> Int {
        guard !sorted.isEmpty else { return 0 }
        let below = sorted.filter { $0 < value }.count
        let equal = sorted.filter { $0 == value }.count
        let rank = (Double(below) + Double(equal) / 2) / Double(sorted.count)
        return min(4, max(1, 1 + Int(4 * rank)))
    }

    // MARK: - Where words go

    static func usage(_ rows: [InsightRow]) -> ([CategoryUsage], [AppUsage]) {
        struct Tally {
            var takes = 0
            var words = 0
            var name: String?
            var nameAt = 0.0
            var styles: [AppStyle: Int] = [:]
        }
        var categories: [AppCategory: Tally] = [:]
        var apps: [String: (bundleID: String?, host: String?, category: AppCategory, tally: Tally)] = [:]
        var resolved: [String: (category: AppCategory, host: String?)] = [:]
        for row in rows {
            let pair = (row.bundleID ?? "") + "\n" + (row.domain ?? "")
            let target = resolved[pair] ?? (AppCategory.resolve(bundleID: row.bundleID, domain: row.domain),
                                            AppCategory.host(bundleID: row.bundleID, domain: row.domain))
            resolved[pair] = target
            let (category, host) = target
            let words = row.mode == .dictation ? row.words : 0
            categories[category, default: Tally()].takes += 1
            categories[category, default: Tally()].words += words
            let id = (row.bundleID ?? "unknown") + (host.map { "|" + $0 } ?? "")
            var entry = apps[id] ?? (row.bundleID, host, category, Tally())
            entry.tally.takes += 1
            entry.tally.words += words
            entry.tally.styles[row.style, default: 0] += 1
            if let name = row.appName, row.createdAt >= entry.tally.nameAt {
                entry.tally.name = name
                entry.tally.nameAt = row.createdAt
            }
            apps[id] = entry
        }
        let totalWords = rows.reduce(0) { $0 + ($1.mode == .dictation ? $1.words : 0) }
        let totalTakes = rows.count
        func share(words: Int, takes: Int) -> Double {
            totalWords > 0 ? Double(words) / Double(totalWords) : (totalTakes > 0 ? Double(takes) / Double(totalTakes) : 0)
        }
        let categoryUsage = categories.map { category, tally in
            CategoryUsage(category: category, takes: tally.takes, words: tally.words,
                          share: share(words: tally.words, takes: tally.takes))
        }.sorted { ($0.words, $0.takes, $1.category.rawValue) > ($1.words, $1.takes, $0.category.rawValue) }
        let appUsage = apps.map { id, app in
            let name = app.tally.name ?? app.bundleID.flatMap(AppCategory.appName(bundleID:)) ?? app.bundleID ?? "Unknown"
            return AppUsage(id: id, bundleID: app.bundleID, name: name, host: app.host, category: app.category,
                            style: app.tally.styles.max { ($0.value, $1.key.rawValue) < ($1.value, $0.key.rawValue) }?.key,
                            takes: app.tally.takes, words: app.tally.words,
                            share: share(words: app.tally.words, takes: app.tally.takes))
        }.sorted { ($0.words, $0.takes, $1.id) > ($1.words, $1.takes, $0.id) }
        return (categoryUsage, appUsage)
    }

    // MARK: - Latency

    static func latency(_ rows: [InsightRow]) -> LatencySummary {
        let timed = rows.filter { $0.timings.totalMs != nil }
        var summary = LatencySummary()
        summary.total = UsageStatsAggregator.percentiles(timed.compactMap(\.timings.totalMs))
        summary.stages = stages(timed)
        for bucket in TakeLengthBucket.allCases {
            let inBucket = timed.filter { TakeLengthBucket(audioSeconds: $0.audioSeconds) == bucket }
            guard let total = UsageStatsAggregator.percentiles(inBucket.compactMap(\.timings.totalMs)) else { continue }
            summary.byBucket.append(BucketLatency(bucket: bucket, total: total, stages: stages(inBucket)))
        }
        let byDay = Dictionary(grouping: timed, by: \.day)
        summary.dailyMedians = byDay.keys.sorted().compactMap { day in
            median((byDay[day] ?? []).compactMap(\.timings.totalMs)).map { DayValue(day: day, value: $0) }
        }
        return summary
    }

    private static func stages(_ rows: [InsightRow]) -> StageMedians {
        var medians = StageMedians()
        medians.finalize = median(rows.compactMap(\.timings.finalizeMs))
        medians.encode = median(rows.compactMap(\.timings.encodeMs))
        medians.whisper = median(rows.compactMap(\.timings.whisperMs))
        medians.rules = median(rows.compactMap(\.timings.rulesMs))
        medians.cleanup = median(rows.compactMap(\.timings.cleanupMs))
        medians.guardAndFormat = median(rows.compactMap(\.timings.guardMs))
        medians.insert = median(rows.compactMap(\.timings.insertMs))
        medians.total = median(rows.compactMap(\.timings.totalMs))
        medians.other = median(rows.compactMap { row in
            row.timings.totalMs.map { max(0, $0 - (row.timings.whisperMs ?? 0) - (row.timings.cleanupMs ?? 0)) }
        })
        return medians
    }

    static func median(_ values: [Double]) -> Double? { UsageStatsAggregator.percentiles(values)?.p50Ms }
}
