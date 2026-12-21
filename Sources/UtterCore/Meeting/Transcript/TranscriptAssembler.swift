import Foundation

/// The Transcript tab's entries (SPEC 14.9, NOTETAKER.md 7.2): lines in time order grouped into turns of one
/// speaker, with the timeline's marks ("Dictated", "Paused") and a gap line for every chunk that failed five times
/// ("Couldn't transcribe 1:02 to 1:31. Retry"). Pure: the meeting window and the Hub rebuild it from the store.
public enum TranscriptAssembler {
    /// Turns, marks and gap lines in time order. A turn is consecutive lines of one track under one label (a
    /// rename such as "Ana" is its own label); a mark or a gap line between two lines ends the turn. Echo and
    /// hallucination lines show only with `showHidden`; deleted lines never do. At the same time a mark comes
    /// first, then a gap line, then lines (You before Them, as `MeetingTranscriptText` orders them).
    public static func items(segments: [TranscriptSegment], marks: [MeetingMark], chunks: [ChunkJob],
                             showHidden: Bool) -> [TranscriptItem] {
        var entries: [Entry] = []
        for mark in marks { entries.append(Entry(ms: mark.startMs, rank: 0, order: entries.count, kind: .mark(mark))) }
        for chunk in chunks where chunk.status == .failed {
            let span = gapSpan(chunk)
            entries.append(Entry(ms: span.lowerBound, rank: 1, order: entries.count,
                                 kind: .gap(chunk.id, chunk.track, span.upperBound)))
        }
        let shown = segments.filter { segment in
            guard let hidden = segment.hidden else { return true }
            return showHidden && hidden != .deleted
        }
        let sorted = shown.sorted {
            ($0.startMs, $0.track.rawValue, $0.id ?? .max) < ($1.startMs, $1.track.rawValue, $1.id ?? .max)
        }
        for segment in sorted {
            entries.append(Entry(ms: segment.startMs, rank: 2, order: entries.count, kind: .line(segment)))
        }
        entries.sort { ($0.ms, $0.rank, $0.order) < ($1.ms, $1.rank, $1.order) }

        var items: [TranscriptItem] = []
        var turn: TranscriptTurn?
        func closeTurn() {
            if let turn { items.append(.turn(turn)) }
            turn = nil
        }
        for entry in entries {
            switch entry.kind {
            case .mark(let mark):
                closeTurn()
                items.append(.mark(mark))
            case .gap(let chunkID, let track, let endMs):
                closeTurn()
                items.append(.gap(chunkID: chunkID, track: track, startMs: entry.ms, endMs: endMs))
            case .line(let segment):
                let line = TranscriptLine(segmentID: segment.id ?? -1, startMs: segment.startMs,
                                          endMs: max(segment.startMs, segment.endMs), text: segment.text,
                                          engine: segment.engine, hidden: segment.hidden)
                if let current = turn, current.track == segment.track, current.speaker == segment.label {
                    turn?.lines.append(line)
                } else {
                    closeTurn()
                    turn = TranscriptTurn(track: segment.track, speaker: segment.label, lines: [line])
                }
            }
        }
        closeTurn()
        return items
    }

    /// Lines Show can bring back: echo and hallucination. Lines the user deleted are not counted.
    public static func hiddenCount(_ segments: [TranscriptSegment]) -> Int {
        segments.filter { $0.hidden == .echo || $0.hidden == .hallucination }.count
    }

    /// Words in the visible lines, counted as dictation's history counts them.
    public static func words(_ segments: [TranscriptSegment]) -> Int {
        segments.filter { $0.hidden == nil }.reduce(0) { $0 + TextTools.wordCount($1.text) }
    }

    // MARK: - Internals

    private struct Entry {
        enum Kind {
            case mark(MeetingMark)
            case gap(ChunkID, Track, Int)
            case line(TranscriptSegment)
        }

        let ms: Int
        /// Marks, then gap lines, then lines at the same time.
        let rank: Int
        /// Input order breaks the remaining ties, so the result is stable.
        let order: Int
        let kind: Kind
    }

    /// The speech a failed chunk held: its first island's start to its last island's end, or the whole chunk.
    private static func gapSpan(_ chunk: ChunkJob) -> ClosedRange<Int> {
        guard let first = chunk.trimMap.pieces.first, let last = chunk.trimMap.pieces.last else {
            return chunk.startMs...max(chunk.startMs, chunk.endMs)
        }
        let start = MeetingTimeline.ms(fromSample: first.start)
        return start...max(start, MeetingTimeline.ms(fromSample: last.end))
    }
}
