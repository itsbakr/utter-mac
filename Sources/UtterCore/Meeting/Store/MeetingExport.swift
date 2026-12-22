import Foundation

/// Copy as Markdown and Export .md (SPEC 14.15, NOTETAKER.md 5.5): the meeting's info as YAML front matter, then
/// the title, My thoughts, Summary, Action items and Transcript, in that order. The summary is the `summary`
/// artifact's Markdown as saved, the edited one when the user edited it; nothing here renders a summary.
/// Pure text work: no files, no store.
public enum MeetingExport {
    public struct Input: Sendable, Equatable {
        public var meeting: MeetingRecord
        /// My thoughts, written by the user and copied as typed.
        public var notes: MeetingNotes?
        /// The current `summary` artifact's `markdown`; nil or blank leaves the section out.
        public var summaryMarkdown: String?
        /// In their saved order. Stale items appear only when the user checked or edited them.
        public var actionItems: [ActionItem]
        /// The transcript lines; hidden ones are left out here too. Empty leaves the section out.
        public var segments: [TranscriptSegment]
        /// False leaves My thoughts out ("Copy summary").
        public var includeNotes: Bool
        /// "Notes taken with Yapnip" at the end (`NotetakerSettings.exportFooter`).
        public var footer: Bool
        /// The YAML header (title, date, length, app, people, meeting ID). False puts one info line under the
        /// title instead, for pasting into a document.
        public var frontMatter: Bool

        public init(meeting: MeetingRecord, notes: MeetingNotes? = nil, summaryMarkdown: String? = nil,
                    actionItems: [ActionItem] = [], segments: [TranscriptSegment] = [], includeNotes: Bool = true,
                    footer: Bool = false, frontMatter: Bool = true) {
            self.meeting = meeting
            self.notes = notes
            self.summaryMarkdown = summaryMarkdown
            self.actionItems = actionItems
            self.segments = segments
            self.includeNotes = includeNotes
            self.footer = footer
            self.frontMatter = frontMatter
        }
    }

    /// The optional footer of copies and exports (NOTETAKER.md 1.4: no watermark by default).
    public static let footerText = "Notes taken with Yapnip"

