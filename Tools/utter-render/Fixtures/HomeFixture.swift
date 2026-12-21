import SwiftUI
import UtterCore
import UtterUI

extension RenderFixture {
    /// Home from the fixture history, read through `HistoryStore.home`, as the app does.
    func homePage() async -> AnyView {
        let snapshot = await store.home(typingWPM: Self.typingWPM, now: now, recentLimit: 8)
        let data = HomePageData(now: now, firstName: Self.firstName, snapshot: snapshot, typingWPM: Self.typingWPM,
                                quota: quota, tip: .dictionary, tipIndex: 0, tipCount: HomeTip.catalog.count)
        return AnyView(HomePage(data: data, search: HubPageSearch(text: .constant(""), prompt: "Search takes")))
    }

    /// Home on the first day, before any take: the empty states of each card.
    func emptyHomePage() -> AnyView {
        let today = LocalDay(now, calendar: calendar)
        let snapshot = HomeSnapshot(
            today: DayTotals(day: today), wordsByHour: Array(repeating: 0, count: 24), sevenDayAverageWords: 0,
            lastFourteenDays: (0..<14).map { DayTotals(day: today.adding(days: $0 - 13)) }, streak: StreakSummary(),
            timeSavedToday: TimeSaved(words: 0, audioSeconds: 0, typingWPM: Self.typingWPM), todayTakes: [], recent: [])
        let quota = HomeQuota(summary: QuotaSummary(), limits: .freePlan, now: now)
        let data = HomePageData(now: now, firstName: Self.firstName, snapshot: snapshot, typingWPM: Self.typingWPM,
                                quota: quota, tip: .handsFree, tipIndex: 1, tipCount: HomeTip.catalog.count)
        return AnyView(HomePage(data: data, search: HubPageSearch(text: .constant(""), prompt: "Search takes")))
    }
}
