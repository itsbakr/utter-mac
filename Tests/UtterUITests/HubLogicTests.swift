import Foundation
import Testing
import UtterCore
@testable import UtterUI

/// The Hub's value logic: navigation and deep links, sidebar badges, the Groq card figures, units and layout
/// thresholds. The views themselves are checked by yapnip-render.
@MainActor
@Suite struct HubModelTests {
    @Test func historyDeepLinkSelectsTheTakeOnceAndClearsItsSearch() {
        let model = HubModel()
        let id = UUID()
        model.searchTexts[.history] = "export"
        model.open(.history(id))
        #expect(model.selection == .history)
        #expect(model.searchTexts[.history] == nil)
        #expect(model.consumeHistoryReveal()?.takeID == id)
        #expect(model.consumeHistoryReveal() == nil)
    }

    @Test func notetakerDeepLinkRevealsTheMeetingOnceAndClearsItsSearch() {
        let model = HubModel()
        let id = UUID()
        model.searchTexts[.notetaker] = "pricing"
        model.open(.notetaker(id))
        #expect(model.selection == .notetaker)
        #expect(model.searchTexts[.notetaker] == nil)
        #expect(model.consumeMeetingReveal()?.meetingID == id)
        #expect(model.consumeMeetingReveal() == nil)
        model.open(.notetaker(nil))
        #expect(model.meetingReveal == nil)
    }

    @Test func settingsRouteOpensItsPaneAndKeepsThePaneOtherwise() {
        let model = HubModel()
        model.open(.settings(.models))
        #expect(model.selection == .settings)
        #expect(model.settingsPane == .models)
        model.open(.home)
        model.open(.settings(nil))
        #expect(model.settingsPane == .models)
    }

    @Test func selectionChangesAreReportedOnce() {
        let model = HubModel()
        var seen: [HubSection] = []
        model.onSelect = { seen.append($0) }
        model.selection = .insights
        model.selection = .insights
        model.open(.dictionary)
        #expect(seen == [.insights, .dictionary])
    }

    @Test func searchBindingDropsEmptyText() {
        let model = HubModel()
        let binding = model.searchText(for: .scratchpad)
        binding.wrappedValue = "groceries"
        #expect(model.searchTexts[.scratchpad] == "groceries")
        binding.wrappedValue = ""
        #expect(model.searchTexts[.scratchpad] == nil)
    }

    @Test func refreshAndFocusTokensAdvance() {
        let model = HubModel()
        model.refresh()
        model.requestSearchFocus()
        model.requestSearchFocus()
        #expect(model.refreshToken == 1)
        #expect(model.searchFocusToken == 2)
    }
}

@Suite struct HubSidebarDataTests {
    @Test func badgesShowCountsAndHideZeros() {
        let data = HubSidebarData(historyToday: 4, dictionaryWords: 147, snippets: 9, scratchpadNotes: 0)
        #expect(data.badge(for: .history) == "4 today")
        #expect(data.badge(for: .dictionary) == "147")
        #expect(data.badge(for: .snippets) == "9")
        #expect(data.badge(for: .scratchpad) == nil)
        #expect(data.badge(for: .styles) == nil)
        #expect(HubSidebarData().badge(for: .history) == nil)
    }

    @Test func notetakerRowShowsTranscribingAndTheRecordingDot() {
        #expect(HubSidebarData().badge(for: .notetaker) == nil)
        #expect(!HubSidebarData().showsRecordingDot(for: .notetaker))
        let data = HubSidebarData(meetingRecording: true, meetingsTranscribing: 2)
        #expect(data.badge(for: .notetaker) == "2 transcribing")
        #expect(data.showsRecordingDot(for: .notetaker))
        #expect(!data.showsRecordingDot(for: .history))
    }

    @Test func dictionaryBadgeLeadsWithSuggestions() {
        let data = HubSidebarData(dictionaryWords: 147, dictionarySuggestions: 1)
        #expect(data.badge(for: .dictionary) == "1 new · 147")
    }

    @Test func groqUseNeverReadsZeroOnceUsed() {
        #expect(HubSidebarData(groqShare: 0).groqUsedText == "Groq 0% used")
        #expect(HubSidebarData(groqShare: 0.001).groqUsedText == "Groq 1% used")
        #expect(HubSidebarData(groqShare: 0.056).groqUsedText == "Groq 6% used")
    }
}

