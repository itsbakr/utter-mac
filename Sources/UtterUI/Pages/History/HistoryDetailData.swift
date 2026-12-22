import Foundation
import UtterCore

/// The whole take as one inline diff (DESIGN 2.6, 10.3): what was said against what went in, as paragraphs of
/// runs. Removed words are struck, added words underlined, and a replacement whose new spelling is a dictionary
/// word is a dictionary fix.
public struct HistoryDiff: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case same, removed, added, dictionary }

    public struct Run: Sendable, Equatable {
        public var text: String
        public var kind: Kind

        public init(_ text: String, _ kind: Kind) {
            self.text = text
            self.kind = kind
        }
    }

    public var paragraphs: [[Run]]
    /// Words drawn struck (dictionary fixes not included).
    public var removed: Int
    /// Words drawn underlined (dictionary fixes not included).
    public var added: Int
    /// Replacements that wrote a dictionary word.
    public var dictionary: Int
    /// Words of the text drawn, for the pane's reading length.
    public var words: Int

    public init(paragraphs: [[Run]] = [], removed: Int = 0, added: Int = 0, dictionary: Int = 0, words: Int = 0) {
        self.paragraphs = paragraphs
        self.removed = removed
        self.added = added
        self.dictionary = dictionary
        self.words = words
    }

    public var hasChanges: Bool { removed + added + dictionary > 0 }

    /// The diff of `before` (what was said) against `after` (what went in). `dictionaryTerms` come from
    /// `dictionaryKeys`; a replacement that writes one of them is a dictionary fix.
    public static func make(before: String, after: String, dictionaryTerms: Set<String> = []) -> HistoryDiff {
        var builder = Builder()
        var diff = HistoryDiff()
        for segment in WordDiff.segments(from: before, to: after) {
            switch segment.kind {
            case .same:
                builder.add(segment.after, .same, breaks: true)
            case .removed:
                diff.removed += words(segment.before)
                builder.add(segment.before, .removed, breaks: false)
            case .added:
                diff.added += words(segment.after)
                builder.add(segment.after, .added, breaks: true)
            case .replaced:
                if dictionaryTerms.contains(normalized(segment.after)) {
                    diff.dictionary += 1
                    builder.add(segment.before, .removed, breaks: false)
                    builder.add(segment.after, .dictionary, breaks: true)
                } else {
                    diff.removed += words(segment.before)
                    diff.added += words(segment.after)
                    builder.add(segment.before, .removed, breaks: false)
                    builder.add(segment.after, .added, breaks: true)
                }
            }
        }
        diff.paragraphs = builder.paragraphs.filter { !$0.isEmpty }
        diff.words = words(after)
        return diff
    }

    /// One text with no changes, in paragraphs.
    public static func plain(_ text: String) -> HistoryDiff {
        var builder = Builder()
        builder.add(text, .same, breaks: true)
        return HistoryDiff(paragraphs: builder.paragraphs.filter { !$0.isEmpty }, words: words(text))
    }

    static func words(_ text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).filter { $0.contains { $0.isLetter || $0.isNumber } }.count
    }

    /// Dictionary words in the form `make` compares them in.
    public static func dictionaryKeys(_ terms: some Sequence<String>) -> Set<String> {
        Set(terms.map(normalized).filter { !$0.isEmpty })
    }

    /// Lowercased letters and digits with single spaces: "Postgres," and "postgres" are the same word.
    static func normalized(_ text: String) -> String {
        text.lowercased()
            .split(whereSeparator: { !($0.isLetter || $0.isNumber) })
            .joined(separator: " ")
    }

    /// Collects runs into paragraphs. Whitespace between runs is a plain space (never struck or underlined); a
    /// line break in the text that went in starts a new paragraph.
    struct Builder {
        var paragraphs: [[Run]] = [[]]

        mutating func add(_ text: String, _ kind: Kind, breaks: Bool) {
            let lines = breaks ? text.components(separatedBy: .newlines) : [text]
            for (index, line) in lines.enumerated() {
                if index > 0, !(paragraphs.last?.isEmpty ?? true) { paragraphs.append([]) }
                let words = line.split(whereSeparator: \.isWhitespace)
                guard !words.isEmpty else { continue }
                if let last = paragraphs[paragraphs.count - 1].last, !last.text.hasSuffix(" ") {
                    append(Run(" ", .same))
                }
                append(Run(words.joined(separator: " "), kind))
            }
        }

        private mutating func append(_ run: Run) {
            let i = paragraphs.count - 1
            if let last = paragraphs[i].last, last.kind == run.kind {
                paragraphs[i][paragraphs[i].count - 1].text += run.text
            } else {
                paragraphs[i].append(run)
            }
        }
    }
}

