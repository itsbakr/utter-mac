import Foundation
import Testing
@testable import UtterCore

/// Insights, Home and the local "today" (SPEC 9.10) on a synthetic history shaped like real use: long
/// developer prompts in Conductor, a few AI chat takes in Chrome. Monday 30 Nov 2026, 3 PM in California.
@Suite struct InsightsTests {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        calendar.firstWeekday = 2
        return calendar
    }()

    private static let today = LocalDay(year: 2026, month: 11, day: 30)
    private static let now = at(0, 15)

    /// `daysAgo` before today at `hour`:`minute` in California.
    private static func at(_ daysAgo: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        let day = today.adding(days: -daysAgo)
        return calendar.date(from: DateComponents(year: day.year, month: day.month, day: day.day, hour: hour,
                                                  minute: minute))!
    }

    private static let filler = "so like the queue worker should um retry three times and then like log the error"
    private static let clean = "The queue worker should retry three times and then log the error."

    private struct Take {
        var record: HistoryRecord
        var words: Int { record.finalText.map(TextTools.wordCount) ?? 0 }
    }

    private static func take(_ daysAgo: Int, _ hour: Int, minute: Int = 0, status: TakeStatus = .inserted,
                             mode: DictationMode = .dictation, app: String? = "com.conductor.app",
                             name: String? = "Conductor", domain: String? = nil, style: AppStyle = .general,
                             seconds: Double, raw: String? = filler, final: String? = clean, total: Double? = nil,
                             whisper: Double? = nil, cleanup: Double? = nil, skip: SkipReason? = nil,
                             fallback: FallbackReason? = nil, dictionary: Int = 0, snippets: Int = 0) -> HistoryRecord {
        var timings = StageTimings()
        timings.totalMs = total
        timings.whisperMs = whisper
        timings.cleanupMs = cleanup
        timings.insertMs = total.map { _ in 34 }
        return HistoryRecord(id: TakeID(), createdAt: at(daysAgo, hour, minute), status: status, mode: mode,
                             appBundleID: app, appName: name, domain: domain, style: style, audioSeconds: seconds,
                             voicedSeconds: seconds * 0.8, rawText: raw, finalText: final, skipReason: skip,
                             fallbackReason: fallback, timings: timings, dictionaryUses: dictionary,
                             snippetUses: snippets)
    }

    private static let longRaw = Array(repeating: filler, count: 12).joined(separator: " ")
    private static let longClean = Array(repeating: clean, count: 12).joined(separator: " ")

    private static func history() -> [HistoryRecord] {
        [
            // Today: two Conductor prompts, a Command Mode take, a failed take and no speech.
            take(0, 10, seconds: 20, total: 600, whisper: 300, cleanup: 250, dictionary: 1),
            take(0, 14, seconds: 120, raw: longRaw, final: longClean, total: 1_300, whisper: 350, cleanup: 800,
                 snippets: 1),
            take(0, 14, minute: 30, mode: .command, seconds: 6, raw: "make it shorter", final: "Retry, then log."),
            take(0, 11, status: .failed, seconds: 30, total: nil),
            take(0, 12, status: .noSpeech, seconds: 2, raw: nil, final: nil),
            // Yesterday 23:30 in California is today in UTC: still yesterday here.
            take(1, 23, minute: 30, app: "com.google.Chrome", name: "Google Chrome", domain: "claude.ai",
                 style: .aiChat, seconds: 30, raw: "what does the retry header mean", final: "What does the retry header mean?",
                 total: 700, whisper: 320, cleanup: nil, skip: .shortAndClean),
            take(2, 9, status: .copied, app: "com.google.Chrome", name: "Google Chrome", seconds: 50, total: 1_000,
                 whisper: 340, cleanup: 450, fallback: .rateLimited),
            take(4, 9, app: "com.example.unknown", name: nil, seconds: 10, total: 450, whisper: 280, cleanup: nil),
            take(5, 9, seconds: 8, total: 400, whisper: 250, cleanup: nil),
            // A four-day run a month ago, and day one.
            take(35, 9, seconds: 20, total: 700),
            take(34, 9, seconds: 20, total: 700),
            take(33, 9, seconds: 20, total: 700),
            take(32, 9, seconds: 20, total: 700),
            take(40, 9, seconds: 20, total: 700),
        ]
    }

    private func makeStore(_ records: [HistoryRecord] = history()) async throws -> (HistoryStore, URL) {
        let dir = FileManager.default.temporaryDirectory.appending(path: "utter-insights-\(UUID().uuidString)")
        let store = try HistoryStore(url: dir.appending(path: "history.sqlite"), calendar: Self.calendar)
        try await store.upsert(records)
        return (store, dir)
    }

    private func words(_ records: [HistoryRecord]) -> Int {
        records.filter { $0.mode == .dictation && [.inserted, .copied].contains($0.status) }
            .reduce(0) { $0 + TextTools.wordCount($1.finalText ?? "") }
    }

    @Test func monthReportCountsWordsTakesAndCorrections() async throws {
        let (store, dir) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let report = await store.insights(range: .month, typingWPM: 40, now: Self.now)
        let inRange = Self.history().filter { $0.createdAt >= Self.at(29, 0) }

        #expect(report.firstDay == LocalDay(year: 2026, month: 11, day: 1) && report.today == Self.today)
        #expect(report.takes == 7 && report.dictationTakes == 6 && report.commandTakes == 1)
        #expect(report.noSpeechTakes == 1 && report.failedTakes == 1)
        #expect(report.words == words(inRange))                       // Command Mode output is not dictated words
        #expect(report.dictionaryFixes == 1 && report.snippetUses == 1)
        #expect(report.daily.count == 30 && report.daily.last?.takes == 3)
        #expect(report.daily.reduce(0) { $0 + $1.words } == report.words)

        let fillerWords = TextTools.wordCount(Self.filler)
        let corrections = report.corrections
        #expect(corrections.eligibleTakes == 6 && corrections.all.takes == 6)
        // Four one-sentence takes and one of 12 sentences; each sentence loses so, like, um and like.
        #expect(corrections.all.removed == 4 * 4 + 12 * 4)
        #expect(corrections.all.fillers == 4 * 3 + 12 * 3)
        #expect(corrections.byRules.takes == 2 && corrections.byCleanup.takes == 4)
        #expect(corrections.all.rawWords == fillerWords * 16 + 6 && report.spokenWords == corrections.all.rawWords)
        #expect(abs((corrections.all.removedShare ?? 0) - 64.0 / Double(fillerWords * 16 + 6)) < 1e-9)
        #expect(report.cleanup.used == 4 && report.cleanup.skipped == [.shortAndClean: 1]
            && report.cleanup.fallbacks == [.rateLimited: 1])
    }

    @Test func paceAndTimeSaved() async throws {
        let (store, dir) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let report = await store.insights(range: .month, typingWPM: 40, now: Self.now)
        let voiced = (20 + 120 + 30 + 50 + 10 + 8) * 0.8
        #expect(abs(report.voicedSeconds - voiced) < 1e-9)
        let pace = try #require(report.pace.wordsPerMinute)
        #expect(abs(pace - Double(report.spokenWords) * 60 / voiced) < 1e-9)
        #expect(abs((report.pace.typingRatio ?? 0) - pace / 40) < 1e-9)
        #expect(report.pace.byDay.map(\.day) == [5, 4, 2, 1, 0].map { Self.today.adding(days: -$0) })
        #expect(report.pace.rollingWordsPerMinute != nil)
        #expect(abs(report.timeSaved.typingMinutes - Double(report.words) / 40) < 1e-9)
        #expect(abs(report.timeSaved.talkingMinutes - 238.0 / 60) < 1e-9)
        #expect(report.timeSaved.savedMinutes == max(0, report.timeSaved.typingMinutes - report.timeSaved.talkingMinutes))
        #expect(report.essays == Double(report.words) / 650)
    }

    @Test func categoriesAndApps() async throws {
        let (store, dir) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let report = await store.insights(range: .month, now: Self.now)
        let byCategory = Dictionary(uniqueKeysWithValues: report.categories.map { ($0.category, $0) })
        #expect(byCategory[.coding]?.takes == 4 && byCategory[.aiChat]?.takes == 1)
        #expect(byCategory[.web]?.takes == 1 && byCategory[.other]?.takes == 1)
        #expect(report.categories.first?.category == .coding)
        #expect(abs(report.categories.reduce(0) { $0 + $1.share } - 1) < 1e-9)
        let chat = try #require(report.apps.first { $0.host == "claude.ai" })
        #expect(chat.id == "com.google.Chrome|claude.ai" && chat.name == "Google Chrome" && chat.category == .aiChat)
        #expect(chat.style == .aiChat)
        let web = try #require(report.apps.first { $0.id == "com.google.Chrome" })
        #expect(web.host == nil && web.category == .web)
        #expect(report.apps.first?.name == "Conductor" && report.apps.first?.takes == 4)
        #expect(report.apps.contains { $0.bundleID == "com.example.unknown" && $0.name == "com.example.unknown" })
    }

    @Test func streakHeatmapAndBestDay() async throws {
        let (store, dir) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let report = await store.insights(range: .allTime, now: Self.now)
        let streak = report.streak
        #expect(streak.current == 3 && streak.best == 4 && streak.todayActive)
        #expect(streak.firstDay == Self.today.adding(days: -40) && report.firstDay == streak.firstDay)
        #expect(streak.activeDays == 10)
        #expect(streak.lastSevenDays == [false, true, true, false, true, true, true])
        #expect(streak.bestDay?.day == Self.today)

        let heatmap = report.heatmap
        // Day one (a Saturday) is in the week of 19 Oct; weeks start on Monday here.
        #expect(heatmap.firstWeekday == 2 && heatmap.weeks == 7 && heatmap.days.count == 49)
        #expect(heatmap.days.first?.day == LocalDay(year: 2026, month: 10, day: 19))
        #expect(heatmap.days.filter(\.isFuture).count == 6)
        #expect(heatmap.days.filter(\.isBeforeFirstDay).count == 2)
        #expect(heatmap.days.filter { $0.level > 0 }.count == 10)
        #expect(heatmap.days.first { $0.isToday }?.level == 4 && heatmap.days.first { $0.isToday }?.isBestDay == true)
        #expect(heatmap.days.filter(\.isBestDay).count == 1)

        // With no take yet today the streak counts back from yesterday.
        let tomorrow = Self.calendar.date(byAdding: .day, value: 1, to: Self.now)!
        let next = await store.insights(range: .week, now: tomorrow).streak
        #expect(next.current == 3 && !next.todayActive && next.lastSevenDays.last == false)
        // A missed day ends it.
        let later = Self.calendar.date(byAdding: .day, value: 2, to: Self.now)!
        #expect(await store.insights(range: .week, now: later).streak.current == 0)
    }

    @Test func latencyByLengthAndStage() async throws {
        let (store, dir) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let latency = await store.insights(range: .month, now: Self.now).latency
        #expect(latency.total == LatencyPercentiles(p50Ms: 600, p90Ms: 1_300, count: 6))
        #expect(latency.byBucket.map(\.bucket) == [.under15s, .from15to40s, .from40to90s, .over90s])
        #expect(latency.byBucket.first { $0.bucket == .under15s }?.total.count == 2)
        #expect(latency.byBucket.first { $0.bucket == .over90s }?.stages.cleanup == 800)
        #expect(latency.longTakesWaitOnCleanup)
        #expect(latency.stages.whisper == 300 && latency.stages.insert == 34)
        #expect(latency.stages.cleanup == 450)                       // over the three takes that called it
        #expect(latency.dailyMedians.count == 5 && latency.dailyMedians.last?.value == 600)
    }

    @Test func todayIsTheLocalDayNotGroqsDay() async throws {
        let (store, dir) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let lateYesterday = Self.at(1, 23, 45)
        #expect(QuotaTracker.dayKey(lateYesterday) == "2026-11-30")
        let yesterday = await store.today(now: lateYesterday)
        #expect(yesterday.day == Self.today.adding(days: -1) && yesterday.takes == 1)
        let today = await store.today(now: Self.now)
        #expect(today.takes == 3 && today.words == words(Array(Self.history().prefix(2))))
        // The menu, sidebar and Home count the no-speech take as History and Insights do.
        #expect(today.noSpeechTakes == 1 && today.shownTakes == 4)
        #expect(await store.dayTotals(Self.today.adding(days: -3)) == DayTotals(day: Self.today.adding(days: -3)))
    }

    @Test func noSpeechTakesAreShownButNeverMakeADayActive() async throws {
        let silent = Self.take(3, 9, status: .noSpeech, seconds: 4, raw: nil, final: nil)
        let (store, dir) = try await makeStore([silent])
        defer { try? FileManager.default.removeItem(at: dir) }
        let day = await store.dayTotals(Self.today.adding(days: -3))
        #expect(day == DayTotals(day: Self.today.adding(days: -3), noSpeechTakes: 1))
        #expect(!day.isActive && day.shownTakes == 1)
        let report = await store.insights(range: .month, now: Self.now)
        #expect(report.streak.activeDays == 0 && report.streak.firstDay == nil && report.noSpeechTakes == 1)
    }

    @Test func fixesCountOnlyTheMeasuredDictationTakes() {
        let measured = TakeCounts(rawWords: 20, finalWords: 16, removedWords: 4, fillerWords: 3)
        func row(_ mode: DictationMode = .dictation, words: Int, counts: TakeCounts? = nil, dictionary: Int = 0,
                 skip: SkipReason? = nil) -> InsightRow {
            InsightRow(createdAt: Self.now.timeIntervalSince1970, day: Self.today, status: .inserted, mode: mode,
                       style: .general, audioSeconds: 12, voicedSeconds: 10, words: words, counts: counts,
                       skipReason: skip, dictionaryUses: dictionary)
        }
        let rows = [
            row(words: 16, counts: measured, dictionary: 1),
            // A Command Mode instruction with a dictionary term, and a take whose text went before it was measured.
            row(.command, words: 30, dictionary: 2),
            row(words: 12, dictionary: 1),
            // "Press enter" alone has no words to measure.
            row(words: 0, skip: .pressEnterOnly),
        ]
        let report = InsightsAggregator.report(rows: rows, allDays: [:], rolling: [], range: .month, today: Self.today,
                                               typingWPM: 40, firstWeekday: 2)
        #expect(report.dictionaryFixes == 4 && report.corrections.dictionary == 1)
        #expect(report.corrections.eligibleTakes == 2 && report.corrections.all.takes == 1)
    }

    @Test func homeSnapshot() async throws {
        let (store, dir) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let home = await store.home(typingWPM: 40, now: Self.now, recentLimit: 4)
        let history = Self.history()
        #expect(home.today.takes == 3 && home.today.shownTakes == 4)
        #expect(home.wordsByHour[10] == TextTools.wordCount(Self.clean))
        #expect(home.wordsByHour[14] == TextTools.wordCount(Self.longClean))
        #expect(home.wordsByHour.reduce(0, +) == home.today.words)
        let lastWeek = words(history.filter { $0.createdAt < Self.at(0, 0) && $0.createdAt >= Self.at(7, 0) })
        #expect(home.sevenDayAverageWords == Double(lastWeek) / 7)
        #expect(home.lastFourteenDays.count == 14 && home.lastFourteenDays.last?.day == Self.today)
        #expect(home.streak.current == 3)
        #expect(home.todayTakes.map(\.createdAt) == [Self.at(0, 14, 30), Self.at(0, 14), Self.at(0, 12), Self.at(0, 11),
                                                     Self.at(0, 10)])
        #expect(home.recent.count == 4)
        let first = try #require(home.todayTakes.last)
        #expect(first.preview == Self.clean && first.cleaned && first.counts?.removedWords == 4)
        #expect(first.wordsPerMinute != nil && home.todayTakes[2].preview == nil)   // no speech
        #expect(home.timeSavedToday == home.today.timeSaved(typingWPM: 40))
    }

    @Test func emptyHistory() async throws {
        let (store, dir) = try await makeStore([])
        defer { try? FileManager.default.removeItem(at: dir) }
        let report = await store.insights(range: .allTime, now: Self.now)
        #expect(report.takes == 0 && report.firstDay == Self.today && report.daily.count == 1)
        #expect(report.pace.wordsPerMinute == nil && report.latency.total == nil && report.categories.isEmpty)
        var none = StreakSummary()
        none.lastSevenDays = Array(repeating: false, count: 7)
        #expect(report.streak == none)
        #expect(report.heatmap.weeks == 13 && report.heatmap.days.allSatisfy { $0.level == 0 })
        let home = await store.home(now: Self.now)
        #expect(home.today == DayTotals(day: Self.today) && home.recent.isEmpty)
    }

    @Test func heatmapLevelsByMidRank() {
        #expect(InsightsAggregator.level(10, among: [10]) == 3)
        #expect([1, 2, 3, 4].map { InsightsAggregator.level($0, among: [1, 2, 3, 4]) } == [1, 2, 3, 4])
        #expect(InsightsAggregator.level(5, among: [5, 5, 5]) == 3)
        #expect(InsightsAggregator.level(0, among: []) == 0)
        #expect(InsightsAggregator.level(900, among: [10, 20, 30, 40, 50, 60, 70, 900]) == 4)
    }

    @Test func tenThousandRowsReportQuickly() async throws {
        let apps = [("com.conductor.app", "Conductor", nil), ("com.google.Chrome", "Google Chrome", "claude.ai"),
                    ("com.google.Chrome", "Google Chrome", nil as String?)]
        let records = (0..<10_000).map { i in
            let app = apps[i % 3]
            return Self.take(i % 180, 8 + i % 10, app: app.0, name: app.1, domain: app.2, seconds: Double(5 + i % 200),
                             total: Double(400 + i % 900), whisper: 300, cleanup: Double(200 + i % 600))
        }
        let (store, dir) = try await makeStore(records)
        defer { try? FileManager.default.removeItem(at: dir) }
        let start = ContinuousClock.now
        let report = await store.insights(range: .allTime, now: Self.now)
        #expect(ContinuousClock.now - start < .seconds(1))
        #expect(report.takes == 10_000 && report.heatmap.weeks == 13)
    }
}

