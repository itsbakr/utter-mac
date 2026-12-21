import Foundation

/// The lines of one chunk's Whisper answer in meeting time, before the transcriber's guards (SPEC 14.9).
///
/// A chunk uploads only its islands, back to back (`TrimMap`), so the trim removes the other side's turns and one
/// track's turns run together in the upload. Whisper may then answer one segment across several turns, and its
/// segments run back to back, so a segment's start often sits in the tail of the speech before it or in the padding
/// the trim keeps, which `TrimMap.meetingMs(uploadSeconds:)` maps to the end of the piece before.
///
/// With word times each word goes to the island that holds its start: the island's voiced audio, or for a word that
/// starts in an island's padding or in a removed gap, the nearest island within `nearIslandSeconds`, else the next
/// one; a word that runs well into a later island's voice goes there (`reachSeconds`). A segment is split where two
/// consecutive words sit in islands at least `splitGapMs` of meeting time apart. Each line starts at its first word
/// (at the island's first voice when Whisper timed that word before the island) and ends at its last, and its text
/// is the segment's own text cut before the word that starts it, so Whisper's punctuation and casing stay. Without
/// word times (an older answer, words that could not be read or matched to the text) each segment stays one line,
/// and a start that lands in the island before its speech moves to where its speech begins.
enum ChunkLines {
    /// One line: Whisper's text, its meeting time and the voiced audio under it, for `HallucinationGuard`.
    struct Line: Sendable, Equatable {
        var text: String
        var startMs: Int
        var endMs: Int
        var voicedSeconds: Double
    }

    /// Two consecutive words of one segment start a new line when the islands holding them are at least this far
    /// apart: the meeting time the upload left out between them (SPEC 14.9). The trim cuts out pauses of 1.2 s or
    /// more between padded islands, so any cut pause, long enough for the other side to say a few words, splits a
    /// line; a map that keeps shorter pauses splits only from 1 s. On the synthetic two-voice meeting every value
    /// from 0.6 s up to its shortest cut between two turns of one track (2.9 s) gave each turn its own line.
    static let splitGapMs = 1_000

    /// A word that starts in an island's padding or in a removed gap belongs to the nearest island's voiced audio
    /// when it is this close (word starts fell within about 0.1 s of their island on Groq), else to the next island.
    static let nearIslandSeconds = 0.25

    /// A word that starts before a later island's voiced audio and ends at least this far into it belongs to that
    /// island. Across a cut Whisper may time one of the two words next to it over the silence the upload keeps there.
    /// On the synthetic two-voice meeting turbo stretched the first word after each cut back to where the word before
    /// it ended, in the turn before, and those words reached 0.16 s to 0.76 s into their own island; v3 stretched the
    /// last word before a cut on to the next word's start, at most 0.04 s into the next island.
    static let reachSeconds = 0.1

    /// Without word times: a segment with less voiced audio than this in the island where it starts, that reaches a
    /// later island with voice, starts there. Whisper's segments run back to back, so the first part is the tail of
    /// the speech before it.
    static let tailSeconds = 0.5

