import Foundation
import UtterCore

/// The figures and copy of the Insights page (DESIGN 10.2, 13, 14), kept apart from the views so every rule is
/// unit tested. Claims name their basis; units are spelled out.
enum InsightsText {
    // MARK: Takes and the toolbar subtitle

    /// Takes as every Hub screen counts them (DESIGN 13): delivered takes plus no-speech takes.
    static func takeCount(_ report: InsightsReport) -> Int { report.takes + report.noSpeechTakes }

    /// "62 takes since November 20", "14 takes in the last 7 days".
    static func subtitle(_ report: InsightsReport, calendar: Calendar = .current) -> String {
        let count = takeCount(report)
        let takes = HubFormat.takes(count)
        switch report.range {
        case .allTime:
            guard count > 0 else { return "Pace, words, fixes, streak and latency from your history on this Mac" }
            if report.firstDay >= report.today { return "\(takes) today" }
            return "\(takes) since \(monthDay(report.firstDay, calendar: calendar))"
        case .days(let n):
            return n <= 1 ? "\(takes) today" : "\(takes) in the last \(HubFormat.days(n))"
        }
    }

    /// "November 20", with the year when it is not this year.
    static func monthDay(_ day: LocalDay, calendar: Calendar = .current, now: Date = Date()) -> String {
        let date = day.start(in: calendar)
        let thisYear = calendar.component(.year, from: now) == day.year
        return thisYear ? date.formatted(.dateTime.day().month(.wide))
            : date.formatted(.dateTime.day().month(.wide).year())
    }

    /// "Nov 20", with the year when it is not the year of `today`.
    static func shortDay(_ day: LocalDay, today: LocalDay, calendar: Calendar = .current) -> String {
        let date = day.start(in: calendar)
        return day.year == today.year ? date.formatted(.dateTime.day().month(.abbreviated))
            : date.formatted(.dateTime.day().month(.abbreviated).year())
    }

    /// A span of days in the locale's day and month order: "Nov 20 to 30", "20 to 30 Nov", "Oct 28 to Nov 30".
    static func daySpan(_ first: LocalDay, _ last: LocalDay, calendar: Calendar = .current,
                        locale: Locale = .current) -> String {
        let start = first.start(in: calendar)
        let end = last.start(in: calendar)
        let style = Date.FormatStyle.dateTime.day().month(.abbreviated).locale(locale)
        guard first != last else { return start.formatted(style) }
        guard first.year == last.year, first.month == last.month else {
            return "\(start.formatted(style)) to \(end.formatted(style))"
        }
        let pattern = DateFormatter.dateFormat(fromTemplate: "dMMM", options: 0, locale: locale) ?? "MMM d"
        let dayFirst = (pattern.firstIndex(of: "d") ?? pattern.endIndex) < (pattern.firstIndex(of: "M") ?? pattern.endIndex)
        let month = start.formatted(Date.FormatStyle().month(.abbreviated).locale(locale))
        return dayFirst ? "\(first.day.formatted()) to \(last.day.formatted()) \(month)"
            : "\(month) \(first.day.formatted()) to \(last.day.formatted())"
    }

    // MARK: Speaking pace

    /// The gauge runs to 160 words per minute (ticks every 10, majors every 40), further for faster speakers.
    static func gaugeMax(_ wordsPerMinute: Double?) -> Double {
        max(160, ((wordsPerMinute ?? 0) / 40).rounded(.up) * 40)
    }

    /// "2.9× typing at 40 wpm": the ratio states its basis (DESIGN 9.3).
    static func typingRatio(_ ratio: Double?, typingWPM: Int) -> String? {
        guard let ratio, ratio > 0, typingWPM > 0 else { return nil }
        return "\(ratio.formatted(.number.precision(.fractionLength(1))))× typing at \(typingWPM) wpm"
    }

    // MARK: Words dictated

    static let bookPageWords = 275

