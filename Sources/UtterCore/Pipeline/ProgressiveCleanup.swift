import Foundation
import Synchronization

/// What progressive cleanup did for one take (History log line, yapnip-cli).
public struct ProgressiveReport: Sendable, Equatable {
    /// Why release ran one full cleanup instead of the tail alone.
    public enum Fallback: String, Sendable, Equatable {
        case prefixFailed       // a part's request failed (429, timeout, server, transport)
        case prefixGuarded      // a part's answer was truncated or rejected by the guards
        case noCut              // a part's answer had no sentence end that lines up with the transcript
        case prefixRunning      // a part was still running past the release budget
        case correction         // the tail opens with a correction that may reach back into the prefix
        case mismatch           // the release rules text does not start with the parts' rules text
        case styleChanged       // a locked take moved to an app with another style
    }

    /// Prefix parts cleaned while recording.
    public var parts = 0
    public var prefixWords = 0
    public var tailWords = 0
    /// Tokens the prefix parts spent (reported usage), used or not.
    public var prefixTokens = 0
    /// Release time spent waiting for a part that was still running.
    public var waitedMs = 0.0
    public var fallback: Fallback?

    public init() {}

    /// True when the inserted text was built from the prefix parts and the tail.
    public var used: Bool { parts > 0 && fallback == nil }
}

