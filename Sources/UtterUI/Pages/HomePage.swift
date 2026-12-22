import SwiftUI
import UtterCore

// MARK: - Data

/// The Groq free plan on Groq's day, for the Home card (DESIGN 10.1, 13).
public struct HomeQuota: Sendable, Equatable {
    public enum Health: Sendable, Equatable {
        case healthy, lean, nearLimit, atLimit
        case rateLimited(until: Date)
    }

    let lines: [ModelBudget]
    public var health: Health
    /// Yapnip starts a new daily count at midnight UTC. Groq can refill separately.
    public var resetsAt: Date

    public init(summary: QuotaSummary, limits: QuotaLimits, now: Date = Date()) {
        let cooldown = summary.cooldowns.values.filter { $0 > now }.max()
        resetsAt = Self.nextGroqMidnight(after: now)

        // Older summaries only counted aggregate speech usage. Never add that total to a per-model count.
        let aggregate = summary.whisperUsage.isEmpty
        let turbo = summary.whisperUsage[.turbo] ?? WhisperUsage(
            model: .turbo, billedSecondsToday: aggregate ? summary.whisperAudioSecondsToday : 0,
            requestsToday: aggregate ? summary.whisperRequestsToday : 0)
        let v3 = summary.whisperUsage[.v3] ?? WhisperUsage(model: .v3)
        let cleanup = ChatModelUsage(model: GroqEndpoint.cleanupModel, requestsToday: summary.chatRequestsToday,
                                     tokensToday: summary.chatTokensToday)
        lines = [turbo, v3].map {
            ModelBudget(speech: $0, limits: limits, now: now, budget: summary.requestBudgets[$0.model.rawValue])
        } + [ModelBudget(chat: cleanup, limits: limits, now: now, budget: summary.requestBudgets[cleanup.model])]
        if let cooldown { health = .rateLimited(until: cooldown) }
        else if lines.contains(where: { $0.fraction >= 1 }) { health = .atLimit }
        else if summary.leanMode { health = .lean }
        else { health = lines.contains(where: { $0.fraction >= 0.9 }) ? .nearLimit : .healthy }
    }

    /// Headroom follows the most constrained model, including its rolling hour of speech audio.
    public var tightestShare: Double { lines.map(\.fraction).max() ?? 0 }
    public var headroom: Double { max(0, 1 - tightestShare) }
    var headroomText: String {
        // Round the used share up before subtracting so 93 of 100 reads as 7% left.
        let usedPercent = (tightestShare * 100).nextDown.rounded(.up)
        return HubFormat.percent((100 - usedPercent) / 100)
    }

    static func share(_ used: Int, _ limit: Int) -> Double { limit > 0 ? min(1, Double(used) / Double(limit)) : 0 }

    /// Groq's day runs on UTC: its next midnight.
    public static func nextGroqMidnight(after now: Date) -> Date {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        let start = utc.startOfDay(for: now)
        return utc.date(byAdding: .day, value: 1, to: start) ?? now.addingTimeInterval(86_400)
    }
}

/// One Home tip (DESIGN 8.14): a headline, one sentence, an illustration tile and a footer that shows the tip in
/// action with a link to the page.
public struct HomeTip: Sendable, Equatable, Identifiable {
    public enum Example: Sendable, Equatable {
        /// A struck heard-as spelling, an arrow and the word.
        case heardAs(heard: String, word: String)
        /// Keycaps and a caption.
        case keys([String], caption: String)
    }

    public var id: String
    public var headline: String
    public var message: String
    public var symbol: String
    public var tile: HubTile
    public var example: Example
    public var linkTitle: String
    public var route: HubRoute

    public init(id: String, headline: String, message: String, symbol: String, tile: HubTile, example: Example,
                linkTitle: String, route: HubRoute) {
        self.id = id
        self.headline = headline
        self.message = message
        self.symbol = symbol
        self.tile = tile
        self.example = example
        self.linkTitle = linkTitle
        self.route = route
    }