    /// "About 9 college essays, or 22 book pages" (DESIGN 13: 650 and 275 words).
    static func wordsCaption(_ words: Int, short: Bool = false) -> String {
        let essays = Int((Double(words) / Double(Insights.essayWords)).rounded())
        let pages = Int((Double(words) / Double(bookPageWords)).rounded())
        if essays >= 1 {
            let essayText = HubFormat.count(essays, short ? "essay" : "college essay", short ? "essays" : "college essays")
            return "About \(essayText), or \(HubFormat.count(pages, "book page", "book pages"))"
        }
        if pages >= 1 { return "About \(HubFormat.count(pages, "book page", "book pages"))" }
        return words > 0 ? "Less than a book page so far" : "Nothing dictated in this range"
    }

    /// The paper stack draws one sheet per essay up to `maxSheets`; past that each sheet stands for a round
    /// number of essays, named beside the stack, so the drawing still encodes the count (DESIGN 9.10).
    static func paperSheets(essays: Double, maxSheets: Int = 12) -> (sheets: Double, essaysPerSheet: Int) {
        guard essays > Double(maxSheets) else { return (max(0, essays), 1) }
        let steps = [2, 5, 10, 20, 50, 100, 200, 500, 1_000, 2_000, 5_000, 10_000]
        let per = steps.first { essays / Double($0) <= Double(maxSheets) } ?? Int((essays / Double(maxSheets)).rounded(.up))
        return (essays / Double(per), per)
    }

    /// "1 hr, 39 min saved versus typing", or the typing time when talking took longer. `short` drops the basis
    /// for narrow cards; the chip's help tag keeps it.
    static func timeSaved(_ saved: TimeSaved, short: Bool = false) -> String? {
        let minutes = saved.savedMinutes
        let basis = short ? "" : " versus typing"
        if minutes >= 1 { return "\(duration(minutes: minutes)) saved\(basis)" }
        if minutes > 0 { return "\(Int((minutes * 60).rounded()).formatted()) s saved\(basis)" }
        guard saved.typingMinutes > 0 else { return nil }
        return "\(short ? "Typing takes" : "Typing these would take") \(duration(minutes: max(1, saved.typingMinutes)))"
    }

    /// "39 min", "1 hr, 39 min" in the locale's abbreviated units.
    static func duration(minutes: Double) -> String {
        let whole = max(1, Int(minutes.rounded()))
        let units: Set<Duration.UnitsFormatStyle.Unit> = whole >= 60 ? [.hours, .minutes] : [.minutes]
        return Duration.seconds(whole * 60).formatted(.units(allowed: units, width: .abbreviated, maximumUnitCount: 2))
    }

    // MARK: Fixes made

    /// The fixes split (DESIGN 9.9). The word diff from the Whisper text to the inserted text already holds the
    /// dictionary's replacements, so those of the measured takes are taken out of "restarts and rewording" and the
    /// three parts add up to the headline.
    struct Fixes: Equatable {
        var fillers: Int
        var rewording: Int
        var dictionary: Int
        /// Words spoken in the measured takes, the base of the share.
        var spokenWords: Int
        var measuredTakes: Int
        var eligibleTakes: Int

        var total: Int { fillers + rewording + dictionary }
        /// The fixes as a share of the words spoken, nil before any measured words.
        var share: Double? { spokenWords > 0 ? Double(total) / Double(spokenWords) : nil }
        /// Takes saved before counts existed whose text is gone are not measured.
        var partlyMeasured: Bool { measuredTakes < eligibleTakes }
    }

    static func fixes(_ report: InsightsReport) -> Fixes {
        let all = report.corrections.all
        let dictionary = max(0, report.corrections.dictionary)
        return Fixes(fillers: all.fillers, rewording: max(0, all.corrected - all.fillers - dictionary),
                     dictionary: dictionary, spokenWords: all.rawWords, measuredTakes: all.takes,
                     eligibleTakes: report.corrections.eligibleTakes)
    }

