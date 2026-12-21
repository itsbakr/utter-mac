import SwiftUI
import UtterCore
import UtterUI

/// Styles from the fixture: style counts read from the synthetic history the way the app reads them, and three
/// rules of the user's own (Notes in Raw, Slack in Dev and AI, linear.app in Chat).
extension RenderFixture {
    func stylesPage() async -> AnyView {
        AnyView(StylesPage(settings: .constant(Self.styleSettings), data: await stylesData(),
                           search: HubPageSearch(text: .constant(""), prompt: "Search apps and sites")))
    }

    /// Styles at the minimum window and with no rules; for RenderPages.
    func stylesJobs(sidebar: HubSidebarData) async -> [RenderJob] {
        [
            RenderJob(name: "proof-styles-min", size: HubLayout.minimumWindow, section: .styles, sidebar: sidebar,
                      view: await stylesPage()),
            RenderJob(name: "proof-styles-norules", size: HubLayout.defaultWindow, section: .styles, sidebar: sidebar,
                      view: AnyView(StylesPage(settings: .constant(UtterCore.Settings()), data: await stylesData(),
                                               search: HubPageSearch(text: .constant(""), prompt: "Search apps and sites")))),
        ]
    }

    static var styleSettings: UtterCore.Settings {
        var settings = UtterCore.Settings()
        settings.styleOverrides = [
            StyleOverride(match: .bundleID, value: "com.apple.Notes", style: .raw),
            StyleOverride(match: .bundleID, value: "com.tinyspeck.slackmacgap", style: .general),
            StyleOverride(match: .domain, value: "linear.app", style: .chat),
        ]
        return settings
    }

    func stylesData() async -> StylesPageData {
        let counts = await store.stats(since: .distantPast, until: now).styleCounts
        let installed: Set<String> = ["com.apple.Safari", "com.apple.Terminal", "com.apple.MobileSMS", "com.apple.mail",
                                      "com.apple.Notes", "com.google.Chrome", "com.apple.dt.Xcode"]
        return StylesPageData(styleCounts: counts, installed: installed,
                              appNames: ["com.apple.Notes": "Notes", "com.tinyspeck.slackmacgap": "Slack"],
                              lastApp: LastApp(bundleID: "com.apple.Safari", name: "Safari"),
                              browserBundleID: "com.google.Chrome")
    }
}