@Suite struct AppCategoryTests {
    @Test func bundleIDs() {
        let expected: [(String?, AppCategory)] = [
            ("com.conductor.app", .coding), ("com.todesktop.230313mzl4w4u92", .coding), ("com.microsoft.VSCode", .coding),
            ("dev.zed.Zed", .coding), ("com.apple.dt.Xcode", .coding), ("com.apple.Terminal", .coding),
            ("com.googlecode.iterm2", .coding), ("dev.warp.Warp-Stable", .coding), ("com.mitchellh.ghostty", .coding),
            ("com.anthropic.claudefordesktop", .aiChat), ("com.openai.chat", .aiChat),
            ("com.tinyspeck.slackmacgap", .messaging), ("com.hnc.Discord", .messaging), ("com.apple.MobileSMS", .messaging),
            ("net.whatsapp.WhatsApp", .messaging), ("com.apple.mail", .email), ("notion.id", .docs), ("com.linear", .docs),
            ("com.google.Chrome", .web), ("com.apple.Safari", .web), ("com.example.unknown", .other), (nil, .other),
        ]
        for (bundle, category) in expected {
            #expect(AppCategory.resolve(bundleID: bundle, domain: nil) == category, "\(bundle ?? "nil")")
        }
        #expect(AppCategory.appName(bundleID: "com.todesktop.230313mzl4w4u92") == "Cursor")
    }