    /// "Cleanup used on 45 of 62 takes", or "Measured on 40 of 58 takes" while older takes lack counts.
    static func fixesCaption(_ report: InsightsReport) -> String {
        let fixes = fixes(report)
        if fixes.partlyMeasured {
            return "Measured on \(fixes.measuredTakes.formatted()) of \(HubFormat.takes(fixes.eligibleTakes))"
        }
        let count = takeCount(report)
        guard count > 0 else { return "Cleanup has not run yet" }
        return "Cleanup used on \(report.cleanup.used.formatted()) of \(HubFormat.takes(count))"
    }

    // MARK: Streak

    /// The line under the streak figure.
    static func streakCaption(_ streak: StreakSummary) -> String {
        if streak.current == 0 { return streak.firstDay == nil ? "Your first take starts one" : "Take one today to start again" }
        if !streak.todayActive { return "Talk today to keep it going" }
        if streak.current >= streak.best && streak.current > 1 { return "Your longest yet" }
        if streak.current == 1 && streak.best <= 1 { return "Day one" }
        return "Your best is \(HubFormat.days(streak.best))"
    }

    /// Days in the range: from day one for all time.
    static func rangeDays(_ report: InsightsReport) -> Int { max(1, report.daily.count) }

    /// "November", "Oct to Nov": the months of the calendar's days so far.
    static func calendarTitle(_ heatmap: Heatmap, today: LocalDay, calendar: Calendar = .current) -> String {
        let shown = heatmap.days.filter { !$0.isFuture }.map(\.day)
        guard let first = shown.first else { return "" }
        let last = shown.last ?? today
        let start = first.start(in: calendar)
        guard first.month != last.month || first.year != last.year else {
            return start.formatted(.dateTime.month(.wide))
        }
        let end = last.start(in: calendar)
        return "\(start.formatted(.dateTime.month(.abbreviated))) to \(end.formatted(.dateTime.month(.abbreviated)))"
    }

    /// Below five weeks the streak card shows a calendar of the weeks since day one; from five weeks on a
    /// 13-week grid (DESIGN 9.7).
    static func usesWeekGrid(_ heatmap: Heatmap) -> Bool { heatmap.weeks >= 5 }

    // MARK: Where your words go

    /// One row of "Where your words go": a category with its apps (a browser by site).
    struct CategoryRow: Identifiable, Equatable {
        var category: AppCategory
        /// The app with the most words in the category, for the icon.
        var bundleID: String?
        /// "Conductor and github.com · 57 takes".
        var detail: String
        var share: Double
        var words: Int
        var takes: Int
        var id: AppCategory { category }
    }

    /// The muted line under the rows.
    enum CategoryFooter: Equatable {
        /// Messages, email or docs with no words yet.
        case unused([AppCategory])
        /// Categories past the rows that fit, with their shares.
        case more([CategoryUsage])
    }

    static let everydayCategories: [AppCategory] = [.messaging, .email, .docs]

    /// Two rows and a footer fit the card; three rows fit when there is nothing for the footer to say.
    static func categoryLayout(_ report: InsightsReport, maxRows: Int = 2) -> (rows: [CategoryRow], footer: CategoryFooter?) {
        let used = report.categories.filter { $0.takes > 0 }
        let unused = everydayCategories.filter { category in !used.contains { $0.category == category } }
        // One more row takes the footer's place when it would be the last category
        let rowCount = used.count <= maxRows + 1 ? used.count : maxRows
        let rows = used.prefix(rowCount).map { usage in
            let apps = report.apps.filter { $0.category == usage.category }
            return CategoryRow(category: usage.category, bundleID: apps.first?.bundleID,
                               detail: "\(appList(apps)) · \(HubFormat.takes(usage.takes))",
                               share: usage.share, words: usage.words, takes: usage.takes)
        }
        let rest = Array(used.dropFirst(rowCount))
        if !rest.isEmpty { return (rows, .more(rest)) }
        if used.count > maxRows || unused.isEmpty { return (rows, nil) }
        return (rows, .unused(unused))
    }

