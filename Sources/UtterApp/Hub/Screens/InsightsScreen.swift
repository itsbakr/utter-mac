import AppKit
import SwiftUI
import UtterCore
import UtterUI

/// Insights: loads `HistoryStore.insights` for the chosen range (SQL over columns, never record JSON), reloads
/// when a take settles, and exports the range's timings and counts as CSV.
struct InsightsScreen: View {
    let context: HubContext
    /// The range picked last, kept while Yapnip runs.
    @MainActor private static var lastRange: InsightsRange = .month
    @State private var range: InsightsRange = InsightsScreen.lastRange
    @State private var data: InsightsPageData?

    var body: some View {
        InsightsPage(data: data, range: $range, actions: actions)
            .task(id: LoadKey(refresh: context.hub.refreshToken, range: range)) {
                let settings = context.settings.settings
                let report = await context.history.insights(range: range, typingWPM: settings.typingWPMForStats, now: Date())
                guard !Task.isCancelled else { return }
                data = InsightsPageData(report: report, progressiveCleanup: settings.progressiveCleanupEnabled)
            }
            .onChange(of: range) { Self.lastRange = range }
    }

    private struct LoadKey: Equatable {
        var refresh: Int
        var range: InsightsRange
    }

    private var actions: InsightsActions {
        InsightsActions(open: { context.hub.open($0) }, exportCSV: { Task { await exportCSV() } })
    }

    /// Timings and counts per take of the range, never text (`StatsCSV`).
    private func exportCSV() async {
        let since: Date? = switch range {
        case .days(let n): LocalDay.today().adding(days: -(max(1, n) - 1)).start()
        case .allTime: nil
        }
        let records = await context.history.query(HistoryQuery(since: since, limit: 100_000))
        let panel = NSSavePanel()
        let label = InsightsRange.pickerOptions.first { $0.range == range }?.title ?? "all time"
        let slug = label.lowercased().replacingOccurrences(of: " ", with: "-")
        panel.nameFieldStringValue = "\(AppIdentity.name.lowercased())-timings-\(slug).csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try StatsCSV.make(records).write(to: url, atomically: true, encoding: .utf8)
        } catch {
            NSSound.beep()
        }
    }
}
