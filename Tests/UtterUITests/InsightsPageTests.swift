import Foundation
import Testing
import UtterCore
@testable import UtterUI

/// The figures and copy of the Insights page (DESIGN 10.2, 13, 14) on synthetic reports shaped like real use:
/// long developer prompts in Conductor, a few AI chat takes in Chrome. The views are checked by yapnip-render.
@Suite struct InsightsTextTests {
    private static let today = LocalDay(year: 2026, month: 11, day: 30)

    private static func report(_ range: InsightsRange = .allTime, firstDay: LocalDay = LocalDay(year: 2026, month: 11, day: 20))
        -> InsightsReport {
        var report = InsightsReport(range: range, firstDay: firstDay, today: today, typingWPM: 40)
        report.takes = 61
        report.noSpeechTakes = 1
        report.dictationTakes = 61
        report.words = 6_071
        report.cleanup.used = 44
        report.corrections.eligibleTakes = 61
        report.corrections.all.takes = 61
        report.corrections.all.rawWords = 6_331
        report.corrections.all.removed = 230
        report.corrections.all.changed = 25
        report.corrections.all.added = 5
        report.corrections.all.fillers = 141
        report.corrections.dictionary = 1
        // Command Mode instructions and unmeasured takes apply dictionary entries too; the split leaves them out.
        report.dictionaryFixes = 3
        return report
    }

    private static func usage(_ category: AppCategory, takes: Int, words: Int, share: Double) -> CategoryUsage {
        CategoryUsage(category: category, takes: takes, words: words, share: share)
    }

    private static func app(_ id: String, name: String, host: String? = nil, category: AppCategory, words: Int) -> AppUsage {
        AppUsage(id: id + (host.map { "|" + $0 } ?? ""), bundleID: id, name: name, host: host, category: category, style: nil,
                 takes: 1, words: words, share: 0)
    }

    // MARK: Takes and the subtitle

    @Test func everyScreenCountsDeliveredAndNoSpeechTakes() {
        let report = Self.report()
        #expect(InsightsText.takeCount(report) == 62)
        #expect(InsightsText.subtitle(report).hasPrefix("62 takes since "))
        #expect(InsightsText.subtitle(Self.report(.week)) == "62 takes in the last 7 days")
        #expect(InsightsText.subtitle(Self.report(.month)) == "62 takes in the last 30 days")
        #expect(InsightsText.subtitle(Self.report(firstDay: Self.today)) == "62 takes today")
    }

    @Test func daySpansFollowTheLocaleDayAndMonthOrder() {
        let first = LocalDay(year: 2026, month: 11, day: 20)
        let us = Locale(identifier: "en_US")
        #expect(InsightsText.daySpan(first, Self.today, locale: us) == "Nov 20 to 30")
        #expect(InsightsText.daySpan(first, Self.today, locale: Locale(identifier: "en_GB")) == "20 to 30 Nov")
        #expect(InsightsText.daySpan(LocalDay(year: 2026, month: 10, day: 28), Self.today, locale: us) == "Oct 28 to Nov 30")
        #expect(InsightsText.daySpan(Self.today, Self.today, locale: us) == "Nov 30")
    }

    // MARK: Pace and words

    @Test func paceRatioStatesItsBasisAndTheGaugeFitsFastSpeakers() {
        #expect(InsightsText.typingRatio(2.875, typingWPM: 40) == "2.9× typing at 40 wpm")
        #expect(InsightsText.typingRatio(nil, typingWPM: 40) == nil)
        #expect(InsightsText.gaugeMax(115) == 160)
        #expect(InsightsText.gaugeMax(175) == 200)
        #expect(InsightsText.gaugeMax(nil) == 160)
    }

    @Test func wordsAsEssaysAndBookPages() {
        #expect(InsightsText.wordsCaption(6_074) == "About 9 college essays, or 22 book pages")
        #expect(InsightsText.wordsCaption(6_074, short: true) == "About 9 essays, or 22 book pages")
        #expect(InsightsText.wordsCaption(600) == "About 1 college essay, or 2 book pages")
        #expect(InsightsText.wordsCaption(300) == "About 1 book page")
        #expect(InsightsText.wordsCaption(100) == "Less than a book page so far")
        #expect(InsightsText.wordsCaption(0) == "Nothing dictated in this range")
    }

    @Test func paperStackKeepsEncodingTheCountWhenItGrows() {
        let few = InsightsText.paperSheets(essays: 9.3)
        #expect(few.sheets == 9.3 && few.essaysPerSheet == 1)
        #expect(InsightsText.paperSheets(essays: 12).essaysPerSheet == 1)
        #expect(InsightsText.paperSheets(essays: 13).essaysPerSheet == 2)
        let many = InsightsText.paperSheets(essays: 28)
        #expect(many.essaysPerSheet == 5)
        #expect(abs(many.sheets - 5.6) < 0.001)
        #expect(InsightsText.paperSheets(essays: 4_000).sheets <= 12)
    }

