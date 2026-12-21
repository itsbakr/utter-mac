import Foundation

/// Plain-English, localized figures (DESIGN 1.5, 14): units in words ("1 word", "130 words"), spans as
/// "1m 12s", latency as "0.94 s", large counts as "9.8K", times and dates from the system locale.
public enum HubFormat {
    /// "1,240" in the current locale.
    public static func number(_ n: Int) -> String { n.formatted() }

    /// "1 word", "1,240 words".
    public static func count(_ n: Int, _ singular: String, _ plural: String) -> String {
        "\(n.formatted()) \(n == 1 ? singular : plural)"
    }

    public static func words(_ n: Int) -> String { count(n, "word", "words") }
    public static func takes(_ n: Int) -> String { count(n, "take", "takes") }
    public static func days(_ n: Int) -> String { count(n, "day", "days") }

    /// The unit alone, for figures set apart from their unit ("558" over "words dictated").
    public static func unit(_ n: Int, _ singular: String, _ plural: String) -> String { n == 1 ? singular : plural }

    /// "11.3K", "200K", "850": compact for token counts.
    public static func compact(_ n: Int) -> String {
        guard abs(n) >= 1000 else { return n.formatted() }
        return n.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)))
    }

    /// "11.3K of 200K".
    public static func compact(_ n: Int, of limit: Int) -> String { "\(compact(n)) of \(compact(limit))" }

    /// "35 of 2,000".
    public static func count(_ n: Int, of limit: Int) -> String { "\(n.formatted()) of \(limit.formatted())" }

    /// "27s", "1m 21s", "1h 4m": a duration of speech or audio, at least 1 second.
    public static func span(seconds: Double) -> String {
        let whole = max(1, Int(seconds.rounded()))
        let units: Set<Duration.UnitsFormatStyle.Unit> = whole >= 3600 ? [.hours, .minutes] : [.minutes, .seconds]
        return Duration.seconds(whole).formatted(.units(allowed: units, width: .narrow, maximumUnitCount: 2))
    }

    /// "0.94 s": key up to text.
    public static func latency(ms: Double) -> String {
        "\((ms / 1000).formatted(.number.precision(.fractionLength(2)))) s"
    }

    /// "3:49 PM" or "15:49", from the system setting.
    public static func time(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }

    /// A compact hour mark for chart axes: "9a", "12p" in 12-hour locales, "09" in 24-hour ones.
    public static func hourMark(_ date: Date) -> String {
        date.formatted(.dateTime.hour(.defaultDigits(amPM: .narrow)))
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\u{202F}", with: "")
    }

    /// "Monday, 30 November" (order from the locale).
    public static func longDay(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }

    /// "20 Nov".
    public static func shortDay(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.abbreviated))
    }

    /// "3 minutes ago", "just now".
    public static func relative(_ date: Date, to now: Date) -> String {
        if abs(now.timeIntervalSince(date)) < 45 { return "just now" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        formatter.dateTimeStyle = .numeric
        return formatter.localizedString(for: date, relativeTo: now)
    }

    /// "94%".
    public static func percent(_ fraction: Double) -> String {
        fraction.formatted(.percent.precision(.fractionLength(0)))
    }

    /// "4.9%".
    public static func percentOneDecimal(_ fraction: Double) -> String {
        fraction.formatted(.percent.precision(.fractionLength(0...1)))
    }
}