/// Progressive cleanup (SPEC 5.11). While a long take is still being recorded, the committed transcript is
/// cleaned in the background with the normal prompt, and the answer is kept up to its last sentence end but
/// one: the model places the sentence ends (Whisper often gives a fast speaker none), and the dropped last
/// sentence is its look-ahead. Release then waits only for the tail. Every part passes the faithfulness guard;
/// any doubt (a failed, guarded or slow part, no cut that lines up, a correction that may reach back, text that
/// no longer lines up) makes release run one full cleanup instead.
public actor ProgressiveCleanup {
    public struct Tuning: Sendable {
        /// Fewest words a kept prefix part may have.
        public var minPartWords = 60
        /// Planned tokens of all calls stay within this multiple of one full cleanup (by the token estimate).
        public var maxTokenRatio = 1.8
        /// Words of cleaned text sent to the next call as read-only `<previous>` context.
        public var contextWords = 30
        /// Words the budget expects to clean twice: the dropped last sentence of a part goes to the next call.
        public var recleanWords = 25
        /// How long release waits for a part still running before it runs one full cleanup instead.
        public var settleBudget: Duration = .milliseconds(500)

        public init() {}
    }

    /// A prefix part cleaned while recording.
    struct Part: Sendable {
        /// Rules text of the take from its start to this part's cut.
        var rulesPrefix: String
        /// This part's kept rules text.
        var input: String
        /// The kept, guarded answer.
        var output: String
        var usage: TokenUsage?
        var style: AppStyle
        /// Whitespace the answer had at the cut: a space, or the line break of a list or paragraph.
        var separator: String
        /// Planned tokens (estimate) of this part's call.
        var plannedTokens: Int
    }

    struct Settled: Sendable {
        /// Usable parts in order; empty when release must run one full cleanup.
        var parts: [Part]
        /// nil when progressive cleanup never started a part.
        var report: ProgressiveReport?
    }

    private struct Launch {
        /// Rules text of the whole committed transcript at launch.
        var rulesText: String
        var input: String
        var previous: String?
        var prompt: BuiltPrompt
        var plannedTokens: Int
        var gateTokens: Int
    }

    private let pipeline: DictationPipeline
    private let lexicon: Lexicon
    private let config: PipelineConfig
    private let tuning: Tuning
    private let frozen = Mutex(false)
    private var style: AppStyle?
    private var committed = ""
    private var parts: [Part] = []
    private var running: Task<Void, Never>?
    private var failure: ProgressiveReport.Fallback?
    /// Lean mode, a cooldown or the Raw style: no more parts for this take.
    private var declined = false
    /// The token gate said not yet (`skip(tokensPerMinute)`): the next part waits for the committed text to grow.
    private var awaitingCommit = false
    private var started = false
    private var spentTokens = 0

    public init(pipeline: DictationPipeline, lexicon: Lexicon, config: PipelineConfig, tuning: Tuning = Tuning()) {
        self.pipeline = pipeline
        self.lexicon = lexicon
        self.config = config
        self.tuning = tuning
    }

    /// The take's style, once the key-down context arrives. Parts start only after it is known.
    public func setStyle(_ style: AppStyle) {
        guard self.style == nil else { return }
        self.style = style
        if style == .raw {
            declined = true   // Raw never reaches the LLM (SkipRule .styleRaw)
            return
        }
        evaluate()
    }

    /// The session's committed transcript grew (`TranscriptionSession` `onCommit`). Older snapshots are ignored.
    public func commit(_ text: String) {
        guard !isFrozen, text.count >= committed.count else { return }
        if text.count > committed.count { awaitingCommit = false }
        committed = text
        evaluate()
    }

    /// Release: no new part starts after this. Callable from any thread.
    public nonisolated func freeze() {
        frozen.withLock { $0 = true }
    }

    /// Cancel, Esc or a switch to Command Mode: stops a running part and starts no other.
    public func cancel() {
        freeze()
        declined = true
        running?.cancel()
    }

    /// Release: waits up to `settleBudget` for a running part, then hands over the usable parts.
    func settle() async -> Settled {
        freeze()
        var waited = 0.0
        if let task = running {
            let start = ContinuousClock.now
            if !(await Self.finishes(task, within: tuning.settleBudget)) {
                failure = failure ?? .prefixRunning
            }
            waited = TextTools.milliseconds(since: start)
            running = nil
        }
        guard started else { return Settled(parts: [], report: nil) }
        var report = ProgressiveReport()
        report.parts = parts.count
        report.prefixWords = parts.reduce(0) { $0 + TextTools.wordCount($1.input) }
        report.prefixTokens = spentTokens
        report.waitedMs = waited
        report.fallback = failure
        return Settled(parts: failure == nil ? parts : [], report: report)
    }

    /// Waits until no part is running (tests).
    func idle() async {
        while let task = running { await task.value }
    }

    /// Parts cleaned so far (tests).
    var partCount: Int { parts.count }

    /// True while a part is running (tests).
    var isRunning: Bool { running != nil }

    private var isFrozen: Bool { frozen.withLock { $0 } }

    // MARK: - Parts

    private func evaluate() {
        guard running == nil, failure == nil, !declined, !awaitingCommit, !isFrozen, let style,
              let launch = nextLaunch(style: style)
        else { return }
        started = true
        running = Task { await self.run(launch, style: style) }
    }

    private func run(_ launch: Launch, style: AppStyle) async {
        defer {
            running = nil
            evaluate()
        }
        let model = config.cleanupModel
        switch await pipeline.quota.chatGate(model: model, estimatedTokens: launch.gateTokens) {
        case .allow: break
        case .skip(.tokensPerMinute):
            awaitingCommit = true   // the next commit may fit
            return
        case .skip, .allowLean:
            declined = true
            return
        }
        guard !Task.isCancelled else { return }
        let call = await pipeline.cleanupCall(launch.prompt, input: launch.input,
                                              words: TextTools.wordCount(launch.input), model: model, lexicon: lexicon,
                                              placeholders: Self.placeholders(in: launch.input),
                                              previous: launch.previous)
        spentTokens += call.response?.usage?.totalTokens ?? 0
        guard !Task.isCancelled else { return }
        guard let output = call.output else {
            failure = failure ?? (call.error != nil ? .prefixFailed : .prefixGuarded)
            return
        }
        guard let cut = acceptedCut(input: launch.input, output: output) else {
            failure = failure ?? .noCut
            return
        }
        // The input is the end of the launch rules text, so the cut maps to an offset there.
        let offset = launch.rulesText.count - launch.input.count + cut.inputEnd
        parts.append(Part(rulesPrefix: String(launch.rulesText.prefix(offset)), input: cut.keptInput,
                          output: cut.keptOutput, usage: call.response?.usage, style: style,
                          separator: cut.separator, plannedTokens: launch.plannedTokens))
    }

    /// The latest cut of the answer whose kept text passes the guard and has no correction on either side.
    private func acceptedCut(input: String, output: String) -> Cut? {
        Self.cuts(input: input, output: output, minWords: tuning.minPartWords).first { cut in
            let rest = String(input.dropFirst(cut.inputEnd))
            return !Self.opensWithCorrection(rest) && !Self.endsWithCorrection(cut.keptInput)
                && FaithfulnessGuard.check(input: cut.keptInput, output: cut.keptOutput, lexicon: lexicon,
                                           placeholders: Self.placeholders(in: cut.keptInput)) == nil
        }
    }

    /// The committed text after the last part, when it is long enough and the token cap allows one more call.
    private func nextLaunch(style: AppStyle) -> Launch? {
        let rules = RulesPass.run(committed, lexicon: lexicon, pressEnterEnabled: false)
        guard rules.wholeTakeSnippet == nil,
              let input = Self.remainder(of: rules.text, after: parts.last?.rulesPrefix ?? ""),
              TextTools.wordCount(input) >= tuning.minPartWords + tuning.recleanWords / 2 else { return nil }

        let prompts = pipeline.prompts
        let previous = parts.last.map { Self.context(of: $0.output, words: tuning.contextWords) }
        let prompt = PromptBuilder.cleanup(rulesText: input, style: style, glossary: lexicon.glossary(for: input),
                                           library: prompts, previous: previous)
        let wholeGlossary = lexicon.glossary(for: rules.text)
        let single = PromptBuilder.cleanup(rulesText: rules.text, style: style, glossary: wholeGlossary, library: prompts)
        let tailCall = PromptBuilder.cleanup(rulesText: "", style: style, glossary: wholeGlossary, library: prompts,
                                             previous: Self.context(of: input, words: tuning.contextWords))
        let reclean = PromptBuilder.estimateTokens(TranscriptJoiner.tail(of: input, words: tuning.recleanWords))
        let planned = prompt.overheadTokens + 2 * PromptBuilder.estimateTokens(input)
        let singleTokens = single.overheadTokens + 2 * PromptBuilder.estimateTokens(rules.text)
        let total = parts.reduce(0) { $0 + $1.plannedTokens } + planned + tailCall.overheadTokens + 2 * reclean
        guard Self.withinBudget(planned: total, single: singleTokens, ratio: tuning.maxTokenRatio) else { return nil }

        // The gate sees this call and room for the tail call, so a part never starves the release.
        let gate = prompt.overheadTokens + PromptBuilder.estimateTokens(input) + prompt.maxCompletionTokens
            + tailCall.overheadTokens + GroqEndpoint.cleanupCompletionTokensFloor
        return Launch(rulesText: rules.text, input: input, previous: previous, prompt: prompt, plannedTokens: planned,
                      gateTokens: gate)
    }

    private static func finishes(_ task: Task<Void, Never>, within budget: Duration) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                await task.value
                return true
            }
            group.addTask {
                try? await Task.sleep(for: budget)
                return false
            }
            let first = await group.next() ?? false
            if !first { task.cancel() }
            group.cancelAll()
            return first
        }
    }
}