    @Test func timeSavedNamesItsBasisAndShortens() {
        let saved = TimeSaved(words: 6_000, audioSeconds: 3_000, typingWPM: 40)
        let full = InsightsText.timeSaved(saved)
        #expect(full?.hasSuffix(" saved versus typing") == true)
        #expect(InsightsText.timeSaved(saved, short: true)?.hasSuffix(" saved") == true)
        let slow = TimeSaved(words: 40, audioSeconds: 120, typingWPM: 40)
        #expect(InsightsText.timeSaved(slow)?.hasPrefix("Typing these would take ") == true)
        #expect(InsightsText.timeSaved(TimeSaved(words: 0, audioSeconds: 0, typingWPM: 40)) == nil)
    }

    // MARK: Fixes

    @Test func fixesAddUpToTheHeadlineWithTheDictionaryCarvedOut() {
        let fixes = InsightsText.fixes(Self.report())
        #expect(fixes.fillers == 141)
        #expect(fixes.dictionary == 1)
        #expect(fixes.rewording == 260 - 141 - 1)
        #expect(fixes.total == 260)
        #expect(abs((fixes.share ?? 0) - 260.0 / 6_331) < 0.0001)
        #expect(InsightsText.fixesCaption(Self.report()) == "Cleanup used on 44 of 62 takes")
    }

    @Test func olderTakesWithoutCountsAreNamed() {
        var report = Self.report()
        report.corrections.all.takes = 40
        #expect(InsightsText.fixesCaption(report) == "Measured on 40 of 61 takes")
        var empty = InsightsReport(range: .month, firstDay: Self.today, today: Self.today, typingWPM: 40)
        empty.dictionaryFixes = 0
        #expect(InsightsText.fixes(empty).share == nil)
        #expect(InsightsText.fixes(empty).total == 0)
    }

    // MARK: Streak

    @Test func streakCaptions() {
        var streak = StreakSummary()
        #expect(InsightsText.streakCaption(streak) == "Your first take starts one")
        streak.firstDay = Self.today.adding(days: -20)
        #expect(InsightsText.streakCaption(streak) == "Take one today to start again")
        streak.current = 11
        streak.best = 11
        streak.todayActive = true
        #expect(InsightsText.streakCaption(streak) == "Your longest yet")
        streak.todayActive = false
        #expect(InsightsText.streakCaption(streak) == "Talk today to keep it going")
        streak.todayActive = true
        streak.current = 3
        #expect(InsightsText.streakCaption(streak) == "Your best is 11 days")
        streak.current = 1
        streak.best = 1
        #expect(InsightsText.streakCaption(streak) == "Day one")
    }

    @Test func calendarBecomesAGridFromFiveWeeks() {
        #expect(!InsightsText.usesWeekGrid(Heatmap(weeks: 4)))
        #expect(InsightsText.usesWeekGrid(Heatmap(weeks: 5)))
        let days = LocalDay.span(LocalDay(year: 2026, month: 11, day: 15), LocalDay(year: 2026, month: 12, day: 5))
            .map { HeatmapDay(day: $0, isFuture: $0 > Self.today) }
        let november = InsightsText.calendarTitle(Heatmap(weeks: 3, days: days), today: Self.today)
        #expect(!november.contains(" to "))
        let spanning = LocalDay.span(LocalDay(year: 2026, month: 10, day: 25), Self.today).map { HeatmapDay(day: $0) }
        #expect(InsightsText.calendarTitle(Heatmap(weeks: 6, days: spanning), today: Self.today).contains(" to "))
    }

    // MARK: Where your words go

    @Test func twoCategoriesLeaveRoomForTheUnusedLine() {
        var report = Self.report()
        report.categories = [Self.usage(.coding, takes: 56, words: 5_741, share: 0.946),
                             Self.usage(.aiChat, takes: 5, words: 330, share: 0.054)]
        report.apps = [Self.app("com.conductor.app", name: "Conductor", category: .coding, words: 5_700),
                       Self.app("com.google.Chrome", name: "Google Chrome", host: "github.com", category: .coding, words: 41),
                       Self.app("com.google.Chrome", name: "Google Chrome", host: "claude.ai", category: .aiChat, words: 330)]
        let layout = InsightsText.categoryLayout(report)
        #expect(layout.rows.map(\.category) == [.coding, .aiChat])
        #expect(layout.rows[0].detail == "Conductor and github.com · 56 takes")
        #expect(layout.rows[0].bundleID == "com.conductor.app")
        #expect(layout.rows[1].detail == "claude.ai · 5 takes")
        #expect(layout.footer == .unused([.messaging, .email, .docs]))
        #expect(InsightsText.footerText(.unused([.messaging, .email, .docs])) == "No messages, email or docs yet")
        #expect(InsightsText.footerText(.unused([.email])) == "No email yet")
    }

