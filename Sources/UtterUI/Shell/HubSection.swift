import Foundation
import UtterCore

/// The Hub's pages, in sidebar order (DESIGN 8.6): Home, Insights, History, Notetaker; Library: Dictionary, Snippets,
/// Styles, Scratchpad; Settings pinned at the bottom.
public enum HubSection: String, CaseIterable, Identifiable, Sendable, Codable {
    case home, insights, history, notetaker, dictionary, snippets, styles, scratchpad, settings

    public var id: String { rawValue }

    public static let main: [HubSection] = [.home, .insights, .history, .notetaker]
    public static let library: [HubSection] = [.dictionary, .snippets, .styles, .scratchpad]

    public var title: String {
        switch self {
        case .home: "Home"
        case .insights: "Insights"
        case .history: "History"
        case .notetaker: "Notetaker"
        case .dictionary: "Dictionary"
        case .snippets: "Snippets"
        case .styles: "Styles"
        case .scratchpad: "Scratchpad"
        case .settings: "Settings"
        }
    }

    public var symbol: String {
        switch self {
        case .home: "house.fill"
        case .insights: "chart.bar.fill"
        case .history: "clock.fill"
        case .notetaker: "person.2.wave.2.fill"
        case .dictionary: "character.book.closed.fill"
        case .snippets: "text.badge.plus"
        case .styles: "paintpalette.fill"
        case .scratchpad: "square.and.pencil"
        case .settings: "gearshape.fill"
        }
    }

    /// Each page owns one tile, used for its sidebar row, hero eyebrow and list header (DESIGN 2.7).
    public var tile: HubTile {
        switch self {
        case .home: .violet
        case .insights: .coral
        case .history: .blue
        case .notetaker: .indigo
        case .dictionary: .mint
        case .snippets: .amber
        case .styles: .rose
        case .scratchpad: .teal
        case .settings: .slate
        }
    }

    /// Command-1 to Command-8 switch pages in sidebar order; Settings is Command-comma.
    public var shortcutKey: Character {
        switch self {
        case .home: "1"
        case .insights: "2"
        case .history: "3"
        case .notetaker: "4"
        case .dictionary: "5"
        case .snippets: "6"
        case .styles: "7"
        case .scratchpad: "8"
        case .settings: ","
        }
    }

    /// The toolbar search prompt of the page, nil when the page has no search.
    public var searchPrompt: String? {
        switch self {
        case .home: "Search takes"
        case .insights: nil
        case .history: "Search words, apps or dates"
        case .notetaker: "Search meetings"
        case .dictionary: "Search words"
        case .snippets: "Search snippets"
        case .styles: "Search apps and sites"
        case .scratchpad: "Search notes"
        case .settings: "Search settings"
        }
    }
}

/// Settings panes (DESIGN 10.5). Styles is its own Library page.
public enum HubSettingsPane: String, CaseIterable, Identifiable, Sendable, Codable {
    case general, shortcuts, models, notetaker, privacy, permissions

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .general: "General"
        case .shortcuts: "Shortcuts"
        case .models: "Models"
        case .notetaker: "Notetaker"
        case .privacy: "Privacy"
        case .permissions: "Permissions"
        }
    }

    public var symbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .shortcuts: "command"
        case .models: "cpu"
        case .notetaker: "person.2.wave.2.fill"
        case .privacy: "hand.raised.fill"
        case .permissions: "lock.shield.fill"
        }
    }

    public var tile: HubTile {
        switch self {
        case .general: .slate
        case .shortcuts: .violet
        case .models: .blue
        case .notetaker: .coral
        case .privacy: .indigo
        case .permissions: .mint
        }
    }
}

/// Where to open the Hub. Pill notices, the menu bar, Home rows and Teach Yapnip link here.
public enum HubRoute: Hashable, Sendable {
    case home
    case insights
    /// History, revealing the take when given.
    case history(TakeID?)
    /// Notetaker, revealing the meeting in the list when given.
    case notetaker(MeetingID?)
    case dictionary
    case snippets
    case styles
    case scratchpad
    case settings(HubSettingsPane?)

    public var section: HubSection {
        switch self {
        case .home: .home
        case .insights: .insights
        case .history: .history
        case .notetaker: .notetaker
        case .dictionary: .dictionary
        case .snippets: .snippets
        case .styles: .styles
        case .scratchpad: .scratchpad
        case .settings: .settings
        }
    }
}