    /// The meeting as Markdown, ending in a newline. Times in the transcript and action items are meeting time,
    /// "00:04" below an hour and "1:02:05" above; the date is local time in `timeZone`.
    public static func markdown(_ input: Input, timeZone: TimeZone = .current) -> String {
        let meeting = input.meeting
        let title = displayTitle(meeting.title)
        let people = people(input)
        var blocks: [String] = []

        if input.frontMatter {
            var header = ["---", "title: \(yaml(title))", "date: \(dateText(meeting.startedAt, timeZone: timeZone))"]
            if meeting.recordedMs > 0 { header.append("length: \(lengthText(ms: meeting.recordedMs))") }
            if let app = meeting.app { header.append("app: \(yaml(oneLine(app.name)))") }
            if !people.isEmpty { header.append("people: [\(people.map { yaml($0, inList: true) }.joined(separator: ", "))]") }
            header += ["utter_meeting_id: \(meeting.id.uuidString)", "---"]
            blocks.append(header.joined(separator: "\n") + "\n# \(title)")
        } else {
            var info = [dateText(meeting.startedAt, timeZone: timeZone)]
            if meeting.recordedMs > 0 { info.append(lengthText(ms: meeting.recordedMs)) }
            if let app = meeting.app { info.append(oneLine(app.name)) }
            if !people.isEmpty { info.append(people.joined(separator: ", ")) }
            blocks.append("# \(title)\n" + info.joined(separator: " · "))
        }

        if input.includeNotes, let body = input.notes?.body, !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            blocks.append("## My thoughts\n" + block(body))
        }
        if let summary = input.summaryMarkdown, !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            blocks.append("## Summary\n" + block(summary))
        }
        let items = input.actionItems.filter { !$0.stale || $0.manual || $0.done }
        if !items.isEmpty {
            blocks.append("## Action items\n" + items.map(actionLine).joined(separator: "\n"))
        }
        let lines = input.segments.filter { $0.hidden == nil }
            .sorted { ($0.startMs, $0.track.rawValue, $0.id ?? 0) < ($1.startMs, $1.track.rawValue, $1.id ?? 0) }
        if !lines.isEmpty {
            blocks.append("## Transcript\n" + lines.map(transcriptLine).joined(separator: "\n"))
        }
        if input.footer { blocks.append(footerText) }
        return blocks.joined(separator: "\n\n") + "\n"
    }

    /// "2026-11-30 1400 Pricing review.md" (NOTETAKER.md 5.5, the export folder): local start time in `timeZone`,
    /// then the title with characters no file system takes replaced, at most 80 characters of it.
    public static func fileName(_ meeting: MeetingRecord, timeZone: TimeZone = .current) -> String {
        let c = components(meeting.startedAt, timeZone: timeZone)
        let stamp = String(format: "%04d-%02d-%02d %02d%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0)
        var title = ""
        for scalar in meeting.title.unicodeScalars {
            let unsafe = CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar)
                || "/\\:*?\"<>|".unicodeScalars.contains(scalar)
            title.unicodeScalars.append(unsafe ? " " : scalar)
        }
        title = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        while title.hasPrefix(".") { title.removeFirst() }
        title = title.trimmingCharacters(in: .whitespaces)
        if title.count > 80 {
            let cut = String(title.prefix(80))
            title = cut.lastIndex(of: " ").map { String(cut[..<$0]) } ?? cut
        }
        if title.isEmpty { title = "Meeting" }
        return "\(stamp) \(title).md"
    }

    // MARK: - Pieces

    /// "- [ ] **You:** send the revised quote (within a week) [12:31]"
    private static func actionLine(_ item: ActionItem) -> String {
        var line = "- [\(item.done ? "x" : " ")] "
        if let owner = item.owner.map(oneLine), !owner.isEmpty { line += "**\(owner):** " }
        line += oneLine(item.text)
        if let due = item.due.map(oneLine), !due.isEmpty { line += " (\(due))" }
        if let ms = item.citeMs { line += " [\(stamp(ms: ms))]" }
        return line
    }

    /// "[00:04] **Them:** text"
    private static func transcriptLine(_ segment: TranscriptSegment) -> String {
        "[\(stamp(ms: segment.startMs))] **\(oneLine(segment.label)):** \(oneLine(segment.text))"
    }

    /// "00:04" below an hour, "1:02:05" from an hour on.
    static func stamp(ms: Int) -> String {
        let seconds = max(0, ms) / 1_000
        guard seconds < 3_600 else { return MeetingTimeline.stamp(ms: ms) }
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    /// "45 s", "52 min", "1 h 5 min", "2 h".
    static func lengthText(ms: Int) -> String {
        let seconds = max(0, ms) / 1_000
        guard seconds >= 60 else { return "\(seconds) s" }
        let minutes = Int((Double(max(0, ms)) / 60_000).rounded())
        guard minutes >= 60 else { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
    }

    /// Attendees, then names the transcript's speakers were given, each once.
    private static func people(_ input: Input) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        let renamed = input.segments.filter { $0.hidden == nil }.sorted { $0.startMs < $1.startMs }.compactMap(\.speaker)
        for name in input.meeting.attendees + renamed {
            let name = oneLine(name)
            guard !name.isEmpty, seen.insert(name.lowercased()).inserted else { continue }
            out.append(name)
        }
        return out
    }

    private static func displayTitle(_ title: String) -> String {
        let line = oneLine(title)
        return line.isEmpty ? "Meeting" : line
    }

    private static func dateText(_ date: Date, timeZone: TimeZone) -> String {
        let c = components(date, timeZone: timeZone)
        return String(format: "%04d-%02d-%02d %02d:%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0)
    }

    private static func components(_ date: Date, timeZone: TimeZone) -> DateComponents {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
    }

    /// White space, line breaks included, collapsed to single spaces.
    private static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// Text as written, without the blank lines around it.
    private static func block(_ text: String) -> String {
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        while let first = lines.first, first.allSatisfy(\.isWhitespace) { lines.removeFirst() }
        while let last = lines.last, last.allSatisfy(\.isWhitespace) { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    /// A YAML scalar: plain when it reads back as the same string, double-quoted otherwise.
    private static func yaml(_ text: String, inList: Bool = false) -> String {
        let reserved: Set<String> = ["true", "false", "yes", "no", "on", "off", "null", "y", "n", "~"]
        let special = "\"'`\\{}[]#&*!|>%@" + (inList ? "," : "")
        let plain = text.first.map { $0.isLetter } == true
            && !text.contains(where: { special.contains($0) })
            && !text.contains(": ") && !text.hasSuffix(":")
            && !reserved.contains(text.lowercased())
        if plain { return text }
        return "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}