    public static let dictionary = HomeTip(
        id: "dictionary", headline: "Say it once, spelled right forever",
        message: "Add a heard-as spelling and \(AppIdentity.name) fixes the word in every take, even short ones.",
        symbol: "character.book.closed.fill", tile: .mint, example: .heardAs(heard: "harbor light", word: "Harborlight"),
        linkTitle: "Dictionary", route: .dictionary)
    public static let handsFree = HomeTip(
        id: "handsFree", headline: "Long prompt? Go hands-free",
        message: "Double-tap the trigger and talk as long as you like. Tap it again to insert.",
        symbol: "lock.fill", tile: .coral, example: .keys(["⌥", "⌥"], caption: "Double-tap to lock"),
        linkTitle: "Shortcuts", route: .settings(.shortcuts))
    public static let snippets = HomeTip(
        id: "snippets", headline: "Stop typing the same prompt",
        message: "Save it as a snippet and say its trigger. \(AppIdentity.name) types the whole thing, word for word.",
        symbol: "text.badge.plus", tile: .amber, example: .heardAs(heard: "", word: "print checklist"),
        linkTitle: "Snippets", route: .snippets)
    public static let pasteLast = HomeTip(
        id: "pasteLast", headline: "Missed the text field?",
        message: "Paste your last take anywhere, even after you switched apps.",
        symbol: "doc.on.clipboard.fill", tile: .blue, example: .keys(["⌃", "⌥", "V"], caption: "Paste last"),
        linkTitle: "Shortcuts", route: .settings(.shortcuts))

    public static let catalog: [HomeTip] = [.dictionary, .handsFree, .snippets, .pasteLast]
}

/// Everything Home shows (DESIGN 10.1), as values.
public struct HomePageData: Sendable {
    public var now: Date
    /// First name for the greeting; nil leaves it out.
    public var firstName: String?
    public var snapshot: HomeSnapshot
    public var typingWPM: Int
    public var quota: HomeQuota
    public var tip: HomeTip?
    /// Position of `tip` in the rotation, for the page dots.
    public var tipIndex: Int
    public var tipCount: Int
    /// The trigger keycap for the empty-state line: "⌥" and "right".
    public var triggerKey: String
    public var triggerSide: String?

    public init(now: Date, firstName: String?, snapshot: HomeSnapshot, typingWPM: Int, quota: HomeQuota,
                tip: HomeTip? = .dictionary, tipIndex: Int = 0, tipCount: Int = HomeTip.catalog.count,
                triggerKey: String = "⌥", triggerSide: String? = "right") {
        self.now = now
        self.firstName = firstName
        self.snapshot = snapshot
        self.typingWPM = typingWPM
        self.quota = quota
        self.tip = tip
        self.tipIndex = tipIndex
        self.tipCount = tipCount
        self.triggerKey = triggerKey
        self.triggerSide = triggerSide
    }

    /// "Good afternoon, Sam".
    public var greeting: String {
        let hour = Calendar.current.component(.hour, from: now)
        let part = hour < 5 ? "Good evening" : hour < 12 ? "Good morning" : hour < 18 ? "Good afternoon" : "Good evening"
        guard let firstName, !firstName.isEmpty else { return part }
        return "\(part), \(firstName)"
    }

    /// "Monday, 30 November · your last take landed in Conductor 3 minutes ago".
    public var contextLine: String {
        let day = HubFormat.longDay(now)
        guard let last = snapshot.recent.first(where: { $0.status == .inserted || $0.status == .copied }) else {
            return "\(day) · hold \(triggerKey)\(triggerSide.map { " \($0)" } ?? "") to talk in any app"
        }
        let verb = last.status == .copied ? "was copied" : "landed in \(HomeText.appName(last))"
        return "\(day) · your last take \(verb) \(HubFormat.relative(last.createdAt, to: now))"
    }
}

/// What Home can ask the app to do.
public struct HomeActions {
    public var copy: @MainActor (TakeID) -> Void
    public var insertAgain: @MainActor (TakeID) -> Void
    public var open: @MainActor (HubRoute) -> Void
    public var nextTip: @MainActor () -> Void

    public init(copy: @escaping @MainActor (TakeID) -> Void = { _ in },
                insertAgain: @escaping @MainActor (TakeID) -> Void = { _ in },
                open: @escaping @MainActor (HubRoute) -> Void = { _ in },
                nextTip: @escaping @MainActor () -> Void = {}) {
        self.copy = copy
        self.insertAgain = insertAgain
        self.open = open
        self.nextTip = nextTip
    }
}

enum HomeText {
    static func appName(_ take: TakeSummary) -> String {
        if let name = take.appName, !name.isEmpty { return name }
        if let id = take.appBundleID { return AppCategory.appName(bundleID: id) ?? id }
        return "an unknown app"
    }
}

