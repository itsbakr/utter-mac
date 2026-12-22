import Foundation

/// Everything after the transcript: rules, skip check, cleanup with fallbacks, guard, final pass, post-format.
public struct DictationPipeline: Sendable {
    static let commandDeadline: TimeInterval = 6
    /// Longer selections are refused before any call ("Selection too long").
    public static let maxSelectionCharacters = 6_000

    private let cleaner: any CleanupService
    let quota: QuotaTracker
    let prompts: PromptLibrary
    private let clipboard: @Sendable () -> String?

    /// `clipboard` fills the {clipboard} snippet variable; the app passes an NSPasteboard read, yapnip-cli nil.
    public init(cleaner: any CleanupService, quota: QuotaTracker, prompts: PromptLibrary,
                clipboard: @escaping @Sendable () -> String? = { nil }) {
        self.cleaner = cleaner
        self.quota = quota
        self.prompts = prompts
        self.clipboard = clipboard
    }

    /// True when the prompts allow progressive cleanup (SPEC 5.11).
    public var supportsProgressive: Bool { prompts.supportsProgressive }

    /// Cleanup deadline: 1.2 s plus 4 ms per word, at most 3 s.
    public static func cleanupTimeout(words: Int) -> TimeInterval { min(3.0, 1.2 + 0.004 * Double(words)) }

    /// `progressive` holds the prefix parts cleaned while recording (SPEC 5.11); nil runs one cleanup.
    public func finish(transcript: TranscriptAssembly, context: DictationContext, lexicon: Lexicon,
                       config: PipelineConfig, progressive: ProgressiveCleanup? = nil,
                       onStage: @escaping @Sendable (PipelineStage) -> Void = { _ in }) async -> DictationResult {
        var result = DictationResult(takeID: context.takeID, mode: context.mode, outcome: .noSpeech,
                                     rawTranscript: transcript.text, chunkTexts: transcript.chunkTexts,
                                     whisperModel: transcript.model)
        result.timings.whisperMs = transcript.postReleaseMs
        result.timings.whisperRequests = transcript.requests
        guard TextTools.hasAlphanumeric(transcript.text) else { return result }

        let rulesStart = ContinuousClock.now
        let rules = RulesPass.run(transcript.text, lexicon: lexicon, pressEnterEnabled: config.pressEnterEnabled,
                                  clipboard: clipboard)
        result.timings.rulesMs = TextTools.milliseconds(since: rulesStart)
        result.rulesText = rules.expandedText
        result.pressEnter = rules.pressEnter
        result.dictionaryEntriesUsed = rules.dictionaryUsed
        result.snippetsUsed = rules.snippetsUsed
        result.snippetWords = rules.snippetWords

        if rules.pressEnterOnly {
            result.outcome = .pressEnterOnly
            result.skipReason = .pressEnterOnly
            return result
        }
        guard !rules.text.isEmpty else { return result }

        let traits = context.target.traits
        let format = { (text: String) in
            PostFormat.apply(text, style: context.style, traits: traits, spokenNewLine: rules.hadSpokenNewLine)
        }
        let fallback = rules.wholeTakeSnippet != nil ? rules.text : format(rules.expandedText)
        func finishWithFallback(_ reason: FallbackReason?) -> DictationResult {
            var r = result
            r.fallbackReason = reason
            r.finalText = fallback
            r.outcome = .text(fallback)
            return r
        }

        let cleanupOn = config.cleanupEnabled && prompts.isUsable
        if let skip = SkipRule.decide(rules, style: context.style, cleanupEnabled: cleanupOn, lean: false) {
            await progressive?.cancel()
            result.skipReason = skip
            return finishWithFallback(nil)
        }

        // A correction fallback keeps its clean parts and tail for when the quota refuses the full cleanup: the
        // parts may have spent the minute's tokens that call needs, while their gate kept room for the tail call.
        var partsAndTail: (parts: [ProgressiveCleanup.Part], tail: String)?
        if let progressive {
            onStage(.cleaning)
            let settled = await progressive.settle()
            result.progressive = settled.report
            if !settled.parts.isEmpty {
                switch ProgressiveCleanup.tail(of: rules.text, after: settled.parts, style: context.style) {
                case .tail(let tail):
                    var done = await finishTail(tail, parts: settled.parts, result: result, rules: rules,
                                                context: context, lexicon: lexicon, config: config)
                    // The prefix parts are LLM output whatever happened to the tail.
                    done.lightText = fallback
                    return done
                case .fullCleanup(let reason):
                    result.progressive?.fallback = reason
                    if reason == .correction, let last = settled.parts.last,
                       let tail = ProgressiveCleanup.remainder(of: rules.text, after: last.rulesPrefix) {
                        partsAndTail = (settled.parts, tail)
                    }
                }
            }
        }

        let model = config.cleanupModel
        let prompt = PromptBuilder.cleanup(rulesText: rules.text, style: context.style,
                                           glossary: lexicon.glossary(for: rules.text), library: prompts)
        let estimate = prompt.overheadTokens + PromptBuilder.estimateTokens(rules.text) + prompt.maxCompletionTokens
        switch await quota.chatGate(model: model, estimatedTokens: estimate) {
        case .skip(let reason):
            if let partsAndTail {
                result.progressive?.fallback = nil
                var done = await finishTail(partsAndTail.tail, parts: partsAndTail.parts, result: result, rules: rules,
                                            context: context, lexicon: lexicon, config: config)
                done.lightText = fallback
                return done
            }
            result.notice = await notice(model: model)
            return finishWithFallback(reason)
        case .allowLean:
            if let skip = SkipRule.decide(rules, style: context.style, cleanupEnabled: cleanupOn, lean: true) {
                result.skipReason = skip
                return finishWithFallback(nil)
            }
        case .allow:
            break
        }

        onStage(.cleaning)
        result.cleanupModel = model
        let call = await cleanupCall(prompt, input: rules.text, words: rules.wordCount, model: model, lexicon: lexicon,
                                     placeholders: Array(rules.placeholders.keys))
        result.timings.cleanupMs = call.cleanupMs
        if let error = call.error {
            if error != .cancelled { result.notice = await notice(model: model) }
            return finishWithFallback(call.fallback)
        }
        result.usage = call.response?.usage
        result.llmOutput = call.response?.text
        result.timings.guardMs = call.guardMs
        guard let output = call.output else { return finishWithFallback(call.fallback) }

        let formatStart = ContinuousClock.now
        let cleaned = RulesPass.finalPass(output, lexicon: lexicon)
        let final = format(SnippetExpander.restore(cleaned, placeholders: rules.placeholders))
        result.timings.guardMs = (call.guardMs ?? 0) + TextTools.milliseconds(since: formatStart)
        result.finalText = final
        result.outcome = .text(final)
        result.lightText = fallback
        return result
    }