    /// The lines of `segments` (taken in time order), split by `words` when they match the segments' text.
    /// `frames` is the meeting VAD over the upload.
    static func lines(segments: [WhisperSegment], words: [WhisperWord]?, trimMap: TrimMap, frames: [VADFrame],
                      splitGapMs: Int = splitGapMs) -> [Line] {
        let ordered = segments.enumerated()
            .sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }.map(\.element)
        let islands = Island.all(trimMap, frames: frames)
        guard !islands.isEmpty else {
            return ordered.map { segment in
                let startMs = trimMap.meetingMs(uploadSeconds: segment.start)
                return Line(text: trimmed(segment.text), startMs: startMs,
                            endMs: max(startMs, trimMap.meetingMs(uploadSeconds: segment.end)),
                            voicedSeconds: voicedSeconds(frames, from: segment.start, to: segment.end))
            }
        }
        let texts = ordered.map { Array($0.text) }
        let words = words ?? []
        var placed = [[Placed]](repeating: [], count: ordered.count)
        for (word, position) in zip(words, WordAligner.align(words, to: texts)) {
            guard let position else { continue }
            placed[position.segment].append(Placed(word: word, offset: position.offset,
                                                   keyLength: WordAligner.key(word.text).count))
        }
        let layout = Layout(islands: islands, frames: frames, trimMap: trimMap)
        var lines: [Line] = []
        for (index, segment) in ordered.enumerated() {
            if WordAligner.covers(placed[index], text: texts[index]) {
                lines += layout.split(segment, text: texts[index], words: placed[index], splitGapMs: splitGapMs)
            } else {
                lines.append(layout.snapped(segment))
            }
        }
        return lines
    }

    // MARK: - Islands

    /// One piece of the trim map as the upload holds it, in upload seconds.
    fileprivate struct Island {
        let piece: TrimMap.Piece
        /// Its span in the upload, padding included.
        let start: Double
        let end: Double
        /// From its first voiced frame to the end of its last; the whole span when the VAD heard no voice in it.
        let voicedStart: Double
        let voicedEnd: Double
        /// Meeting milliseconds the upload left out between the island before and this one.
        let cutBeforeMs: Int

        /// An upload time in meeting milliseconds, held inside this island.
        func meetingMs(_ uploadSeconds: Double) -> Int {
            let clamped = min(max(uploadSeconds, start), end)
            let sample = Double(piece.start) + (clamped - start) * Double(MeetingTimeline.sampleRate)
            return Int((sample / Double(MeetingTimeline.samplesPerMs)).rounded())
        }

        static func all(_ map: TrimMap, frames: [VADFrame]) -> [Island] {
            let rate = Double(MeetingTimeline.sampleRate)
            let frameSamples = VoiceActivityDetector.frameSamples
            var islands: [Island] = []
            var cursor = 0
            for (index, piece) in map.pieces.enumerated() {
                let start = Double(cursor) / rate
                let end = Double(cursor + piece.count) / rate
                let first = min(frames.count, cursor / frameSamples)
                let last = min(frames.count, (cursor + piece.count + frameSamples - 1) / frameSamples)
                let voiced = frames[first..<last].indices.filter { frames[$0].voiced }
                let voicedStart = voiced.first.map { max(start, Double($0 * frameSamples) / rate) } ?? start
                let voicedEnd = voiced.last.map { min(end, Double(($0 + 1) * frameSamples) / rate) } ?? end
                let cut = index == 0
                    ? 0 : MeetingTimeline.ms(fromSample: max(0, piece.start - map.pieces[index - 1].end))
                islands.append(Island(piece: piece, start: start, end: end, voicedStart: voicedStart,
                                      voicedEnd: voicedEnd, cutBeforeMs: cut))
                cursor += piece.count + map.gapSamples
            }
            return islands
        }
    }

    /// A word matched to its segment's text: where its first letter or digit is, and how many it has.
    fileprivate struct Placed {
        let word: WhisperWord
        let offset: Int
        let keyLength: Int
    }

    /// The islands of one chunk and the VAD over its upload.
    private struct Layout {
        let islands: [Island]
        let frames: [VADFrame]
        let trimMap: TrimMap

        /// The island holding an upload time: the one whose voiced audio holds it; from padding or a removed gap,
        /// the nearest within `nearIslandSeconds` (the later one on a tie), else the next one, else the last.
        func island(holding time: Double) -> Int {
            if let inside = islands.firstIndex(where: { time >= $0.voicedStart && time <= $0.voicedEnd }) {
                return inside
            }
            let before = islands.lastIndex { $0.voicedEnd < time }
            let after = islands.firstIndex { $0.voicedStart > time }
            switch (before, after) {
            case let (before?, after?):
                let toBefore = time - islands[before].voicedEnd
                let toAfter = islands[after].voicedStart - time
                if toAfter <= nearIslandSeconds, toAfter <= toBefore { return after }
                return toBefore <= nearIslandSeconds ? before : after
            case let (before?, nil): return before
            case let (nil, after?): return after
            case (nil, nil): return 0
            }
        }

        /// The island a word belongs to: the one holding its start, or a later island whose voiced audio the word runs
        /// at least `reachSeconds` into.
        func island(of word: WhisperWord) -> Int {
            let home = island(holding: word.start)
            return islands.indices.last { $0 > home && word.end >= islands[$0].voicedStart + reachSeconds } ?? home
        }

        /// Meeting time the upload left out between two islands, `from` before `to`.
        func cutMs(from: Int, to: Int) -> Int {
            guard to > from else { return 0 }
            return islands[(from + 1)...to].reduce(0) { $0 + $1.cutBeforeMs }
        }

        /// One segment's lines from its words: a new line wherever two words sit in islands `splitGapMs` apart.
        func split(_ segment: WhisperSegment, text: [Character], words: [Placed], splitGapMs: Int) -> [Line] {
            var holders = words.map { island(of: $0.word) }
            // Words go forward: one that Whisper timed before the word ahead of it stays in that word's island.
            for index in holders.indices.dropFirst() { holders[index] = max(holders[index], holders[index - 1]) }
            var firsts = [0]
            var cuts = [0]
            for index in words.indices.dropFirst() where holders[index] != holders[index - 1]
                && cutMs(from: holders[index - 1], to: holders[index]) >= splitGapMs {
                // The text is cut where the word's token begins, so punctuation before it goes with it.
                var cut = words[index].offset
                while cut > 0, !text[cut - 1].isWhitespace { cut -= 1 }
                guard let last = cuts.last, cut > last else { continue }
                firsts.append(index)
                cuts.append(cut)
            }
            cuts.append(text.count)
            return firsts.indices.map { part in
                let first = firsts[part]
                let last = part + 1 < firsts.count ? firsts[part + 1] - 1 : words.count - 1
                let firstIsland = islands[holders[first]]
                let lastIsland = islands[holders[last]]
                // A word timed before its island (in a removed gap, or stretched back into the turn before) starts
                // where the island's voice does.
                let start = words[first].word.start
                let startMs = firstIsland.meetingMs(start < firstIsland.start ? firstIsland.voicedStart : start)
                let endMs = max(startMs, lastIsland.meetingMs(words[last].word.end))
                // The voiced audio under the line: its islands, cut to the segment at the segment's own ends. Where
                // the two do not meet (a segment Whisper timed past its words' island), the segment's span, as before.
                var lower = firstIsland.start
                var upper = lastIsland.end
                if part == 0 { lower = max(lower, segment.start) }
                if part == firsts.count - 1 { upper = min(upper, segment.end) }
                if upper <= lower { (lower, upper) = (segment.start, segment.end) }
                return Line(text: trimmed(String(text[cuts[part]..<cuts[part + 1]])), startMs: startMs, endMs: endMs,
                            voicedSeconds: voicedSeconds(frames, from: lower, to: upper))
            }
        }

        /// A segment without word times, as one line. Its start moves forward to the first voiced frame at or after it
        /// in its island, and never lands in the island before its speech: from a removed gap or padding it goes to
        /// the next island's first voiced frame, and from the tail of the speech before (less than `tailSeconds`
        /// voiced in its island) to the first voiced frame of a later island the segment reaches.
        func snapped(_ segment: WhisperSegment) -> Line {
            let start = segment.start
            let end = max(segment.start, segment.end)
            let home = island(holding: start)
            var holder = home
            var time: Double
            if start < islands[home].start {
                time = firstVoiced(from: islands[home].start, to: min(end, islands[home].end)) ?? islands[home].start
            } else {
                time = firstVoiced(from: start, to: min(end, islands[home].end)) ?? start
                if voicedSeconds(frames, from: start, to: min(end, islands[home].end)) < tailSeconds {
                    for later in islands.indices.dropFirst(home + 1) where islands[later].start < end {
                        guard let onset = firstVoiced(from: islands[later].start, to: min(end, islands[later].end))
                        else { continue }
                        holder = later
                        time = onset
                        break
                    }
                }
            }
            let startMs = islands[holder].meetingMs(time)
            return Line(text: trimmed(segment.text), startMs: startMs,
                        endMs: max(startMs, trimMap.meetingMs(uploadSeconds: end)),
                        voicedSeconds: voicedSeconds(frames, from: start, to: end))
        }

        /// The upload time of the first voiced frame in `from..<to`, no earlier than `from`.
        private func firstVoiced(from: Double, to: Double) -> Double? {
            let range = ChunkLines.frames(from: from, to: to, count: frames.count)
            guard let first = range.first(where: { frames[$0].voiced }) else { return nil }
            return max(from, Double(first) * VoiceActivityDetector.frameDuration)
        }
    }

    // MARK: - Helpers

    /// Seconds of voiced frames in `from..<to` of the upload.
    static func voicedSeconds(_ frames: [VADFrame], from start: Double, to end: Double) -> Double {
        Double(Self.frames(from: start, to: end, count: frames.count).lazy.filter { frames[$0].voiced }.count)
            * VoiceActivityDetector.frameDuration
    }

    /// The frames that cover `from..<to` of the upload.
    private static func frames(from start: Double, to end: Double, count: Int) -> Range<Int> {
        let duration = VoiceActivityDetector.frameDuration
        let first = max(0, Int((start / duration).rounded(.down)))
        let last = min(count, Int((end / duration).rounded(.up)))
        return first < last ? first..<last : 0..<0
    }

    private static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// Matches Whisper's words to its segments' text on letters and digits alone, so a word may come with or without
