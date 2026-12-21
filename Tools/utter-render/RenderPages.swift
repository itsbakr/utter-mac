import SwiftUI
import UtterCore
import UtterUI

/// One image to draw: a Hub page in the window frame, or a free-standing sheet.
struct RenderJob {
    var name: String
    var size: CGSize
    /// The Hub page shown in the window frame; nil draws `view` on its own.
    var section: HubSection?
    var sidebar: HubSidebarData
    var view: AnyView
}

extension RenderFixture {
    /// The page of each section, from the fixture. Each page's fixture lives in Fixtures/<Page>Fixture.swift.
    func page(_ section: HubSection) async -> AnyView {
        switch section {
        case .home: await homePage()
        case .insights: await insightsPage()
        case .history: await historyPage()
        case .notetaker: await notetakerPage()
        case .dictionary: await dictionaryPage()
        case .snippets: await snippetsPage()
        case .styles: await stylesPage()
        case .scratchpad: await scratchpadPage()
        case .settings: await settingsPage()
        }
    }

    /// Every page at the default window, then each page's proofs (awkward sizes, empty, error and sheet states),
    /// the note editor, meeting window, card and pill sheets, then the component sheet.
    func jobs() async -> [RenderJob] {
        let todayTakes = await store.today(now: now).takes
        let sidebar = sidebar(todayTakes: todayTakes)
        var jobs: [RenderJob] = []
        for section in HubSection.allCases {
            jobs.append(RenderJob(name: section.rawValue, size: HubLayout.defaultWindow, section: section, sidebar: sidebar,
                                  view: await page(section)))
        }
        jobs.append(RenderJob(name: "proof-home-min", size: HubLayout.minimumWindow, section: .home, sidebar: sidebar,
                              view: await homePage()))
        jobs.append(RenderJob(name: "proof-home-empty", size: HubLayout.defaultWindow, section: .home,
                              sidebar: self.sidebar(todayTakes: 0, firstRun: true), view: emptyHomePage()))
        jobs.append(RenderJob(name: "proof-insights-min", size: HubLayout.minimumWindow, section: .insights, sidebar: sidebar,
                              view: await insightsPage(range: .month)))
        jobs.append(RenderJob(name: "proof-insights-week", size: HubLayout.defaultWindow, section: .insights, sidebar: sidebar,
                              view: await insightsPage(range: .week)))
        jobs.append(RenderJob(name: "proof-insights-long", size: HubLayout.defaultWindow, section: .insights, sidebar: sidebar,
                              view: await longHistoryInsightsPage()))
        jobs.append(RenderJob(name: "proof-insights-pin", size: HubLayout.defaultWindow, section: .insights, sidebar: sidebar,
                              view: await longHistoryInsightsPage(weeksBack: [-21, -35])))
        jobs.append(RenderJob(name: "proof-insights-empty", size: HubLayout.defaultWindow, section: .insights,
                              sidebar: self.sidebar(todayTakes: 0, firstRun: true), view: emptyInsightsPage()))
        jobs.append(RenderJob(name: "history-empty", size: HubLayout.defaultWindow, section: .history,
                              sidebar: self.sidebar(todayTakes: 0, firstRun: true), view: historyEmptyPage()))
        jobs.append(RenderJob(name: "proof-history-long", size: HubLayout.defaultWindow, section: .history, sidebar: sidebar,
                              view: await historyLongProof()))
        jobs.append(RenderJob(name: "proof-history-oneword", size: HubLayout.defaultWindow, section: .history,
                              sidebar: sidebar, view: await historyOneWordProof()))
        jobs.append(RenderJob(name: "proof-history-min", size: HubLayout.minimumWindow, section: .history, sidebar: sidebar,
                              view: await historyPage()))
        jobs.append(RenderJob(name: "proof-history-search", size: HubLayout.defaultWindow, section: .history,
                              sidebar: sidebar, view: await historySearchProof()))
        jobs += await dictionaryProofJobs(sidebar: sidebar)
        jobs += snippetsProofJobs(sidebar: sidebar)
        jobs += await stylesJobs(sidebar: sidebar)
        jobs += await scratchpadJobs(sidebar: sidebar)
        jobs += await settingsJobs(sidebar: sidebar)
        jobs += await notetakerJobs(sidebar: sidebar)
        jobs += meetingJobs(sidebar: sidebar)
        jobs += cardJobs(sidebar: sidebar)
        jobs += extrasJobs(sidebar: sidebar)
        jobs.append(RenderJob(name: "components", size: ComponentSheet.size, section: nil, sidebar: sidebar,
                              view: AnyView(ComponentSheet(heatmap: await store.insights(range: .allTime, now: now).heatmap))))
        return jobs
    }
}
