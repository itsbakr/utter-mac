import Foundation
import UtterCore

// The History list as values (DESIGN 10.3): scopes, the status filter, search over the loaded rows, day
// sections and totals. Pure and Sendable, so the app can run it off the main actor and the render fixture and
// tests get the same answers.

/// What the scope chips above the list narrow to: every take, one app, or one style.
public enum HistoryScope: Hashable, Sendable {
    case all
    /// One app, by bundle ID.
    case app(String)
    case style(AppStyle)
}

/// The status part of the toolbar filter menu.
public enum HistoryStatusFilter: String, CaseIterable, Identifiable, Sendable {
    case any, delivered, noSpeech, failed, cancelled

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .any: "Any status"
        case .delivered: "Inserted or copied"
        case .noSpeech: "No speech"
        case .failed: "Failed"
        case .cancelled: "Cancelled"
        }
    }

    /// nil matches every status.
    public var statuses: Set<TakeStatus>? {
        switch self {
        case .any: nil
        case .delivered: [.inserted, .copied]
        case .noSpeech: [.noSpeech]
        case .failed: [.failed]
        case .cancelled: [.cancelled]
        }
    }

    public func matches(_ status: TakeStatus) -> Bool { statuses?.contains(status) ?? true }
}

/// The list filter: a scope and a status.
public struct HistoryFilter: Hashable, Sendable {
    public var scope: HistoryScope
    public var status: HistoryStatusFilter

    public init(scope: HistoryScope = .all, status: HistoryStatusFilter = .any) {
        self.scope = scope
        self.status = status
    }

    public var isActive: Bool { scope != .all || status != .any }

    public func matches(_ take: TakeSummary) -> Bool {
        guard status.matches(take.status) else { return false }
        switch scope {
        case .all: return true
        case .app(let bundleID): return take.appBundleID == bundleID
        case .style(let style): return take.style == style
        }
    }
}

/// One scope chip or filter menu entry: a title, an app icon or a symbol, and how many loaded takes it holds.
public struct HistoryScopeOption: Identifiable, Hashable, Sendable {
    public var scope: HistoryScope
    public var title: String
    public var bundleID: String?
    public var symbol: String?
    public var count: Int

    public var id: HistoryScope { scope }

    public init(scope: HistoryScope, title: String, bundleID: String? = nil, symbol: String? = nil, count: Int) {
        self.scope = scope
        self.title = title
        self.bundleID = bundleID
        self.symbol = symbol
        self.count = count
    }
}

/// Takes and words the toolbar subtitle and the day headers count (DESIGN 13): inserted, copied and no-speech
/// takes count as takes; words are the final words of delivered dictation. Failed and cancelled takes are
/// listed but not counted.
public struct HistoryTotals: Sendable, Equatable {
    public var takes: Int
    public var words: Int

    public init(takes: Int = 0, words: Int = 0) {
        self.takes = takes
        self.words = words
    }

    public init(_ rows: some Sequence<TakeSummary>) {
        var takes = 0, words = 0
        for row in rows {
            if HistoryTotals.counts(row.status) { takes += 1 }
            if row.mode == .dictation, row.status == .inserted || row.status == .copied { words += row.words }
        }
        self.init(takes: takes, words: words)
    }

    static func counts(_ status: TakeStatus) -> Bool { status == .inserted || status == .copied || status == .noSpeech }

    /// "62 takes · 6,074 words".
    public var line: String { "\(HubFormat.takes(takes)) · \(HubFormat.words(words))" }
}

/// One day of the list: "Today 30 Nov" with "5 takes · 558 words", newest take first.
public struct HistoryDaySection: Identifiable, Equatable, Sendable {
    public var day: LocalDay
    public var title: String
    public var subtitle: String
    public var summary: String
    public var rows: [TakeSummary]

    public var id: LocalDay { day }

    public init(day: LocalDay, title: String, subtitle: String, summary: String, rows: [TakeSummary]) {
        self.day = day
        self.title = title
        self.subtitle = subtitle
        self.summary = summary
        self.rows = rows
    }
}

public enum HistoryList {
    /// Rows (newest first) grouped by their local day, one section per day, latest day first. A take keeps the
    /// day it was stored with, so after a time zone change one day's takes need not sit together in the rows.
    public static func sections(_ rows: [TakeSummary], today: LocalDay, calendar: Calendar = .current) -> [HistoryDaySection] {
        var byDay: [LocalDay: [TakeSummary]] = [:]
        for row in rows { byDay[row.day, default: []].append(row) }
        return byDay.keys.sorted(by: >).map { day in
            let current = byDay[day] ?? []
            let totals = HistoryTotals(current)
            let summary = totals.takes > 0 ? totals.line : HubFormat.count(current.count, "attempt", "attempts")
            return HistoryDaySection(day: day, title: dayTitle(day, today: today, calendar: calendar),
                                     subtitle: daySubtitle(day, today: today, calendar: calendar),
                                     summary: summary, rows: current)
        }
    }