// MARK: - Cutting an answer

extension ProgressiveCleanup {
    /// A cut of a part's answer: the kept answer, the input it came from, and the whitespace at the cut.
    struct Cut: Equatable {
        var keptOutput: String
        var keptInput: String
        /// Character offset in the input where the kept input ends.
        var inputEnd: Int
        var separator: String
    }

    /// Cuts of `output` at its sentence ends, latest first, always dropping at least the last sentence. A cut is
    /// kept only where the words line up with `input`: the last kept answer word and one of the first three
    /// dropped words match input words at most 4 apart, in order. A last kept word the answer rewrote ("cloud" as
    /// "Claude", "ten percent" as "10%") gives no cut, since its spoken form would start the next call as well.
    /// The input cut falls after the matched last kept word, so the words between (dropped fillers) start the
    /// next call.
    static func cuts(input: String, output: String, minWords: Int) -> [Cut] {
        let inTokens = TextTools.tokens(input)
        let outTokens = TextTools.tokens(output)
        let pairs = alignment(inTokens.map(\.norm), outTokens.map(\.norm))
        let chars = Array(output)
        var result: [Cut] = []
        for brk in sentenceBreaks(in: output).reversed() {
            let keptEnd = output.index(output.startIndex, offsetBy: brk.end)
            guard let lastKept = outTokens.lastIndex(where: { $0.range.upperBound <= keptEnd }),
                  lastKept + 1 < outTokens.count else { continue }
            guard let a = pairs.last(where: { $0.out <= lastKept }), a.out == lastKept,
                  let b = pairs.first(where: { $0.out > lastKept }), b.out <= lastKept + 3,
                  b.in > a.in, b.in - a.in <= 4 else { continue }
            let cutIndex = inTokens[a.in].range.upperBound
            let keptInput = String(input[..<cutIndex])
            guard TextTools.wordCount(keptInput) >= minWords else { break }
            let gap = String(chars[brk.end..<brk.next])
            let separator = gap.contains("\n\n") ? "\n\n" : (gap.contains("\n") ? "\n" : " ")
            result.append(Cut(keptOutput: String(output[..<keptEnd]).trimmingCharacters(in: .whitespacesAndNewlines),
                              keptInput: keptInput, inputEnd: input.distance(from: input.startIndex, to: cutIndex),
                              separator: separator))
        }
        return result
    }