// MARK: - Page

/// Home (DESIGN 10.1): the greeting toolbar, the plate hero with words by hour, three stat tiles, Recent takes
/// with footer shortcuts, the Groq free plan card and a tip.
public struct HomePage: View {
    @Environment(\.hubViewport) private var viewport
    let data: HomePageData
    let actions: HomeActions
    let search: HubPageSearch?

    public init(data: HomePageData, actions: HomeActions = HomeActions(), search: HubPageSearch? = nil) {
        self.data = data
        self.actions = actions
        self.search = search
    }

    public var body: some View {
        HomeContent(data: data, actions: actions, query: search?.text.wrappedValue ?? "")
            .hubPage(data.greeting, subtitle: data.contextLine, search: search)
    }
}

private struct HomeContent: View {
    @Environment(\.hubViewport) private var viewport
    let data: HomePageData
    let actions: HomeActions
    let query: String

    static let heroHeight: CGFloat = 188

    var body: some View {
        VStack(alignment: .leading, spacing: HubSpace.cardGap) {
            HStack(spacing: 12) {
                TodayHero(data: data)
                TimeSavedTile(data: data)
                StreakTile(data: data)
                // Narrow windows keep two tiles; the take count stays in the sidebar badge and Recent takes
                if !viewport.isNarrow { TakesTodayTile(data: data) }
            }
            .frame(height: Self.heroHeight)
            HStack(alignment: .top, spacing: HubSpace.cardGap) {
                RecentTakesCard(data: data, actions: actions, query: query)
                VStack(spacing: HubSpace.cardGap) {
                    QuotaCard(quota: data.quota).frame(height: 244)
                    if let tip = data.tip {
                        TipCard(tip: tip, index: data.tipIndex, count: data.tipCount, actions: actions)
                    }
                }
                .frame(width: viewport.isNarrow ? 300 : 330)
            }
            .frame(height: max(380, viewport.height - Self.heroHeight - HubSpace.cardGap))
        }
    }
}

// MARK: - Today hero: the icon's plate, with today's words by hour as its voice bars

struct TodayHero: View {
    let data: HomePageData

    var body: some View {
        let today = data.snapshot.today
        PlateCard {
            HStack(alignment: .center, spacing: 18) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 6) {
                        Image(systemName: "sun.max.fill").font(.system(size: 11, weight: .bold)).foregroundStyle(HubBrand.peach)
                        Text("TODAY").font(HubFont.eyebrow).tracking(0.8).foregroundStyle(.white.opacity(0.78))
                    }
                    .accessibilityHidden(true)
                    Spacer(minLength: 6)
                    Text(today.words.formatted())
                        .font(HubFont.display(60))
                        .monospacedDigit()
                        .foregroundStyle(LinearGradient(colors: [.white, HubBrand.peachLight], startPoint: .top, endPoint: .bottom))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .contentTransition(.numericText())
                    Text(today.words == 1 ? "word dictated" : "words dictated")
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.92))
                        .padding(.top, -4)
                    Text(today.audioSeconds > 0 ? "\(HubFormat.span(seconds: today.audioSeconds)) of talking" : "Nothing said yet")
                        .font(HubFont.callout)
                        .foregroundStyle(.white.opacity(0.72))
                        .padding(.top, 2)
                    Spacer(minLength: 8)
                    PlateChip(deltaText, symbol: deltaSymbol)
                }
                .frame(maxHeight: .infinity, alignment: .topLeading)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Today, \(HubFormat.words(today.words)) dictated. \(deltaText)")
                HourBars(hours: hourWindow, now: data.now)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    private var delta: Double? {
        let average = data.snapshot.sevenDayAverageWords
        guard average > 0, data.snapshot.today.words > 0 else { return nil }
        return Double(data.snapshot.today.words) / average - 1
    }

    private var deltaText: String {
        guard let delta else {
            return data.snapshot.today.words > 0 ? "Your first words this week" : "Hold \(data.triggerKey) to start today"
        }
        if abs(delta) < 0.05 { return "About your 7-day average" }
        return "\(HubFormat.percent(abs(delta))) \(delta > 0 ? "above" : "below") your 7-day average"
    }

    private var deltaSymbol: String? {
        guard let delta, abs(delta) >= 0.05 else { return nil }
        return delta > 0 ? "arrow.up.right" : "arrow.down.right"
    }

    /// 9 AM to 6 PM, widened to every hour with words; at most 12 bars, so longer days group hours in pairs.
    private var hourWindow: [HourWords] {
        let byHour = data.snapshot.wordsByHour.count == 24 ? data.snapshot.wordsByHour : Array(repeating: 0, count: 24)
        let active = byHour.indices.filter { byHour[$0] > 0 }
        let lo = min(9, active.first ?? 9)
        let hi = max(18, active.last ?? 18)
        let step = Int((Double(hi - lo + 1) / 12).rounded(.up))
        return stride(from: lo, through: hi, by: step).map { start in
            HourWords(hour: start, words: (start..<min(24, start + step)).reduce(0) { $0 + byHour[$1] })
        }
    }
}

