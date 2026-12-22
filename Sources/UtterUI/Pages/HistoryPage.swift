import Observation
import SwiftUI
import UtterCore

// MARK: - Data

/// Everything History shows (DESIGN 10.3), as values. The app builds it from `HistoryStore` summaries and the
/// selected take's record; the render fixture builds it from its synthetic store.
public struct HistoryPageData: Sendable {
    /// No take was ever recorded: the first-run empty state (DESIGN 10.6).
    public var isFirstRun: Bool
    /// Takes and words of the whole history, for the toolbar subtitle.
    public var totals: HistoryTotals
    /// The rows that pass the filter and search, by day.
    public var sections: [HistoryDaySection]
    public var scopes: [HistoryScopeOption]
    /// Every app and style of the loaded rows, for the filter menu.
    public var apps: [HistoryScopeOption]
    public var styles: [HistoryScopeOption]
    /// The search text, for the no-results message and the highlight in previews.
    public var query: String
    public var detail: HistoryDetailData?
    /// Older takes are not loaded yet; the list loads them when it reaches its end.
    public var canLoadMore: Bool
    /// A take to scroll to the centre and flash once (deep links from pill notices, Home and Teach Yapnip).
    public var reveal: HistoryReveal?
    /// A deep link asked for a take that is no longer in History.
    public var missingTake: Bool
    /// Dictionary words for the Correct a word sheet: autocomplete, and heard-as spellings that already belong to
    /// a word (lowercased spelling to its word).
    public var dictionaryTerms: [String]
    public var heardAsOwners: [String: String]
    /// Keys for the first-run starters.
    public var triggerKey: String
    public var triggerSide: String?
    public var pasteLastKeys: [String]
    public var today: LocalDay

    public init(isFirstRun: Bool = false, totals: HistoryTotals = HistoryTotals(), sections: [HistoryDaySection] = [],
                scopes: [HistoryScopeOption] = [], apps: [HistoryScopeOption] = [], styles: [HistoryScopeOption] = [],
                query: String = "", detail: HistoryDetailData? = nil, canLoadMore: Bool = false,
                reveal: HistoryReveal? = nil, missingTake: Bool = false, dictionaryTerms: [String] = [],
                heardAsOwners: [String: String] = [:], triggerKey: String = "⌥", triggerSide: String? = "right",
                pasteLastKeys: [String] = ["⌃", "⌥", "V"], today: LocalDay = LocalDay.today()) {
        self.isFirstRun = isFirstRun
        self.totals = totals
        self.sections = sections
        self.scopes = scopes
        self.apps = apps
        self.styles = styles
        self.query = query
        self.detail = detail
        self.canLoadMore = canLoadMore
        self.reveal = reveal
        self.missingTake = missingTake
        self.dictionaryTerms = dictionaryTerms
        self.heardAsOwners = heardAsOwners
        self.triggerKey = triggerKey
        self.triggerSide = triggerSide
        self.pasteLastKeys = pasteLastKeys
        self.today = today
    }

    /// "62 takes · 6,074 words".
    public var subtitle: String { isFirstRun ? "No takes yet" : totals.line }

    var rowCount: Int { sections.reduce(0) { $0 + $1.rows.count } }
}

/// The player under the take facts. An observable object rather than a value, so only the player strip redraws
/// while audio plays.
@MainActor
@Observable
public final class HistoryPlaybackState {
    /// The take whose audio is loaded.
    public var takeID: TakeID?
    /// The take kept audio and it can be played.
    public var isAvailable: Bool
    public var isPlaying: Bool
    /// Seconds from the start.
    public var position: Double
    public var duration: Double
    /// 1, 1.5 or 2.
    public var rate: Double
    /// The audio's loudness in equal slices, 0 to 1; empty while it loads.
    public var waveform: [Double]

    public init(takeID: TakeID? = nil, isAvailable: Bool = false, isPlaying: Bool = false, position: Double = 0,
                duration: Double = 0, rate: Double = 1, waveform: [Double] = []) {
        self.takeID = takeID
        self.isAvailable = isAvailable
        self.isPlaying = isPlaying
        self.position = position
        self.duration = duration
        self.rate = rate
        self.waveform = waveform
    }

    public static let rates: [Double] = [1, 1.5, 2]
}

/// What History can ask the app to do.
public struct HistoryActions {
    public var copy: @MainActor (TakeID) -> Void
    /// Copies what Whisper heard.
    public var copySpoken: @MainActor (TakeID) -> Void
    public var insertAgain: @MainActor (TakeID) -> Void
    /// Cleans what was said again, in the take's style (nil) or another one. No Whisper call.
    public var cleanAgain: @MainActor (TakeID, AppStyle?) -> Void
    /// Transcribes the kept audio again, with the configured model (nil) or another one.
    public var retryFromAudio: @MainActor (TakeID, WhisperModel?) -> Void
    /// Teaches the dictionary a spelling; returns nil when saved, else what went wrong.
    public var teach: @MainActor (_ term: String, _ heardAs: String?) -> String?
    public var delete: @MainActor (TakeID) -> Void
    public var showInFinder: @MainActor (TakeID) -> Void
    public var loadMore: @MainActor () -> Void
    public var togglePlay: @MainActor () -> Void
    /// Seeks to a fraction of the audio.
    public var seek: @MainActor (Double) -> Void
    public var setRate: @MainActor (Double) -> Void
    public var open: @MainActor (HubRoute) -> Void
    /// The reveal was scrolled to and flashed.
    public var revealHandled: @MainActor () -> Void
    /// Clears the search text and the filter.
    public var clearSearch: @MainActor () -> Void

