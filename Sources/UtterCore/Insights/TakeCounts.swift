import Foundation

/// Word counts of one dictation take, measured from its Whisper text against its final text when the row is
/// written (SPEC 9.9), and stored in their own columns so Insights keep them after text retention drops the text.
public struct TakeCounts: Sendable, Equatable, Codable {
    public var rawWords: Int
    public var finalWords: Int
    public var removedWords: Int
    public var changedWords: Int
    public var addedWords: Int
    /// Removed or replaced words that were fillers (`WordDiff.Counts.fillers`).
    public var fillerWords: Int

    /// Words cleanup or the rules pass changed: removed + changed + added.
    public var correctedWords: Int { removedWords + changedWords + addedWords }

    public init(rawWords: Int, finalWords: Int, removedWords: Int = 0, changedWords: Int = 0, addedWords: Int = 0,
                fillerWords: Int = 0) {
        self.rawWords = rawWords
        self.finalWords = finalWords
        self.removedWords = removedWords
        self.changedWords = changedWords
        self.addedWords = addedWords
        self.fillerWords = fillerWords
    }

    public static func measure(raw: String, final: String) -> TakeCounts {
        let diff = WordDiff.counts(from: raw, to: final)
        return TakeCounts(rawWords: diff.beforeWords, finalWords: diff.afterWords, removedWords: diff.removed,
                          changedWords: diff.changed, addedWords: diff.added, fillerWords: diff.fillers)
    }

    /// Dictation takes with both texts. A snippet expansion is not an edit of what was said: a whole-take snippet
    /// counts its words but no corrections, and the words mid-sentence expansions differ from their triggers by
    /// (`snippetWords`) come out of the corrections. Command Mode and rows without text give nil.
    public static func measure(_ record: HistoryRecord) -> TakeCounts? {
        guard record.mode == .dictation, let raw = record.rawText, let final = record.finalText,
              TextTools.hasAlphanumeric(raw), TextTools.hasAlphanumeric(final) else { return nil }
        if record.skipReason == .wholeTakeSnippet {
            return TakeCounts(rawWords: TextTools.tokens(raw).count, finalWords: TextTools.tokens(final).count)
        }
        var counts = measure(raw: raw, final: final)
        counts.leaveOut(record.snippetWords ?? 0)
        return counts
    }

    /// Takes `words` out of the added, then the changed, then the removed words (an expansion mostly adds words,
    /// and the fillers sit in the removed ones), never below zero.
    mutating func leaveOut(_ words: Int) {
        var left = words
        let order: [WritableKeyPath<TakeCounts, Int>] = [\.addedWords, \.changedWords, \.removedWords]
        for path in order where left > 0 {
            let taken = min(left, self[keyPath: path])
            self[keyPath: path] -= taken
            left -= taken
        }
        fillerWords = min(fillerWords, removedWords + changedWords)
    }

    /// Words per minute of speaking: spoken words over voiced minutes; nil for a take under `minimumSeconds` of
    /// audio or with no voiced time.
    public static func pace(words: Int, voicedSeconds: Double, audioSeconds: Double,
                            minimumSeconds: Double = Insights.minimumPaceSeconds) -> Double? {
        guard audioSeconds >= minimumSeconds, voicedSeconds > 0, words > 0 else { return nil }
        return Double(words) * 60 / voicedSeconds
    }
}

extension HistoryRecord {
    /// Words of the final text, counted as the `words` column counts them, and kept after the text was dropped;
    /// nil for a take that never had one.
    public var finalWordCount: Int? { finalText.map(TextTools.wordCount) ?? droppedTextWords }

    /// True while any field holds dictated or selected text (the fields `dropText()` clears).
    var holdsText: Bool {
        [whisperPrompt, rawText, rulesText, llmOutput, finalText, selectionOriginal]
            .contains { !($0 ?? "").isEmpty } || chunkTexts.contains { !$0.isEmpty }
    }
}