struct HourWords: Equatable {
    var hour: Int
    var words: Int
}

/// Words by hour as the icon's voice bars, to true scale up to 92 pt (DESIGN 9.2): a zero hour is a 5 pt dot,
/// the peak is labelled above its bar, hour marks every third bar.
struct HourBars: View {
    let hours: [HourWords]
    let now: Date

    var body: some View {
        let peak = max(1, hours.map(\.words).max() ?? 1)
        VStack(alignment: .trailing, spacing: 6) {
            Text("Words by hour").font(HubFont.subheadlineSemibold).foregroundStyle(HubBrand.onPlateLabel)
            Spacer(minLength: 0)
            HStack(alignment: .bottom, spacing: 7) {
                ForEach(hours, id: \.hour) { item in
                    VStack(spacing: 4) {
                        if item.words == peak {
                            Text(item.words.formatted()).font(.system(size: 11, weight: .bold, design: .rounded)).monospacedDigit()
                                .foregroundStyle(.white).fixedSize()
                        }
                        if item.words == 0 {
                            Circle().fill(.white.opacity(0.28)).frame(width: 5, height: 5)
                        } else {
                            Capsule()
                                .fill(LinearGradient(colors: HubBrand.voiceBar, startPoint: .top, endPoint: .bottom))
                                .frame(width: 11, height: max(3, 92 * Double(item.words) / Double(peak)))
                        }
                    }
                    .frame(width: 13, alignment: .bottom)
                    .accessibilityElement()
                    .accessibilityLabel(label(item.hour))
                    .accessibilityValue(HubFormat.words(item.words))
                }
            }
            .frame(height: 112, alignment: .bottom)
            HStack(spacing: 0) {
                ForEach(Array(hours.enumerated()), id: \.offset) { index, item in
                    Text(index % 3 == 0 ? label(item.hour) : "")
                        .font(HubFont.footnote).foregroundStyle(.white.opacity(0.66))
                        .fixedSize()
                        .frame(width: 13 + (index < hours.count - 1 ? 7 : 0), alignment: .leading)
                }
            }
            .accessibilityHidden(true)
        }
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Words by hour")
    }

    private func label(_ hour: Int) -> String { HubFormat.hourMark(Self.start(of: hour, on: now)) }

    /// The clock hour `hour` on the day of `now`, as the bars are bucketed. Adding hours to midnight would land
    /// an hour off on a daylight saving day.
    nonisolated static func start(of hour: Int, on now: Date, calendar: Calendar = .current) -> Date {
        let day = calendar.startOfDay(for: now)
        return calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day) ?? day
    }
}

// MARK: - Stat tiles

struct TimeSavedTile: View {
    @Environment(\.hubPalette) private var p
    let data: HomePageData

    var body: some View {
        let saved = data.snapshot.timeSavedToday
        let minutes = saved.savedMinutes
        let figure: (String, String) = minutes >= 1 || minutes == 0
            ? (Int(minutes.rounded()).formatted(), "min")
            : (Int((minutes * 60).rounded()).formatted(), "s")
        MetricTile("Time saved", value: figure.0, unit: figure.1, caption: "vs \(data.typingWPM) wpm typing",
                   symbol: "hourglass", tile: .mint) {
            SavedViz(typing: saved.typingMinutes, talking: saved.talkingMinutes)
        }
    }
}

/// Typing time against talking time for today's words, as two labelled bars on one scale.
struct SavedViz: View {
    @Environment(\.hubPalette) private var p
    let typing: Double
    let talking: Double

