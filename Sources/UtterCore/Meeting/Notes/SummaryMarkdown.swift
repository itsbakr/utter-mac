import Foundation

/// The summary as Markdown (SPEC 14.12): what the Summary tab copies and opens for editing, what the `summary`
/// artifact keeps and what the export puts under "## Summary".
///
///     **TL;DR** Ana and Ben agreed to open the garden in April and split the watering.
///
///     ### Spring planting
///     - Tomatoes go in after the last frost [4:12]
///
///     ### Decisions
///     - Open the garden on 12 April [9:30]
///
///     ### Action items
///     - [ ] **You:** order the seed trays (by Friday) [12:31]
///     - [x] **Ana:** ask the council about the water tap [14:05]
///
///     ### Open questions
///     - Who keeps the shed key? [15:02]
///
/// Every cited time is a chip in brackets after the text it supports.
public enum SummaryMarkdown {
    /// The summary with `items` (the checked action items, checkmarks included) as its Action items section, owners
    /// grouped with You first and items without an owner last. Stale items are left out, and with no items the
    /// section is left out: the `summary` artifact keeps the Markdown without them, since the Summary tab and the
    /// export show the action item rows on their own.
    public static func render(_ doc: MeetingSummaryDoc, items: [ActionItem]) -> String {
        var blocks: [String] = []
        let tldr = oneLine(doc.tldr)
        if !tldr.isEmpty { blocks.append("**TL;DR** " + tldr) }
        for topic in doc.topics {
            let bullets = topic.bullets.map(bullet).filter { !$0.isEmpty }
            let title = heading(topic.title)
            guard !title.isEmpty || !bullets.isEmpty else { continue }
            blocks.append((["### " + (title.isEmpty ? "Other" : title)] + bullets).joined(separator: "\n"))
        }
        if let block = section("Decisions", doc.decisions.map(bullet)) { blocks.append(block) }
        if let block = section("Action items", grouped(items.filter { !$0.stale }).map(actionLine)) { blocks.append(block) }
        if let block = section("Open questions", doc.openQuestions.map(bullet)) { blocks.append(block) }
        return blocks.joined(separator: "\n\n")
    }

    // MARK: - Writing

    private static func section(_ title: String, _ lines: [String]) -> String? {
        let lines = lines.filter { !$0.isEmpty }
        return lines.isEmpty ? nil : (["### " + title] + lines).joined(separator: "\n")
    }

    private static func bullet(_ item: CitedText) -> String {
        let text = oneLine(item.text)
        return text.isEmpty ? "" : "- " + text + chips(item.cites.map(\.ms))
    }

    private static func actionLine(_ item: ActionItem) -> String {
        let text = oneLine(item.text)
        guard !text.isEmpty else { return "" }
        var line = item.done ? "- [x] " : "- [ ] "
        if let owner = item.owner.map(oneLine), !owner.isEmpty { line += "**\(owner):** " }
        line += text
        // A date the task already says ("Send the notes tonight") is not said twice.
        if let due = item.due.map(oneLine), !due.isEmpty,
           text.range(of: due, options: [.caseInsensitive, .diacriticInsensitive]) == nil {
            line += " (\(due))"
        }
        return line + chips(item.citeMs.map { [$0] } ?? [])
    }

    /// " [12:31] [14:02]": each time once, in order.
    private static func chips(_ times: [Int]) -> String {
        var seen = Set<String>()
        return times.map(MeetingTimeline.stamp).filter { seen.insert($0).inserted }.map { " [\($0)]" }.joined()
    }

    /// You first, then each named owner in order of appearance, then items nobody owns.
    private static func grouped(_ items: [ActionItem]) -> [ActionItem] {
        var owners: [String] = []
        for item in items {
            let owner = MeetingTextMatch.normalize(item.owner ?? "")
            if !owner.isEmpty, !owners.contains(owner) { owners.append(owner) }
        }
        let you = MeetingTextMatch.normalize(Track.me.label)
        if let index = owners.firstIndex(of: you) { owners.insert(owners.remove(at: index), at: 0) }
        func rank(_ item: ActionItem) -> Int {
            owners.firstIndex(of: MeetingTextMatch.normalize(item.owner ?? "")) ?? owners.count
        }
        return items.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }

    private static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func heading(_ text: String) -> String {
        oneLine(text).trimmingCharacters(in: CharacterSet(charactersIn: "#* ")).trimmingCharacters(in: .whitespaces)
    }

    // MARK: - Reading

    private enum Section { case none, tldr, topic, decisions, actions, questions, container }

