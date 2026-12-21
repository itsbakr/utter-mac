import Foundation

/// Line stamps of My thoughts (NOTETAKER.md 4.1, SPEC 14.11): each non-empty line keeps a stable ID ("L3") and the
/// meeting time it was first typed, across edits, inserts, moves and deletes, so enhancements stay keyed to the
/// line they extend. Pure: the app calls `update` at each autosave and saves the result.
///
/// Matching an old body to a new one: unchanged lines in order first (common start and end, then the longest
/// common run), then lines moved elsewhere unchanged, then lines edited in place (between the same unchanged
/// neighbours, and still alike: one is the start of the other, one changed stretch, or half the content words
/// kept). Everything else is new. IDs are never shared by two lines, and never given twice: a new line takes
/// `MeetingNotes.nextLineNumber` (or the number after the highest one present, when that is higher), so the ID of a
/// deleted line, and the enhancement keyed to it, never come back on another line.
public enum NoteLineStamps {
    /// A non-empty line of the notes with its stamp.
    public struct Line: Sendable, Equatable {
        /// The line as typed, without its line break.
        public var text: String
        public var stamp: LineStamp

        public init(text: String, stamp: LineStamp) {
            self.text = text
            self.stamp = stamp
        }
    }

    /// Stamps for the new body: unchanged and edited lines keep their ID and time, new lines get the next ID and
    /// `nowMs` (nil after stop). Every stamp's hash is `MeetingTextMatch.lineHash` of its line now, and
    /// `nextLineNumber` moves past every ID given.
    public static func update(_ previous: MeetingNotes?, body: String, meetingID: MeetingID, nowMs: Int?,
                              at: Date) -> MeetingNotes {
        let texts = lines(body)
        let old = previous.map(stamped) ?? []
        let match = matches(old: old.map(\.text), new: texts)

        var taken = Set<String>()
        let highest = previous?.lineStamps.compactMap { number(of: $0.id) }.max() ?? 0
        var next = max(previous?.nextLineNumber ?? 1, highest + 1)
        var stamps: [LineStamp] = []
        stamps.reserveCapacity(texts.count)
        for (index, text) in texts.enumerated() {
            let hash = MeetingTextMatch.lineHash(text)
            if let source = match[index], taken.insert(old[source].stamp.id).inserted {
                stamps.append(LineStamp(id: old[source].stamp.id, ms: old[source].stamp.ms, hash: hash))
                continue
            }
            var id = "L\(next)"
            while taken.contains(id) {
                next += 1
                id = "L\(next)"
            }
            next += 1
            taken.insert(id)
            stamps.append(LineStamp(id: id, ms: nowMs, hash: hash))
        }
        return MeetingNotes(meetingID: meetingID, body: body, lineStamps: stamps, updatedAt: at, nextLineNumber: next)
    }