    var body: some View {
        let scale = max(typing, talking, 0.0001)
        VStack(alignment: .leading, spacing: 6) {
            bar("keyboard", typing / scale, typing, p.seriesOther.opacity(0.7))
            bar("mic.fill", talking / scale, talking, p.peachMark)
        }
        .accessibilityElement()
        .accessibilityLabel("Typing \(HubFormat.span(seconds: typing * 60)), talking \(HubFormat.span(seconds: talking * 60))")
    }

    private func bar(_ symbol: String, _ fraction: Double, _ minutes: Double, _ color: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 8.5, weight: .bold)).foregroundStyle(p.text3).frame(width: 12)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(p.track).frame(height: 6)
                    if minutes > 0 {
                        Capsule().fill(color).frame(width: max(6, geo.size.width * fraction), height: 6)
                    }
                }
                .frame(maxHeight: .infinity, alignment: .center)
            }
            .frame(height: 10)
            Text(minutes >= 1 ? "\(Int(minutes.rounded()))m" : "\(Int((minutes * 60).rounded()))s")
                .font(.system(size: 10, weight: .semibold)).monospacedDigit().foregroundStyle(p.text2)
                .fixedSize()
                .frame(width: 24, alignment: .trailing)
        }
    }
}

struct StreakTile: View {
    let data: HomePageData

    var body: some View {
        let streak = data.snapshot.streak
        let longest = streak.current >= streak.best && streak.current > 1
        let caption = streak.current == 0 ? "None yet"
            : longest ? "Your longest yet"
            : streak.best > streak.current ? "Best \(HubFormat.days(streak.best))" : "Day one"
        MetricTile("Streak", value: streak.current.formatted(), unit: HubFormat.unit(streak.current, "day", "days"),
                   caption: caption, symbol: "flame.fill", tile: .coral, badge: longest ? "Best" : nil) {
            WeekDots(days: streak.lastSevenDays, now: data.now)
        }
    }
}

/// The last seven days, one dot each, oldest first; today ringed in peach.
struct WeekDots: View {
    @Environment(\.hubPalette) private var p
    let days: [Bool]
    let now: Date