    /// Reads Markdown in the layout `render` writes, the one the meeting window seeds the summary editor with
    /// ("## Topics", times in parentheses such as "(12:31, 14:02)"), and the looser forms a model answers with
    /// ("TL;DR:", "## Topic: ...", "Decisions:", "- Ana: task (due Friday) [12:31] \"quote\""), back into a summary.
    /// Cited times are read as written; the caller checks them against the transcript. Nil when nothing is found.
    static func parse(_ markdown: String) -> MeetingSummaryDoc? {
        var tldr: [String] = []
        var topics: [SummaryTopic] = []
        var decisions: [CitedText] = []
        var actions: [ActionCandidate] = []
        var questions: [CitedText] = []
        var section = Section.none
        var marked = false
        for raw in cleaned(markdown).components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                if section == .tldr, !tldr.isEmpty { section = .none }
                continue
            }
            if let rest = tldrLine(line) {
                // A lead-in before the first TL;DR ("Here is the summary.") is not part of it.
                if !marked { tldr = [] }
                marked = true
                section = .tldr
                if !rest.isEmpty { tldr.append(rest) }
                continue
            }
            if let title = headingLine(line) {
                section = kind(of: title)
                if section == .topic { topics.append(SummaryTopic(title: topicTitle(title), bullets: [])) }
                continue
            }
            let item = bulletLine(line)
            let text = item ?? line
            switch section {
            case .tldr:
                tldr.append(text)
            case .topic:
                if let cited = cited(text) { topics[topics.count - 1].bullets.append(cited) }
            case .decisions:
                if let cited = cited(text) { decisions.append(cited) }
            case .questions:
                if let cited = cited(text) { questions.append(cited) }
            case .actions:
                if let action = action(text) { actions.append(action) }
            case .none, .container:
                if item == nil, topics.isEmpty, decisions.isEmpty, actions.isEmpty, questions.isEmpty {
                    tldr.append(text)
                } else if let cited = cited(text) {
                    // Bullets under no topic heading.
                    if topics.last?.title != "Notes" { topics.append(SummaryTopic(title: "Notes", bullets: [])) }
                    topics[topics.count - 1].bullets.append(cited)
                }
            }
        }
        let doc = MeetingSummaryDoc(tldr: oneLine(tldr.joined(separator: " ")), topics: topics, decisions: decisions,
                                    actionItems: actions, openQuestions: questions)
        let empty = doc.tldr.isEmpty && doc.topics.allSatisfy { $0.bullets.isEmpty } && doc.decisions.isEmpty
            && doc.actionItems.isEmpty && doc.openQuestions.isEmpty
        return empty ? nil : doc
    }

    private static let thinkBlock = TextPattern(#"<think>[\s\S]*?(?:</think>|$)"#, .caseInsensitive)
    private static let tldrPattern = TextPattern(#"^\**\s*tl\s*;?\s*dr\s*\**\s*:?\s*\**\s*(.*)$"#, .caseInsensitive)
    private static let hashHeading = TextPattern(#"^#{1,6}\s*(.+?)\s*#*$"#)
    private static let boldHeading = TextPattern(#"^\*\*([^*]+?)\*\*\s*:?$"#)
    private static let labelHeading = TextPattern(
        #"^(decisions?|key decisions|action items?|actions|next steps|tasks|open questions?|questions|topics|key topics|summary)\s*:$"#,
        .caseInsensitive)
    private static let bulletPattern = TextPattern(#"^(?:[-*+\u2022]|\d{1,3}[.)])\s+(.*)$"#)
    private static let checkbox = TextPattern(#"^\[( |x|X)\]\s*"#)
    private static let bracketCites = TextPattern(#"\[\s*(\d{1,2}:\d{2}(?::\d{2})?(?:\s*[,;]\s*\d{1,2}:\d{2}(?::\d{2})?)*)\s*\]"#)
    /// "(12:31)" or "(12:31, 14:02)", as the meeting window seeds the summary editor.
    private static let parenCites = TextPattern(#"\(\s*(\d{1,2}:\d{2}(?::\d{2})?(?:\s*[,;]\s*\d{1,2}:\d{2}(?::\d{2})?)*)\s*\)"#)
    private static let stampPattern = TextPattern(#"\d{1,2}:\d{2}(?::\d{2})?"#)
    private static let boldOwner = TextPattern(#"^\*\*([^*]{1,60}?)\s*:?\s*\*\*\s*:?\s+(.+)$"#)
    private static let plainOwner = TextPattern(#"^(You|Them|\p{Lu}[\p{L}.'-]*(?: \p{Lu}[\p{L}.'-]*){0,2}):\s+(.+)$"#)
    private static let trailingQuote = TextPattern(#"\s*["\u201C]([^"\u201C\u201D]+)["\u201D]\s*$"#)
    private static let trailingParen = TextPattern(#"\s*\(([^()]+)\)\s*$"#)

    private static func cleaned(_ markdown: String) -> String {
        let text = thinkBlock.replace(markdown.replacingOccurrences(of: "\r\n", with: "\n"), with: "")
        return text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("```") }
            .joined(separator: "\n")
    }

    private static func tldrLine(_ line: String) -> String? {
        let body = line.hasPrefix("#") ? String(line.drop { $0 == "#" }).trimmingCharacters(in: .whitespaces) : line
        guard let match = tldrPattern.firstMatch(body) else { return nil }
        return capture(match, 1, in: body).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "* ")) } ?? ""
    }

    private static func headingLine(_ line: String) -> String? {
        for pattern in [hashHeading, boldHeading, labelHeading] {
            if let match = pattern.firstMatch(line), let title = capture(match, 1, in: line) {
                let cleaned = title.trimmingCharacters(in: CharacterSet(charactersIn: "*: "))
                    .trimmingCharacters(in: .whitespaces)
                if !cleaned.isEmpty { return cleaned }
            }
        }
        return nil
    }

    private static func kind(of title: String) -> Section {
        let name = MeetingTextMatch.normalize(title)
        switch name {
        case "tl dr", "tldr", "tl;dr": return .tldr
        case "decisions", "decision", "key decisions", "decisions made": return .decisions
        case "action items", "action item", "actions", "next steps", "tasks", "to do", "todo": return .actions
        case "open questions", "open question", "questions", "unanswered questions": return .questions
        case "topics", "key topics", "summary", "notes", "discussion": return .container
        default: return .topic
        }
    }

    private static func topicTitle(_ title: String) -> String {
        var text = title
        for prefix in ["Topic:", "topic:", "Topic "] where text.hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
        }
        return heading(text)
    }

    private static func bulletLine(_ line: String) -> String? {
        guard let match = bulletPattern.firstMatch(line) else { return nil }
        return capture(match, 1, in: line)?.trimmingCharacters(in: .whitespaces)
    }

    /// The text without its cited times, and the times as citations.
    private static func cited(_ text: String) -> CitedText? {
        let (body, times) = stamps(in: text)
        let clean = oneLine(body).trimmingCharacters(in: CharacterSet(charactersIn: " -"))
        return clean.isEmpty ? nil : CitedText(clean, cites: times.map { Citation(ms: $0) })
    }

    private static func stamps(in text: String) -> (String, [Int]) {
        var times: [Int] = []
        for pattern in [bracketCites, parenCites] {
            for match in pattern.matches(text) {
                guard let inside = capture(match, 1, in: text) else { continue }
                for stamp in stampPattern.matches(inside).compactMap({ capture($0, 0, in: inside) }) {
                    if let ms = MeetingTimeline.ms(fromStamp: stamp), !times.contains(ms) { times.append(ms) }
                }
            }
        }
        let body = parenCites.replace(bracketCites.replace(text, with: ""), with: "")
        return (body, times)
    }

    private static func action(_ text: String) -> ActionCandidate? {
        var body = text
        if let match = checkbox.firstMatch(body), let range = Range(match.range, in: body) { body.removeSubrange(range) }
        let (withoutStamps, times) = stamps(in: body)
        body = withoutStamps.trimmingCharacters(in: .whitespaces)
        var quote: String?
        if let match = trailingQuote.firstMatch(body), let range = Range(match.range, in: body) {
            quote = capture(match, 1, in: body).map(oneLine)
            body.removeSubrange(range)
        }
        var owner: String?
        for pattern in [boldOwner, plainOwner] {
            if let match = pattern.firstMatch(body), let name = capture(match, 1, in: body),
               let rest = capture(match, 2, in: body) {
                owner = oneLine(name).trimmingCharacters(in: CharacterSet(charactersIn: ":* "))
                body = rest
                break
            }
        }
        var due: String?
        if let match = trailingParen.firstMatch(body), let range = Range(match.range, in: body),
           let inside = capture(match, 1, in: body) {
            var said = oneLine(inside)
            for prefix in ["due:", "due", "Due:", "Due"] where said.hasPrefix(prefix) {
                said = String(said.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                break
            }
            due = said.isEmpty ? nil : said
            body.removeSubrange(range)
        }
        let task = oneLine(body).trimmingCharacters(in: CharacterSet(charactersIn: " -.*"))
        guard !task.isEmpty else { return nil }
        return ActionCandidate(task: task, owner: owner?.isEmpty == false ? owner : nil, due: due,
                               cite: times.first.map { Citation(ms: $0) }, quote: quote)
    }

    private static func capture(_ match: NSTextCheckingResult, _ group: Int, in text: String) -> String? {
        guard group < match.numberOfRanges, let range = Range(match.range(at: group), in: text) else { return nil }
        return String(text[range])
    }
}