    /// Longest common subsequence of two word lists, as matched index pairs in order.
    static func alignment(_ a: [String], _ b: [String]) -> [(in: Int, out: Int)] {
        let n = a.count, m = b.count
        guard n > 0, m > 0 else { return [] }
        var ids: [String: Int] = [:]
        var x: [Int] = []
        for word in a {
            if ids[word] == nil { ids[word] = ids.count }
            x.append(ids[word] ?? 0)
        }
        let y = b.map { ids[$0] ?? -1 }
        var table = [[Int32]](repeating: [Int32](repeating: 0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                table[i][j] = x[i] == y[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
            }
        }
        var pairs: [(in: Int, out: Int)] = []
        var i = 0, j = 0
        while i < n, j < m {
            if x[i] == y[j] {
                pairs.append((i, j))
                i += 1
                j += 1
            } else if table[i + 1][j] >= table[i][j + 1] {
                i += 1
            } else {
                j += 1
            }
        }
        return pairs
    }

    private static let abbreviations: Set<String> = [
        "mr", "mrs", "ms", "dr", "vs", "etc", "st", "jr", "sr", "inc", "ltd", "approx", "no", "fig", "eg", "ie",
    ]

    /// Sentence ends of cleaned text as character offsets: `end` just past the `.`, `?`, `!` or line, `next` at
    /// the first character of the next sentence. A stop counts when a capital or digit follows, and not after an
    /// ellipsis, an initial, a list number or an abbreviation; a line break always counts.
    static func sentenceBreaks(in text: String) -> [(end: Int, next: Int)] {
        let chars = Array(text)
        var breaks: [(end: Int, next: Int)] = []
        var i = 0
        while i < chars.count - 1 {
            defer { i += 1 }
            let c = chars[i]
            guard ".?!\n".contains(c), chars[i + 1].isWhitespace || c == "\n" else { continue }
            guard let next = (i + 1..<chars.count).first(where: { !chars[$0].isWhitespace }) else { break }
            if c == "\n" {
                var end = i
                while end > 0, chars[end - 1] == " " { end -= 1 }
                if breaks.last?.next != next, end > 0 { breaks.append((end, next)) }
                continue
            }
            guard chars[next].isUppercase || chars[next].isNumber else { continue }
            if c == "." {
                var j = i - 1
                while j >= 0, !chars[j].isWhitespace { j -= 1 }
                let word = String(chars[(j + 1)..<i])
                if word.isEmpty || word.hasSuffix(".") || word.allSatisfy(\.isNumber)
                    || word.contains(".") && word.allSatisfy({ $0.isLetter || $0 == "." }) {
                    continue   // ellipsis, list number, U.S., e.g.
                }
                let letters = word.filter(\.isLetter)
                if letters.count == 1, word.count == 1 { continue }   // an initial
                if abbreviations.contains(letters.lowercased()), letters.count == word.count { continue }
            }
            breaks.append((i + 1, next))
        }
        return breaks
    }
}

// MARK: - Text rules

extension ProgressiveCleanup {
    private static let reachBack = TextPattern(
        #"\b(?:no,? wait|wait,? no|wait,? wait|actually,? no|no,? actually|scratch that|strike that|forget that|ignore that|never ?mind|i mean|i meant|sorry|make that|or rather|rather|no,? no|let me rephrase|correction|not that)\b"#,
        .caseInsensitive)
    private static let leadingCorrection = TextPattern(#"^\W*(?:(?:wait|actually|nope|oops|oh,? no)\b|no,)"#,
                                                       .caseInsensitive)

