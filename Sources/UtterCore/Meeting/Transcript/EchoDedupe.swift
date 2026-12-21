// Echo rules reimplemented from Yogurt app/src/main/asr/echo.ts (MIT, Copyright (c) 2026 Frigade, commit
// e48167c434312f9f0eef9889229e63b1485107db): the 1.5 s window, the word-share thresholds by line length, the
// speakers' tail, the check against several lines joined, the rule for one and two word scraps and the
// acknowledgement list.
import Foundation

/// Text-level echo removal (SPEC 14.8, NOTETAKER.md 2.6 step 3). Without headphones the mic hears the other side
/// through the speakers, so their words land on both tracks; a participant on open speakers can send the user's
/// own words back on Them. A line is a copy of a line of the other track said within 1.5 s of it when that line
/// holds enough of its words: 60% for a line of 8 or more words, 80% for 6 or 7, 95% for a shorter one. The copy
/// is the You line, unless the Them line repeats the You line (each holds the other's words) and the user's voice
/// came back a far-end round trip later: Them's audio is 300 ms or more behind the mic's there (`audioLagMs`, the
/// transcriber measures it). With headphones, only that far-end echo is checked. A line made only of acknowledgements ("yeah",
/// "right", "okay") is the person's own and is never hidden. The transcriber hides copies with `.echo`; nothing is
/// deleted.
public enum EchoDedupe {
    /// A You line and a Them line that repeat each other, by row ID: either may be the copy.
    public struct Pair: Hashable, Sendable {
        public var me: Int64
        public var them: Int64

        public init(me: Int64, them: Int64) {
            self.me = me
            self.them = them
        }
    }

    /// The pairs `echoIDs` would order by the audio: a You line and a Them line, at least one of them new, that each
    /// hold the other's words. Their audio lag, where it can be measured, settles which one is the copy.
    public static func pairs(new: [TranscriptSegment], neighbours: [TranscriptSegment]) -> [Pair] {
        let (me, them, judged) = lines(new: new, neighbours: neighbours)
        return them.flatMap { line in
            me.filter { judged(line, $0) && isCopy($0, of: [line]) && isCopy(line, of: [$0]) }
                .map { Pair(me: $0.id, them: line.id) }
        }
        .sorted { ($0.them, $0.me) < ($1.them, $1.me) }
    }

    /// IDs to hide as echo among `new` and `neighbours` (the other track within 1.5 s), whichever arrived second.
    /// Only pairs with at least one line from `new` are judged (older pairs were judged when they arrived); lines
    /// without a row ID and lines already hidden are never hidden, and hidden lines are never the original.
    /// `lagMs` holds how much later Them's audio is than the mic's for the pairs it could be measured for;
    /// `headphones` is what the session reported (nil: unknown). Sorted ascending.
    public static func echoIDs(new: [TranscriptSegment], neighbours: [TranscriptSegment], headphones: Bool? = nil,
                               lagMs: [Pair: Int] = [:]) -> [Int64] {
        let (me, them, judged) = lines(new: new, neighbours: neighbours)
        var hidden = Set<Int64>()
        // The user's voice coming back on Them: a Them line that repeats a You line, a round trip later.
        for line in them {
            let originals = me.filter {
                judged(line, $0) && isCopy($0, of: [line])
                    && lagMs[Pair(me: $0.id, them: line.id), default: 0] >= roundTripMs
            }
            if isCopy(line, of: originals) { hidden.insert(line.id) }
        }
        // Their voice from the speakers on the mic: the You line is the copy.
        if headphones != true {
            for line in me {
                let originals = them.filter { judged(line, $0) && !hidden.contains($0.id) }
                if isCopy(line, of: originals) { hidden.insert(line.id) }
            }
        }
        return hidden.sorted()
    }

    /// How much later the Them track's voice is than the mic's over the same stretch of meeting time, in ms
    /// (negative: Them first), from 20 ms frames of both read from the same start: the shift, up to 1 s either way,
    /// that best lines up their levels and so their voiced onsets (Pearson correlation of the levels floored at
    /// -70 dBFS, at least 0.6, over at least 0.5 s). Nil when either track holds under 0.2 s of voice, or when no
    /// shift lines them up.
    public static func audioLagMs(me: [VADFrame], them: [VADFrame]) -> Int? {
        guard me.lazy.filter(\.voiced).count >= minVoicedFrames, them.lazy.filter(\.voiced).count >= minVoicedFrames
        else { return nil }
        let a = me.map { Double(max($0.rmsDBFS, levelFloor)) }
        let b = them.map { Double(max($0.rmsDBFS, levelFloor)) }
        var best: (shift: Int, r: Double)?
        // Nearer shifts first, so a tie keeps the smaller lag.
        for shift in (0...maxShiftFrames).flatMap({ $0 == 0 ? [0] : [-$0, $0] }) {
            let lower = max(0, -shift)
            let upper = min(a.count, b.count - shift)
            guard upper - lower >= minOverlapFrames,
                  let r = correlation(a[lower..<upper], b[(lower + shift)..<(upper + shift)]) else { continue }
            if r > (best?.r ?? -1) { best = (shift, r) }
        }
        guard let best, best.r >= minCorrelation else { return nil }
        return best.shift * frameMs
    }

