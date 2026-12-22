import SwiftUI
import UtterCore
import UtterUI

extension RenderFixture {
    /// Insights from the fixture history, read through `HistoryStore.insights`, as the app does. All time by
    /// default, so the subtitle counts from day one.
    func insightsPage(range: InsightsRange = .allTime) async -> AnyView {
        let report = await store.insights(range: range, typingWPM: Self.typingWPM, now: now)
        return AnyView(InsightsPage(data: InsightsPageData(report: report, progressiveCleanup: true), range: .constant(range),
                                    actions: InsightsActions(exportCSV: {})))
    }

    /// Insights before the first take: the shared empty state.
    func emptyInsightsPage() -> AnyView {
        let today = LocalDay(now, calendar: calendar)
        let report = InsightsReport(range: .month, firstDay: today.adding(days: -29), today: today, typingWPM: Self.typingWPM)
        return AnyView(InsightsPage(data: InsightsPageData(report: report), range: .constant(.month)))
    }

    /// Insights over about nine weeks: the fixture's takes plus copies moved back by `weeksBack` days (three, six
    /// and eight weeks, with gaps), some of them in Slack, Mail and Notion and some expanding a snippet. Shows the
    /// 13-week grid with day one ringed, folded categories, the snippets row and the progressive cleanup link.
    /// With `[-21, -35]` day one sits far enough right for the "Day one" pin.
    func longHistoryInsightsPage(weeksBack shifts: [Int] = [-21, -42, -56]) async -> AnyView {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("yapnip-render-insights-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        guard let longStore = try? HistoryStore(url: folder.appendingPathComponent("history.sqlite"), calendar: calendar) else {
            return AnyView(EmptyView())
        }
        let elsewhere: [(bundleID: String, name: String)] = [
            ("com.tinyspeck.slackmacgap", "Slack"), ("com.apple.mail", "Mail"), ("notion.id", "Notion"),
        ]
        var all = records
        for (week, shift) in shifts.enumerated() {
            for (index, record) in records.enumerated() where (index + week) % (week + 2) != 0 {
                var copy = record
                copy.id = Self.id(1_000 * (week + 1) + index)
                copy.createdAt = calendar.date(byAdding: .day, value: shift, to: record.createdAt) ?? record.createdAt
                if index % 7 == week {
                    let app = elsewhere[(index / 7) % elsewhere.count]
                    copy.appBundleID = app.bundleID
                    copy.appName = app.name
                    copy.domain = nil
                }
                if index % 9 == 0 { copy.snippetUses = 1 }
                all.append(copy)
            }
        }
        try? await longStore.upsert(all)
        let report = await longStore.insights(range: .allTime, typingWPM: Self.typingWPM, now: now)
        return AnyView(InsightsPage(data: InsightsPageData(report: report, progressiveCleanup: false), range: .constant(.allTime),
                                    actions: InsightsActions(exportCSV: {})))
    }
}