    /// "Conductor", "Conductor and github.com", "Conductor, Zed and 3 more". A browser row is named by its site.
    static func appList(_ apps: [AppUsage]) -> String {
        let names = apps.map { $0.host ?? $0.name }
        switch names.count {
        case 0: return "No app recorded"
        case 1: return names[0]
        case 2: return "\(names[0]) and \(names[1])"
        default: return "\(names[0]), \(names[1]) and \(names.count - 2) more"
        }
    }

    /// "95%", "<1%" for a sliver, "None" for zero.
    static func share(_ fraction: Double) -> String {
        if fraction <= 0 { return "None" }
        if fraction < 0.005 { return "<1%" }
        return HubFormat.percent(fraction)
    }

    /// `names` caps the categories named in a "more" footer; the rest are counted.
    static func footerText(_ footer: CategoryFooter, names: Int = 3) -> String {
        switch footer {
        case .unused(let categories):
            let labels = categories.map { category -> String in
                switch category {
                case .messaging: "messages"
                case .email: "email"
                case .docs: "docs"
                default: category.displayName.lowercased()
                }
            }
            return "No \(join(labels, last: "or")) yet"
        case .more(let rest):
            // A kind with takes but no words (Command Mode only) is named without a share
            let shown = rest.prefix(max(1, names)).map { usage in
                usage.share > 0 ? "\(usage.category.displayName) \(share(usage.share))" : usage.category.displayName
            }
            let extra = rest.count - shown.count
            return "Also \(extra > 0 ? shown.joined(separator: ", ") + " and \(extra) more" : join(shown, last: "and"))"
        }
    }

    /// "a", "a or b", "a, b or c".
    static func join(_ items: [String], last word: String) -> String {
        guard items.count > 1 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " \(word) " + (items.last ?? "")
    }

    // MARK: Key up to text

    /// "90% of takes land under 1.4 s": the p90 rounded up, so "under" stays true.
    static func p90Caption(_ p90Ms: Double) -> String {
        let tenths = (p90Ms / 100).rounded(.up) / 10
        return "90% of takes land under \(tenths.formatted(.number.precision(.fractionLength(1)))) s"
    }

    /// "0.81": seconds with two decimals, the unit set apart.
    static func seconds(_ ms: Double) -> String {
        (ms / 1000).formatted(.number.precision(.fractionLength(2)))
    }

    /// The bucket that tells the story: the longest one, when long takes wait on cleanup (DESIGN 9.1, 9.4).
    static func highlightedBucket(_ latency: LatencySummary) -> TakeLengthBucket? {
        latency.longTakesWaitOnCleanup ? .over90s : nil
    }

    /// The one-line insight under the stage bar: a fact and its consequence (DESIGN 14).
    static func latencyInsight(_ latency: LatencySummary, progressiveCleanup: Bool) -> String {
        let short = latency.byBucket.first { $0.bucket == .under15s }?.total.p50Ms
        let shortLine = short.map { ms in
            ms < 500 ? "Short ones land in under half a second." : "Short ones land in \(HubFormat.latency(ms: ms))."
        }
        if latency.longTakesWaitOnCleanup {
            if !progressiveCleanup {
                return "Long takes wait on cleanup after you let go. Cleaning them while you speak cuts that wait."
            }
            return ["Long takes wait on cleanup to finish after you let go.", shortLine].compactMap { $0 }.joined(separator: " ")
        }
        let whisper = latency.stages.whisper ?? 0
        let cleanup = latency.stages.cleanup ?? 0
        if whisper > 0, whisper >= cleanup {
            return ["Most of the wait is Whisper turning speech into text.", shortLine].compactMap { $0 }.joined(separator: " ")
        }
        if let total = latency.total {
            return "A typical take lands \(HubFormat.latency(ms: total.p50Ms)) after you let go."
        }
        return "Timings show up after your first take."
    }
}