    var body: some View {
        let shown = Array((Array(repeating: false, count: max(0, 7 - days.count)) + days).suffix(7))
        HStack(spacing: 3.5) {
            ForEach(0..<7, id: \.self) { index in
                let today = index == 6
                VStack(spacing: 3) {
                    Circle()
                        .fill(today && shown[index]
                              ? AnyShapeStyle(LinearGradient(colors: [Color(hex: 0xFFC4AF), p.peachMark], startPoint: .top, endPoint: .bottom))
                              : AnyShapeStyle(shown[index] ? p.accent : p.track))
                        .overlay(shown[index] ? nil : Circle().strokeBorder(p.hairline, lineWidth: 1))
                        .frame(width: 10, height: 10)
                        .overlay(today ? Circle().strokeBorder(p.peachMark.opacity(0.45), lineWidth: 1).padding(-2.5) : nil)
                    Text(letter(daysAgo: 6 - index)).font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(today ? p.text : p.text3)
                }
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Last seven days")
        .accessibilityValue("\(shown.filter { $0 }.count) of 7 days with a take")
    }

    private func letter(daysAgo: Int) -> String {
        let calendar = Calendar.current
        let date = calendar.date(byAdding: .day, value: -daysAgo, to: now) ?? now
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        return symbols[(calendar.component(.weekday, from: date) - 1) % symbols.count]
    }
}

struct TakesTodayTile: View {
    @Environment(\.hubPalette) private var p
    let data: HomePageData

    var body: some View {
        let takes = data.snapshot.todayTakes.reversed().filter { [.inserted, .copied, .noSpeech].contains($0.status) }
        let longest = takes.map(\.audioSeconds).max() ?? 0
        let count = data.snapshot.today.shownTakes
        let shown = Array(takes.suffix(6))
        MetricTile("Takes today", value: count.formatted(), unit: HubFormat.unit(count, "take", "takes"),
                   caption: longest > 0 ? "Longest \(HubFormat.span(seconds: longest))" : "None yet",
                   symbol: "waveform", tile: .blue) {
            if shown.isEmpty {
                // No takes: an empty baseline, not stubs that would read as takes
                Capsule().fill(p.track).frame(width: 97, height: 3)
            } else {
                MiniBars(shown.map { Double($0.words) },
                         firstLabel: shown.first.map { HubFormat.hourMark($0.createdAt) } ?? "",
                         lastLabel: shown.last.map { HubFormat.hourMark($0.createdAt) } ?? "")
            }
        }
    }
}

// MARK: - Recent takes

struct RecentTakesCard: View {
    @Environment(\.hubPalette) private var p
    let data: HomePageData
    let actions: HomeActions
    let query: String
    @State private var selected: TakeID?

    private var takes: [TakeSummary] {
        let base = data.snapshot.todayTakes.isEmpty ? data.snapshot.recent : data.snapshot.todayTakes
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return Array(base.prefix(20)) }
        return base.filter {
            ($0.preview ?? "").localizedStandardContains(needle) || HomeText.appName($0).localizedStandardContains(needle)
        }
    }

    var body: some View {
        let rows = takes
        let current = selected.flatMap { id in rows.first { $0.id == id } } ?? rows.first
        VStack(alignment: .leading, spacing: 0) {
            CardHeader("Recent takes", symbol: "clock.fill", tile: .blue) {
                CardLink("All history") { actions.open(.history(nil)) }
            }
            .padding(.bottom, 8)
            if rows.isEmpty {
                CardMessage(query.isEmpty ? "No takes yet" : "No takes match \u{201C}\(query)\u{201D}",
                            symbol: query.isEmpty ? "waveform" : "magnifyingglass",
                            detail: query.isEmpty ? "Hold \(data.triggerKey) in any app and talk. Your takes land here." : nil)
            } else {
                OverflowFade {
                    VStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, take in
                            if index > 0 && rows[index - 1].id != current?.id && take.id != current?.id {
                                RowSeparator(leadingInset: 44)
                            }
                            RecentTakeRow(take: take, selected: take.id == current?.id)
                                .onTapGesture { selected = take.id }
                                .simultaneousGesture(TapGesture(count: 2).onEnded { actions.open(.history(take.id)) })
                                .contextMenu {
                                    Button("Copy") { actions.copy(take.id) }
                                    Button("Insert again") { actions.insertAgain(take.id) }
                                    Divider()
                                    Button("Open in History") { actions.open(.history(take.id)) }
                                }
                                .accessibilityAction(named: "Copy") { actions.copy(take.id) }
                                .accessibilityAction(named: "Insert again") { actions.insertAgain(take.id) }
                                .accessibilityAction(named: "Open in History") { actions.open(.history(take.id)) }
                        }
                    }
                    .padding(.horizontal, 10)
                }
                .padding(.horizontal, -10)
                // Edit > Copy (Command-C) copies the selected take while the list has focus; search fields keep theirs
                .focusable()
                .focusEffectDisabled()
                .onCopyCommand {
                    if let id = current?.id { actions.copy(id) }
                    return []
                }
                .onMoveCommand { direction in
                    guard let at = rows.firstIndex(where: { $0.id == current?.id }) else { return }
                    let next = direction == .up ? at - 1 : direction == .down ? at + 1 : at
                    if rows.indices.contains(next) { selected = rows[next].id }
                }
            }
            Spacer(minLength: 0)
            HubDivider().padding(.horizontal, -HubSpace.card)
            HStack(spacing: 14) {
                // With no takes there is nothing to copy or insert, so only Paste last stays
                if !rows.isEmpty {
                    Button { if let id = current?.id { actions.copy(id) } } label: {
                        ShortcutLabel("Copy", symbol: "doc.on.doc", keys: ["⌘", "C"])
                    }
                    .buttonStyle(.hubPlain)
                    .disabled(current == nil)
                    Button { if let id = current?.id { actions.insertAgain(id) } } label: {
                        ShortcutLabel("Insert again", symbol: "arrow.uturn.left", keys: ["⌘", "↩"])
                    }
                    .buttonStyle(.hubPlain)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(current == nil)
                }
                Spacer(minLength: 8)
                ViewThatFits(in: .horizontal) {
                    ShortcutLabel("Paste last anywhere", keys: ["⌃", "⌥", "V"])
                    ShortcutLabel("Paste last", keys: ["⌃", "⌥", "V"])
                }
            }
            .padding(.top, 12)
        }
        .hubCard()
    }
}