@Suite struct HomeQuotaTests {
    private static let california: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return calendar
    }()

    @Test func groqDayEndsAtUTCMidnight() {
        let now = Self.california.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 15, minute: 52))!
        let reset = HomeQuota.nextGroqMidnight(after: now)
        // 4:00 PM in California is midnight UTC in November
        #expect(Self.california.dateComponents([.day, .hour, .minute], from: reset) == DateComponents(day: 30, hour: 16, minute: 0))
    }

    @Test func headroomUsesTheTighterLimit() {
        let summary = QuotaSummary(whisperRequestsToday: 25, chatTokensToday: 20_000)
        let quota = HomeQuota(summary: summary, limits: .freePlan, now: Date())
        #expect(quota.lines.last?.resourceShare == 0.1)
        #expect(quota.lines.first?.requestShare == 0.25)
        #expect(quota.headroom == 0.75)
    }

    @Test func headroomKeepsWhisperModelsSeparateAndUsesServerAndHourLimits() {
        var summary = QuotaSummary(whisperRequestsToday: 53, whisperUsage: [
            .turbo: WhisperUsage(model: .turbo, requestsToday: 35),
            .v3: WhisperUsage(model: .v3, requestsToday: 18),
        ])
        func quota() -> HomeQuota { HomeQuota(summary: summary, limits: .freePlan) }
        #expect(quota().tightestShare == 0.35)
        summary.whisperUsage[.v3]?.billedSecondsLastHour = 900
        #expect(quota().tightestShare == 0.5)
        #expect(quota().lines[1].tightestRemaining == "15 min left this hour")
        summary.requestBudgets[GroqEndpoint.cleanupModel] = RequestBudget(limit: 100, used: 93)
        #expect(quota().tightestShare == 0.93)
        #expect(quota().lines[2].tightestRemaining == "7 requests left")
        #expect(quota().headroomText == HubFormat.percent(0.07))
        #expect(quota().health == .nearLimit)
        summary.whisperUsage[.v3]?.billedSecondsLastHour = 1_800
        #expect(quota().health == .atLimit)
        #expect(quota().headroomText == HubFormat.percent(0))
    }

    @Test func healthFollowsCooldownsThenLeanMode() {
        let now = Date()
        let limited = HomeQuota(summary: QuotaSummary(leanMode: true, cooldowns: ["model": now.addingTimeInterval(90)]),
                                limits: .freePlan, now: now)
        #expect(limited.health == .rateLimited(until: now.addingTimeInterval(90)))
        let lean = HomeQuota(summary: QuotaSummary(leanMode: true, cooldowns: ["model": now.addingTimeInterval(-5)]),
                             limits: .freePlan, now: now)
        #expect(lean.health == .lean)
        #expect(HomeQuota(summary: QuotaSummary(), limits: .freePlan, now: now).health == .healthy)
    }
}

@Suite struct HomePageDataTests {
    private func data(hour: Int, firstName: String?, recent: [TakeSummary] = []) -> HomePageData {
        let calendar = Calendar.current
        let day = calendar.date(from: DateComponents(year: 2026, month: 11, day: 30))!
        let now = calendar.date(bySettingHour: hour, minute: 10, second: 0, of: day)!
        let today = LocalDay(now, calendar: calendar)
        let snapshot = HomeSnapshot(today: DayTotals(day: today), wordsByHour: Array(repeating: 0, count: 24),
                                    sevenDayAverageWords: 0, lastFourteenDays: [], streak: StreakSummary(),
                                    timeSavedToday: TimeSaved(words: 0, audioSeconds: 0, typingWPM: 40), todayTakes: recent,
                                    recent: recent)
        return HomePageData(now: now, firstName: firstName, snapshot: snapshot, typingWPM: 40,
                            quota: HomeQuota(summary: QuotaSummary(), limits: .freePlan, now: now))
    }