    /// "Today", "Yesterday", then the weekday ("Saturday").
    public static func dayTitle(_ day: LocalDay, today: LocalDay, calendar: Calendar = .current) -> String {
        switch day.days(to: today) {
        case 0: return "Today"
        case 1: return "Yesterday"
        default: return day.start(in: calendar).formatted(.dateTime.weekday(.wide))
        }
    }

    /// "30 Nov" in the locale's order, with the year when it is not this year's.
    public static func daySubtitle(_ day: LocalDay, today: LocalDay, calendar: Calendar = .current) -> String {
        let date = day.start(in: calendar)
        return day.year == today.year
            ? date.formatted(.dateTime.day().month(.abbreviated))
            : date.formatted(.dateTime.day().month(.abbreviated).year())
    }

    /// "Today", "Yesterday", "Sat 21 Nov": the day of the detail header.
    public static func shortDayLabel(_ day: LocalDay, today: LocalDay, calendar: Calendar = .current) -> String {
        switch day.days(to: today) {
        case 0: return "Today"
        case 1: return "Yesterday"
        default:
            let date = day.start(in: calendar)
            return day.year == today.year
                ? date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
                : date.formatted(.dateTime.day().month(.abbreviated).year())
        }
    }

    /// The chips above the list: All, the busiest apps (at most `apps`), then AI chat when there are AI chat
    /// takes. A selected scope that would not show gets its chip too, so the chips always show the filter.
    public static func scopes(_ rows: [TakeSummary], selected: HistoryScope = .all, apps: Int = 2) -> [HistoryScopeOption] {
        let byApp = appOptions(rows)
        var out = [HistoryScopeOption(scope: .all, title: "All", count: rows.count)]
        out += byApp.prefix(apps)
        let aiChat = rows.reduce(0) { $0 + ($1.style == .aiChat ? 1 : 0) }
        if aiChat > 0 {
            out.append(HistoryScopeOption(scope: .style(.aiChat), title: "AI chat", symbol: "sparkles", count: aiChat))
        }
        if selected != .all, !out.contains(where: { $0.scope == selected }) {
            if let option = byApp.first(where: { $0.scope == selected }) {
                out.insert(option, at: 1)
            } else if case .style(let style) = selected {
                out.insert(HistoryScopeOption(scope: selected, title: style.historyName, symbol: "paintpalette.fill", count: 0), at: 1)
            } else if case .app(let bundleID) = selected {
                out.insert(HistoryScopeOption(scope: selected, title: HistoryText.shortAppName(bundleID: bundleID, name: nil),
                                              bundleID: bundleID, count: 0), at: 1)
            }
        }
        return out
    }

    /// Every app of the loaded rows, busiest first, for the filter menu.
    public static func appOptions(_ rows: [TakeSummary]) -> [HistoryScopeOption] {
        var counts: [String: (name: String?, count: Int)] = [:]
        for row in rows {
            guard let bundleID = row.appBundleID, !bundleID.isEmpty else { continue }
            counts[bundleID, default: (row.appName, 0)].count += 1
        }
        return counts.map { bundleID, value in
            HistoryScopeOption(scope: .app(bundleID), title: HistoryText.shortAppName(bundleID: bundleID, name: value.name),
                               bundleID: bundleID, count: value.count)
        }
        .sorted { $0.count != $1.count ? $0.count > $1.count : $0.title < $1.title }
    }

    /// Every style of the loaded rows, in the catalog order, for the filter menu.
    public static func styleOptions(_ rows: [TakeSummary]) -> [HistoryScopeOption] {
        var counts: [AppStyle: Int] = [:]
        for row in rows { counts[row.style, default: 0] += 1 }
        return AppStyle.allCases.compactMap { style in
            counts[style].map { HistoryScopeOption(scope: .style(style), title: style.historyName, count: $0) }
        }
    }
}

/// Search over the loaded rows: every word of the query must start a word of the take's text preview, its app,
/// browser host or style, or its day ("today", "yesterday", "monday", "30 nov", "2026-11-30"). The full text of
/// older or longer takes is matched by the store and passed in as `textMatches`.
public struct HistorySearchIndex: Sendable {
    private var entries: [TakeID: String] = [:]

    public init() {}

    public init(_ rows: [TakeSummary], today: LocalDay, calendar: Calendar = .current) {
        var days: [LocalDay: String] = [:]
        entries.reserveCapacity(rows.count)
        for row in rows {
            let day = days[row.day] ?? {
                let words = Self.dayWords(row.day, today: today, calendar: calendar)
                days[row.day] = words
                return words
            }()
            let parts = [row.preview ?? "", HistoryText.appName(row), row.domain ?? "", row.style.historyName,
                         Self.statusWords(row.status), day]
            entries[row.id] = Self.fold(parts.joined(separator: " "))
        }
    }

    public var isEmpty: Bool { entries.isEmpty }

