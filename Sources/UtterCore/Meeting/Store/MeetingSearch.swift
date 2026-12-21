import Foundation

/// Search across meetings (SPEC 14.15, NOTETAKER.md 5.5): FTS5 over each meeting's title, My thoughts, summary
/// (`docs_fts`, `docs_words`) and visible transcript lines (`segments_fts`, `segments_words`), ranked by `bm25()`.
/// A query's words are quoted one by one, so nothing typed is FTS5 syntax. Every word must match. The words before
/// the last match through the porter stemmer ("prices" finds "pricing"); the last one, which may still be being
/// typed, matches as a prefix through the stemmer ("pric" finds "pricing", "priced" and "prices") or as a plain
/// prefix of the words as written ("meeti" finds "meeting", which the stemmer keeps as "meet"), so results follow
/// typing letter by letter. A last word under `minimumPrefix` letters matches whole.
enum MeetingSearch {
    /// Characters a snippet shows (NOTETAKER.md 5.5: "about 160").
    static let snippetLength = 160
    /// Characters kept before the first match when the text is longer than a snippet.
    static let snippetLead = 40
    /// Words of a query that count; the rest are ignored.
    static let maxWords = 32
    /// A last word shorter than this (in letters and digits) is not a prefix: "m*" would read every term that
    /// starts with m. The indexes keep prefixes of 2 and 3 characters ready (`prefix='2 3'`).
    static let minimumPrefix = 2

    /// How much a match in each source counts against the same match in a transcript line: a meeting named for
    /// the words comes first, then what was written about it, then what was said.
    static func weight(_ source: MeetingSearchHit.Source) -> Double {
        switch source {
        case .title: 4
        case .summary, .notes: 2
        case .transcript: 1
        }
    }

    /// `weight` of a docs row's `kind` column, as SQL.
    static func weights(_ kind: String) -> String {
        "(CASE \(kind) WHEN 'title' THEN \(weight(.title)) WHEN 'notes' THEN \(weight(.notes))"
            + " WHEN 'summary' THEN \(weight(.summary)) ELSE \(weight(.transcript)) END)"
    }

    /// The markers `highlight()` puts around a match; neither can occur in saved text that reaches a snippet.
    static let open: Character = "\u{2}"
    static let close: Character = "\u{3}"

    // MARK: - Queries

    /// A query as the two indexes of a text take it.
    struct Match: Equatable {
        /// Every word through the stemmer, the last as a prefix from `minimumPrefix` letters on.
        var stemmed: String
        /// The last word in the index without the stemmer, the same way.
        var last: String
        /// The words before the last through the stemmer; nil for a one-word query.
        var rest: String?
        /// Any of the words through the stemmer, the last as in `stemmed`: what a snippet marks.
        var any: String
    }

