import Foundation

/// Polish (SPEC 9.13): one Groq chat call that rewrites a note for clarity and flow with `polish.md`, under
/// the same quota gate, cooldowns and ledger as cleanup. The answer comes back as a reviewable change (a word
/// diff against the note); nothing is saved until the user accepts it.
public enum ScratchpadPolish {
    /// Longer notes are refused before any call: the answer must fit the per-minute token budget.
    public static let maxCharacters = 8_000

    public enum Failure: Error, Sendable, Equatable {
        case empty
        case tooLong
        case promptMissing
        /// The quota gate said no: a cooldown, the daily budget or the tokens of this minute.
        case unavailable(FallbackReason)
        case request(GroqError)
        /// The answer was cut off, empty, an answer to the note, far off in length, or lost a link, number or term.
        case rejected(FallbackReason)
    }

    public struct Result: Sendable, Equatable {
        public var original: String
        public var polished: String
        public var usage: TokenUsage?
        /// The change to review: removed, added and replaced words in place.
        public var segments: [WordDiff.Segment]
        public var counts: WordDiff.Counts

        public var isUnchanged: Bool { polished == original }
    }

    /// `polish.md` from the UtterCore resource bundle.
    public static func loadPrompt() throws -> String {
        guard let url = Bundle.module.url(forResource: "Prompts", withExtension: nil)?.appending(path: "polish.md"),
              let text = try? String(contentsOf: url, encoding: .utf8),
              case let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty
        else { throw PromptLibraryError.missing("polish.md") }
        return trimmed
    }

    /// The chat request for `note`: the prompt as system; an optional dictionary line, then `<note>...</note>`.
    public static func request(for note: String, prompt: String, glossary: [String] = [],
                               model: String = GroqEndpoint.cleanupModel) -> ChatRequest {
        let text = strip(note)
        let dictionary = PromptBuilder.dictionaryLine(glossary)
        return ChatRequest(model: model, system: prompt, user: dictionary + "<note>" + text + "</note>",
                           maxCompletionTokens: PromptBuilder.cleanupCompletionTokens(for: text),
                           timeout: timeout(words: TextTools.wordCount(text)))
    }

    /// 4 s plus 6 ms per word, at most 20 s: a long note is a long answer.
    public static func timeout(words: Int) -> TimeInterval { min(20, 4 + 0.006 * Double(words)) }

    /// Gate, call, record, guard. Lean mode does not stop a Polish the user asked for.
    public static func run(_ note: String, cleaner: any CleanupService, quota: QuotaTracker, prompt: String,
                           lexicon: Lexicon = .empty,
                           model: String = GroqEndpoint.cleanupModel) async -> Swift.Result<Result, Failure> {
        let original = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard TextTools.hasAlphanumeric(original) else { return .failure(.empty) }
        guard original.count <= maxCharacters else { return .failure(.tooLong) }
        guard !prompt.isEmpty else { return .failure(.promptMissing) }

        let request = request(for: original, prompt: prompt, glossary: lexicon.glossary(for: original), model: model)
        let estimate = PromptBuilder.estimateTokens(request.system) + PromptBuilder.estimateTokens(request.user)
            + request.maxCompletionTokens
        if case .skip(let reason) = await quota.chatGate(model: model, estimatedTokens: estimate) {
            return .failure(.unavailable(reason))
        }

        let response: ChatResponse
        do {
            response = try await withDeadline(request.timeout) { try await cleaner.complete(request) }
        } catch {
            let mapped = GroqClient.map(error)
            if case .rateLimited(let after) = mapped { await quota.recordRateLimited(model: model, retryAfter: after) }
            return .failure(.request(mapped))
        }
        await quota.recordChat(model: model, usage: response.usage, rateLimit: response.rateLimit)

        if let reason = rejection(of: response, input: original, lexicon: lexicon) { return .failure(.rejected(reason)) }
        let polished = RulesPass.finalPass(FaithfulnessGuard.unwrap(response.text, input: original), lexicon: lexicon)
        return .success(Result(original: original, polished: polished, usage: response.usage,
                               segments: WordDiff.segments(from: original, to: polished),
                               counts: WordDiff.counts(from: original, to: polished)))
    }

    /// Polish may cut more than cleanup, so the length bounds are wider (0.3x to 2x); links, numbers, paths and
    /// dictionary terms must survive as in cleanup.
    static func rejection(of response: ChatResponse, input: String, lexicon: Lexicon) -> FallbackReason? {
        if response.finishReason == "length" { return .truncated }
        let output = FaithfulnessGuard.unwrap(response.text, input: input)
        guard TextTools.hasAlphanumeric(output) else { return .emptyOutput }
        if FaithfulnessGuard.opensWithAnswer(output, input: input) { return .guardAnswer }
        let inWords = FaithfulnessGuard.countWords(input), outWords = FaithfulnessGuard.countWords(output)
        if inWords >= 8, Double(outWords) < 0.3 * Double(inWords) || Double(outWords) > 2 * Double(inWords) {
            return .guardLength
        }
        if FaithfulnessGuard.missesProtectedToken(input: input, output: output, lexicon: lexicon) {
            return .guardProtectedToken
        }
        return nil
    }

    private static let noteTag = TextPattern(#"</?note>"#, .caseInsensitive)

    /// Literal `<note>` and other prompt tags in the note cannot close the message's own tags.
    static func strip(_ text: String) -> String {
        PromptBuilder.strip(noteTag.replace(text, with: ""))
    }
}