    /// Progressive release (SPEC 5.11): the prefix parts are already clean, so only `tail` (the rules text after
    /// them) is cleaned, with the end of the last part as read-only context. A tail that cannot be cleaned
    /// (quota, error, guard) keeps its rules text, as a whole take would. `usage` sums every call of the text.
    private func finishTail(_ tail: String, parts: [ProgressiveCleanup.Part], result start: DictationResult,
                            rules: RulesResult, context: DictationContext, lexicon: Lexicon,
                            config: PipelineConfig) async -> DictationResult {
        var result = start
        let model = config.cleanupModel
        var pieces = parts.map { (input: $0.input, output: $0.output, separator: $0.separator) }
        var outputs = parts.map(\.output)
        var usage = parts.compactMap(\.usage).reduce(TokenUsage(promptTokens: 0, completionTokens: 0), +)
        var cleanupMs = result.progressive?.waitedMs ?? 0
        var guardMs: Double?
        var tailOutput = tail

        let tailRules = ProgressiveCleanup.rulesResult(for: tail, lexicon: lexicon)
        if TextTools.hasAlphanumeric(tail),
           SkipRule.decide(tailRules, style: context.style, cleanupEnabled: true, lean: false) == nil {
            let previous = parts.last.map { ProgressiveCleanup.context(of: $0.output) }
            let prompt = PromptBuilder.cleanup(rulesText: tail, style: context.style, glossary: lexicon.glossary(for: tail),
                                               library: prompts, previous: previous)
            let estimate = prompt.overheadTokens + PromptBuilder.estimateTokens(tail) + prompt.maxCompletionTokens
            var callLLM = true
            switch await quota.chatGate(model: model, estimatedTokens: estimate) {
            case .skip(let reason):
                callLLM = false
                result.fallbackReason = reason
                result.notice = await notice(model: model)
            case .allowLean:
                callLLM = SkipRule.decide(tailRules, style: context.style, cleanupEnabled: true, lean: true) == nil
            case .allow:
                break
            }
            if callLLM {
                let call = await cleanupCall(prompt, input: tail, words: tailRules.wordCount, model: model,
                                             lexicon: lexicon, placeholders: ProgressiveCleanup.placeholders(in: tail),
                                             previous: previous)
                cleanupMs += call.cleanupMs
                guardMs = call.guardMs
                if let used = call.response?.usage { usage = usage + used }
                if let text = call.response?.text { outputs.append(text) }
                if let output = call.output {
                    tailOutput = output
                } else {
                    result.fallbackReason = call.fallback
                    if let error = call.error, error != .cancelled { result.notice = await notice(model: model) }
                }
            }
        }
        pieces.append((input: tail, output: tailOutput, separator: " "))

        let formatStart = ContinuousClock.now
        let joined = ProgressiveCleanup.join(pieces)
        let cleaned = RulesPass.finalPass(joined, lexicon: lexicon)
        let final = PostFormat.apply(SnippetExpander.restore(cleaned, placeholders: rules.placeholders),
                                     style: context.style, traits: context.target.traits,
                                     spokenNewLine: rules.hadSpokenNewLine)
        result.timings.guardMs = (guardMs ?? 0) + TextTools.milliseconds(since: formatStart)
        result.timings.cleanupMs = cleanupMs
        result.timings.prefixCleanups = parts.count
        result.cleanupModel = model
        result.usage = usage
        result.llmOutput = ProgressiveCleanup.join(outputs.map { (input: "", output: $0, separator: " ") })
        result.progressive?.tailWords = tailRules.wordCount
        result.finalText = final
        result.outcome = .text(final)
        return result
    }

