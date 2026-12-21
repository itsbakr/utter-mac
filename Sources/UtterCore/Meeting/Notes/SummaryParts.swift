import Foundation

/// Cuts a meeting's transcript into the parts the summary maps one by one (SPEC 14.12): at most 10 minutes of
/// recorded time or 3,500 estimated tokens each, whichever comes first, ending where the speaker changes.
public enum SummaryParts {
    /// Ranges of `segments` in order, covering every segment once. Pass the lines as the prompts show them: visible
    /// segments in time order (`MeetingTranscriptText.lines` order); hidden ones are carried along but count for
    /// nothing.
    ///
    /// A part grows line by line while its span (first start to last end) stays within `maxMs` and its prompt lines
    /// (`MeetingTranscriptText.line`, one token for each line break) within `maxTokens`. When the next line does not
    /// fit, the part ends at a change of speaker: right there when the next line is someone else's, else at the
    /// last change inside the part, as long as that keeps at least half of it by tokens or by time. A speaker who
    /// held the floor longer than that is cut between two of their own lines. A line too big on its own is a part.
    public static func cut(_ segments: [TranscriptSegment], maxMs: Int = 600_000, maxTokens: Int = 3_500) -> [Range<Int>] {
        var parts: [Range<Int>] = []
        var start = 0
        while start < segments.count {
            let end = partEnd(segments, from: start, maxMs: maxMs, maxTokens: maxTokens)
            parts.append(start..<end)
            start = end
        }
        return parts
    }

    /// Estimated prompt tokens of one line, its line break included; nothing for a hidden line.
    static func lineTokens(_ segment: TranscriptSegment) -> Int {
        segment.hidden == nil ? PromptBuilder.estimateTokens(MeetingTranscriptText.line(segment)) + 1 : 0
    }

    /// The end (exclusive) of the part that starts at `start`.
    private static func partEnd(_ segments: [TranscriptSegment], from start: Int, maxMs: Int, maxTokens: Int) -> Int {
        var tokens = 0
        var end = start
        var first: Int?
        var lastEnd = Int.min
        var previous: TranscriptSegment?
        // The last change of speaker inside the part: its index and how much of the part comes before it.
        var change: (index: Int, tokens: Int, span: Int)?
        while end < segments.count {
            let segment = segments[end]
            guard segment.hidden == nil else {
                end += 1
                continue
            }
            let cost = lineTokens(segment)
            let span = max(lastEnd, segment.endMs) - (first ?? segment.startMs)
            if first != nil, tokens + cost > maxTokens || span > maxMs { break }
            if let previous, speaker(previous) != speaker(segment), let first {
                change = (end, tokens, lastEnd - first)
            }
            tokens += cost
            first = first ?? segment.startMs
            lastEnd = max(lastEnd, segment.endMs)
            previous = segment
            end += 1
        }
        guard end < segments.count, let previous, let first else { return end }
        if speaker(segments[end]) != speaker(previous) { return end }
        if let change, change.index > start,
           2 * change.tokens >= tokens || 2 * change.span >= lastEnd - first {
            return change.index
        }
        return end
    }

    /// Who a line belongs to for turns: the track and its shown label (a rename splits a track's turns too).
    private static func speaker(_ segment: TranscriptSegment) -> String { segment.track.rawValue + "|" + segment.label }
}