    public init(copy: @escaping @MainActor (TakeID) -> Void = { _ in },
                copySpoken: @escaping @MainActor (TakeID) -> Void = { _ in },
                insertAgain: @escaping @MainActor (TakeID) -> Void = { _ in },
                cleanAgain: @escaping @MainActor (TakeID, AppStyle?) -> Void = { _, _ in },
                retryFromAudio: @escaping @MainActor (TakeID, WhisperModel?) -> Void = { _, _ in },
                teach: @escaping @MainActor (String, String?) -> String? = { _, _ in nil },
                delete: @escaping @MainActor (TakeID) -> Void = { _ in },
                showInFinder: @escaping @MainActor (TakeID) -> Void = { _ in },
                loadMore: @escaping @MainActor () -> Void = {},
                togglePlay: @escaping @MainActor () -> Void = {},
                seek: @escaping @MainActor (Double) -> Void = { _ in },
                setRate: @escaping @MainActor (Double) -> Void = { _ in },
                open: @escaping @MainActor (HubRoute) -> Void = { _ in },
                revealHandled: @escaping @MainActor () -> Void = {},
                clearSearch: @escaping @MainActor () -> Void = {}) {
        self.copy = copy
        self.copySpoken = copySpoken
        self.insertAgain = insertAgain
        self.cleanAgain = cleanAgain
        self.retryFromAudio = retryFromAudio
        self.teach = teach
        self.delete = delete
        self.showInFinder = showInFinder
        self.loadMore = loadMore
        self.togglePlay = togglePlay
        self.seek = seek
        self.setRate = setRate
        self.open = open
        self.revealHandled = revealHandled
        self.clearSearch = clearSearch
    }
}

// MARK: - Page

/// History (DESIGN 10.3): scope chips and takes by day on the left; the selected take on the right with its
/// facts and player, the whole take as an inline diff (Changes, Cleaned, What you said), the stage waterfall and
/// the action tiles. Arrow keys move the selection, Command-C copies, Command-Return inserts again, Command-R
/// cleans again, Delete deletes after a confirmation and Space plays the audio.
public struct HistoryPage: View {
    let data: HistoryPageData
    @Binding var selection: TakeID?
    @Binding var filter: HistoryFilter
    let playback: HistoryPlaybackState
    let actions: HistoryActions
    let search: HubPageSearch?

    public init(data: HistoryPageData, selection: Binding<TakeID?>, filter: Binding<HistoryFilter>,
                playback: HistoryPlaybackState, actions: HistoryActions = HistoryActions(), search: HubPageSearch? = nil) {
        self.data = data
        _selection = selection
        _filter = filter
        self.playback = playback
        self.actions = actions
        self.search = search
    }

    public var body: some View {
        Group {
            if data.isFirstRun {
                HistoryFirstRun(data: data, actions: actions)
            } else {
                HistoryContent(data: data, selection: $selection, filter: $filter, playback: playback, actions: actions)
            }
        }
        .hubPage("History", subtitle: data.subtitle, search: search, scrolls: false) {
            if !data.isFirstRun { HistoryFilterMenu(data: data, filter: $filter) }
        }
    }
}

private struct HistoryContent: View {
    @Environment(\.hubViewport) private var viewport
    let data: HistoryPageData
    @Binding var selection: TakeID?
    @Binding var filter: HistoryFilter
    let playback: HistoryPlaybackState
    let actions: HistoryActions

    var body: some View {
        HStack(alignment: .top, spacing: HubSpace.cardGap) {
            HistoryListCard(data: data, selection: $selection, filter: $filter, actions: actions)
                .frame(width: viewport.isNarrow ? 292 : 316)
            if let detail = data.detail {
                HistoryDetailCard(detail: detail, data: data, playback: playback, actions: actions)
            } else {
                CardMessage(data.rowCount == 0 ? "Nothing to show" : "No take selected", symbol: "waveform",
                            detail: data.rowCount == 0 ? nil : "Pick a take to see what you said and what went in.")
                    .hubCard()
            }
        }
        .frame(height: max(420, viewport.height), alignment: .top)
    }
}

/// The toolbar filter menu: status, app and style. The system menu in the app, a drawn button in renders.
struct HistoryFilterMenu: View {
    @Environment(\.hubRenderMode) private var renderMode
    let data: HistoryPageData
    @Binding var filter: HistoryFilter

    var body: some View {
        if renderMode {
            Button {} label: { label }.buttonStyle(.hub(.bordered, compact: true))
        } else {
            Menu {
                Picker("Status", selection: $filter.status) {
                    ForEach(HistoryStatusFilter.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
                Picker("App", selection: $filter.scope) {
                    Text("All apps").tag(HistoryScope.all)
                    ForEach(data.apps) { Text("\($0.title)  \($0.count.formatted())").tag($0.scope) }
                    if !data.styles.isEmpty {
                        Divider()
                        ForEach(data.styles) { Text("\($0.title) style  \($0.count.formatted())").tag($0.scope) }
                    }
                }
                .pickerStyle(.inline)
                if filter.isActive {
                    Divider()
                    Button("Show every take") { filter = HistoryFilter() }
                }
            } label: {
                label
            }
            .menuIndicator(.hidden)
            .help("Filter by status, app or style")
            .accessibilityLabel(filter.isActive ? "Filter, on" : "Filter")
        }
    }

    private var label: some View {
        HubButtonLabel(filter.status == .any ? "Filter" : filter.status.title,
                       symbol: filter.isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle",
                       menu: true)
    }
}
