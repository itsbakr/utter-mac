import SwiftUI
import UtterCore

// MARK: - Data

/// Everything Insights shows (DESIGN 10.2), as values: the report of the chosen range from
/// `HistoryStore.insights(range:typingWPM:now:)`.
public struct InsightsPageData: Sendable, Equatable {
    public var report: InsightsReport
    /// Clean long takes while you speak (progressive cleanup) is on; the latency insight suggests it when off.
    public var progressiveCleanup: Bool

    public init(report: InsightsReport, progressiveCleanup: Bool = true) {
        self.report = report
        self.progressiveCleanup = progressiveCleanup
    }

    /// No take at all yet, in any range: the page shows its first-run state.
    public var isFirstRun: Bool { report.streak.firstDay == nil && InsightsText.takeCount(report) == 0 }
}

/// What Insights can ask the app to do.
public struct InsightsActions {
    public var open: @MainActor (HubRoute) -> Void
    /// Exports timings and counts of the range as CSV, never text; nil hides the button.
    public var exportCSV: (@MainActor () -> Void)?

    public init(open: @escaping @MainActor (HubRoute) -> Void = { _ in }, exportCSV: (@MainActor () -> Void)? = nil) {
        self.open = open
        self.exportCSV = exportCSV
    }
}

extension InsightsRange {
    /// The toolbar's ranges, in order.
    public static let pickerOptions: [(range: InsightsRange, title: String)] = [
        (.week, "7 days"), (.month, "30 days"), (.allTime, "All time"),
    ]
}

// MARK: - Page

/// Insights (DESIGN 10.2): speaking pace, words dictated, fixes made; the streak with its calendar and where your
/// words go; key up to text by day, by take length and by stage. The range picker sits in the toolbar.
public struct InsightsPage: View {
    @Environment(\.hubRenderMode) private var renderMode
    let data: InsightsPageData?
    @Binding var range: InsightsRange
    let actions: InsightsActions

    /// `data` is nil while the first report loads.
    public init(data: InsightsPageData?, range: Binding<InsightsRange>, actions: InsightsActions = InsightsActions()) {
        self.data = data
        _range = range
        self.actions = actions
    }

    public var body: some View {
        content.hubPage("Insights", subtitle: subtitle) { toolbar }
    }

    @ViewBuilder
    private var content: some View {
        if let data, data.isFirstRun {
            InsightsFirstRun(open: actions.open)
        } else if let data {
            InsightsContent(data: data, actions: actions)
        } else {
            Color.clear
        }
    }

    private var subtitle: String {
        guard let data, !data.isFirstRun else {
            return "Pace, words, fixes, streak and latency from your history on this Mac"
        }
        return InsightsText.subtitle(data.report)
    }

    /// Export and the range picker; neither until there is a take.
    @ViewBuilder
    private var toolbar: some View {
        if data?.isFirstRun != true {
            if let export = actions.exportCSV {
                Button(action: export) {
                    Label("Export timings", systemImage: "square.and.arrow.up")
                        .labelStyle(.iconOnly)
                        .font(.system(size: 12, weight: .semibold))
                }
                .modifier(ToolbarIconStyle(renderMode: renderMode))
                .help("Export timings and counts of this range as CSV. No text is exported.")
                .accessibilityLabel("Export timings and counts as CSV")
            }
            if renderMode {
                HubSegmented("Range", selection: $range,
                             segments: InsightsRange.pickerOptions.map { HubSegment($0.range, $0.title) })
            } else {
                // The system segmented control, as macOS toolbars use
                Picker("Range", selection: $range) {
                    ForEach(InsightsRange.pickerOptions, id: \.range) { option in Text(option.title).tag(option.range) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .help("Show the last 7 days, the last 30 days or all time")
            }
        }
    }
}

/// The drawn icon button in renders; the system toolbar button in the app.
private struct ToolbarIconStyle: ViewModifier {
    let renderMode: Bool

    func body(content: Content) -> some View {
        if renderMode {
            content.buttonStyle(.hubIcon)
        } else {
            content
        }
    }
}

/// The three rows (DESIGN 4): 226, 226 and the rest of the window; row 1 is three equal cards, row 2 splits
/// flexible and 404 (290 in narrow windows). The page scrolls when the window is shorter than the rows.
private struct InsightsContent: View {
    @Environment(\.hubViewport) private var viewport
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let data: InsightsPageData
    let actions: InsightsActions

    static let rowHeight: CGFloat = 226
    static let latencyMinHeight: CGFloat = 200

    var body: some View {
        let narrow = viewport.isNarrow
        let gap = HubSpace.cardGap
        let third = max(0, (viewport.width - gap * 2) / 3)
        let report = data.report
        VStack(alignment: .leading, spacing: gap) {
            HStack(spacing: gap) {
                InsightsPaceCard(report: report).frame(width: third)
                InsightsWordsCard(report: report).frame(width: third)
                InsightsFixesCard(report: report, compact: narrow).frame(width: third)
            }
            .frame(height: Self.rowHeight)
            HStack(spacing: gap) {
                InsightsStreakCard(report: report, cell: narrow ? 25 : 29)
                InsightsAppsCard(report: report, compact: narrow).frame(width: narrow ? 290 : 404)
            }
            .frame(height: Self.rowHeight)
            InsightsLatencyCard(report: report, progressiveCleanup: data.progressiveCleanup, narrow: narrow,
                                openModels: { actions.open(.settings(.models)) })
                // Grows past the window when its content needs more; the page scrolls
                .frame(minHeight: max(Self.latencyMinHeight, viewport.height - Self.rowHeight * 2 - gap * 2))
        }
        .animation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.9), value: data)
    }
}

/// Before the first take: the shared empty-state pattern (DESIGN 8.12) with the figures Insights will show.
private struct InsightsFirstRun: View {
    let open: @MainActor (HubRoute) -> Void

    var body: some View {
        HubEmptyState(
            "Your numbers start with your first take",
            message: "Hold ⌥ and talk in any app. Your pace, words, fixes, streak and how fast text lands "
                + "show up here, from your history on this Mac.",
            primary: EmptyStateAction("Try it in Scratchpad", symbol: "square.and.pencil") { open(.scratchpad) },
            secondary: EmptyStateAction("Shortcuts", symbol: "keyboard") { open(.settings(.shortcuts)) },
            startersTitle: "What you will see",
            starters: [
                EmptyStateStarter("Speaking pace", detail: "Against your typing speed", symbol: "gauge.with.needle.fill",
                                  tile: .violet),
                EmptyStateStarter("Streak", detail: "Days in a row, from day one", symbol: "flame.fill", tile: .coral),
                EmptyStateStarter("Key up to text", detail: "How fast text lands", symbol: "bolt.fill", tile: .amber),
            ]
        ) {
            InsightsFirstRunArt()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Three tiles of what Insights measures, set on the empty-state glow. Decoration only: no figures.
private struct InsightsFirstRunArt: View {
    var body: some View {
        HStack(alignment: .bottom, spacing: 14) {
            IconTile("gauge.with.needle.fill", tile: .violet, size: 52, glyph: 24).rotationEffect(.degrees(-8)).offset(y: -6)
            IconTile("chart.bar.fill", tile: .coral, size: 72, glyph: 32)
            IconTile("flame.fill", tile: .amber, size: 52, glyph: 24).rotationEffect(.degrees(8)).offset(y: -6)
        }
    }
}