    /// The query's words, folded for matching.
    public static func tokens(_ query: String) -> [String] {
        fold(query).split(separator: " ").map(String.init)
    }

    /// True when every token starts a word of the row.
    public func matches(_ id: TakeID, tokens: [String]) -> Bool {
        guard !tokens.isEmpty else { return true }
        guard let haystack = entries[id] else { return false }
        return tokens.allSatisfy { haystack.contains(" " + $0) }
    }

    /// Lowercased, accent-free words separated by single spaces, with a leading space so " word" finds a word
    /// start.
    static func fold(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
        var out = " "
        out.reserveCapacity(folded.count + 1)
        var lastWasSpace = true
        for character in folded {
            if character.isLetter || character.isNumber {
                out.append(character)
                lastWasSpace = false
            } else if !lastWasSpace {
                out.append(" ")
                lastWasSpace = true
            }
        }
        return out
    }

    /// The words a day can be found by, in English and in the current locale.
    static func dayWords(_ day: LocalDay, today: LocalDay, calendar: Calendar) -> String {
        let date = day.start(in: calendar)
        var words: [String] = []
        switch day.days(to: today) {
        case 0: words.append("today")
        case 1: words.append("yesterday")
        default: break
        }
        let english = Locale(identifier: "en_US_POSIX")
        for locale in [Locale.current, english] {
            words.append(date.formatted(.dateTime.weekday(.wide).locale(locale)))
            words.append(date.formatted(.dateTime.month(.wide).locale(locale)))
            words.append(date.formatted(.dateTime.month(.abbreviated).locale(locale)))
        }
        words.append(String(day.day))
        words.append(String(day.year))
        words.append(day.description)
        return words.joined(separator: " ")
    }

    static func statusWords(_ status: TakeStatus) -> String {
        switch status {
        case .inserted: "inserted"
        case .copied: "copied"
        case .noSpeech: "no speech"
        case .failed: "failed"
        case .cancelled: "cancelled"
        case .recording, .processing: ""
        }
    }
}

/// Words shared by the list, the detail and the menus.
enum HistoryText {
    static func appName(_ take: TakeSummary) -> String { appName(bundleID: take.appBundleID, name: take.appName) }

    static func appName(bundleID: String?, name: String?) -> String {
        if let name, !name.isEmpty { return name }
        if let bundleID, !bundleID.isEmpty { return AppCategory.appName(bundleID: bundleID) ?? bundleID }
        return "Unknown app"
    }

    /// "Chrome" for "Google Chrome": vendor prefixes drop on chips.
    static func shortAppName(bundleID: String?, name: String?) -> String {
        let full = appName(bundleID: bundleID, name: name)
        for vendor in ["Google ", "Microsoft ", "Apple ", "Mozilla "] where full.hasPrefix(vendor) && full.count > vendor.count {
            return String(full.dropFirst(vendor.count))
        }
        return full
    }

    /// "1:21": a position or length in the player.
    static func clock(_ seconds: Double) -> String {
        Duration.seconds(max(0, seconds.rounded(.down))).formatted(.time(pattern: .minuteSecond))
    }

    /// "1,084 ms".
    static func milliseconds(_ ms: Double) -> String { "\(Int(ms.rounded()).formatted()) ms" }

    static func skipped(_ reason: SkipReason) -> String {
        switch reason {
        case .shortAndClean: "short and clean"
        case .styleRaw: "Raw style"
        case .cleanupDisabled: "cleanup off"
        case .wholeTakeSnippet: "snippet"
        case .pressEnterOnly: "only press enter"
        case .leanMode: "lean mode"
        }
    }

    static func fallback(_ reason: FallbackReason) -> String {
        switch reason {
        case .timeout: "cleanup timed out"
        case .rateLimited: "Groq rate limit"
        case .cooldown: "Groq cooling down"
        case .tokensPerMinute: "tokens per minute limit"
        case .serverError: "Groq server error"
        case .transport: "network error"
        case .guardLength: "length changed too much"
        case .guardAnswer: "it answered instead of cleaning"
        case .guardProtectedToken: "it dropped a term"
        case .guardPlaceholder: "it lost a snippet"
        case .emptyOutput: "empty answer"
        case .truncated: "answer cut off"
        }
    }

    static func failure(_ reason: FailureReason) -> String {
        switch reason {
        case .offline: "you were offline"
        case .speechRateLimited: "Groq's speech limit was reached"
        case .timeout: "Groq took too long"
        case .unauthorized: "Groq rejected the key"
        case .missingKey: "there was no Groq key"
        case .server: "Groq had a server error"
        case .interrupted: "\(AppIdentity.name) quit during the take"
        case .audio: "the recording could not be read"
        }
    }
}

extension AppStyle {
    /// The style written out (DESIGN 14).
    var historyName: String {
        switch self {
        case .general: "Dev and AI"
        case .code: "Code and terminal"
        case .aiChat: "AI chat"
        case .chat: "Chat"
        case .email: "Email"
        case .raw: "Raw"
        }
    }
}
