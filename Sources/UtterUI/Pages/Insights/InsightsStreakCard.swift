import SwiftUI
import UtterCore

/// Streak (DESIGN 9.7, 10.2): the current run, active days, best day and daily average beside a calendar of the
/// weeks since day one; from five weeks on, a 13-week grid with a "Day one" pin while day one is in view.
struct InsightsStreakCard: View {
    @Environment(\.hubPalette) private var p
    let report: InsightsReport
    /// Calendar cell size: 29 at the default window, smaller in narrow windows.
    let cell: CGFloat

    static let calendarGap: CGFloat = 4

    var body: some View {
        let streak = report.streak
        let map = heatmap
        let calendarWidth = cell * 7 + Self.calendarGap * 6
        let rangeDays = InsightsText.rangeDays(report).formatted()
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 0) {
                CardHeader("Streak", symbol: "flame.fill", tile: .coral)
                FigureText(streak.current.formatted(), unit: streak.current == 1 ? "day in a row" : "days in a row",
                           size: 40, unitSize: 13)
                    .padding(.top, 10)
                Text(InsightsText.streakCaption(streak))
                    .font(HubFont.subheadline).foregroundStyle(p.text3).lineLimit(1)
                Spacer(minLength: 8)
                VStack(alignment: .leading, spacing: 7) {
                    StatPair("Active days", value: "\(streak.activeDays.formatted()) of \(rangeDays)", labelWidth: 78)
                    StatPair("Best day", value: streak.bestDay.map { HubFormat.words($0.words) } ?? "None yet", labelWidth: 78)
                        .help(streak.bestDay.map { InsightsText.monthDay($0.day) } ?? "")
                    StatPair("Daily average", value: HubFormat.words(Int(streak.dailyAverageWords.rounded())), labelWidth: 78)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(InsightsText.usesWeekGrid(map) ? "Last \(Insights.heatmapWeeks) weeks"
                         : InsightsText.calendarTitle(map, today: report.today))
                        .font(HubFont.subheadlineSemibold).foregroundStyle(p.text2).lineLimit(1)
                    Spacer(minLength: 4)
                    if let dayOne = streak.firstDay {
                        HStack(spacing: 4) {
                            Circle().fill(p.peachMark).frame(width: 6, height: 6)
                            Text("Day one, \(InsightsText.shortDay(dayOne, today: report.today))")
                                .font(HubFont.footnote).foregroundStyle(p.text3).lineLimit(1)
                        }
                        .fixedSize()
                        .accessibilityElement(children: .combine)
                    }
                }
                if map.days.isEmpty {
                    CardMessage("No days yet", symbol: "calendar", detail: "Your first take starts the calendar.")
                } else if InsightsText.usesWeekGrid(map) {
                    InsightsWeekGrid(heatmap: map, dayOne: streak.firstDay, width: calendarWidth)
                } else {
                    CalendarHeatmap(heatmap: map, cell: cell, gap: Self.calendarGap)
                }
                Spacer(minLength: 0)
                HeatmapLegend()
            }
            .frame(width: calendarWidth)
        }
        .hubCard()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Streak, \(HubFormat.days(streak.current)) in a row")
    }

    /// The calendar with the star on the range's best day, so the star and the "Best day" figure agree.
    private var heatmap: Heatmap {
        var map = report.heatmap
        let best = report.streak.bestDay?.day
        map.days = map.days.map { day in
            var day = day
            day.isBestDay = !day.isFuture && day.day == best
            return day
        }
        return map
    }
}

/// The 13-week grid of the streak card (DESIGN 9.7): one column per week, oldest first, weekdays down; the
/// same ramp, today ringed, the best day starred, weeks before the window padded as "before day one", and a
/// peach "Day one" pin pointing at day one while it is in view.
struct InsightsWeekGrid: View {
    @Environment(\.hubPalette) private var p
    let heatmap: Heatmap
    let dayOne: LocalDay?
    let width: CGFloat

    static let gap: CGFloat = 3
    static let labelColumn: CGFloat = 12
    static let monthRow: CGFloat = 13
    /// Levels 1 to 4 map to ramp steps 1, 2, 4 and 5, as in the calendar.
    static let steps = [0, 1, 2, 4, 5]