    /// The non-empty lines of a My thoughts body, in order. A paragraph break ends a line (`\n`, `\r\n`, `\r`,
    /// U+2029, U+0085); a line of only spaces is empty. `MeetingNotes.lineStamps` holds one stamp per entry.
    public static func lines(_ body: String) -> [String] {
        body.split(omittingEmptySubsequences: false, whereSeparator: isParagraphBreak).map(String.init)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// The notes' lines paired with their stamps in order. Stamps past the last line, or lines past the last stamp
    /// (never written by `update`), are left out.
    public static func stamped(_ notes: MeetingNotes) -> [Line] {
        zip(lines(notes.body), notes.lineStamps).map { Line(text: $0, stamp: $1) }
    }

    // MARK: - Matching

    private static func isParagraphBreak(_ character: Character) -> Bool {
        character == "\n" || character == "\r\n" || character == "\r" || character == "\u{2029}" || character == "\u{85}"
    }

    /// For each new line, the old line it continues, or nil for a new line.
    private static func matches(old: [String], new: [String]) -> [Int?] {
        let oldKeys = old.map(key)
        let newKeys = new.map(key)
        var match = [Int?](repeating: nil, count: new.count)
        var used = Set<Int>()
        var anchors: [(old: Int, new: Int)] = []
        func pair(_ o: Int, _ n: Int, anchor: Bool) {
            match[n] = o
            used.insert(o)
            if anchor { anchors.append((o, n)) }
        }

        // 1. Unchanged lines in order: the common start and end, then the longest common run of the middle.
        var start = 0
        while start < old.count, start < new.count, oldKeys[start] == newKeys[start] {
            pair(start, start, anchor: true)
            start += 1
        }
        var end = 0
        while end < old.count - start, end < new.count - start,
              oldKeys[old.count - 1 - end] == newKeys[new.count - 1 - end] {
            pair(old.count - 1 - end, new.count - 1 - end, anchor: true)
            end += 1
        }
        for (o, n) in commonRun(oldKeys, start..<(old.count - end), newKeys, start..<(new.count - end)) {
            pair(o, n, anchor: true)
        }
        anchors.sort { $0.new < $1.new }

        // 2. Lines moved elsewhere unchanged.
        for n in new.indices where match[n] == nil {
            if let o = old.indices.first(where: { !used.contains($0) && oldKeys[$0] == newKeys[n] }) {
                pair(o, n, anchor: false)
            }
        }

        // 3. Lines edited in place: between the same unchanged neighbours, in order, and still alike.
        let bounds = [(old: -1, new: -1)] + anchors + [(old: old.count, new: new.count)]
        for (lower, upper) in zip(bounds, bounds.dropFirst()) {
            guard upper.old - lower.old > 1, upper.new - lower.new > 1 else { continue }
            var candidates = ((lower.old + 1)..<upper.old).filter { !used.contains($0) }
            for n in (lower.new + 1)..<upper.new where match[n] == nil {
                guard let position = candidates.firstIndex(where: { alike(old[$0], new[n]) }) else { continue }
                pair(candidates[position], n, anchor: false)
                candidates.removeSubrange(...position)
            }
        }
        return match
    }

    /// Lines compare by their words, so a changed bullet or punctuation keeps a line; lines with no words
    /// ("-", "---") compare as typed.
    private static func key(_ line: String) -> String {
        let words = MeetingTextMatch.normalize(line)
        return words.isEmpty ? "\u{1}" + line.trimmingCharacters(in: .whitespaces) : words
    }

    /// Index pairs of the longest common run of `a[ra]` and `b[rb]`, in order. Past a million cells a greedy
    /// in-order match stands in (notes are rarely that long).
    private static func commonRun(_ a: [String], _ ra: Range<Int>, _ b: [String], _ rb: Range<Int>) -> [(Int, Int)] {
        guard !ra.isEmpty, !rb.isEmpty else { return [] }
        guard ra.count * rb.count <= 1_000_000 else {
            var pairs: [(Int, Int)] = []
            var from = ra.lowerBound
            for j in rb {
                if let i = (from..<ra.upperBound).first(where: { a[$0] == b[j] }) {
                    pairs.append((i, j))
                    from = i + 1
                }
            }
            return pairs
        }
        let rows = ra.count, columns = rb.count
        // lengths[i][j]: the longest common run of a[ra][i...] and b[rb][j...]
        var lengths = [[Int32]](repeating: [Int32](repeating: 0, count: columns + 1), count: rows + 1)
        for i in stride(from: rows - 1, through: 0, by: -1) {
            for j in stride(from: columns - 1, through: 0, by: -1) {
                lengths[i][j] = a[ra.lowerBound + i] == b[rb.lowerBound + j]
                    ? lengths[i + 1][j + 1] + 1 : max(lengths[i + 1][j], lengths[i][j + 1])
            }
        }
        var pairs: [(Int, Int)] = []
        var i = 0, j = 0
        while i < rows, j < columns {
            if a[ra.lowerBound + i] == b[rb.lowerBound + j] {
                pairs.append((ra.lowerBound + i, rb.lowerBound + j))
                i += 1
                j += 1
            } else if lengths[i + 1][j] >= lengths[i][j + 1] {
                i += 1
            } else {
                j += 1
            }
        }
        return pairs
    }

    /// Two versions of one line: one is the start of the other (typing on, or cutting the end), one changed
    /// stretch leaves half the longer line in place, or half the shorter line's content words remain.
    static func alike(_ a: String, _ b: String) -> Bool {
        let x = Array(a.trimmingCharacters(in: .whitespaces).lowercased())
        let y = Array(b.trimmingCharacters(in: .whitespaces).lowercased())
        guard !x.isEmpty, !y.isEmpty else { return false }
        var prefix = 0
        while prefix < min(x.count, y.count), x[prefix] == y[prefix] { prefix += 1 }
        if prefix == min(x.count, y.count) { return true }
        var suffix = 0
        while suffix < min(x.count, y.count) - prefix, x[x.count - 1 - suffix] == y[y.count - 1 - suffix] { suffix += 1 }
        if 2 * (prefix + suffix) >= max(x.count, y.count) { return true }

        let wordsA = contentWords(a), wordsB = contentWords(b)
        let shorter = min(wordsA.count, wordsB.count)
        guard shorter > 0 else { return false }
        var left: [String: Int] = [:]
        for word in wordsA { left[word, default: 0] += 1 }
        var kept = 0
        for word in wordsB where left[word, default: 0] > 0 {
            left[word, default: 0] -= 1
            kept += 1
        }
        return 2 * kept >= shorter
    }

    private static func contentWords(_ text: String) -> [String] {
        MeetingTextMatch.words(text).filter { !CommonWords.isFunctionWord($0) }
    }

    /// 3 for "L3"; nil for any other shape.
    private static func number(of id: String) -> Int? {
        guard id.first == "L", id.count > 1 else { return nil }
        return Int(id.dropFirst())
    }
}
