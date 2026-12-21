import SwiftUI
import UtterCore

/// A Polish waiting for review (DESIGN 8.18, 9.11): the note as it was, the polished text, the word diff between
/// them and what the call cost. Nothing is saved until the user keeps it.
public struct NotePolishReview: Equatable, Sendable {
    public var original: String
    public var polished: String
    public var segments: [WordDiff.Segment]
    public var counts: WordDiff.Counts
    /// Wall time of the one cleanup call.
    public var seconds: Double?
    /// Prompt plus completion tokens.
    public var tokens: Int?

    public init(original: String, polished: String, segments: [WordDiff.Segment]? = nil, counts: WordDiff.Counts? = nil,
                seconds: Double? = nil, tokens: Int? = nil) {
        self.original = original
        self.polished = polished
        self.segments = segments ?? WordDiff.segments(from: original, to: polished)
        self.counts = counts ?? WordDiff.counts(from: original, to: polished)
        self.seconds = seconds
        self.tokens = tokens
    }

    /// Struck words: removed ones and the before side of replacements.
    public var removedWords: Int { counts.removed + counts.changed }
    /// Underlined words: added ones and the after side of replacements.
    public var addedWords: Int { counts.added + counts.changed }

    /// "One cleanup call, 0.9 s and 612 tokens. Your original stays until you keep the polish."
    public var costLine: String {
        var parts: [String] = []
        if let seconds { parts.append(ScratchpadText.seconds(seconds)) }
        if let tokens { parts.append(HubFormat.count(tokens, "token", "tokens")) }
        let cost = parts.isEmpty ? "One cleanup call" : "One cleanup call, " + parts.joined(separator: " and ")
        return cost + ". Your original stays until you keep the polish."
    }
}

/// How the review shows the note: the change, the polished text or the original (DESIGN 8.18).
public enum NoteReviewView: String, CaseIterable, Sendable, Hashable {
    case changes, polished, original

    public var title: String {
        switch self {
        case .changes: "Changes"
        case .polished: "Polished"
        case .original: "Original"
        }
    }
}

/// One run of a paragraph in the review.
struct NoteDiffRun: Equatable {
    enum Kind: Equatable { case same, removed, added }
    var kind: Kind
    var text: String
}

/// Turns a review into paragraphs of runs for one view. A line break inside any run starts a new paragraph, so
/// lists keep one item per line. Pure, so it is unit tested.
enum NoteDiffLayout {
    static func paragraphs(_ review: NotePolishReview, view: NoteReviewView) -> [[NoteDiffRun]] {
        var runs: [NoteDiffRun] = []
        switch view {
        case .polished: runs = [NoteDiffRun(kind: .same, text: review.polished)]
        case .original: runs = [NoteDiffRun(kind: .same, text: review.original)]
        case .changes:
            for segment in review.segments {
                switch segment.kind {
                case .same: runs.append(NoteDiffRun(kind: .same, text: segment.after))
                case .removed: runs.append(NoteDiffRun(kind: .removed, text: segment.before))
                case .added: runs.append(NoteDiffRun(kind: .added, text: segment.after))
                case .replaced:
                    runs.append(NoteDiffRun(kind: .removed, text: segment.before))
                    runs.append(NoteDiffRun(kind: .added, text: separated(segment.after, after: segment.before)))
                }
            }
        }
        return split(runs)
    }

    /// A replacement's new words follow the struck ones with one space between them.
    private static func separated(_ added: String, after removed: String) -> String {
        guard let last = removed.last, !last.isWhitespace, let first = added.first, !first.isWhitespace else { return added }
        return " " + added
    }

    private static func split(_ runs: [NoteDiffRun]) -> [[NoteDiffRun]] {
        var paragraphs: [[NoteDiffRun]] = [[]]
        for run in runs {
            let lines = run.text.split(separator: "\n", omittingEmptySubsequences: false)
            for (index, line) in lines.enumerated() {
                if index > 0 { paragraphs.append([]) }
                if !line.isEmpty { paragraphs[paragraphs.count - 1].append(NoteDiffRun(kind: run.kind, text: String(line))) }
            }
        }
        // Leading spaces of a paragraph come from the line break before it
        return paragraphs.compactMap { paragraph in
            var trimmed = paragraph
            while let first = trimmed.first, first.text.allSatisfy(\.isWhitespace) { trimmed.removeFirst() }
            if let first = trimmed.first {
                trimmed[0].text = String(first.text.drop(while: \.isWhitespace))
            }
            return trimmed.contains(where: { !$0.text.allSatisfy(\.isWhitespace) }) ? trimmed : nil
        }
    }

    /// What VoiceOver reads for a paragraph of the change: "I agree, removed: that, the sidebar…".
    static func spoken(_ paragraph: [NoteDiffRun]) -> String {
        paragraph.map { run in
            let text = run.text.trimmingCharacters(in: .whitespaces)
            switch run.kind {
            case .same: return text
            case .removed: return "removed: \(text),"
            case .added: return "added: \(text),"
            }
        }
        .joined(separator: " ")
    }
}

extension HubPalette {
    /// The History diff styles (DESIGN 2.6) at a given size: removed struck in `diffRemoved`, added medium and
    /// underlined in `diffAdded`, no washes. Spaces around a change stay plain, as in History, so a strike or an
    /// underline never joins two words.
    func noteDiff(_ paragraph: [NoteDiffRun], size: CGFloat) -> AttributedString {
        var out = AttributedString()
        for run in paragraph {
            guard run.kind != .same else {
                var piece = AttributedString(run.text)
                piece.foregroundColor = text
                out += piece
                continue
            }
            let lead = run.text.prefix(while: \.isWhitespace)
            let trail = run.text.dropFirst(lead.count).reversed().prefix(while: \.isWhitespace).count
            var piece = AttributedString(String(run.text.dropFirst(lead.count).dropLast(trail)))
            if run.kind == .removed {
                piece.foregroundColor = diffRemoved.opacity(0.9)
                piece.strikethroughStyle = Text.LineStyle(pattern: .solid, color: diffRemoved.opacity(0.8))
            } else {
                piece.foregroundColor = diffAdded
                piece.font = .system(size: size, weight: .medium)
                piece.underlineStyle = Text.LineStyle(pattern: .solid, color: diffAdded.opacity(0.55))
            }
            var before = AttributedString(String(lead))
            before.foregroundColor = text
            var after = AttributedString(String(run.text.suffix(trail)))
            after.foregroundColor = text
            out += before
            out += piece
            out += after
        }
        return out
    }
}

/// The counts legend with a style sample before each count: "abc 22 removed", "abc 9 added" (DESIGN 9.11).
struct NoteDiffLegend: View {
    @Environment(\.hubPalette) private var p
    let review: NotePolishReview

    var body: some View {
        HStack(spacing: 10) {
            item(sample: removedSample, count: review.removedWords, label: "removed")
            item(sample: addedSample, count: review.addedWords, label: "added")
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(HubFormat.words(review.removedWords)) removed, \(HubFormat.words(review.addedWords)) added")
    }

    private var removedSample: AttributedString { p.noteDiff([NoteDiffRun(kind: .removed, text: "abc")], size: 11) }
    private var addedSample: AttributedString { p.noteDiff([NoteDiffRun(kind: .added, text: "abc")], size: 11) }

    private func item(sample: AttributedString, count: Int, label: String) -> some View {
        HStack(spacing: 5) {
            Text(sample).font(HubFont.subheadlineMedium)
            Text("\(count.formatted()) \(label)").font(HubFont.subheadlineMedium).monospacedDigit().foregroundStyle(p.text3)
        }
        .fixedSize()
    }
}