    /// The query's words as quoted FTS5 phrases: control characters removed, split at white space, pieces without
    /// a letter or digit dropped, repeats dropped (case ignored), at most `maxWords`.
    static func phrases(_ query: String) -> [String] {
        var cleaned = String.UnicodeScalarView()
        cleaned.append(contentsOf: query.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : $0 })
        var seen = Set<String>()
        var out: [String] = []
        for piece in String(cleaned).split(whereSeparator: \.isWhitespace)
        where piece.contains(where: { $0.isLetter || $0.isNumber }) {
            guard seen.insert(piece.lowercased()).inserted else { continue }
            out.append("\"" + piece.replacingOccurrences(of: "\"", with: "\"\"") + "\"")
            if out.count == maxWords { break }
        }
        return out
    }

    /// The query for both indexes; nil for a query with no words.
    static func match(_ query: String) -> Match? {
        let words = phrases(query)
        guard let word = words.last else { return nil }
        let last = isPrefix(word) ? word + "*" : word
        let rest = Array(words.dropLast())
        return Match(stemmed: (rest + [last]).joined(separator: " AND "), last: last,
                     rest: rest.isEmpty ? nil : rest.joined(separator: " AND "),
                     any: (rest + [last]).joined(separator: " OR "))
    }

    /// Any word may match; BM25 puts lines with more of the words, and rarer ones, first. Nil for no words.
    static func matchAny(_ query: String) -> String? {
        let words = phrases(query)
        return words.isEmpty ? nil : words.joined(separator: " OR ")
    }

    /// Whether a quoted word ends in at least `minimumPrefix` letters or digits: the token the prefix applies to
    /// ("a-b" ends in "b", one letter).
    static func isPrefix(_ phrase: String) -> Bool {
        let tail = phrase.reversed().drop { !($0.isLetter || $0.isNumber) }.prefix { $0.isLetter || $0.isNumber }
        return tail.count >= minimumPrefix
    }

    /// One text with the marks of both: `highlight()` of the same row from the two indexes. A text that differs
    /// keeps the first one's marks.
    static func merge(_ first: String?, _ second: String?) -> String? {
        guard let first else { return second }
        guard let second else { return first }
        let a = unmark(first)
        let b = unmark(second)
        guard a.text == b.text else { return first }
        var marked = [Bool](repeating: false, count: a.text.count)
        for range in a.ranges + b.ranges { for index in range where index < marked.count { marked[index] = true } }
        var out = ""
        var inside = false
        for (index, character) in a.text.enumerated() {
            if marked[index] != inside {
                out.append(marked[index] ? open : close)
                inside = marked[index]
            }
            out.append(character)
        }
        if inside { out.append(close) }
        return out
    }

    /// The text without its markers and the character ranges they enclosed.
    private static func unmark(_ marked: String) -> (text: [Character], ranges: [Range<Int>]) {
        var text: [Character] = []
        var ranges: [Range<Int>] = []
        var start: Int?
        for character in marked {
            if character == open {
                start = text.count
            } else if character == close {
                if let from = start, text.count > from { ranges.append(from..<text.count) }
                start = nil
            } else {
                text.append(character)
            }
        }
        return (text, ranges)
    }

    // MARK: - Snippets

    /// About `length` characters of `marked` (text from `highlight()` with `open` and `close` around matches) with
    /// white space collapsed, chosen to show the most matches, cut at word boundaries with "…" where text was left
    /// out, and the ranges of the snippet that matched.
    static func snippet(_ marked: String, length: Int = snippetLength) -> (text: String, matches: [Range<String.Index>]) {
        var chars: [Character] = []
        chars.reserveCapacity(min(marked.count, 4_096))
        var ranges: [Range<Int>] = []
        var start: Int?
        for ch in marked {
            if ch == open {
                start = chars.count
            } else if ch == close {
                if let from = start, chars.count > from { ranges.append(from..<chars.count) }
                start = nil
            } else if ch.isWhitespace {
                if let last = chars.last, last != " " { chars.append(" ") }
            } else {
                chars.append(ch)
            }
        }
        if chars.last == " " { chars.removeLast() }
        let count = chars.count
        ranges = ranges.compactMap { range in
            let clipped = range.clamped(to: 0..<count)
            return clipped.isEmpty ? nil : clipped
        }

        var lower = 0
        var upper = count
        if count > length {
            // The window that holds the most matches, starting a little before one of them.
            var best = (start: 0, hits: -1)
            for range in ranges {
                let from = max(0, min(range.lowerBound - snippetLead, count - length))
                let hits = ranges.filter { $0.lowerBound >= from && $0.upperBound <= from + length }.count
                if hits > best.hits { best = (from, hits) }
            }
            lower = best.start
            upper = min(count, lower + length)
            // Whole words: start after a space and end before one, never cutting into a match.
            let firstMatch = ranges.first { $0.lowerBound >= lower }?.lowerBound ?? upper
            if lower > 0, chars[lower - 1] != " ", let space = chars[lower..<upper].firstIndex(of: " "),
               space + 1 <= firstMatch {
                lower = space + 1
            }
            let lastMatch = ranges.last { $0.upperBound <= upper }?.upperBound ?? lower
            if upper < count, chars[upper] != " ", let space = chars[lower..<upper].lastIndex(of: " "),
               space >= lastMatch {
                upper = space
            }
            while lower < upper, chars[lower] == " " { lower += 1 }
            while upper > lower, chars[upper - 1] == " " { upper -= 1 }
        }

        let lead = lower > 0 ? "…" : ""
        let text = lead + String(chars[lower..<upper]) + (upper < count ? "…" : "")
        // Characters that combine once the markers are gone would shift every offset: keep the text, drop the bold.
        let expected = lead.count + (upper - lower) + (upper < count ? 1 : 0)
        guard text.count == expected else { return (text, []) }
        let shift = lead.count - lower
        let matches: [Range<String.Index>] = ranges.compactMap { range in
            let clipped = range.clamped(to: lower..<upper)
            guard !clipped.isEmpty else { return nil }
            let from = text.index(text.startIndex, offsetBy: clipped.lowerBound + shift)
            let to = text.index(from, offsetBy: clipped.count)
            return from..<to
        }
        return (text, matches)
    }

    // MARK: - Indexed text

    private static let heading = TextPattern(#"^#{1,6}(?:\s+|$)"#)
    private static let quote = TextPattern(#"^>\s?"#)
    private static let bullet = TextPattern(#"^(?:[-*+]|\d{1,9}[.)])\s+"#)
    private static let task = TextPattern(#"^\[[ xX]\]\s+"#)
    private static let rule = TextPattern(#"^(?:(?:-\s*){3,}|(?:\*\s*){3,}|(?:_\s*){3,})$"#)
    private static let link = TextPattern(#"!?\[([^\]\n]*)\]\([^)\n]*\)"#)
    private static let emphasis = TextPattern(#"\*\*|__|~~|`|\*"#)

    /// Markdown as the search index and snippets show it: heading, quote, list and task markers, emphasis, code
    /// ticks, rules and link targets removed; one line per line.
    static func plainText(markdown: String) -> String {
        var lines: [String] = []
        for raw in markdown.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if rule.contains(line) { continue }
            var previous = ""
            while previous != line {
                previous = line
                for pattern in [heading, quote, bullet, task] {
                    line = pattern.replace(line, with: "").trimmingCharacters(in: .whitespaces)
                }
            }
            line = emphasis.replace(link.replace(line, with: "$1"), with: "")
            lines.append(line.trimmingCharacters(in: .whitespaces))
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A summary's searchable text: its Markdown (the edited one when there is one), or, when it has none, the
    /// words of its `MeetingSummaryDoc` JSON. Never a rendering for display.
    static func summaryText(markdown: String?, json: String?) -> String {
        if let markdown, !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return plainText(markdown: markdown)
        }
        guard let json, let data = json.data(using: .utf8),
              let doc = try? JSONDecoder().decode(MeetingSummaryDoc.self, from: data) else { return "" }
        var lines = [doc.tldr]
        for topic in doc.topics { lines += [topic.title] + topic.bullets.map(\.text) }
        lines += doc.decisions.map(\.text)
        lines += doc.actionItems.map { [$0.owner, $0.task, $0.due].compactMap { $0 }.joined(separator: " ") }
        lines += doc.openQuestions.map(\.text)
        return lines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    /// A ranked match before its snippet is made.
    fileprivate struct Candidate {
        var rowID: Int
        var meetingID: MeetingID
        var source: MeetingSearchHit.Source
        var ms: Int?
        var rank: Double
        var startedAt: Double
    }
}

// MARK: - Running a search

extension MeetingSearch {
    /// `MeetingStore.searchSegments`: one meeting's visible lines that match, read from the line index only between
    /// the meeting's first and last line IDs. Binds the query, the two row IDs, the meeting ID and the limit.
    static let meetingLines = "SELECT \(MeetingStoreSchema.segmentColumnsAsS), bm25(segments_fts) FROM segments_fts"
        + " JOIN segments s ON s.id = segments_fts.rowid"
        + " WHERE segments_fts MATCH ? AND segments_fts.rowid BETWEEN ? AND ? AND s.meeting_id = ? AND s.hidden IS NULL"
        + " ORDER BY bm25(segments_fts), s.start_ms, s.id LIMIT ?"

    /// `MeetingStore.search` on `db`, the store's connection or the read-only one.
    static func run(_ db: SQLiteDB, query: String, limit: Int, perMeeting: Int) throws -> [MeetingSearchHit] {
        guard limit > 0, let match = match(query) else { return [] }
        let terms: [SQLValue] = [.text(match.stemmed), .text(match.last)] + (match.rest.map { [SQLValue.text($0)] } ?? [])
        let rest = match.rest != nil
        var candidates = try rows(
            db, "WITH " + found("docs_fts", "docs_words", columns: ["meeting_id", "kind"], rest: rest)
                + " SELECT f.id, f.meeting_id, f.kind, f.score * \(weights("f.kind")) AS weighted, m.started_at"
                + " FROM found f JOIN meetings m ON m.id = f.meeting_id ORDER BY weighted, m.started_at DESC LIMIT ?",
            terms + [.int(limit)]
        ) { s -> Candidate? in
            guard let meetingID = MeetingStoreSchema.uuid(s, 1),
                  let source = s.text(2).flatMap(MeetingSearchHit.Source.init(rawValue:)) else { return nil }
            return Candidate(rowID: s.int(0), meetingID: meetingID, source: source, ms: nil, rank: s.double(3),
                             startedAt: s.double(4))
        }
        // bm25() is evaluated where each full-text query runs; the window then keeps each meeting's best lines.
        candidates += try rows(
            db, "WITH " + found("segments_fts", "segments_words", columns: [], rest: rest)
                + ", hits AS MATERIALIZED (SELECT s.id AS id, s.meeting_id AS meeting_id, s.start_ms AS start_ms,"
                + " f.score AS score FROM found f JOIN segments s ON s.id = f.id WHERE s.hidden IS NULL)"
                + " SELECT h.id, h.meeting_id, h.start_ms, h.score, m.started_at FROM (SELECT *, ROW_NUMBER() OVER"
                + " (PARTITION BY meeting_id ORDER BY score, start_ms, id) AS n FROM hits) h"
                + " JOIN meetings m ON m.id = h.meeting_id WHERE h.n <= ?"
                + " ORDER BY h.score, m.started_at DESC, h.start_ms LIMIT ?",
            terms + [.int(max(1, perMeeting)), .int(limit)]
        ) { s -> Candidate? in
            guard let meetingID = MeetingStoreSchema.uuid(s, 1) else { return nil }
            return Candidate(rowID: s.int(0), meetingID: meetingID, source: .transcript, ms: s.int(2),
                             rank: s.double(3) * weight(.transcript), startedAt: s.double(4))
        }
        candidates.sort { a, b in
            if a.rank != b.rank { return a.rank < b.rank }
            if a.startedAt != b.startedAt { return a.startedAt > b.startedAt }
            return (a.ms ?? -1, a.rowID) < (b.ms ?? -1, b.rowID)
        }
        let chosen = Array(candidates.prefix(limit))
        let docs = try marked(db, "docs_fts", "docs_words", column: 2, match: match,
                              rowIDs: chosen.filter { $0.source != .transcript }.map(\.rowID))
        let lines = try marked(db, "segments_fts", "segments_words", column: 0, match: match,
                               rowIDs: chosen.filter { $0.source == .transcript }.map(\.rowID))
        return chosen.compactMap { candidate in
            guard let text = candidate.source == .transcript ? lines[candidate.rowID] : docs[candidate.rowID]
            else { return nil }
            let cut = snippet(text)
            return MeetingSearchHit(meetingID: candidate.meetingID, source: candidate.source, ms: candidate.ms,
                                    snippet: cut.text, matches: cut.matches, rank: candidate.rank)
        }
    }

    /// The common table expressions `stem`, `word`, `rest` and `found` (row ID, `columns`, score) over `stemmed` and
    /// `words`, two indexes of the same rows: the rows every word matches through the stemmer, then the rows whose
    /// last word only the plain index matches (the others through the stemmer), scored by both. Binds the
    /// stemmed query, the last word, then the words before it when `rest`.
    private static func found(_ stemmed: String, _ words: String, columns: [String], rest: Bool) -> String {
        let own = columns.map { ", \($0)" }.joined()
        let fromWord = columns.map { ", word.\($0)" }.joined()
        var sql = "stem AS MATERIALIZED (SELECT rowid AS id\(own), bm25(\(stemmed)) AS score FROM \(stemmed)"
            + " WHERE \(stemmed) MATCH ?), word AS MATERIALIZED (SELECT rowid AS id\(own), bm25(\(words)) AS score"
            + " FROM \(words) WHERE \(words) MATCH ?),"
        if rest {
            sql += " rest AS MATERIALIZED (SELECT rowid AS id, bm25(\(stemmed)) AS score FROM \(stemmed)"
                + " WHERE \(stemmed) MATCH ?), found AS (SELECT id\(own), score FROM stem UNION ALL"
                + " SELECT word.id\(fromWord), word.score + rest.score FROM word JOIN rest ON rest.id = word.id"
                + " WHERE word.id NOT IN (SELECT id FROM stem))"
        } else {
            sql += " found AS (SELECT id\(own), score FROM stem UNION ALL SELECT word.id\(fromWord), word.score"
                + " FROM word WHERE word.id NOT IN (SELECT id FROM stem))"
        }
        return sql
    }

    /// Snippet text of the chosen rows of one source, by row ID: the words marked through the stemmer and the
    /// last word marked as written.
    private static func marked(_ db: SQLiteDB, _ stemmed: String, _ words: String, column: Int, match: Match,
                               rowIDs: [Int]) throws -> [Int: String] {
        guard !rowIDs.isEmpty else { return [:] }
        let first = try highlights(db, table: stemmed, column: column, match: match.any, rowIDs: rowIDs)
        let second = try highlights(db, table: words, column: column, match: match.last, rowIDs: rowIDs)
        var out: [Int: String] = [:]
        for id in rowIDs {
            if let text = merge(first[id], second[id]) { out[id] = text }
        }
        return out
    }

    /// `highlight()` text of the given rows that match, by row ID.
    private static func highlights(_ db: SQLiteDB, table: String, column: Int, match: String,
                                   rowIDs: [Int]) throws -> [Int: String] {
        let pairs = try rows(db, "SELECT rowid, highlight(\(table), \(column), char(2), char(3)) FROM \(table)"
                             + " WHERE \(table) MATCH ? AND rowid IN (\(MeetingStoreSchema.marks(rowIDs.count)))",
                             [.text(match)] + rowIDs.map { .int($0) }) { s in s.text(1).map { (s.int(0), $0) } }
        return Dictionary(pairs, uniquingKeysWith: { first, _ in first })
    }

    /// The rows of `query` read by `read`; a row it cannot read is skipped.
    private static func rows<T>(_ db: SQLiteDB, _ query: String, _ values: [SQLValue],
                                _ read: (Statement) -> T?) throws -> [T] {
        let statement = try db.prepare(query)
        try statement.bind(values)
        var out: [T] = []
        while try statement.step() {
            if let row = read(statement) { out.append(row) }
        }
        return out
    }
}

extension MeetingStore {
    /// The Notetaker's search (Hub search field and Cmd+K): the best `limit` matches of `query` across every
    /// meeting's title, My thoughts, summary and visible transcript lines, best first (lowest weighted `bm25()`,
    /// then newer meetings, then earlier lines). At most `perMeeting` transcript lines per meeting, so one long call
    /// does not fill the list. Each hit carries a snippet of about 160 characters and the ranges to show bold.
    /// An empty query, or one with no letters or digits, finds nothing. Runs on the read-only connection, so it
    /// never waits for this actor.
    public nonisolated func search(_ query: String, limit: Int = 50, perMeeting: Int = 3) async throws
        -> [MeetingSearchHit] {
        if let reader { return try await reader.search(query, limit: limit, perMeeting: perMeeting) }
        return try await searchHere(query, limit: limit, perMeeting: perMeeting)
    }

    /// `search` on the store's own connection, when the read-only one could not open.
    func searchHere(_ query: String, limit: Int, perMeeting: Int) throws -> [MeetingSearchHit] {
        try checked { try MeetingSearch.run(db, query: query, limit: limit, perMeeting: perMeeting) }
    }

    /// BM25 matches of any of the query's words among the meeting's visible lines, best first, then by time
    /// (porter stemming: "budgets" finds "budget"). Ask uses it to pick the lines a question is about. The index is
    /// read only between the meeting's first and last line IDs, so other meetings' lines are never scanned.
    public func searchSegments(meetingID: MeetingID, query: String, limit: Int) throws -> [SegmentHit] {
        guard limit > 0, let match = MeetingSearch.matchAny(query) else { return [] }
        return try checked {
            let span = try rows("SELECT MIN(id), MAX(id) FROM segments WHERE meeting_id = ?", [.text(meetingID.uuidString)]) {
                s -> (Int, Int)? in s.isNull(0) ? nil : (s.int(0), s.int(1))
            }
            guard let (first, last) = span.first else { return [] }
            return try rows(MeetingSearch.meetingLines,
                            [.text(match), .int(first), .int(last), .text(meetingID.uuidString), .int(limit)]) { s in
                MeetingStoreSchema.segment(s).map { SegmentHit(segment: $0, rank: s.double(10)) }
            }
        }
    }
}
