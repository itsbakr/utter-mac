import SwiftUI
import UtterCore
import UtterUI

/// Home: loads `HistoryStore.home` (SQL over columns, never record JSON) and binds the page's actions.
struct HomeScreen: View {
    let context: HubContext
    @State private var snapshot: HomeSnapshot?
    @State private var loadedAt = Date()
    /// One tip a day, in rotation; the page dots step through the rest.
    @State private var tipIndex = Calendar.current.ordinality(of: .day, in: .era, for: Date()).map { $0 % HomeTip.catalog.count } ?? 0

    var body: some View {
        Group {
            if let snapshot {
                HomePage(data: data(snapshot), actions: actions,
                         search: HubPageSearch(text: context.hub.searchText(for: .home), prompt: "Search takes"))
            } else {
                Color.clear.hubPage("Home", subtitle: HubFormat.longDay(Date()))
            }
        }
        .task(id: context.hub.refreshToken) {
            let typingWPM = context.settings.settings.typingWPMForStats
            let now = Date()
            snapshot = await context.history.home(typingWPM: typingWPM, now: now, recentLimit: 8)
            loadedAt = now
        }
        // "3 minutes ago" and the greeting move on while the page is open; nothing runs once it closes
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                loadedAt = Date()
            }
        }
    }

    private func data(_ snapshot: HomeSnapshot) -> HomePageData {
        let settings = context.settings.settings
        let tip = HomeTip.catalog[tipIndex % HomeTip.catalog.count]
        return HomePageData(now: loadedAt, firstName: context.firstName, snapshot: snapshot,
                            typingWPM: settings.typingWPMForStats,
                            quota: HomeQuota(summary: context.model.quota, limits: settings.limits, now: loadedAt),
                            tip: tip, tipIndex: tipIndex % HomeTip.catalog.count, tipCount: HomeTip.catalog.count,
                            triggerKey: "⌥", triggerSide: context.triggerSide)
    }

    private var actions: HomeActions {
        HomeActions(
            copy: { context.copyTake($0) },
            insertAgain: { context.insertAtCaret($0) },
            open: { context.hub.open($0) },
            nextTip: { tipIndex = (tipIndex + 1) % HomeTip.catalog.count })
    }
}
