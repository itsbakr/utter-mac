import SwiftUI
import UtterCore

/// One day of a `CalendarHeatmap`.
public struct HeatmapCell: Identifiable, Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// Before day one: no data, not zero.
        case beforeFirstDay
        /// A day with data; `step` 0 (no words) to 5 on the ramp (DESIGN 2.5).
        case day(step: Int)
        /// Still to come this week.
        case future
    }

    public var id: String
    public var dayNumber: Int
    public var kind: Kind
    public var isToday: Bool
    public var isBestDay: Bool
    /// "Friday 20 November, 1,736 words".
    public var accessibilityText: String

    public init(id: String, dayNumber: Int, kind: Kind, isToday: Bool = false, isBestDay: Bool = false,
                accessibilityText: String = "") {
        self.id = id
        self.dayNumber = dayNumber
        self.kind = kind
        self.isToday = isToday
        self.isBestDay = isBestDay
        self.accessibilityText = accessibilityText
    }
}

/// The calendar heatmap of the streak card (DESIGN 9.7): rows are weeks, columns weekdays, 29 pt cells with radius
/// 7 and the day number inside; the sequential violet ramp; today ringed in `text`; the best day with a peach
/// star badge; days before day one near empty, days to come outlined.
public struct CalendarHeatmap: View {
    @Environment(\.hubPalette) private var p
    let weeks: [[HeatmapCell]]
    let weekdaySymbols: [String]
    let cell: CGFloat
    let gap: CGFloat

    public init(weeks: [[HeatmapCell]], weekdaySymbols: [String], cell: CGFloat = 29, gap: CGFloat = 4) {
        self.weeks = weeks
        self.weekdaySymbols = weekdaySymbols
        self.cell = cell
        self.gap = gap
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: gap) {
                ForEach(Array(weekdaySymbols.enumerated()), id: \.offset) { _, symbol in
                    Text(symbol).font(HubFont.footnote).foregroundStyle(p.text3).frame(width: cell)
                }
            }
            .accessibilityHidden(true)
            VStack(spacing: gap) {
                ForEach(Array(weeks.enumerated()), id: \.offset) { _, week in
                    HStack(spacing: gap) {
                        ForEach(week) { day in cellView(day) }
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Calendar of words by day")
    }

    @ViewBuilder
    private func cellView(_ day: HeatmapCell) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        let label = Text(day.dayNumber.formatted()).monospacedDigit()
        Group {
            switch day.kind {
            case .future:
                shape.strokeBorder(p.hairline, lineWidth: 1)
                    .overlay(label.font(HubFont.footnote).foregroundStyle(p.text3.opacity(0.8)))
            case .beforeFirstDay:
                shape.fill(p.isDark ? Color.white.opacity(0.025) : Color(hex: 0x16122E, alpha: 0.025))
                    .overlay(label.font(HubFont.footnote).foregroundStyle(p.text3.opacity(0.8)))
            case .day(let rawStep):
                let step = min(5, max(0, rawStep))
                let deep = step >= (p.isDark ? 4 : 3)
                shape.fill(p.ramp[step])
                    .overlay(label.font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(step == 0 ? p.text3 : (deep ? (p.isDark ? HubBrand.ink : Color.white)
                                                                    : (p.isDark ? Color.white : HubBrand.ink.opacity(0.75)))))
            }
        }
        .overlay(day.isToday ? shape.strokeBorder(p.text, lineWidth: 1.5).padding(-2.5) : nil)
        .overlay(alignment: .topTrailing) {
            if day.isBestDay {
                Image(systemName: "star.fill").font(.system(size: 7, weight: .bold)).foregroundStyle(p.peachMark)
                    .padding(2.5)
                    .background(Circle().fill(p.isDark ? p.cardTop : Color.white))
                    .offset(x: 5, y: -5)
            }
        }
        .frame(width: cell, height: cell)
        .accessibilityElement()
        .accessibilityLabel(day.accessibilityText)
    }
}

extension CalendarHeatmap {
    /// The calendar of an Insights heatmap. Its levels 1 to 4 (mid-rank among active days) map to ramp steps
    /// 1, 2, 4 and 5, so the top level is the deepest step.
    public init(heatmap: Heatmap, calendar: Calendar = .current, cell: CGFloat = 29, gap: CGFloat = 4) {
        let steps = [0, 1, 2, 4, 5]
        let cells = heatmap.days.map { day -> HeatmapCell in
            let kind: HeatmapCell.Kind = day.isFuture ? .future
                : day.isBeforeFirstDay ? .beforeFirstDay
                : .day(step: steps[min(4, max(0, day.level))])
            let date = calendar.date(from: DateComponents(year: day.day.year, month: day.day.month, day: day.day.day))
            let name = date.map { $0.formatted(.dateTime.weekday(.wide).day().month(.wide)) } ?? day.day.description
            return HeatmapCell(id: day.day.description, dayNumber: day.day.day, kind: kind, isToday: day.isToday,
                               isBestDay: day.isBestDay,
                               accessibilityText: day.isFuture ? name : "\(name), \(HubFormat.words(day.words))")
        }
        let weeks = stride(from: 0, to: cells.count, by: 7).map { Array(cells[$0..<min(cells.count, $0 + 7)]) }
        self.init(weeks: weeks, weekdaySymbols: Self.weekdaySymbols(firstWeekday: heatmap.firstWeekday, calendar: calendar),
                  cell: cell, gap: gap)
    }

    /// One-letter weekday names starting on `firstWeekday` (1 is Sunday).
    public static func weekdaySymbols(firstWeekday: Int, calendar: Calendar = .current) -> [String] {
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        let start = max(0, min(6, firstWeekday - 1))
        return Array(symbols[start...] + symbols[..<start])
    }
}

/// The heatmap legend pinned under the calendar: "★ Best day" on the left, "Less" five steps "More" on the right.
public struct HeatmapLegend: View {
    @Environment(\.hubPalette) private var p

    public init() {}

    public var body: some View {
        HStack(spacing: 3) {
            HStack(spacing: 3) {
                Image(systemName: "star.fill").font(.system(size: 8, weight: .bold)).foregroundStyle(p.peachMark)
                Text("Best day").font(HubFont.footnote).foregroundStyle(p.text3)
            }
            Spacer(minLength: 8)
            Text("Less").font(HubFont.footnote).foregroundStyle(p.text3).padding(.trailing, 3)
            ForEach(1..<6, id: \.self) { step in
                RoundedRectangle(cornerRadius: 3, style: .continuous).fill(p.ramp[step]).frame(width: 11, height: 11)
            }
            Text("More").font(HubFont.footnote).foregroundStyle(p.text3).padding(.leading, 3)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Best day is starred. Darker days have more words.")
    }
}