    @Test func aThirdCategoryTakesTheFooterAndMoreFold() {
        var report = Self.report()
        report.categories = [Self.usage(.coding, takes: 50, words: 5_000, share: 0.8),
                             Self.usage(.messaging, takes: 5, words: 1_000, share: 0.16),
                             Self.usage(.email, takes: 2, words: 250, share: 0.04)]
        let three = InsightsText.categoryLayout(report)
        #expect(three.rows.count == 3)
        #expect(three.footer == nil)
        report.categories += [Self.usage(.docs, takes: 1, words: 12, share: 0.002), Self.usage(.web, takes: 1, words: 0, share: 0)]
        let folded = InsightsText.categoryLayout(report)
        #expect(folded.rows.count == 2)
        guard case .more(let rest)? = folded.footer else {
            Issue.record("expected the remaining categories in the footer")
            return
        }
        #expect(rest.map(\.category) == [.email, .docs, .web])
        #expect(InsightsText.footerText(.more(rest)) == "Also Email 4%, Docs and tasks <1% and Web")
        #expect(InsightsText.footerText(.more(rest), names: 1) == "Also Email 4% and 2 more")
    }

    @Test func appListsAndShares() {
        #expect(InsightsText.appList([]) == "No app recorded")
        let apps = ["Conductor", "Zed", "Cursor", "Xcode"].map { Self.app("id.\($0)", name: $0, category: .coding, words: 1) }
        #expect(InsightsText.appList(apps) == "Conductor, Zed and 2 more")
        #expect(InsightsText.share(0) == "None")
        #expect(InsightsText.share(0.003) == "<1%")
        #expect(InsightsText.share(0.946) == "95%")
    }

    // MARK: Key up to text

    @Test func p90RoundsUpSoUnderStaysTrue() {
        #expect(InsightsText.p90Caption(1_330) == "90% of takes land under 1.4 s")
        #expect(InsightsText.p90Caption(1_300) == "90% of takes land under 1.3 s")
        #expect(InsightsText.p90Caption(1_301) == "90% of takes land under 1.4 s")
        #expect(InsightsText.seconds(797) == "0.80")
    }

    @Test func latencyInsightStatesTheFactAndItsConsequence() {
        var latency = LatencySummary()
        latency.total = LatencyPercentiles(p50Ms: 800, p90Ms: 1_330, count: 61)
        latency.byBucket = [
            BucketLatency(bucket: .under15s, total: LatencyPercentiles(p50Ms: 455, p90Ms: 500, count: 20), stages: StageMedians()),
            BucketLatency(bucket: .over90s, total: LatencyPercentiles(p50Ms: 1_231, p90Ms: 1_800, count: 12),
                          stages: { var s = StageMedians(); s.cleanup = 830; s.total = 1_231; return s }()),
        ]
        #expect(latency.longTakesWaitOnCleanup)
        #expect(InsightsText.highlightedBucket(latency) == .over90s)
        #expect(InsightsText.latencyInsight(latency, progressiveCleanup: true)
                == "Long takes wait on cleanup to finish after you let go. Short ones land in under half a second.")
        #expect(InsightsText.latencyInsight(latency, progressiveCleanup: false).contains("while you speak"))

        latency.byBucket = [latency.byBucket[0]]
        latency.stages.whisper = 350
        latency.stages.cleanup = 200
        #expect(InsightsText.highlightedBucket(latency) == nil)
        #expect(InsightsText.latencyInsight(latency, progressiveCleanup: true).hasPrefix("Most of the wait is Whisper"))

        latency.stages.whisper = nil
        #expect(InsightsText.latencyInsight(latency, progressiveCleanup: true) == "A typical take lands 0.80 s after you let go.")
    }

    @Test func firstRunIsNoTakeInAnyRange() {
        let empty = InsightsReport(range: .month, firstDay: Self.today.adding(days: -29), today: Self.today, typingWPM: 40)
        #expect(InsightsPageData(report: empty).isFirstRun)
        var quietWeek = empty
        quietWeek.streak.firstDay = Self.today.adding(days: -40)
        #expect(!InsightsPageData(report: quietWeek).isFirstRun)
        #expect(!InsightsPageData(report: Self.report()).isFirstRun)
    }
}