/// A recent take (DESIGN 8.8): app icon 30, the text in Body (two lines, then an ellipsis) and a meta line of app,
/// time, duration, words and latency, then tags.
struct RecentTakeRow: View {
    @Environment(\.hubPalette) private var p
    let take: TakeSummary
    let selected: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            AppIconView(bundleID: take.appBundleID, size: 30)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 5) {
                Group {
                    if let preview = take.preview, !preview.isEmpty {
                        Text(preview).foregroundStyle(p.text)
                    } else {
                        Text(take.status == .noSpeech ? "No speech heard" : "Text removed by your history setting")
                            .foregroundStyle(p.text3).italic()
                    }
                }
                .font(HubFont.body)
                .lineSpacing(2)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 6) {
                    Text(meta)
                        .font(HubFont.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(p.text3)
                        .lineLimit(1)
                    ForEach(tags, id: \.0) { tag in HubTag(tag.0, symbol: tag.2, tone: tag.1) }
                }
            }
        }
        .padding(.vertical, 13)
        .padding(.horizontal, 10)
        .hubRowSelection(selected)
        .padding(.horizontal, -10)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
        .accessibilityAddTraits(.isButton)
    }

    private var meta: String {
        var parts = [HomeText.appName(take), HubFormat.time(take.createdAt), HubFormat.span(seconds: take.audioSeconds),
                     HubFormat.words(take.words)]
        if let ms = take.totalMs { parts.append(HubFormat.latency(ms: ms)) }
        return parts.joined(separator: " · ")
    }

    private var tags: [(String, ChipTone, String?)] {
        var out: [(String, ChipTone, String?)] = []
        switch take.status {
        case .failed: out.append(("Failed", .warn, "exclamationmark.triangle.fill"))
        case .cancelled: out.append(("Cancelled", .neutral, nil))
        case .noSpeech: out.append(("No speech", .neutral, nil))
        default: break
        }
        if take.mode == .command { out.append(("Command", .accent, nil)) }
        if take.style != .general && take.style != .raw { out.append((take.style.tagName, .accent, nil)) }
        if take.fallbackReason != nil {
            out.append(("Fallback", .warn, "exclamationmark.triangle.fill"))
        } else if take.skipReason != nil && take.status != .noSpeech {
            out.append(("as spoken", .neutral, nil))
        }
        return out
    }

    private var spoken: String {
        var parts = [HomeText.appName(take), HubFormat.time(take.createdAt), HubFormat.words(take.words)]
        if let ms = take.totalMs { parts.append("\((ms / 1000).formatted(.number.precision(.fractionLength(2)))) seconds") }
        parts.append(take.status == .copied ? "copied" : take.status == .inserted ? "inserted" : take.status.rawValue)
        return parts.joined(separator: ", ") + ". " + (take.preview ?? "")
    }
}

extension AppStyle {
    /// The style written out for tags ("AI chat"); DESIGN 14.
    var tagName: String {
        switch self {
        case .general: "Dev and AI"
        case .code: "Code"
        case .aiChat: "AI chat"
        case .chat: "Chat"
        case .email: "Email"
        case .raw: "Raw"
        }
    }
}

// MARK: - Groq quota

struct QuotaCard: View {
    @Environment(\.hubPalette) private var p
    let quota: HomeQuota

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CardHeader("Groq free plan", symbol: "gauge.with.dots.needle.33percent", tile: .mint) {
                QuotaHealthChip(health: quota.health)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(quota.headroomText)
                    .font(HubFont.display(30)).monospacedDigit().foregroundStyle(p.text)
                Text("headroom left").font(HubFont.calloutMedium).foregroundStyle(p.text2)
            }
            .padding(.top, 12)
            .accessibilityElement(children: .combine)
            VStack(spacing: 11) {
                ForEach(quota.lines) { line in
                    ModelBudgetRow(line: line, compact: true)
                }
            }
            .padding(.top, 12)
            Spacer(minLength: 0)
            HStack(spacing: 5) {
                Image(systemName: "arrow.clockwise").font(.system(size: 9.5, weight: .bold)).accessibilityHidden(true)
                Text("Local daily counts reset at \(HubFormat.time(quota.resetsAt))").font(HubFont.subheadlineMedium)
            }
            .foregroundStyle(p.text3)
        }
        .hubCard()
    }
}

struct QuotaHealthChip: View {
    let health: HomeQuota.Health