    @Test func greetingFollowsTheHourAndOmitsAnEmptyName() {
        #expect(data(hour: 9, firstName: "Sam").greeting == "Good morning, Sam")
        #expect(data(hour: 15, firstName: "Sam").greeting == "Good afternoon, Sam")
        #expect(data(hour: 20, firstName: nil).greeting == "Good evening")
        #expect(data(hour: 13, firstName: "").greeting == "Good afternoon")
    }

    @Test func hourMarksFollowTheClockOnDaylightSavingDays() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles") ?? .gmt
        // Spring forward skips 2 AM, fall back repeats 1 AM; the bars are bucketed by clock hour.
        for (month, day) in [(3, 8), (11, 1)] {
            let noon = calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: 12))!
            for hour in [0, 1, 3, 9, 18, 23] {
                #expect(calendar.component(.hour, from: HourBars.start(of: hour, on: noon, calendar: calendar)) == hour)
            }
        }
    }

    @Test func contextLineNamesTheLastAppOrHowToStart() {
        let empty = data(hour: 15, firstName: "Sam")
        #expect(empty.contextLine.hasSuffix("hold ⌥ right to talk in any app"))
        let take = TakeSummary(id: UUID(), createdAt: empty.now.addingTimeInterval(-180), day: LocalDay(empty.now),
                               status: .inserted, appBundleID: "com.conductor.app", appName: "Conductor", words: 12)
        let line = data(hour: 15, firstName: "Sam", recent: [take]).contextLine
        #expect(line.contains("your last take landed in Conductor"))
        #expect(line.contains("3 minutes ago"))
    }
}

@Suite struct HubFormatTests {
    @Test func unitsAreSpelledOutAndSingular() {
        #expect(HubFormat.words(1) == "1 word")
        #expect(HubFormat.words(130) == "130 words")
        #expect(HubFormat.takes(1) == "1 take")
        #expect(HubFormat.days(11) == "11 days")
        #expect(HubFormat.unit(1, "day", "days") == "day")
    }

    @Test func spansUseMinutesAndSecondsAndNeverZero() {
        #expect(HubFormat.span(seconds: 81) == "1m 21s")
        #expect(HubFormat.span(seconds: 27) == "27s")
        #expect(HubFormat.span(seconds: 0.2) == "1s")
    }

    @Test func compactCountsStayExactBelowAThousand() {
        #expect(HubFormat.compact(850) == 850.formatted())
        #expect(HubFormat.compact(11_300) != 11_300.formatted())
    }
}

@MainActor
@Suite struct HubLayoutTests {
    @Test func narrowLayoutStartsBelowElevenHundredPoints() {
        #expect(!HubViewport(window: CGSize(width: 1100, height: 780)).isNarrow)
        #expect(HubViewport(window: CGSize(width: 1099, height: 780)).isNarrow)
        #expect(HubViewport(window: HubLayout.minimumWindow).isNarrow)
        #expect(!HubViewport.reference.isNarrow)
    }

    @Test func weekdaysStartOnTheCalendarsFirstDay() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US")
        let monday = CalendarHeatmap.weekdaySymbols(firstWeekday: 2, calendar: calendar)
        #expect(monday == ["M", "T", "W", "T", "F", "S", "S"])
        #expect(CalendarHeatmap.weekdaySymbols(firstWeekday: 1, calendar: calendar).first == "S")
    }

    @Test func everySectionHasAShortcutAndOnlyLibraryPagesAreInTheLibrary() {
        #expect(Set(HubSection.allCases.map(\.shortcutKey)).count == HubSection.allCases.count)
        #expect(HubSection.library == [.dictionary, .snippets, .styles, .scratchpad])
        #expect(HubSection.main + HubSection.library + [.settings] == HubSection.allCases)
        // Command-1 to Command-8 in sidebar order
        #expect((HubSection.main + HubSection.library).map(\.shortcutKey) == Array("12345678"))
        #expect(HubRoute.notetaker(nil).section == .notetaker)
        #expect(HubSettingsPane.allCases.map(\.title) == ["General", "Shortcuts", "Models", "Notetaker", "Privacy", "Permissions"])
    }

    @Test func pageTilesAreOwnedByOnePageEach() {
        let tiles = HubSection.allCases.map(\.tile)
        #expect(Set(tiles).count == tiles.count)
    }
}