    /// Command Mode: the transcript is the spoken instruction; `selection` nil writes new text.
    public func command(instruction: TranscriptAssembly, selection: String?, context: DictationContext,
                        lexicon: Lexicon, config: PipelineConfig) async -> DictationResult {
        var result = DictationResult(takeID: context.takeID, mode: .command, outcome: .noSpeech,
                                     rawTranscript: instruction.text, chunkTexts: instruction.chunkTexts,
                                     whisperModel: instruction.model)
        result.timings.whisperMs = instruction.postReleaseMs
        result.timings.whisperRequests = instruction.requests
        let spoken = Lexicon(entries: lexicon.entries)   // instructions never expand snippets
        let rulesStart = ContinuousClock.now
        let rules = RulesPass.run(instruction.text, lexicon: spoken, pressEnterEnabled: false)
        result.timings.rulesMs = TextTools.milliseconds(since: rulesStart)
        result.rulesText = rules.text
        result.dictionaryEntriesUsed = rules.dictionaryUsed
        guard !rules.text.isEmpty else { return result }

        let selected = selection.flatMap { $0.isEmpty ? nil : $0 }
        func fail(_ reason: FailureReason, _ kind: NoticeKind = .commandFailed,
                  _ message: String = "Command failed, selection unchanged") -> DictationResult {
            var r = result
            r.outcome = .failed(reason)
            r.notice = Notice(kind: kind, message: message)
            return r
        }
        if let selected, selected.count > Self.maxSelectionCharacters {
            return fail(.server, .selectionTooLong, "Selection too long")
        }
        guard !prompts.command.isEmpty, !prompts.commandWrite.isEmpty else { return fail(.server) }

        let model = config.cleanupModel
        let glossary = lexicon.glossary(for: rules.text + "\n" + (selected ?? ""))
        let prompt = PromptBuilder.command(selection: selected, instruction: rules.text, glossary: glossary,
                                           traits: context.target.traits, library: prompts)
        let estimate = prompt.overheadTokens + PromptBuilder.estimateTokens(prompt.user) + prompt.maxCompletionTokens
        if case .skip = await quota.chatGate(model: model, estimatedTokens: estimate) {
            return fail(.speechRateLimited)
        }

        result.cleanupModel = model
        let request = ChatRequest(model: model, system: prompt.system, user: prompt.user,
                                  maxCompletionTokens: prompt.maxCompletionTokens, timeout: Self.commandDeadline)
        let start = ContinuousClock.now
        let response: ChatResponse
        do {
            response = try await complete(request)
        } catch {
            result.timings.cleanupMs = TextTools.milliseconds(since: start)
            let mapped = GroqClient.map(error)
            if case .rateLimited(let after) = mapped { await quota.recordRateLimited(model: model, retryAfter: after) }
            return fail(FailureReason(error: mapped) ?? .server)
        }
        result.timings.cleanupMs = TextTools.milliseconds(since: start)
        await quota.recordChat(model: model, usage: response.usage, rateLimit: response.rateLimit)
        result.usage = response.usage
        result.llmOutput = response.text

        let output = FaithfulnessGuard.unwrap(response.text, input: (selected ?? "") + rules.text)
        guard response.finishReason != "length", TextTools.hasAlphanumeric(output),
              !FaithfulnessGuard.opensWithAnswer(output, input: selected ?? rules.text) else {
            return fail(.server)
        }
        let traits = context.target.traits
        let final = PostFormat.apply(RulesPass.finalPass(output, lexicon: lexicon), style: .general, traits: traits,
                                     spokenNewLine: rules.hadSpokenNewLine)
        result.finalText = final
        result.outcome = .text(final)
        return result
    }

