import Observation
import SwiftUI
import UtterCore

/// A request to show one take in History: select it, scroll it to the centre and flash it. `token` makes a
/// repeated request for the same take a new request.
public struct HistoryReveal: Equatable, Sendable {
    public var takeID: TakeID
    public var token: UUID

    public init(takeID: TakeID, token: UUID = UUID()) {
        self.takeID = takeID
        self.token = token
    }
}

/// A request to show one meeting in the Notetaker list: scroll to it and flash it. `token` makes a repeated request
/// for the same meeting a new request.
public struct MeetingReveal: Equatable, Sendable {
    public var meetingID: MeetingID
    public var token: UUID

    public init(meetingID: MeetingID, token: UUID = UUID()) {
        self.meetingID = meetingID
        self.token = token
    }
}

/// The Hub's navigation state: the page, the Settings pane, per-page search text, deep links and the reload
/// signal. Value only: it never touches stores; the app loads data when `refreshToken` changes.
@MainActor
@Observable
public final class HubModel {
    /// The page on screen. `onSelect` hears every change, so the app can remember the last page.
    public var selection: HubSection {
        didSet { if selection != oldValue { onSelect?(selection) } }
    }
    public var settingsPane: HubSettingsPane = .general
    /// Search text per page; pages read and write theirs through `searchText(for:)`.
    public var searchTexts: [HubSection: String] = [:]
    /// Set by `open(.history(id))`; History clears it with `consumeHistoryReveal()` once handled.
    public private(set) var historyReveal: HistoryReveal?
    /// Set by `open(.notetaker(id))`; the Notetaker page clears it with `consumeMeetingReveal()` once handled.
    public private(set) var meetingReveal: MeetingReveal?
    /// Bumped by Command-F and Command-K: the page's search field takes focus.
    public private(set) var searchFocusToken = 0
    /// Bumped when data changed (a take finished, the dictionary changed): visible pages reload.
    public private(set) var refreshToken = 0
    public var columnVisibility: NavigationSplitViewVisibility = .all

    @ObservationIgnored public var onSelect: ((HubSection) -> Void)?

    public init(selection: HubSection = .home) {
        self.selection = selection
    }

    /// Shows `route`: its page, its Settings pane, the take to reveal.
    public func open(_ route: HubRoute) {
        switch route {
        case .history(let id?):
            historyReveal = HistoryReveal(takeID: id)
            searchTexts[.history] = nil
        case .notetaker(let id?):
            meetingReveal = MeetingReveal(meetingID: id)
            searchTexts[.notetaker] = nil
        case .settings(let pane?):
            settingsPane = pane
        default:
            break
        }
        selection = route.section
    }

    /// History calls this once it has acted on the reveal, so a reload does not repeat it.
    @discardableResult
    public func consumeHistoryReveal() -> HistoryReveal? {
        defer { historyReveal = nil }
        return historyReveal
    }

    /// The Notetaker page calls this once it has acted on the reveal.
    @discardableResult
    public func consumeMeetingReveal() -> MeetingReveal? {
        defer { meetingReveal = nil }
        return meetingReveal
    }

    public func requestSearchFocus() {
        searchFocusToken &+= 1
    }

    public func refresh() {
        refreshToken &+= 1
    }

    public func searchText(for section: HubSection) -> Binding<String> {
        Binding(get: { [weak self] in self?.searchTexts[section] ?? "" },
                set: { [weak self] in self?.searchTexts[section] = $0.isEmpty ? nil : $0 })
    }
}
