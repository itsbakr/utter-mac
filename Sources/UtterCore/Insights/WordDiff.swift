import Foundation

/// Word-level diff of two texts (SPEC 9.10): what cleanup changed in a take, and what Polish changed in a note.
/// Words are compared lowercased with punctuation removed, so case and punctuation changes never count.
/// Myers' O(ND) algorithm on the words between the common prefix and suffix; past `maxEdits` (or 5,000 words
/// on a side) the middle becomes one coarse replacement and the counts are estimates.
public enum WordDiff {
    public struct Counts: Sendable, Equatable, Codable {
        public var beforeWords: Int
        public var afterWords: Int
        /// Words of the before text with no counterpart.
        public var removed: Int
        /// Words replaced by other words, counted once per pair.
        public var changed: Int
        /// Words of the after text with no counterpart.
        public var added: Int
        /// Removed or replaced words that were fillers: um, uh, like, you know, I mean, kind of, sort of,
        /// basically, actually, literally (and the other sounds the rules pass deletes).
        public var fillers: Int
        /// True when the diff hit the size cap and the middle was compared as one block.
        public var estimated: Bool

        public var corrected: Int { removed + changed + added }

        public init(beforeWords: Int = 0, afterWords: Int = 0, removed: Int = 0, changed: Int = 0, added: Int = 0,
                    fillers: Int = 0, estimated: Bool = false) {
            self.beforeWords = beforeWords
            self.afterWords = afterWords
            self.removed = removed
            self.changed = changed
            self.added = added
            self.fillers = fillers
            self.estimated = estimated
        }
    }

    /// A run of the two texts. Joining every `before` gives the before text and joining every `after` gives the
    /// after text, whitespace and line breaks included, so a view can draw either side or both.
    public struct Segment: Sendable, Equatable {
        public enum Kind: String, Sendable { case same, removed, added, replaced }
        public var kind: Kind
        public var before: String
        public var after: String

        public init(kind: Kind, before: String, after: String) {
            self.kind = kind
            self.before = before
            self.after = after
        }
    }

    public static let maxEdits = 1_500
    static let maxWords = 5_000

    public static func counts(from before: String, to after: String) -> Counts {
        let a = TextTools.tokens(before)
        let b = TextTools.tokens(after)
        let (hunks, estimated) = diff(a.map(\.norm), b.map(\.norm))
        var counts = Counts(beforeWords: a.count, afterWords: b.count, estimated: estimated)
        for hunk in hunks where hunk.kind != .same {
            let r = hunk.a.count, f = hunk.b.count
            let paired = min(r, f)
            counts.changed += paired
            counts.removed += r - paired
            counts.added += f - paired
            counts.fillers += fillerCount(a, in: hunk.a, keeping: Set(b[hunk.b].map(\.norm)))
        }
        return counts
    }

    public static func segments(from before: String, to after: String) -> [Segment] {
        let a = TextTools.tokens(before)
        let b = TextTools.tokens(after)
        guard !a.isEmpty || !b.isEmpty else {
            return before.isEmpty && after.isEmpty ? [] : [Segment(kind: .same, before: before, after: after)]
        }
        var segments: [Segment] = []
        var cursorA = before.startIndex
        var cursorB = after.startIndex
        for hunk in diff(a.map(\.norm), b.map(\.norm)).hunks {
            let endA = hunk.a.isEmpty ? cursorA : a[hunk.a.upperBound - 1].range.upperBound
            let endB = hunk.b.isEmpty ? cursorB : b[hunk.b.upperBound - 1].range.upperBound
            segments.append(Segment(kind: hunk.kind.segmentKind, before: String(before[cursorA..<endA]),
                                    after: String(after[cursorB..<endB])))
            cursorA = endA
            cursorB = endB
        }
        if cursorA < before.endIndex, let i = segments.lastIndex(where: { !$0.before.isEmpty }) ?? segments.indices.last {
            segments[i].before += before[cursorA...]
        }
        if cursorB < after.endIndex, let i = segments.lastIndex(where: { !$0.after.isEmpty }) ?? segments.indices.last {
            segments[i].after += after[cursorB...]
        }
        return segments
    }

    // MARK: - Hunks

    enum HunkKind: Equatable {
        case same, delete, insert, replace

        var segmentKind: Segment.Kind {
            switch self {
            case .same: .same
            case .delete: .removed
            case .insert: .added
            case .replace: .replaced
            }
        }
    }

    struct Hunk: Equatable {
        var kind: HunkKind
        var a: Range<Int>
        var b: Range<Int>
    }