/// One stage of the waterfall (DESIGN 9.6), positioned from key up.
public struct HistoryStage: Identifiable, Sendable, Equatable {
    public enum Kind: String, CaseIterable, Sendable {
        case finalize, encode, whisper, rules, cleanup, guardCheck, insert

        public var title: String {
            switch self {
            case .finalize: "Finalize"
            case .encode: "Encode"
            case .whisper: "Whisper"
            case .rules: "Rules"
            case .cleanup: "Cleanup"
            case .guardCheck: "Guard"
            case .insert: "Insert"
            }
        }
    }

    public var kind: Kind
    /// Milliseconds after key up when the stage began.
    public var start: Double
    /// nil when the stage did not run.
    public var ms: Double?
    /// "last of 3 chunks", "qwen3 · 892 → 169 tokens", or why a stage was skipped.
    public var note: String?

    public var id: Kind { kind }

    public init(_ kind: Kind, start: Double, ms: Double?, note: String? = nil) {
        self.kind = kind
        self.start = start
        self.ms = ms
        self.note = note
    }
}

/// A labelled figure of the detail.
public struct HistoryFact: Sendable, Equatable, Identifiable {
    public var label: String
    public var value: String

    public var id: String { label }

    public init(_ label: String, _ value: String) {
        self.label = label
        self.value = value
    }
}

/// A heard-as spelling and the word it should be, to prefill Teach Yapnip.
public struct TeachPair: Sendable, Equatable {
    public var heard: String
    public var term: String

    public init(heard: String, term: String) {
        self.heard = heard
        self.term = term
    }
}

/// The status chip of the detail header: always a symbol and a word (DESIGN 12).
public struct HistoryStatusChip: Sendable, Equatable {
    public var text: String
    public var symbol: String
    public var tone: ChipTone
}

/// Everything the detail pane shows for one take, from its stored record.
public struct HistoryDetailData: Identifiable, Sendable, Equatable {
    public var id: TakeID
    public var appName: String
    public var bundleID: String?
    public var status: TakeStatus
    public var mode: DictationMode
    public var style: AppStyle
    public var createdAt: Date
    /// "Today at 1:09 PM · Dev and AI".
    public var contextLine: String
    public var chip: HistoryStatusChip
    public var audioSeconds: Double
    public var words: Int
    /// Speaking pace, nil under 10 s (DESIGN 13) and for Command Mode.
    public var wordsPerMinute: Double?
    public var totalMs: Double?
    public var hasAudio: Bool
    /// What went in (Command Mode: the result).
    public var finalText: String?
    /// What Whisper heard.
    public var spokenText: String?
    /// What was said against what went in; Command Mode compares the selection with the result.
    public var diff: HistoryDiff
    /// A line under the text that explains a skip, a fallback or a failure.
    public var note: String?
    /// "Cleanup skipped: short and clean", shown in the legend slot when nothing changed.
    public var skippedLabel: String?
    public var stages: [HistoryStage]
    /// The longest end of the stages and the recorded total: the waterfall's scale.
    public var stagesScaleMs: Double
    /// The take's text was removed by the history setting; its counts remain.
    public var textRemoved: Bool
    public var teachPair: TeachPair?
    /// What left the Mac for this take (SPEC 10.3 transparency): labelled figures and the Whisper prompt.
    public var sent: [HistoryFact]
    public var whisperPrompt: String?

    public var canInsert: Bool { !(finalText ?? "").isEmpty }
    public var canCleanAgain: Bool { !(spokenText ?? "").isEmpty && mode == .dictation }
    public var hasText: Bool { !(finalText ?? "").isEmpty || !(spokenText ?? "").isEmpty }

