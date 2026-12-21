import Foundation
import UtterCore

/// Plain-English text for the Scratchpad page and the note editor (DESIGN 10.10, 10.11, 14): row times, the
/// one-line preview, open to-dos, word counts and the subtitle. Pure, so it is unit tested.
public enum ScratchpadText {
    /// "6 notes · saved on this Mac"; "No notes yet · saved on this Mac".
    public static func subtitle(notes: Int) -> String {
        (notes == 0 ? "No notes yet" : HubFormat.count(notes, "note", "notes")) + " · saved on this Mac"
    }

    /// Recents time: "Today, 3:12 PM", "Yesterday, 6:05 PM", "Saturday, 9:20 AM" within the past week, then
    /// "20 Nov" this year and "20 Nov 2025" before.
    public static func rowTime(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        switch dayName(date, now: now, calendar: calendar) {
        case .some(let day): "\(day), \(HubFormat.time(date))"
        case nil: olderDay(date, now: now, calendar: calendar)
        }
    }

    /// Note editor meta: "Today at 3:12 PM", "Saturday at 9:20 AM", "20 Nov at 9:20 AM".
    public static func editorTime(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let day = dayName(date, now: now, calendar: calendar) ?? olderDay(date, now: now, calendar: calendar)
        return "\(day) at \(HubFormat.time(date))"
    }

    /// "Today", "Yesterday" or the weekday for the past six days; nil before that.
    static func dayName(_ date: Date, now: Date, calendar: Calendar) -> String? {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date),
                                           to: calendar.startOfDay(for: now)).day ?? 0
        switch days {
        case ..<0: return HubFormat.shortDay(date)
        case 0: return "Today"
        case 1: return "Yesterday"
        case 2...6: return date.formatted(Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).weekday(.wide))
        default: return nil
        }
    }

    private static func olderDay(_ date: Date, now: Date, calendar: Calendar) -> String {
        if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            return HubFormat.shortDay(date)
        }
        return date.formatted(.dateTime.day().month(.abbreviated).year())
    }

    /// Heading, quote, bullet, number and checkbox markers at the start of a line, as the store strips them
    /// from titles ("# ", "- [ ] ", "1. ").
    private static let markers = #"^\s*(?:#{1,6}\s+|[-*•>]\s+|\d+[.)]\s+|\[[ xX]\]\s+)+"#
    private static let item = #"^\s*(?:[-*•]\s+|\d+[.)]\s+|\[[ xX]\]\s+)"#
    private static let checked = #"^\s*(?:[-*•]\s+|\d+[.)]\s+)?\[[xX]\]"#

    /// The row's one-line preview: the text after the title line (all of it when the title is custom), list
    /// markers removed, on one line, at most 200 characters.
    public static func preview(body: String, hasCustomTitle: Bool) -> String {
        var lines = body.split(whereSeparator: \.isNewline)
            .map { stripMarkers(String($0)).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        if !hasCustomTitle, !lines.isEmpty { lines.removeFirst() }
        let joined = lines.joined(separator: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return String(joined.prefix(200))
    }

    /// List and checkbox items not ticked: the "4 to-dos" tag. Ticked items ("- [x]") do not count.
    public static func openTodos(_ body: String) -> Int {
        body.split(whereSeparator: \.isNewline).reduce(0) { count, line in
            guard line.range(of: item, options: .regularExpression) != nil,
                  line.range(of: checked, options: .regularExpression) == nil else { return count }
            return count + 1
        }
    }

    /// Words as the Hub counts them everywhere (`ScratchNote.wordCount`).
    public static func words(_ text: String) -> Int { ScratchNote(body: text).wordCount }

    static func stripMarkers(_ line: String) -> String {
        line.replacingOccurrences(of: markers, with: "", options: .regularExpression)
    }

    /// "Thanks for the notes…" for VoiceOver and row tags: the title, the time, the words and the tags.
    public static func rowLabel(_ row: ScratchpadNoteRow, now: Date) -> String {
        var parts = [row.title, rowTime(row.updatedAt, now: now), HubFormat.words(row.words)]
        if row.pinned { parts.append("pinned") }
        if row.polished { parts.append("polished") }
        if row.openTodos >= 2 { parts.append("\(row.openTodos) to-dos") }
        if let app = row.sentTo { parts.append("sent to \(app)") }
        return parts.joined(separator: ", ")
    }

    /// "0.9 s" for the Polish cost line.
    public static func seconds(_ value: Double) -> String {
        "\(value.formatted(.number.precision(.fractionLength(1)))) s"
    }
}