    /// Hunks covering both sequences in order, equal runs included.
    static func diff(_ a: [String], _ b: [String], maxEdits: Int = maxEdits) -> (hunks: [Hunk], estimated: Bool) {
        var ids: [String: Int] = [:]
        func intern(_ word: String) -> Int {
            if let id = ids[word] { return id }
            ids[word] = ids.count
            return ids.count - 1
        }
        let x = a.map(intern)
        let y = b.map(intern)
        var prefix = 0
        while prefix < x.count, prefix < y.count, x[prefix] == y[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < x.count - prefix, suffix < y.count - prefix, x[x.count - 1 - suffix] == y[y.count - 1 - suffix] {
            suffix += 1
        }
        let midA = Array(x[prefix..<(x.count - suffix)])
        let midB = Array(y[prefix..<(y.count - suffix)])

        var matches: [(Int, Int)] = []
        var estimated = false
        if !midA.isEmpty, !midB.isEmpty {
            if midA.count <= maxWords, midB.count <= maxWords,
               let found = myers(midA, midB, maxEdits: maxEdits) {
                matches = found.map { ($0.0 + prefix, $0.1 + prefix) }
            } else {
                estimated = true
            }
        }
        let all = (0..<prefix).map { ($0, $0) } + matches
            + (0..<suffix).map { (x.count - suffix + $0, y.count - suffix + $0) }
        return (hunks(matches: all, countA: x.count, countB: y.count), estimated)
    }

    private static func hunks(matches: [(Int, Int)], countA: Int, countB: Int) -> [Hunk] {
        var out: [Hunk] = []
        var i = 0, j = 0
        func gap(to endA: Int, _ endB: Int) {
            guard i < endA || j < endB else { return }
            let kind: HunkKind = i == endA ? .insert : (j == endB ? .delete : .replace)
            out.append(Hunk(kind: kind, a: i..<endA, b: j..<endB))
        }
        for (mi, mj) in matches {
            gap(to: mi, mj)
            if let last = out.last, last.kind == .same, last.a.upperBound == mi, last.b.upperBound == mj {
                out[out.count - 1].a = last.a.lowerBound..<(mi + 1)
                out[out.count - 1].b = last.b.lowerBound..<(mj + 1)
            } else {
                out.append(Hunk(kind: .same, a: mi..<(mi + 1), b: mj..<(mj + 1)))
            }
            i = mi + 1
            j = mj + 1
        }
        gap(to: countA, countB)
        return out
    }

    /// Matched index pairs of a shortest edit script, ascending; nil when it needs more than `maxEdits` edits.
    static func myers(_ a: [Int], _ b: [Int], maxEdits: Int) -> [(Int, Int)]? {
        let n = a.count, m = b.count
        let limit = n + m
        let offset = limit + 1
        var v = [Int](repeating: 0, count: 2 * limit + 3)
        // trace[d] holds v[-(d + 1) ... d + 1] as it was before step d.
        var trace: [[Int]] = []
        var found: Int?
        search: for d in 0...min(limit, maxEdits) {
            trace.append(Array(v[(offset - d - 1)...(offset + d + 1)]))
            for k in stride(from: -d, through: d, by: 2) {
                var x = (k == -d || (k != d && v[offset + k - 1] < v[offset + k + 1]))
                    ? v[offset + k + 1] : v[offset + k - 1] + 1
                var y = x - k
                while x < n, y < m, a[x] == b[y] {
                    x += 1
                    y += 1
                }
                v[offset + k] = x
                if x >= n, y >= m {
                    found = d
                    break search
                }
            }
        }
        guard let edits = found else { return nil }

        var matches: [(Int, Int)] = []
        var x = n, y = m
        for d in stride(from: edits, through: 0, by: -1) {
            let row = trace[d]
            func value(_ k: Int) -> Int { row[k + d + 1] }
            let k = x - y
            let previousK = (k == -d || (k != d && value(k - 1) < value(k + 1))) ? k + 1 : k - 1
            let previousX = value(previousK)
            let previousY = previousX - previousK
            while x > previousX, y > previousY {
                matches.append((x - 1, y - 1))
                x -= 1
                y -= 1
            }
            if d > 0 {
                x = previousX
                y = previousY
            }
        }
        return matches.reversed()
    }

    // MARK: - Fillers

    static let singleFillers: Set<String> = [
        "um", "umm", "uh", "uhm", "er", "erm", "hmm", "mm", "ah", "like", "basically", "actually", "literally",
    ]
    static let pairFillers: Set<String> = ["you know", "i mean", "kind of", "sort of"]

    /// Fillers among the words of `range` that the other side of the hunk does not keep.
    private static func fillerCount(_ tokens: [WordToken], in range: Range<Int>, keeping kept: Set<String>) -> Int {
        var count = 0
        var i = range.lowerBound
        while i < range.upperBound {
            let word = tokens[i].norm
            if i + 1 < range.upperBound, pairFillers.contains(word + " " + tokens[i + 1].norm),
               !kept.contains(word) || !kept.contains(tokens[i + 1].norm) {
                count += 2
                i += 2
                continue
            }
            if singleFillers.contains(word), !kept.contains(word) { count += 1 }
            i += 1
        }
        return count
    }
}