    var body: some View {
        switch health {
        case .healthy: HubChip("Healthy", symbol: "checkmark", tone: .good)
        case .lean: HubChip("Lean mode", symbol: "leaf.fill", tone: .warn)
        case .nearLimit: HubChip("Near limit", symbol: "exclamationmark.triangle.fill", tone: .warn)
        case .atLimit: HubChip("At limit", symbol: "exclamationmark.triangle.fill", tone: .warn)
        case .rateLimited(let until):
            HubChip("Until \(HubFormat.time(until))", symbol: "hourglass", tone: .warn)
                .help("Rate limited until \(HubFormat.time(until))")
        }
    }
}

struct QuotaRow: View {
    @Environment(\.hubPalette) private var p
    let label: String
    let value: String
    let fraction: Double
    var color: Color? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(label).font(HubFont.calloutMedium).foregroundStyle(p.text2)
                Spacer()
                Text(value).font(HubFont.subheadlineMedium).monospacedDigit().foregroundStyle(p.text3)
            }
            HubMeter(fraction, height: 6, color: color ?? p.good)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Tip

struct TipCard: View {
    @Environment(\.hubPalette) private var p
    let tip: HomeTip
    let index: Int
    let count: Int
    let actions: HomeActions

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "lightbulb.fill").font(.system(size: 10.5, weight: .bold)).foregroundStyle(p.peachMark)
                    .accessibilityHidden(true)
                Eyebrow("Tip", color: p.peachText)
                Spacer()
                Button(action: actions.nextTip) {
                    HStack(spacing: 4) {
                        ForEach(0..<max(1, count), id: \.self) { dot in
                            Circle().fill(dot == index ? p.peachMark : p.text3.opacity(0.3)).frame(width: 5, height: 5)
                        }
                    }
                    // A 24 pt hit area that takes no more room than the eyebrow
                    .frame(minWidth: 24, minHeight: 24)
                    .contentShape(Rectangle())
                    .padding(.vertical, -6)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Next tip")
                .help("Next tip")
            }
            // Short cards keep the headline and drop the sentence and picture
            ViewThatFits(in: .vertical) {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 5) {
                        headline.fixedSize(horizontal: false, vertical: true)
                        Text(tip.message)
                            .font(HubFont.callout).foregroundStyle(p.text2).lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ZStack {
                        IconTile(tip.symbol, tile: tip.tile, size: 40, glyph: 19)
                            .rotationEffect(.degrees(8))
                        Image(systemName: "sparkle").font(.system(size: 10, weight: .bold)).foregroundStyle(p.peachMark).offset(x: -24, y: -18)
                        Image(systemName: "sparkle").font(.system(size: 7, weight: .bold)).foregroundStyle(p.accent).offset(x: 24, y: 18)
                    }
                    .frame(width: 58, height: 58)
                    .accessibilityHidden(true)
                }
                .padding(.top, 10)
                headline.lineLimit(1).padding(.top, 8)
            }
            Spacer(minLength: 10)
            HStack(spacing: 8) {
                example
                Spacer(minLength: 4)
                CardLink(tip.linkTitle) { actions.open(tip.route) }
            }
        }
        .hubWarmCard()
        .accessibilityElement(children: .contain)
    }

    private var headline: some View {
        Text(tip.headline).font(HubFont.title3).foregroundStyle(p.text)
    }

    @ViewBuilder
    private var example: some View {
        switch tip.example {
        case .heardAs(let heard, let word):
            HStack(spacing: 8) {
                if heard.isEmpty {
                    SpokenChip(word, height: 24)
                } else {
                    Text(heard).font(.system(size: 12, weight: .medium, design: .rounded)).foregroundStyle(p.text3)
                        .strikethrough(true, color: p.text3)
                        .padding(.horizontal, 9).frame(height: 24)
                        .background(Capsule().fill(p.inset))
                        .overlay(Capsule().strokeBorder(p.insetStroke, lineWidth: 1))
                    Image(systemName: "arrow.right").font(.system(size: 10, weight: .bold)).foregroundStyle(p.peachMark)
                    Text(word).font(.system(size: 12, weight: .semibold, design: .rounded)).foregroundStyle(p.accentStrong)
                        .padding(.horizontal, 9).frame(height: 24)
                        .background(ControlBackground(Capsule()))
                }
            }
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(heard.isEmpty ? "Say \(word)" : "\(heard) becomes \(word)")
        case .keys(let keys, let caption):
            HStack(spacing: 6) {
                KeyCombo(keys, compact: false)
                Text(caption).font(HubFont.subheadlineMedium).foregroundStyle(p.text2)
            }
            .fixedSize()
        }
    }
}