    /// True when the first `words` words carry a correction that may undo what came before them.
    static func opensWithCorrection(_ text: String, words: Int = 12) -> Bool {
        let head = text.split(whereSeparator: \.isWhitespace).prefix(words).joined(separator: " ")
        return reachBack.contains(head) || leadingCorrection.contains(head)
    }

    /// True when a part would end on a correction marker whose new version follows the cut.
    static func endsWithCorrection(_ text: String, words: Int = 6) -> Bool {
        reachBack.contains(text.split(whereSeparator: \.isWhitespace).suffix(words).joined(separator: " "))
    }

    /// `text` after `prefix` when `prefix` ends at a word boundary of it; nil when the texts no longer line up.
    static func remainder(of text: String, after prefix: String) -> String? {
        guard !prefix.isEmpty else { return text }
        guard text.hasPrefix(prefix) else { return nil }
        let rest = text.dropFirst(prefix.count)
        if let first = rest.first, !first.isWhitespace { return nil }
        return rest.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    enum TailPlan: Equatable {
        case tail(String)
        case fullCleanup(ProgressiveReport.Fallback)
    }

    /// Release check: the tail is the rules text after the parts, unless the style changed, the texts no longer
    /// line up, or the tail opens with a correction.
    static func tail(of rulesText: String, after parts: [Part], style: AppStyle) -> TailPlan {
        guard let last = parts.last else { return .fullCleanup(.mismatch) }
        guard parts.allSatisfy({ $0.style == style }) else { return .fullCleanup(.styleChanged) }
        guard let tail = remainder(of: rulesText, after: last.rulesPrefix) else { return .fullCleanup(.mismatch) }
        if opensWithCorrection(tail, words: releaseCorrectionWords) { return .fullCleanup(.correction) }
        return .tail(tail)
    }

    /// At release more of the tail is known than when the part was cut, so its correction check looks further.
    static let releaseCorrectionWords = 20

    /// The last sentences of `text`, at most `words` words, for `<previous>`; placeholders are left out.
    static func context(of text: String, words limit: Int = 30) -> String {
        let clean = TextTools.tidy(placeholder.replace(text, with: ""))
        let tokens = TextTools.tokens(clean)
        guard tokens.count > limit else { return clean }
        let window = tokens[(tokens.count - limit)...]
        for token in window.dropLast() {
            let before = clean[..<token.range.lowerBound]
            if TextTools.endsSentence(before) { return String(clean[token.range.lowerBound...]) }
        }
        return String(clean[window.first!.range.lowerBound...])
    }

    /// True when an answer repeats the read-only context: it opens with the context's first 8 words, or holds it all.
    static func echoes(_ output: String, previous: String) -> Bool {
        let context = TextTools.tokens(previous).map(\.norm)
        let answer = TextTools.tokens(output).map(\.norm)
        let n = min(8, context.count)
        guard n >= 4 else { return false }
        if answer.count >= n, Array(answer.prefix(n)) == Array(context.prefix(n)) { return true }
        return context.count >= 5
            && (" " + answer.joined(separator: " ") + " ").contains(" " + context.joined(separator: " ") + " ")
    }

    private static let placeholder = TextPattern(#"⟦S\d+⟧"#)

    static func placeholders(in text: String) -> [String] {
        placeholder.matches(text).compactMap { Range($0.range, in: text).map { String(text[$0]) } }
    }

    /// The flags and word count `SkipRule` needs for a tail that is already rules text.
    static func rulesResult(for text: String, lexicon: Lexicon) -> RulesResult {
        var result = RulesResult(text: text)
        result.wordCount = TextTools.wordCount(text)
        result.flags = RulesPass.markerFlags(text)
        if !placeholders(in: text).isEmpty { result.flags.insert(.snippetPlaceholder) }
        if !text.isEmpty, !lexicon.nearMisses(in: text).isEmpty { result.flags.insert(.glossaryNearMiss) }
        return result
    }

    private static let leadingNewLine = TextPattern(#"^\W*new (?:line|paragraph)\b"#, .caseInsensitive)
    private static let trailingNewLine = TextPattern(#"\bnew (?:line|paragraph)\W*$"#, .caseInsensitive)

    /// Joins cleaned pieces in order: with the line break the answer had at a cut, else the one the speaker
    /// asked for ("new line", "new paragraph") at the cut, else one space. A piece that starts in lowercase after
    /// a sentence end (a tail that kept its rules text) gets a capital.
    static func join(_ pieces: [(input: String, output: String, separator: String)]) -> String {
        var joined = ""
        var previous: (input: String, separator: String) = ("", " ")
        for piece in pieces {
            var text = piece.output.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            if TextTools.endsSentence(joined), let first = text.first, first.isLowercase {
                text = first.uppercased() + text.dropFirst()   // a rules-text tail after a cleaned sentence
            }
            if joined.isEmpty {
                joined = text
            } else {
                let spoken = spokenSeparator(after: previous.input, before: piece.input)
                let breaks = { (gap: String) in gap.filter { $0 == "\n" }.count }
                joined += (breaks(previous.separator) >= breaks(spoken) && breaks(previous.separator) > 0
                           ? previous.separator : spoken) + text
            }
            previous = (piece.input, piece.separator)
        }
        return joined
    }

    private static func spokenSeparator(after previous: String, before next: String) -> String {
        let spoken = [trailingNewLine.firstMatch(previous).flatMap { Range($0.range, in: previous).map { previous[$0] } },
                      leadingNewLine.firstMatch(next).flatMap { Range($0.range, in: next).map { next[$0] } }]
            .compactMap { $0?.lowercased() }
        if spoken.contains(where: { $0.contains("paragraph") }) { return "\n\n" }
        return spoken.isEmpty ? " " : "\n"
    }

    /// Planned tokens of every call against `ratio` times one full cleanup.
    static func withinBudget(planned: Int, single: Int, ratio: Double) -> Bool {
        Double(planned) <= ratio * Double(single)
    }
}

extension TokenUsage {
    static func + (lhs: TokenUsage, rhs: TokenUsage) -> TokenUsage {
        TokenUsage(promptTokens: lhs.promptTokens + rhs.promptTokens,
                   completionTokens: lhs.completionTokens + rhs.completionTokens)
    }
}