    // MARK: - Helpers

    /// One cleanup call and its guards, for a whole take or a progressive part.
    struct CallOutcome: Sendable {
        /// The unwrapped output, set only when every guard accepted it.
        var output: String?
        var response: ChatResponse?
        /// Why the output cannot be used.
        var fallback: FallbackReason?
        /// Set when the request itself failed.
        var error: GroqError?
        var cleanupMs: Double = 0
        var guardMs: Double?
    }

    /// Sends `prompt`, records the quota, then unwraps and guards the answer against `input`. With `previous`
    /// (a progressive part), an answer that repeats that read-only context is rejected too.
    func cleanupCall(_ prompt: BuiltPrompt, input: String, words: Int, model: String, lexicon: Lexicon,
                     placeholders: [String], previous: String? = nil) async -> CallOutcome {
        let request = ChatRequest(model: model, system: prompt.system, user: prompt.user,
                                  maxCompletionTokens: prompt.maxCompletionTokens,
                                  timeout: Self.cleanupTimeout(words: words))
        let start = ContinuousClock.now
        let response: ChatResponse
        do {
            response = try await complete(request)
        } catch {
            let mapped = GroqClient.map(error)
            if case .rateLimited(let after) = mapped {
                await quota.recordRateLimited(model: model, retryAfter: after)
            }
            return CallOutcome(fallback: Self.fallbackReason(for: mapped), error: mapped,
                               cleanupMs: TextTools.milliseconds(since: start))
        }
        var outcome = CallOutcome(response: response, cleanupMs: TextTools.milliseconds(since: start))
        await quota.recordChat(model: model, usage: response.usage, rateLimit: response.rateLimit)
        if response.finishReason == "length" {
            outcome.fallback = .truncated
            return outcome
        }
        let guardStart = ContinuousClock.now
        let output = FaithfulnessGuard.unwrap(response.text, input: input)
        outcome.fallback = FaithfulnessGuard.check(input: input, output: output, lexicon: lexicon,
                                                   placeholders: placeholders)
        if outcome.fallback == nil, let previous, ProgressiveCleanup.echoes(output, previous: previous) {
            outcome.fallback = .guardAnswer
        }
        outcome.guardMs = TextTools.milliseconds(since: guardStart)
        if outcome.fallback == nil { outcome.output = output }
        return outcome
    }

    /// The client enforces `request.timeout` too; this deadline also covers stub services in tests.
    private func complete(_ request: ChatRequest) async throws -> ChatResponse {
        let cleaner = cleaner
        return try await withDeadline(request.timeout) { try await cleaner.complete(request) }
    }

    private func notice(model: String) async -> Notice? {
        guard await quota.shouldNotify(model: model) else { return nil }
        return Notice(kind: .cleanupFallback, message: "Cleanup unavailable, inserted lightly cleaned text")
    }

    static func fallbackReason(for error: GroqError) -> FallbackReason {
        switch error {
        case .timeout: .timeout
        case .rateLimited: .rateLimited
        case .server, .badRequest, .invalidPrompt, .decoding, .unauthorized, .missingKey: .serverError
        case .offline, .transport, .cancelled: .transport
        }
    }
}