    @Test func browserHosts() {
        let chrome = "com.google.Chrome"
        #expect(AppCategory.resolve(bundleID: chrome, domain: "claude.ai") == .aiChat)
        #expect(AppCategory.resolve(bundleID: chrome, domain: "https://www.chatgpt.com/c/1") == .aiChat)
        #expect(AppCategory.resolve(bundleID: chrome, domain: "gemini.google.com") == .aiChat)
        #expect(AppCategory.resolve(bundleID: chrome, domain: "mail.google.com") == .email)
        #expect(AppCategory.resolve(bundleID: chrome, domain: "docs.google.com") == .docs)
        #expect(AppCategory.resolve(bundleID: chrome, domain: "acme.slack.com") == .web)
        #expect(AppCategory.resolve(bundleID: chrome, domain: "team.notion.so") == .docs)
        #expect(AppCategory.resolve(bundleID: chrome, domain: "linear.app") == .docs)
        #expect(AppCategory.resolve(bundleID: chrome, domain: "github.com") == .coding)
        #expect(AppCategory.resolve(bundleID: chrome, domain: "example.org") == .web)
        // A native app's category is not overridden by a stray domain.
        #expect(AppCategory.resolve(bundleID: "com.conductor.app", domain: "claude.ai") == .coding)
        #expect(AppCategory.host(bundleID: chrome, domain: "WWW.Claude.ai") == "claude.ai")
        #expect(AppCategory.host(bundleID: "com.conductor.app", domain: "claude.ai") == nil)
    }
}