/// its spacing and punctuation. Words are taken in order; a word that is not where the text has got to is looked for
/// a little further on, at the start of a token, and kept only when the word after it follows there too (or it is
/// long enough not to match by chance), so one odd word never shifts the rest.
enum WordAligner {
    /// Where a word begins: its segment, and the Character offset of its first letter or digit in that segment's text.
    struct Position: Equatable {
        let segment: Int
        let offset: Int
    }

    /// How far ahead, in letters and digits, a word that is not where the text has got to is looked for.
    static let lookahead = 80
    /// A word this long, found further on, is kept without the next word to confirm it.
    static let sureLength = 4

    /// Each word's position in `texts`, nil for a word with no letters or digits or one the text does not hold.
    static func align(_ words: [WhisperWord], to texts: [[Character]]) -> [Position?] {
        var stream: [(character: Character, segment: Int, offset: Int, tokenStart: Bool)] = []
        for (segment, text) in texts.enumerated() {
            var tokenHasKey = false
            for (offset, character) in text.enumerated() {
                if character.isWhitespace {
                    tokenHasKey = false
                    continue
                }
                for (index, keyed) in key(character).enumerated() {
                    stream.append((keyed, segment, offset, index == 0 && !tokenHasKey))
                }
                if !key(character).isEmpty { tokenHasKey = true }
            }
        }
        func matches(_ key: [Character], at position: Int) -> Bool {
            guard position >= 0, position + key.count <= stream.count else { return false }
            return key.indices.allSatisfy { stream[position + $0].character == key[$0] }
        }
        let keys = words.map { key($0.text) }
        var cursor = 0
        var positions: [Position?] = []
        for (index, key) in keys.enumerated() {
            guard !key.isEmpty else {
                positions.append(nil)
                continue
            }
            var found: Int?
            if matches(key, at: cursor) {
                found = cursor
            } else {
                let next = keys[(index + 1)...].first { !$0.isEmpty }
                var probe = cursor + 1
                while probe <= cursor + lookahead, probe + key.count <= stream.count {
                    if stream[probe].tokenStart, matches(key, at: probe),
                       key.count >= sureLength || next.map({ matches($0, at: probe + key.count) }) ?? true {
                        found = probe
                        break
                    }
                    probe += 1
                }
            }
            guard let found else {
                positions.append(nil)
                continue
            }
            positions.append(Position(segment: stream[found].segment, offset: stream[found].offset))
            cursor = found + key.count
        }
        return positions
    }

    /// True when the matched words hold at least half of the text's letters and digits: enough to cut it by them.
    fileprivate static func covers(_ words: [ChunkLines.Placed], text: [Character]) -> Bool {
        let total = text.reduce(0) { $0 + key($1).count }
        guard total > 0, !words.isEmpty else { return false }
        return 2 * words.reduce(0) { $0 + $1.keyLength } >= total
    }

    /// Letters and digits, lowercased: what a word and the text are matched on.
    static func key(_ text: String) -> [Character] { text.flatMap(key) }

    private static func key(_ character: Character) -> [Character] {
        character.isLetter || character.isNumber ? Array(String(character).lowercased()) : []
    }
}