    // MARK: - Rules

    private static let windowMs = 1_500
    /// A copy that starts later than this after the original ended is the person's own (a read-back).
    private static let tailMs = 500
    /// The user's voice back on Them comes at least a far-end round trip after it was said.
    private static let roundTripMs = 300
    /// One and two word scraps are judged only against lines said at that moment.
    private static let scrapWindowMs = 300
    private static let minWords = 3
    private static let midWords = 6
    private static let longWords = 8
    private static let longShare = 0.6
    private static let midShare = 0.8
    private static let shortShare = 0.95
    /// Against several lines at once more of the words must be there: common words add up over a longer stretch.
    private static let joinedShare = 0.75
    // The audio lag.
    private static let frameMs = 20
    private static let levelFloor: Float = -70
    private static let maxShiftFrames = 50
    private static let minOverlapFrames = 25
    private static let minVoicedFrames = 10
    private static let minCorrelation = 0.6

    /// The person's own short replies: a line made only of these is never hidden.
    private static let acknowledgements: Set<String> = [
        "yeah", "yes", "yep", "yup", "no", "nope", "right", "okay", "ok", "sure", "exactly", "true", "agreed", "fine",
        "great", "good", "thanks", "thank", "you", "please", "sorry", "absolutely", "definitely", "indeed", "correct",
        "cool", "perfect", "hi", "hello", "bye", "alright", "well", "so", "and", "but", "i", "me", "too", "also",
    ]

    private struct Line {
        let id: Int64
        let track: Track
        let startMs: Int
        let endMs: Int
        let words: [String]

        init(_ segment: TranscriptSegment, id: Int64) {
            self.id = id
            track = segment.track
            startMs = segment.startMs
            endMs = max(segment.startMs, segment.endMs)
            words = MeetingTextMatch.words(segment.text)
        }
    }

    /// The lines with row IDs and not hidden, each once, by track, and whether a pair of them is judged now.
    private static func lines(new: [TranscriptSegment], neighbours: [TranscriptSegment])
        -> (me: [Line], them: [Line], judged: (Line, Line) -> Bool) {
        let arrived = Set(new.compactMap(\.id))
        var seen = Set<Int64>()
        let lines = (new + neighbours).compactMap { segment -> Line? in
            guard let id = segment.id, segment.hidden == nil, seen.insert(id).inserted else { return nil }
            return Line(segment, id: id)
        }
        return (lines.filter { $0.track == .me }, lines.filter { $0.track == .them },
                { arrived.contains($0.id) || arrived.contains($1.id) })
    }

    private static func isCopy(_ line: Line, of originals: [Line]) -> Bool {
        let words = line.words
        guard !words.isEmpty, !words.allSatisfy(acknowledgements.contains) else { return false }
        if words.count < minWords {
            // Too short to compare by share: only a scrap of a line said at the same moment.
            return originals.contains { original in
                line.startMs < original.endMs + scrapWindowMs && line.endMs > original.startMs - scrapWindowMs
                    && Set(words).isSubset(of: Set(original.words))
            }
        }
        let near = originals.filter { original in
            line.startMs <= original.endMs + windowMs && line.endMs >= original.startMs - windowMs
                && line.startMs < original.endMs + tailMs
        }
        let needed = words.count >= longWords ? longShare : words.count >= midWords ? midShare : shortShare
        if near.contains(where: { $0.words.count >= minWords && share(of: words, in: $0.words) >= needed }) {
            return true
        }
        // The tracks are cut at different pauses, so the copy of one sentence can straddle two lines.
        guard words.count >= longWords, near.count > 1 else { return false }
        return share(of: words, in: near.flatMap(\.words)) >= joinedShare
    }

    /// Pearson correlation of two equally long runs of levels; nil when either is flat.
    private static func correlation(_ a: ArraySlice<Double>, _ b: ArraySlice<Double>) -> Double? {
        let count = Double(a.count)
        let meanA = a.reduce(0, +) / count
        let meanB = b.reduce(0, +) / count
        var covariance = 0.0
        var varianceA = 0.0
        var varianceB = 0.0
        for (x, y) in zip(a, b) {
            covariance += (x - meanA) * (y - meanB)
            varianceA += (x - meanA) * (x - meanA)
            varianceB += (y - meanB) * (y - meanB)
        }
        guard varianceA > 1e-9, varianceB > 1e-9 else { return nil }
        return covariance / (varianceA * varianceB).squareRoot()
    }

    /// Share of `words` that `other` holds too, each word counted as often as it appears in both.
    private static func share(of words: [String], in other: [String]) -> Double {
        guard !words.isEmpty else { return 0 }
        var left: [String: Int] = [:]
        for word in other { left[word, default: 0] += 1 }
        var shared = 0
        for word in words where left[word, default: 0] > 0 {
            left[word, default: 0] -= 1
            shared += 1
        }
        return Double(shared) / Double(words.count)
    }
}
