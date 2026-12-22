import Foundation

/// Holds the summary's action items to what was said (SPEC 14.12). The evidence rules follow the idea of checking
/// every item against the transcript; the code is Yapnip's own.
///
/// - The quote must be what a transcript line near the cited time says (`MeetingTextMatch.supports`, the line or a
///   neighbour, or one sentence split over two lines of the same speaker). A quote found word for word elsewhere
///   moves the citation there. An item whose quote fails is kept, unverified, without the quote. Among lines that
///   say it, the one on the proposed owner's track or under their name wins over a nearer one.
/// - Without headphones both tracks can hold the same words. A quote found on a You line while a call side line
///   within 1.5 s of it (shown, or hidden as echo) holds most of the quote's words cannot tell who said it: the call
///   side line is the evidence, and the owner is the model's when it names a person, else none.
/// - An owner needs evidence: "You" only for a commitment in the first person on the You track ("I'll", "I will",
///   "let me"), which makes You the owner whatever the model said; a name only when it is in the verified quote or
///   is the renamed speaker of a first person line. "Them" only for a first person commitment on the call side
///   nobody named, when the quote names no one and the model did not give the task to You.
/// - A due date stays only when the lines around the item say it ("within a week" stays "within a week").
public enum ActionItemChecker {
    /// Checked items in the candidates' order, one per task key (the first wins). `segments` are the meeting's
    /// lines; hidden ones are ignored, but for call side lines hidden as echo, which can stand for a You line.
    public static func check(_ candidates: [ActionCandidate], segments: [TranscriptSegment], meetingID: MeetingID)
        -> [ActionItem] {
        let lines = segments.filter { $0.hidden == nil }
            .sorted { ($0.startMs, $0.track.rawValue) < ($1.startMs, $1.track.rawValue) }
        let calls = segments.filter { $0.track == .them && ($0.hidden == nil || $0.hidden == .echo) }
        var keys = Set<String>()
        var items: [ActionItem] = []
        for candidate in candidates {
            let task = tidy(candidate.task)
            guard !task.isEmpty else { continue }
            let quote = tidy(candidate.quote ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "\"'\u{201C}\u{201D}"))
            let anchor = candidate.cite.flatMap { index(near: $0.ms, in: lines) }
            let evidence = quote.isEmpty ? nil : find(quote, near: anchor, owner: candidate.owner, in: lines)
            let copy = evidence.flatMap { lines[$0].track == .me ? callCopy(of: quote, near: lines[$0], in: calls) : nil }
            let owner = copy == nil ? checkedOwner(candidate.owner, quote: quote, evidence: evidence.map { lines[$0] })
                : person(candidate.owner)
            let around = (evidence ?? anchor).map { neighbourhood(of: $0, in: lines) } ?? []
            let due = tidy(candidate.due ?? "")
            let saidDue = !due.isEmpty && MeetingTextMatch.supports(quote: due, line: around.map { lines[$0].text }
                .joined(separator: " "))
            let key = taskKey(task: task, owner: owner)
            guard keys.insert(key).inserted else { continue }
            items.append(ActionItem(meetingID: meetingID, taskKey: key, text: task, owner: owner,
                                    due: saidDue ? due : nil,
                                    citeMs: copy?.startMs ?? (evidence ?? anchor).map { lines[$0].startMs },
                                    quote: evidence == nil ? nil : quote, verified: evidence != nil))
        }
        return items
    }

    /// A regeneration's items merged with the stored ones. An item that comes back (same task key, or nearly the
    /// same words with the same owner) keeps its ID and checkmark; one the user added or edited stays as the user
    /// left it. Stored items that did not come back are kept and marked stale, except the user's own, which are
    /// never stale. New items come first in their order, then the rest in their stored order.
    public static func merge(new: [ActionItem], old: [ActionItem]) -> [ActionItem] {
        var used = Set<UUID>()
        var merged: [ActionItem] = []
        for item in new {
            let match = old.first { !used.contains($0.id) && $0.taskKey == item.taskKey }
                ?? old.first { !used.contains($0.id) && similar($0, item) }
            guard let match else {
                merged.append(item)
                continue
            }
            used.insert(match.id)
            if match.manual {
                var kept = match
                kept.stale = false
                merged.append(kept)
            } else {
                var updated = item
                updated.id = match.id
                updated.done = match.done
                updated.stale = false
                merged.append(updated)
            }
        }
        for item in old where !used.contains(item.id) {
            var kept = item
            if !item.manual { kept.stale = true }
            merged.append(kept)
        }
        return merged
    }

    /// The normalized task and owner (`MeetingTextMatch.normalize`), so wording changes in case and punctuation
    /// keep an item's identity.
    public static func taskKey(task: String, owner: String?) -> String {
        MeetingTextMatch.normalize(task) + "|" + MeetingTextMatch.normalize(owner ?? "")
    }

    // MARK: - Evidence

    /// Lines this close to a cited time count as near it.
    private static let nearMs = 60_000
    /// A cite this far from any line start points at nothing.
    private static let snapMs = 3_000
    /// Words a quote needs before it is looked for across the whole meeting.
    private static let minimumSearchWords = 3
    /// A call side line this close to a You line can be the same words on the other track (`EchoDedupe`'s window).
    private static let copyWindowMs = 1_500

    /// The line a cited time points at: one shown at that second, else the line playing at that time, else the
    /// nearest line start within 3 s.
    private static func index(near ms: Int, in lines: [TranscriptSegment]) -> Int? {
        if let exact = lines.firstIndex(where: { $0.startMs / 1_000 == ms / 1_000 }) { return exact }
        if let playing = lines.lastIndex(where: { $0.startMs <= ms && ms < $0.endMs }) { return playing }
        let nearest = lines.indices.min { abs(lines[$0].startMs - ms) < abs(lines[$1].startMs - ms) }
        guard let nearest, abs(lines[nearest].startMs - ms) <= snapMs else { return nil }
        return nearest
    }

    /// Up to two lines on each side of `index`, within a minute of it.
    private static func neighbourhood(of index: Int, in lines: [TranscriptSegment]) -> [Int] {
        let center = lines[index].startMs
        return (max(0, index - 2)...min(lines.count - 1, index + 2)).filter { abs(lines[$0].startMs - center) <= nearMs }
    }

    /// The line that says `quote`: near the anchor by the shared quote rule, else anywhere word for word; the
    /// nearest, unless one of them is the proposed owner's.
    private static func find(_ quote: String, near anchor: Int?, owner: String?, in lines: [TranscriptSegment]) -> Int? {
        if let anchor {
            let near = neighbourhood(of: anchor, in: lines).sorted(by: { abs($0 - anchor) < abs($1 - anchor) })
                .filter { index in
                    MeetingTextMatch.supports(quote: quote, line: lines[index].text)
                        || joined(index, in: lines).map { MeetingTextMatch.supports(quote: quote, line: $0) } == true
                }
            if let found = near.first(where: { belongs(lines[$0], to: owner) }) ?? near.first { return found }
        }
        guard MeetingTextMatch.words(quote).count >= minimumSearchWords else { return nil }
        let found = lines.indices.filter { index in
            inOrder(quote, lines[index].text) || joined(index, in: lines).map { inOrder(quote, $0) } == true
        }
        let owned = found.filter { belongs(lines[$0], to: owner) }
        let pool = owned.isEmpty ? found : owned
        guard let anchor else { return pool.first }
        return pool.min { abs(lines[$0].startMs - lines[anchor].startMs) < abs(lines[$1].startMs - lines[anchor].startMs) }
    }

    /// The line is the proposed owner's: on You for the note taker, on Them for "Them", else under that name.
    private static func belongs(_ line: TranscriptSegment, to owner: String?) -> Bool {
        let normalized = MeetingTextMatch.normalize(tidy(owner ?? ""))
        guard !normalized.isEmpty else { return false }
        if noteTaker.contains(normalized) { return line.track == .me }
        if normalized == MeetingTextMatch.normalize(Track.them.label) { return line.track == .them }
        return !nobody.contains(normalized) && MeetingTextMatch.normalize(line.label) == normalized
    }

    /// A call side line within 1.5 s of the You line `line` that holds most of the quote's words: the same words
    /// on both tracks, the mic's copy of the call or the call's copy of the user. The nearest such line.
    private static func callCopy(of quote: String, near line: TranscriptSegment,
                                 in calls: [TranscriptSegment]) -> TranscriptSegment? {
        let words = MeetingTextMatch.words(quote)
        guard !words.isEmpty else { return nil }
        let copies = calls.filter { call in
            guard call.startMs <= max(line.startMs, line.endMs) + copyWindowMs,
                  max(call.startMs, call.endMs) >= line.startMs - copyWindowMs else { return false }
            var left: [String: Int] = [:]
            for word in MeetingTextMatch.words(call.text) { left[word, default: 0] += 1 }
            var held = 0
            for word in words where left[word, default: 0] > 0 {
                left[word, default: 0] -= 1
                held += 1
            }
            return 2 * held > words.count
        }
        return copies.min { abs($0.startMs - line.startMs) < abs($1.startMs - line.startMs) }
    }

    /// A line and the next one, when the same speaker says both (Whisper splits sentences across lines).
    private static func joined(_ index: Int, in lines: [TranscriptSegment]) -> String? {
        guard index + 1 < lines.count, lines[index + 1].track == lines[index].track,
              lines[index + 1].label == lines[index].label else { return nil }
        return lines[index].text + " " + lines[index + 1].text
    }

    /// The quote's words appear in this order in the line.
    private static func inOrder(_ quote: String, _ line: String) -> Bool {
        let quoted = MeetingTextMatch.normalize(quote)
        return !quoted.isEmpty && (" " + MeetingTextMatch.normalize(line) + " ").contains(" " + quoted + " ")
    }

    // MARK: - Owners

    /// Owners that name nobody in particular.
    private static let nobody: Set<String> = [
        "them", "they", "someone", "somebody", "anyone", "everyone", "everybody", "all", "team", "the team", "we", "us",
        "unknown", "unassigned", "tbd", "n a", "na", "none", "null", "nobody", "other", "others", "speaker", "unclear",
    ]
    /// Owners that mean the note taker.
    private static let noteTaker: Set<String> = ["you", "me", "i", "myself", "note taker", "the note taker", "user"]

    /// The proposed owner when it names a person: not the note taker, Them or nobody in particular.
    private static func person(_ proposed: String?) -> String? {
        let owner = tidy(proposed ?? "")
        let normalized = MeetingTextMatch.normalize(owner)
        guard !normalized.isEmpty, !nobody.contains(normalized), !noteTaker.contains(normalized),
              normalized != MeetingTextMatch.normalize(Track.them.label) else { return nil }
        return owner
    }

    private static func checkedOwner(_ proposed: String?, quote: String, evidence: TranscriptSegment?) -> String? {
        let words = MeetingTextMatch.words(quote)
        let owner = tidy(proposed ?? "")
        let normalized = MeetingTextMatch.normalize(owner)
        var unnamed: String?
        if let evidence, isCommitment(words) {
            if evidence.track == .me { return Track.me.label }
            // A first person line under a name the user gave the speaker.
            if evidence.speaker != nil, evidence.label.lowercased() != Track.them.label.lowercased() {
                return evidence.label
            }
            // Someone on the call side took it on ("I can book the hall"), unless the model heard it as a task of
            // the note taker's.
            if !noteTaker.contains(normalized) { unnamed = Track.them.label }
        }
        guard let evidence, !normalized.isEmpty, !nobody.contains(normalized), !noteTaker.contains(normalized),
              normalized != MeetingTextMatch.normalize(Track.them.label) else { return unnamed }
        // A name: its first word in the quote, or the speaker of the quoted line.
        let first = MeetingTextMatch.words(owner).first ?? normalized
        if words.contains(first) { return owner }
        if evidence.speaker != nil, MeetingTextMatch.normalize(evidence.label) == normalized { return owner }
        return unnamed
    }

    /// A commitment in the first person: "I'll", "I will", "I can", "I'm going to", "let me", "leave it with me".
    private static func isCommitment(_ words: [String]) -> Bool {
        let modal: Set<String> = ["will", "can", "shall", "must", "need", "have", "promise", "owe"]
        let progressive: Set<String> = ["going", "gonna", "on", "taking", "doing", "handling", "happy"]
        if words.contains("i'll") { return true }
        for (word, next) in zip(words, words.dropFirst()) {
            if word == "i", modal.contains(next) { return true }
            if word == "i'm", progressive.contains(next) { return true }
            if word == "let", next == "me" { return true }
            if word == "with" || word == "on", next == "me" { return true }
        }
        return false
    }

    // MARK: - Text

    /// One line, single spaces, no list marker or trailing period.
    private static func tidy(_ text: String) -> String {
        var line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        for marker in ["- [ ] ", "- [x] ", "- ", "* ", "\u{2022} "] where line.hasPrefix(marker) {
            line.removeFirst(marker.count)
        }
        while line.hasSuffix(".") { line.removeLast() }
        return line.trimmingCharacters(in: .whitespaces)
    }

    /// Nearly the same task for the same owner: three quarters of the longer task's words in common.
    private static func similar(_ a: ActionItem, _ b: ActionItem) -> Bool {
        guard MeetingTextMatch.normalize(a.owner ?? "") == MeetingTextMatch.normalize(b.owner ?? "") else { return false }
        let wordsA = MeetingTextMatch.words(a.text)
        let wordsB = MeetingTextMatch.words(b.text)
        guard !wordsA.isEmpty, !wordsB.isEmpty else { return false }
        var left: [String: Int] = [:]
        for word in wordsA { left[word, default: 0] += 1 }
        var common = 0
        for word in wordsB where left[word, default: 0] > 0 {
            left[word, default: 0] -= 1
            common += 1
        }
        return 4 * common >= 3 * max(wordsA.count, wordsB.count)
    }
}