    /// `words` is the list row's count when known, so the list and the detail agree; `rawWords` its stored spoken
    /// words, for the pace of a take whose text is gone. `dictionaryTerms` come from `HistoryDiff.dictionaryKeys`;
    /// `today` names "Today" and "Yesterday".
    public init(record r: HistoryRecord, words: Int? = nil, rawWords: Int? = nil, hasAudio: Bool,
                dictionaryTerms: Set<String> = [], today: LocalDay, calendar: Calendar = .current) {
        id = r.id
        appName = HistoryText.appName(bundleID: r.appBundleID, name: r.appName)
        bundleID = r.appBundleID
        status = r.status
        mode = r.mode
        style = r.style
        createdAt = r.createdAt
        audioSeconds = r.audioSeconds
        totalMs = r.timings.totalMs
        self.hasAudio = hasAudio
        let final = r.finalText.flatMap { $0.isEmpty ? nil : $0 }
        let spoken = r.rawText.flatMap { $0.isEmpty ? nil : $0 } ?? r.rulesText.flatMap { $0.isEmpty ? nil : $0 }
        finalText = final
        spokenText = spoken
        self.words = words ?? final.map(HistoryDiff.words) ?? r.droppedTextWords ?? 0
        // Pace is of spoken words, as Insights count it; a Command Mode take's words are its result's.
        let spokenWords = TakeCounts.measure(r)?.rawWords ?? rawWords ?? self.words
        wordsPerMinute = r.mode == .dictation
            ? TakeCounts.pace(words: spokenWords, voicedSeconds: r.voicedSeconds, audioSeconds: r.audioSeconds) : nil
        textRemoved = final == nil && spoken == nil && (r.status == .inserted || r.status == .copied)

        let day = LocalDay(r.createdAt, calendar: calendar)
        var context = ["\(HistoryList.shortDayLabel(day, today: today, calendar: calendar)) at \(HubFormat.time(r.createdAt))"]
        if let host = AppCategory.host(bundleID: r.appBundleID, domain: r.domain) { context.append(host) }
        context.append(r.mode == .command ? "Command Mode" : r.style.historyName)
        if let detail = Self.insertionDetail(r.insertion) { context.append(detail) }
        contextLine = context.joined(separator: " · ")
        chip = Self.chip(r)

        let before = r.mode == .command ? r.selectionOriginal.flatMap { $0.isEmpty ? nil : $0 } : spoken
        if let before, let final {
            diff = HistoryDiff.make(before: before, after: final, dictionaryTerms: dictionaryTerms)
        } else if let text = final ?? spoken {
            diff = HistoryDiff.plain(text)
        } else {
            diff = HistoryDiff()
        }
        skippedLabel = r.skipReason.map { "Cleanup skipped: \(HistoryText.skipped($0))" }
        note = Self.note(r, hasAudio: hasAudio)
        (stages, stagesScaleMs) = Self.stages(r)
        teachPair = r.mode == .dictation && before != nil && final != nil
            ? Self.teachPair(before: before ?? "", after: final ?? "", dictionaryTerms: dictionaryTerms) : nil
        sent = Self.sent(r)
        whisperPrompt = r.whisperPrompt.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Uploaded audio, requests, models and tokens, in plain words.
    static func sent(_ r: HistoryRecord) -> [HistoryFact] {
        var facts: [HistoryFact] = []
        if r.uploadedSeconds > 0 {
            facts.append(HistoryFact("Audio uploaded", HubFormat.span(seconds: r.uploadedSeconds)))
        }
        if r.timings.whisperRequests > 0 {
            facts.append(HistoryFact("Transcription requests", r.timings.whisperRequests.formatted()))
        }
        if let model = r.whisperModel {
            facts.append(HistoryFact("Speech model", model == .turbo ? "Whisper Large v3 Turbo" : "Whisper Large v3"))
        }
        if let model = r.cleanupModel, r.usage != nil { facts.append(HistoryFact("Cleanup model", model)) }
        if let usage = r.usage {
            facts.append(HistoryFact("Cleanup tokens",
                                     "\(usage.promptTokens.formatted()) in, \(usage.completionTokens.formatted()) out"))
        }
        if r.dictionaryUses > 0 { facts.append(HistoryFact("Dictionary words applied", r.dictionaryUses.formatted())) }
        if r.snippetUses > 0 { facts.append(HistoryFact("Snippets used", r.snippetUses.formatted())) }
        if r.retryCount > 0 { facts.append(HistoryFact("Retries", r.retryCount.formatted())) }
        return facts
    }

    // MARK: Pieces

    static func chip(_ r: HistoryRecord) -> HistoryStatusChip {
        switch r.status {
        case .inserted:
            r.insertion == .pressedReturnOnly
                ? HistoryStatusChip(text: "Pressed Return", symbol: "return", tone: .good)
                : HistoryStatusChip(text: "Inserted", symbol: "checkmark", tone: .good)
        case .copied: HistoryStatusChip(text: "Copied", symbol: "doc.on.doc", tone: .accent)
        case .noSpeech: HistoryStatusChip(text: "No speech", symbol: "waveform.slash", tone: .neutral)
        case .failed: HistoryStatusChip(text: "Failed", symbol: "exclamationmark.triangle.fill", tone: .warn)
        case .cancelled: HistoryStatusChip(text: "Cancelled", symbol: "xmark", tone: .neutral)
        case .recording, .processing: HistoryStatusChip(text: "In progress", symbol: "ellipsis", tone: .neutral)
        }
    }

    static func insertionDetail(_ outcome: InsertionOutcome?) -> String? {
        switch outcome {
        case .copiedNoField: "no text field, so it was copied"
        case .copiedSecureInput: "secure input was on, so it was copied"
        case .copiedNoPermission: "copied without Accessibility"
        case .failed: "insert failed"
        default: nil
        }
    }

    static func note(_ r: HistoryRecord, hasAudio: Bool) -> String? {
        switch r.status {
        case .failed:
            let reason = r.failureReason.map { "Could not transcribe: \(HistoryText.failure($0))." } ?? "Could not transcribe."
            return reason + (hasAudio ? " The audio is kept, so you can retry." : " The audio was not kept.")
        case .cancelled:
            return "You cancelled this take before it went in."
        case .noSpeech:
            return "Nothing was heard, so nothing was inserted."
        default:
            break
        }
        if let reason = r.fallbackReason {
            return "Cleanup fell back (\(HistoryText.fallback(reason))), so the rules text went in."
        }
        switch r.skipReason {
        case .shortAndClean: return "Short, clean takes go in exactly as you said them. Clean again for a pass anyway."
        case .styleRaw: return "The Raw style goes in as you said it, with only the rules pass."
        case .cleanupDisabled: return "Cleanup is off in Settings, so only the rules pass ran."
        case .wholeTakeSnippet: return "The whole take was a snippet trigger, so the snippet went in as saved."
        case .pressEnterOnly: return "Only \u{201C}press enter\u{201D} was heard, so \(AppIdentity.name) pressed Return."
        case .leanMode: return "Lean mode skipped cleanup to save Groq tokens."
        case nil: return nil
        }
    }

    /// Stages in pipeline order, each starting where the previous ended (DESIGN 9.6).
    static func stages(_ r: HistoryRecord) -> ([HistoryStage], Double) {
        let t = r.timings
        guard t.totalMs != nil else { return ([], 0) }
        var out: [HistoryStage] = []
        var at = 0.0
        func add(_ kind: HistoryStage.Kind, _ ms: Double?, _ note: String? = nil) {
            out.append(HistoryStage(kind, start: at, ms: ms, note: note))
            at += ms ?? 0
        }
        add(.finalize, t.finalizeMs)
        add(.encode, t.encodeMs)
        add(.whisper, t.whisperMs, t.whisperRequests > 1 ? "last of \(t.whisperRequests) chunks" : nil)
        add(.rules, t.rulesMs)
        if let reason = r.skipReason {
            add(.cleanup, nil, HistoryText.skipped(reason))
        } else if let reason = r.fallbackReason {
            add(.cleanup, t.cleanupMs, "fell back: \(HistoryText.fallback(reason))")
        } else {
            add(.cleanup, t.cleanupMs, cleanupNote(r))
        }
        add(.guardCheck, t.guardMs)
        add(.insert, t.insertMs)
        return (out, max(at, t.totalMs ?? 0, 1))
    }

    /// "qwen3 · 892 → 169 tokens", with the parts cleaned while recording when there were any.
    static func cleanupNote(_ r: HistoryRecord) -> String? {
        var parts: [String] = []
        if let model = r.cleanupModel.map(shortModel), !model.isEmpty { parts.append(model) }
        if let usage = r.usage {
            parts.append("\(usage.promptTokens.formatted()) \u{2192} \(usage.completionTokens.formatted()) tokens")
        }
        if let prefix = r.timings.prefixCleanups, prefix > 0 { parts.append("last of \(prefix + 1) parts") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// "qwen/qwen3.8-27b" to "qwen3".
    static func shortModel(_ model: String) -> String {
        let name = model.split(separator: "/").last.map(String.init) ?? model
        return name.split(separator: ".").first.map(String.init) ?? name
    }

    /// The first short replacement that looks like a misheard word: a heard-as spelling and the word it became.
    static func teachPair(before: String, after: String, dictionaryTerms: Set<String>) -> TeachPair? {
        var fallback: TeachPair?
        for segment in WordDiff.segments(from: before, to: after) where segment.kind == .replaced {
            let heard = core(segment.before)
            let term = core(segment.after)
            let heardWords = heard.split(separator: " ").count
            let termWords = term.split(separator: " ").count
            guard !heard.isEmpty, !term.isEmpty, heardWords <= 3, termWords <= 3,
                  !dictionaryTerms.contains(HistoryDiff.normalized(term)), heard.lowercased() != term.lowercased() else { continue }
            let everyday = term.split(separator: " ").allSatisfy { CommonWords.isCommon(String($0)) }
            if term.contains(where: \.isUppercase) && !everyday { return TeachPair(heard: heard, term: term) }
            if fallback == nil, !everyday {
                fallback = TeachPair(heard: heard, term: term)
            }
        }
        return fallback
    }

    /// The words of a segment without leading or trailing punctuation.
    static func core(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace)
            .map { $0.trimmingCharacters(in: .punctuationCharacters.union(.symbols)) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