    var body: some View {
        let weeks = paddedWeeks
        let columns = CGFloat(max(1, weeks.count))
        let cell = min(18, (width - Self.labelColumn - Self.gap * (columns - 1)) / columns)
        let symbols = CalendarHeatmap.weekdaySymbols(firstWeekday: heatmap.firstWeekday)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: Self.gap) {
                Color.clear.frame(width: Self.labelColumn - Self.gap, height: 1)
                ForEach(Array(weeks.enumerated()), id: \.offset) { index, week in
                    Text(monthLabel(week, index: index))
                        .font(HubFont.footnote).foregroundStyle(p.text3)
                        .fixedSize()
                        .frame(width: cell, alignment: .leading)
                }
            }
            .frame(height: Self.monthRow, alignment: .leading)
            .accessibilityHidden(true)
            HStack(alignment: .top, spacing: Self.gap) {
                VStack(spacing: Self.gap) {
                    ForEach(0..<7, id: \.self) { row in
                        // Monday, Wednesday and Friday, wherever the week starts
                        Text([2, 4, 6].contains((heatmap.firstWeekday - 1 + row) % 7 + 1) ? symbols[row] : "")
                            .font(.system(size: 9, weight: .medium)).foregroundStyle(p.text3)
                            .frame(width: Self.labelColumn - Self.gap, height: cell)
                    }
                }
                .accessibilityHidden(true)
                ForEach(Array(weeks.enumerated()), id: \.offset) { _, week in
                    VStack(spacing: Self.gap) {
                        ForEach(week, id: \.day) { day in cellView(day, size: cell) }
                    }
                }
            }
            .overlay(alignment: .topLeading) { pin(weeks: weeks, cell: cell) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Words by day, last \(Insights.heatmapWeeks) weeks")
    }

    /// The window's weeks, padded on the left to 13 with days before day one.
    private var paddedWeeks: [[HeatmapDay]] {
        let days = heatmap.days
        let weeks = stride(from: 0, to: days.count, by: 7).map { Array(days[$0..<min(days.count, $0 + 7)]) }
        guard let first = heatmap.days.first, weeks.count < Insights.heatmapWeeks else { return weeks }
        let missing = Insights.heatmapWeeks - weeks.count
        let padding = (0..<missing).map { week in
            (0..<7).map { HeatmapDay(day: first.day.adding(days: -7 * (missing - week) + $0), isBeforeFirstDay: true) }
        }
        return padding + weeks
    }

    /// The abbreviated month over the first week of each month, and over the first column.
    private func monthLabel(_ week: [HeatmapDay], index: Int) -> String {
        guard let first = week.first else { return "" }
        let startsMonth = week.contains { $0.day.day == 1 }
        guard index == 0 || startsMonth else { return "" }
        let day = startsMonth ? (week.first { $0.day.day == 1 } ?? first) : first
        // A label needs about three cells; the first column only gets one when the next month is not close
        if index == 0 && first.day.day > 22 { return "" }
        return day.day.start(in: .current).formatted(.dateTime.month(.abbreviated))
    }

    @ViewBuilder
    private func cellView(_ day: HeatmapDay, size: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: max(2.5, size * 0.24), style: .continuous)
        Group {
            if day.isFuture {
                shape.strokeBorder(p.hairline, lineWidth: 1)
            } else if day.isBeforeFirstDay {
                shape.fill(p.isDark ? Color.white.opacity(0.03) : HubBrand.ink.opacity(0.03))
            } else {
                shape.fill(p.ramp[Self.steps[min(4, max(0, day.level))]])
            }
        }
        .overlay(day.isToday ? shape.strokeBorder(p.text, lineWidth: 1.5).padding(-2)
                 : day.day == dayOne ? shape.strokeBorder(p.peachMark, lineWidth: 1.5).padding(-2) : nil)
        .overlay(alignment: .topTrailing) {
            if day.isBestDay {
                Image(systemName: "star.fill").font(.system(size: 6, weight: .bold)).foregroundStyle(p.peachMark)
                    .padding(1.5)
                    .background(Circle().fill(p.isDark ? p.cardTop : Color.white))
                    .offset(x: 4, y: -4)
            }
        }
        .frame(width: size, height: size)
        .help(helpText(day))
        .accessibilityElement()
        .accessibilityLabel(helpText(day))
    }

    private func helpText(_ day: HeatmapDay) -> String {
        let name = day.day.start(in: .current).formatted(.dateTime.weekday(.wide).day().month(.wide))
        if day.isFuture || day.isBeforeFirstDay { return name }
        return "\(name), \(HubFormat.words(day.words))"
    }

    /// The "Day one" pin, left of day one's cell over the empty days before it; left out when it would not fit.
    @ViewBuilder
    private func pin(weeks: [[HeatmapDay]], cell: CGFloat) -> some View {
        if let dayOne, let column = weeks.firstIndex(where: { $0.contains { $0.day == dayOne } }),
           let row = weeks[column].firstIndex(where: { $0.day == dayOne }) {
            let x = Self.labelColumn + CGFloat(column) * (cell + Self.gap)
            let y = CGFloat(row) * (cell + Self.gap) + cell / 2
            if x - Self.labelColumn >= 62 {
                HStack(spacing: 3) {
                    Text("Day one").font(HubFont.footnoteSemibold)
                    Image(systemName: "arrow.right").font(.system(size: 8, weight: .bold))
                }
                .foregroundStyle(p.peachText)
                .padding(.horizontal, 6)
                .frame(height: 16)
                // A solid card base under the wash, so the empty days behind never show through the text
                .background(Capsule().fill(p.cardTop).overlay(Capsule().fill(p.peachWash)))
                .overlay(Capsule().strokeBorder(p.peachMark.opacity(0.45), lineWidth: 1))
                .fixedSize()
                .frame(width: x - 3, alignment: .trailing)
                .offset(y: y - 8)
                .accessibilityHidden(true)
            }
        }
    }
}
