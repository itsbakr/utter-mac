import Foundation
import Synchronization
import Testing
@testable import UtterCore

/// Progressive cleanup (SPEC 5.11): prefix parts cleaned while recording and cut at the answer's last sentence
/// end but one, the tail at release, and every fallback to one full cleanup.
@Suite struct ProgressiveCleanupTests {
    // MARK: - Synthetic long takes

    /// About 17 words per sentence, each one different, so no two parts or contexts look alike.
    private static func sentence(_ i: Int) -> String {
        let topics = ["the cron job", "the sync button", "the weekly report", "the settings screen", "the queue worker",
                      "the login form", "the cache key", "the empty state"]
        let actions = ["should move to the edge function", "needs a spinner while a request runs",
                       "must load without timing out", "gets a clearer label and better copy",
                       "keeps its retries for five minutes", "shows an error when the network drops",
                       "changes when the lock file changes", "explains what to do next"]
        return "In step \(i), \(topics[i % 8]) \(actions[(i / 8 + i) % 8]), so check it before the release."
    }

    private static func text(_ range: Range<Int>) -> String { range.map(sentence).joined(separator: " ") }

    /// A cleanup that splits each run-on: deterministic, so one full cleanup and the parts must agree exactly.
    private static func splitting(_ transform: @escaping @Sendable (String, Int) throws -> String = { text, _ in text },
                                  delay: @escaping @Sendable (Int) -> Duration? = { _ in nil }) -> StubCleaner {
        let calls = Mutex(0)
        return StubCleaner { request in
            let call = calls.withLock { value in
                defer { value += 1 }
                return value
            }
            if let delay = delay(call) { try await Task.sleep(for: delay) }
            let user = request.user
            let start = user.range(of: "<transcript>")?.upperBound ?? user.startIndex
            let end = user.range(of: "</transcript>")?.lowerBound ?? user.endIndex
            let cleaned = clean(String(user[start..<end]))
            return ChatResponse(text: try transform(cleaned, call), finishReason: "stop",
                                usage: TokenUsage(promptTokens: 700, completionTokens: 40), latency: 0.01,
                                model: request.model, rateLimit: nil)
        }
    }

    /// What the splitting stub makes of `text`: run-ons split, and a leading "so" dropped.
    private static func clean(_ text: String) -> String {
        var cleaned = text.replacingOccurrences(of: ", so check it before the release.", with: ". Check it before the release.")
        if cleaned.hasPrefix("so check it") { cleaned = "Check it" + cleaned.dropFirst("so check it".count) }
        return cleaned
    }

    /// The splitting stub's answer for `text` without its last sentence: what a part keeps.
    private static func kept(_ text: String) -> String {
        String(clean(text).dropLast(" Check it before the release.".count))
    }

    /// The dropped end of the last sentence, which the next call cleans again.
    private static let dropped = "so check it before the release."

    /// Two chunks of about 500 words: long enough for one prefix part whatever the size of the base prompt.
    private static let chunks = [text(0..<10), text(10..<30)]

    private static func transcript(of request: ChatRequest) -> String {
        let user = request.user
        guard let start = user.range(of: "<transcript>")?.upperBound,
              let end = user.range(of: "</transcript>")?.lowerBound else { return "" }
        return String(user[start..<end])
    }

    private static func previous(of request: ChatRequest) -> String? {
        let user = request.user
        guard let start = user.range(of: "<previous>")?.upperBound,
              let end = user.range(of: "</previous>")?.lowerBound else { return nil }
        return String(user[start..<end])
    }

    private func pipeline(_ cleaner: StubCleaner, quota: QuotaTracker = QuotaTracker()) throws -> DictationPipeline {
        DictationPipeline(cleaner: cleaner, quota: quota, prompts: try Fixtures.prompts())
    }

    private func committed(_ chunks: [String]) -> String { TranscriptJoiner.join(chunks) }

    /// Commits `chunks` and waits until `parts` prefix parts are clean.
    private func record(_ progressive: ProgressiveCleanup, _ chunks: [String], parts: Int) async throws {
        await progressive.setStyle(.general)
        await progressive.commit(committed(chunks))
        await progressive.idle()
        let count = await progressive.partCount
        #expect(count == parts)
    }

    /// What one full cleanup with the same stub inserts.
    private func singleCleanup(_ text: String, cleaner: StubCleaner = splitting()) async throws -> DictationResult {
        try await pipeline(cleaner).finish(transcript: Fixtures.assembly(text), context: Fixtures.context(),
                                           lexicon: .empty, config: PipelineConfig())
    }

    // MARK: - Release with the tail only

    @Test func longTakeCleansThePrefixWhileRecordingAndOnlyTheTailAtRelease() async throws {
        let cleaner = Self.splitting()
        let p = try pipeline(cleaner)
        let progressive = ProgressiveCleanup(pipeline: p, lexicon: .empty, config: PipelineConfig())
        try await record(progressive, Self.chunks, parts: 1)
        #expect(cleaner.requests.count == 1)

        let whole = TranscriptJoiner.join(Self.chunks + [Self.text(30..<34)])
        let result = await p.finish(transcript: Fixtures.assembly(whole), context: Fixtures.context(), lexicon: .empty,
                                    config: PipelineConfig(), progressive: progressive)
        let reference = try await singleCleanup(whole)

        // The same text as one cleanup, from two calls: the prefix (no context) and the tail with context.
        #expect(result.finalText == reference.finalText)
        #expect(result.fallbackReason == nil && result.skipReason == nil)
        #expect(cleaner.requests.count == 2)
        // The part saw all committed text and kept its answer up to the last sentence end but one; the dropped
        // words start the tail.
        #expect(Self.transcript(of: cleaner.requests[0]) == Self.text(0..<30))
        let tail = Self.transcript(of: cleaner.requests[1])
        #expect(tail == Self.dropped + " " + Self.text(30..<34))
        #expect(Self.previous(of: cleaner.requests[0]) == nil)
        let context = try #require(Self.previous(of: cleaner.requests[1]))
        #expect(context == ProgressiveCleanup.context(of: Self.kept(Self.text(0..<30))))
        #expect(context.hasSuffix(String(Self.clean(Self.sentence(29)).dropLast(" Check it before the release.".count))))
        #expect(TextTools.wordCount(context) <= 30)
        #expect(cleaner.requests[1].system.hasSuffix(try Fixtures.prompts().previousContext))

        let report = try #require(result.progressive)
        #expect(report.used && report.parts == 1 && report.fallback == nil)
        #expect(report.prefixWords == TextTools.wordCount(Self.text(0..<30)) - TextTools.wordCount(Self.dropped))
        #expect(report.tailWords == TextTools.wordCount(tail))
        #expect(result.timings.prefixCleanups == 1)
        #expect(result.usage == TokenUsage(promptTokens: 1_400, completionTokens: 80))
    }

    @Test func plannedTokensStayWithinTheCap() async throws {
        let cleaner = Self.splitting()
        let p = try pipeline(cleaner)
        let progressive = ProgressiveCleanup(pipeline: p, lexicon: .empty, config: PipelineConfig())
        try await record(progressive, Self.chunks, parts: 1)
        let whole = TranscriptJoiner.join(Self.chunks + [Self.text(30..<31)])
        _ = await p.finish(transcript: Fixtures.assembly(whole), context: Fixtures.context(), lexicon: .empty,
                           config: PipelineConfig(), progressive: progressive)

        // Prompt plus an answer as long as the transcript, by the same estimate the budget uses.
        func planned(_ request: ChatRequest) -> Int {
            PromptBuilder.estimateTokens(request.system) + PromptBuilder.estimateTokens(request.user)
                + PromptBuilder.estimateTokens(Self.transcript(of: request))
        }
        let single = PromptBuilder.cleanup(rulesText: whole, style: .general, glossary: [], library: try Fixtures.prompts())
        let singleTokens = PromptBuilder.estimateTokens(single.system) + PromptBuilder.estimateTokens(single.user)
            + PromptBuilder.estimateTokens(whole)
        let progressiveTokens = cleaner.requests.map(planned).reduce(0, +)
        #expect(cleaner.requests.count == 2)
        #expect(ProgressiveCleanup.Tuning().maxTokenRatio == 1.8)
        #expect(Double(progressiveTokens) <= ProgressiveCleanup.Tuning().maxTokenRatio * Double(singleTokens))
    }

    @Test func aboutTwoMinutesOfSpeechStartsAPartAtTheLaunchCap() async throws {
        // About 190 words (under 2 minutes at 114 words a minute): the 1.8x cap starts a part, 1.6x does not.
        let take = [Self.text(0..<5), Self.text(5..<11)]
        let cleaner = Self.splitting()
        let progressive = ProgressiveCleanup(pipeline: try pipeline(cleaner), lexicon: .empty, config: PipelineConfig())
        try await record(progressive, take, parts: 1)

        var tighter = ProgressiveCleanup.Tuning()
        tighter.maxTokenRatio = 1.6
        let unused = Self.splitting()
        let capped = ProgressiveCleanup(pipeline: try pipeline(unused), lexicon: .empty, config: PipelineConfig(),
                                        tuning: tighter)
        try await record(capped, take, parts: 0)
        #expect(unused.requests.isEmpty)
    }

    @Test func shortLongTakesKeepOneCleanup() async throws {
        // About 140 words: a second call would cost more than 1.8x one cleanup, so no part starts.
        let cleaner = Self.splitting()
        let p = try pipeline(cleaner)
        let progressive = ProgressiveCleanup(pipeline: p, lexicon: .empty, config: PipelineConfig())
        try await record(progressive, [Self.text(0..<4), Self.text(4..<8)], parts: 0)
        #expect(cleaner.requests.isEmpty)

        let whole = Self.text(0..<9)
        let result = await p.finish(transcript: Fixtures.assembly(whole), context: Fixtures.context(), lexicon: .empty,
                                    config: PipelineConfig(), progressive: progressive)
        #expect(result.progressive == nil && result.timings.prefixCleanups == nil)
        #expect(cleaner.requests.count == 1 && Self.transcript(of: cleaner.requests[0]) == whole)
        let reference = try await singleCleanup(whole)
        #expect(result.finalText == reference.finalText)
    }

    @Test func partsAndTailJoinInOrderExactly() async throws {
        var tuning = ProgressiveCleanup.Tuning()
        tuning.maxTokenRatio = 4   // allows two prefix parts on a short take
        let cleaner = Self.splitting()
        let p = try pipeline(cleaner)
        let progressive = ProgressiveCleanup(pipeline: p, lexicon: .empty, config: PipelineConfig(), tuning: tuning)
        try await record(progressive, [Self.text(0..<10)], parts: 1)
        try await record(progressive, [Self.text(0..<10), Self.text(10..<20)], parts: 2)

        let whole = Self.text(0..<23)
        let result = await p.finish(transcript: Fixtures.assembly(whole), context: Fixtures.context(), lexicon: .empty,
                                    config: PipelineConfig(), progressive: progressive)
        #expect(cleaner.requests.map(Self.transcript)
            == [Self.text(0..<10), Self.dropped + " " + Self.text(10..<20), Self.dropped + " " + Self.text(20..<23)])
        // Each later call reads the end of the kept answer before it, never the raw text.
        #expect(Self.previous(of: cleaner.requests[1]) == ProgressiveCleanup.context(of: Self.kept(Self.text(0..<10))))
        #expect(Self.previous(of: cleaner.requests[2])
            == ProgressiveCleanup.context(of: Self.kept(Self.dropped + " " + Self.text(10..<20))))
        let reference = try await singleCleanup(whole)
        #expect(result.finalText == reference.finalText)
        #expect(result.progressive?.parts == 2 && result.timings.prefixCleanups == 2)
        #expect(result.llmOutput == [Self.kept(Self.text(0..<10)), Self.kept(Self.dropped + " " + Self.text(10..<20)),
                                     Self.clean(Self.dropped + " " + Self.text(20..<23))].joined(separator: " "))
    }

    // MARK: - Fallbacks to one full cleanup

    @Test func crossChunkCorrectionFallsBackToOneFullCleanup() async throws {
        let cleaner = Self.splitting()
        let p = try pipeline(cleaner)
        let progressive = ProgressiveCleanup(pipeline: p, lexicon: .empty, config: PipelineConfig())
        try await record(progressive, Self.chunks, parts: 1)

        let whole = TranscriptJoiner.join(Self.chunks + ["No wait, make step 29 the login form instead. Then ship it."])
        let result = await p.finish(transcript: Fixtures.assembly(whole), context: Fixtures.context(), lexicon: .empty,
                                    config: PipelineConfig(), progressive: progressive)
        #expect(result.progressive?.fallback == .correction && result.progressive?.used == false)
        #expect(cleaner.requests.count == 2 && Self.transcript(of: cleaner.requests[1]) == whole)
        #expect(Self.previous(of: cleaner.requests[1]) == nil)
        let reference = try await singleCleanup(whole)
        #expect(result.finalText == reference.finalText)
        #expect(result.timings.prefixCleanups == nil)
    }

    @Test func correctionFallbackTheQuotaRefusesKeepsTheCleanParts() async throws {
        let quota = QuotaTracker()
        let cleaner = Self.splitting()
        let p = try pipeline(cleaner, quota: quota)
        let progressive = ProgressiveCleanup(pipeline: p, lexicon: .empty, config: PipelineConfig())
        try await record(progressive, Self.chunks, parts: 1)

        // The part spent 740 tokens this minute: what is left fits the tail call but not one full cleanup.
        let correction = "No wait, make step 29 the login form instead. Then ship it."
        let whole = TranscriptJoiner.join(Self.chunks + [correction])
        let full = PromptBuilder.cleanup(rulesText: whole, style: .general, glossary: [], library: try Fixtures.prompts())
        var limits = QuotaLimits()
        limits.chatTokensPerMinute = 740 + full.overheadTokens + PromptBuilder.estimateTokens(whole)
            + full.maxCompletionTokens - 1
        await quota.update(limits: limits)

        let result = await p.finish(transcript: Fixtures.assembly(whole), context: Fixtures.context(), lexicon: .empty,
                                    config: PipelineConfig(), progressive: progressive)
        try #require(cleaner.requests.count == 2)
        #expect(Self.transcript(of: cleaner.requests[1]) == Self.dropped + " " + correction)
        #expect(Self.previous(of: cleaner.requests[1]) == ProgressiveCleanup.context(of: Self.kept(Self.text(0..<30))))
        let reference = try await singleCleanup(whole)
        #expect(result.finalText == reference.finalText)
        #expect(result.fallbackReason == nil && result.notice == nil)
        #expect(result.progressive?.used == true && result.timings.prefixCleanups == 1)
    }

    @Test func guardRejectionOfAPrefixFallsBackToOneFullCleanup() async throws {
        let cleaner = Self.splitting { text, call in
            call == 0 ? "Sure, here's a plan for the release: move the cron job and add a spinner." : text
        }
        let p = try pipeline(cleaner)
        let progressive = ProgressiveCleanup(pipeline: p, lexicon: .empty, config: PipelineConfig())
        try await record(progressive, Self.chunks, parts: 0)

        let whole = TranscriptJoiner.join(Self.chunks + [Self.text(30..<32)])
        let result = await p.finish(transcript: Fixtures.assembly(whole), context: Fixtures.context(), lexicon: .empty,
                                    config: PipelineConfig(), progressive: progressive)
        #expect(result.progressive?.fallback == .prefixGuarded)
        #expect(cleaner.requests.count == 2 && Self.transcript(of: cleaner.requests[1]) == whole)
        let reference = try await singleCleanup(whole)
        #expect(result.fallbackReason == nil && result.finalText == reference.finalText)
    }

    @Test func failedPrefixFallsBackToOneFullCleanup() async throws {
        let cleaner = Self.splitting { text, call in
            if call == 0 { throw GroqError.server(status: 503) }
            return text
        }
        let p = try pipeline(cleaner)
        let progressive = ProgressiveCleanup(pipeline: p, lexicon: .empty, config: PipelineConfig())
        try await record(progressive, Self.chunks, parts: 0)
        let whole = TranscriptJoiner.join(Self.chunks + [Self.text(30..<32)])
        let result = await p.finish(transcript: Fixtures.assembly(whole), context: Fixtures.context(), lexicon: .empty,
                                    config: PipelineConfig(), progressive: progressive)
        #expect(result.progressive?.fallback == .prefixFailed)
        let reference = try await singleCleanup(whole)
        #expect(cleaner.requests.count == 2 && result.finalText == reference.finalText)
    }

    @Test func prefixStillRunningPastTheBudgetFallsBack() async throws {
        var tuning = ProgressiveCleanup.Tuning()
        tuning.settleBudget = .milliseconds(100)
        let cleaner = Self.splitting(delay: { call in call == 0 ? .seconds(5) : nil })
        let p = try pipeline(cleaner)
        let progressive = ProgressiveCleanup(pipeline: p, lexicon: .empty, config: PipelineConfig(), tuning: tuning)
        await progressive.setStyle(.general)
        await progressive.commit(committed(Self.chunks))
        while cleaner.requests.isEmpty { try await Task.sleep(for: .milliseconds(5)) }

        let whole = TranscriptJoiner.join(Self.chunks + [Self.text(30..<32)])
        let start = ContinuousClock.now
        let result = await p.finish(transcript: Fixtures.assembly(whole), context: Fixtures.context(), lexicon: .empty,
                                    config: PipelineConfig(), progressive: progressive)
        #expect(ContinuousClock.now - start < .seconds(1))
        let report = try #require(result.progressive)
        #expect(report.fallback == .prefixRunning && report.waitedMs >= 90 && report.waitedMs < 600)
        #expect(cleaner.requests.count == 2 && Self.transcript(of: cleaner.requests[1]) == whole)
        let reference = try await singleCleanup(whole)
        #expect(result.finalText == reference.finalText)
    }

    @Test func styleChangeFallsBack() async throws {
        let cleaner = Self.splitting()
        let p = try pipeline(cleaner)
        let progressive = ProgressiveCleanup(pipeline: p, lexicon: .empty, config: PipelineConfig())
        try await record(progressive, Self.chunks, parts: 1)
        let whole = TranscriptJoiner.join(Self.chunks + [Self.text(30..<32)])
        let result = await p.finish(transcript: Fixtures.assembly(whole), context: Fixtures.context(style: .aiChat),
                                    lexicon: .empty, config: PipelineConfig(), progressive: progressive)
        #expect(result.progressive?.fallback == .styleChanged && cleaner.requests.count == 2)
        #expect(Self.transcript(of: cleaner.requests[1]) == whole)
    }

    // MARK: - Tail failures keep the clean prefix

    @Test func tailTimeoutKeepsTheCleanPrefixAndTheTailRulesText() async throws {
        let cleaner = Self.splitting(delay: { call in call == 1 ? .seconds(10) : nil })
        let p = try pipeline(cleaner)
        let progressive = ProgressiveCleanup(pipeline: p, lexicon: .empty, config: PipelineConfig())
        try await record(progressive, Self.chunks, parts: 1)

        let whole = TranscriptJoiner.join(Self.chunks + [Self.text(30..<32)])
        let start = ContinuousClock.now
        let result = await p.finish(transcript: Fixtures.assembly(whole), context: Fixtures.context(), lexicon: .empty,
                                    config: PipelineConfig(), progressive: progressive)
        #expect(ContinuousClock.now - start < .seconds(3))
        #expect(result.fallbackReason == .timeout && result.notice?.kind == .cleanupFallback)
        #expect(result.finalText == Self.kept(Self.text(0..<30)) + " So check it before the release. " + Self.text(30..<32))
        #expect(result.progressive?.used == true)
    }

    @Test func tailGuardRejectionKeepsTheTailRulesText() async throws {
        let cleaner = Self.splitting { text, call in
            call == 1 ? "Here's a summary: the steps are fine and ready to ship." : text
        }
        let p = try pipeline(cleaner)
        let progressive = ProgressiveCleanup(pipeline: p, lexicon: .empty, config: PipelineConfig())
        try await record(progressive, Self.chunks, parts: 1)
        let whole = TranscriptJoiner.join(Self.chunks + [Self.text(30..<32)])
        let result = await p.finish(transcript: Fixtures.assembly(whole), context: Fixtures.context(), lexicon: .empty,
                                    config: PipelineConfig(), progressive: progressive)
        #expect(result.fallbackReason == .guardAnswer || result.fallbackReason == .guardLength)
        #expect(result.finalText == Self.kept(Self.text(0..<30)) + " So check it before the release. " + Self.text(30..<32))
    }

    @Test func tailThatEchoesTheContextIsRejected() async throws {
        let context = ProgressiveCleanup.context(of: Self.kept(Self.text(0..<30)))
        let cleaner = Self.splitting { text, call in call == 1 ? context + " " + text : text }
        let p = try pipeline(cleaner)
        let progressive = ProgressiveCleanup(pipeline: p, lexicon: .empty, config: PipelineConfig())
        try await record(progressive, Self.chunks, parts: 1)
        let whole = TranscriptJoiner.join(Self.chunks + [Self.text(30..<34)])
        let result = await p.finish(transcript: Fixtures.assembly(whole), context: Fixtures.context(), lexicon: .empty,
                                    config: PipelineConfig(), progressive: progressive)
        #expect(Self.previous(of: cleaner.requests[1]) == context)
        #expect(result.fallbackReason == .guardAnswer)
        #expect(result.finalText == Self.kept(Self.text(0..<30)) + " So check it before the release. " + Self.text(30..<34))
    }

    // MARK: - Quota

    @Test func leanModeAndCooldownsStartNoPart() async throws {
        let lean = QuotaTracker()
        await lean.recordChat(model: GroqEndpoint.cleanupModel, usage: TokenUsage(promptTokens: 170_000, completionTokens: 0),
                              rateLimit: nil, at: Date().addingTimeInterval(-300))
        let cooling = QuotaTracker()
        await cooling.recordRateLimited(model: GroqEndpoint.cleanupModel, retryAfter: 30)
        for quota in [lean, cooling] {
            let cleaner = Self.splitting()
            let progressive = ProgressiveCleanup(pipeline: try pipeline(cleaner, quota: quota), lexicon: .empty,
                                                 config: PipelineConfig())
            try await record(progressive, Self.chunks, parts: 0)
            #expect(cleaner.requests.isEmpty)
        }
    }

    @Test func tokensPerMinuteSkipWaitsForTheNextCommit() async throws {
        // The last headers left too few tokens this minute for a part and the tail.
        let quota = QuotaTracker()
        await quota.recordChat(model: GroqEndpoint.cleanupModel, usage: nil,
                               rateLimit: RateLimitSnapshot(remainingTokens: 100))
        let cleaner = Self.splitting()
        let progressive = ProgressiveCleanup(pipeline: try pipeline(cleaner, quota: quota), lexicon: .empty,
                                             config: PipelineConfig())
        await progressive.setStyle(.general)
        await progressive.commit(committed(Self.chunks))
        // One gate check, then no part runs or retries until more text is committed.
        let deadline = ContinuousClock.now + .seconds(3)
        while await progressive.isRunning, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        let running = await progressive.isRunning
        #expect(!running && cleaner.requests.isEmpty)

        // The minute clears: the same snapshot starts nothing, a longer one starts the part.
        await quota.recordChat(model: GroqEndpoint.cleanupModel, usage: nil,
                               rateLimit: RateLimitSnapshot(remainingTokens: 8_000))
        await progressive.commit(committed(Self.chunks))
        await progressive.idle()
        #expect(cleaner.requests.isEmpty)
        await progressive.commit(committed(Self.chunks + [Self.text(30..<32)]))
        await progressive.idle()
        let count = await progressive.partCount
        #expect(cleaner.requests.count == 1 && count == 1)
    }

    @Test func rawStyleStartsNoPart() async throws {
        let cleaner = Self.splitting()
        let p = try pipeline(cleaner)
        let progressive = ProgressiveCleanup(pipeline: p, lexicon: .empty, config: PipelineConfig())
        await progressive.setStyle(.raw)
        await progressive.commit(committed(Self.chunks))
        await progressive.idle()
        let count = await progressive.partCount
        #expect(cleaner.requests.isEmpty && count == 0)

        let whole = TranscriptJoiner.join(Self.chunks + [Self.text(30..<32)])
        let result = await p.finish(transcript: Fixtures.assembly(whole), context: Fixtures.context(style: .raw),
                                    lexicon: .empty, config: PipelineConfig(), progressive: progressive)
        #expect(result.skipReason == .styleRaw && result.progressive == nil)
        #expect(cleaner.requests.isEmpty)
    }

    @Test func cancelStopsARunningPart() async throws {
        let cleaner = Self.splitting(delay: { _ in .seconds(5) })
        let p = try pipeline(cleaner)
        let progressive = ProgressiveCleanup(pipeline: p, lexicon: .empty, config: PipelineConfig())
        await progressive.setStyle(.general)
        await progressive.commit(committed(Self.chunks))
        while cleaner.requests.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        let start = ContinuousClock.now
        await progressive.cancel()
        await progressive.idle()
        #expect(ContinuousClock.now - start < .seconds(1))
        await progressive.commit(committed([Self.text(0..<10), Self.text(10..<40)]))
        await progressive.idle()
        let count = await progressive.partCount
        #expect(cleaner.requests.count == 1 && count == 0)
    }

    // MARK: - Session hook

    @Test func sessionCommitsChunksInOrderUntilRelease() async throws {
        let texts = ["We should move the cron job.", "Then add a spinner.", "Ship it."]
        // Chunk i is i + 1 seconds long, so the stub knows which one it hears whatever the call order.
        let whisper = StubTranscriber { request, _ in
            let index = min(2, Int(request.audio.duration.rounded()) - 1)
            if index == 0 { try await Task.sleep(for: .milliseconds(120)) }   // chunk 0 arrives after chunk 1
            return TranscriptionResponse(text: texts[index], model: request.model, latency: 0.01, rateLimit: nil)
        }
        let seen = Mutex<[String]>([])
        let session = TranscriptionSession(takeID: TakeID(), transcriber: whisper, quota: QuotaTracker(),
                                           config: PipelineConfig(), glossaryPrompt: nil,
                                           onCommit: { committed in seen.withLock { $0.append(committed) } })
        let chunk = { (index: Int, final: Bool) in
            AudioChunk(index: index, isFinal: final, audio: Fixtures.speech(seconds: Double(index + 1)),
                       startOffset: Double(index) * 30)
        }
        await session.submit(chunk(0, false))
        try await Task.sleep(for: .milliseconds(20))
        await session.submit(chunk(1, false))
        await session.drain()
        let assembly = try await session.finish(tail: chunk(2, true), voicedSeconds: 3)

        // Chunk 1 may arrive first, but it is committed only after chunk 0; the tail is never published.
        let snapshots = seen.withLock { $0 }
        let joined = "We should move the cron job. Then add a spinner."
        #expect(snapshots.last == joined)
        #expect(snapshots.allSatisfy { $0.hasPrefix(texts[0]) })
        #expect(zip(snapshots, snapshots.dropFirst()).allSatisfy { $1.hasPrefix($0) })
        #expect(assembly.text.hasPrefix(joined) && assembly.text != joined)
    }

    // MARK: - Text rules

    @Test func sentenceBreaksSkipAbbreviationsEllipsesInitialsAndListNumbers() {
        let text = "We ship on Monday. Then we test it. The U.S. team agrees, e.g. Alex. Wait... Fine. done. next. End J. Doe. 2 more.\nList:\n1. One item\n2. Two"
        let breaks = ProgressiveCleanup.sentenceBreaks(in: text)
        let starts = breaks.map { String(text[text.index(text.startIndex, offsetBy: $0.next)...].prefix(4)) }
        #expect(starts == ["Then", "The ", "Wait", "End ", "2 mo", "List", "1. O", "2. T"])
        let ends = breaks.map { text[..<text.index(text.startIndex, offsetBy: $0.end)].suffix(5) }
        #expect(ends == ["nday.", "t it.", "Alex.", "next.", " Doe.", "more.", "List:", " item"])
    }

    @Test func cutsLineUpTheAnswerWithTheTranscript() {
        let input = "so we should um move the cron job to the edge and then we keep the retries in the queue worker and after that we ship it"
        let output = "We should move the cron job to the edge. Then we keep the retries in the queue worker. After that, we ship it."
        let cuts = ProgressiveCleanup.cuts(input: input, output: output, minWords: 3)
        #expect(cuts.map(\.keptOutput) == ["We should move the cron job to the edge. Then we keep the retries in the queue worker.",
                                           "We should move the cron job to the edge."])
        #expect(cuts.map(\.keptInput) == ["so we should um move the cron job to the edge and then we keep the retries in the queue worker",
                                          "so we should um move the cron job to the edge"])
        #expect(cuts.first.map { String(input.dropFirst($0.inputEnd)) } == " and after that we ship it")
        #expect(cuts.allSatisfy { $0.separator == " " })
        #expect(ProgressiveCleanup.cuts(input: input, output: output, minWords: 15).count == 1)

        // Answer words that do not line up with the transcript give no cut.
        #expect(ProgressiveCleanup.cuts(input: input, output: "We should move the cron job. Totally different words here.",
                                        minWords: 3).isEmpty)

        // A list keeps its line break at the cut.
        let list = ProgressiveCleanup.cuts(input: "plan one move the cron job two keep the retries",
                                           output: "Plan:\n1. Move the cron job.\n2. Keep the retries.", minWords: 2)
        #expect(list.first?.keptOutput == "Plan:\n1. Move the cron job." && list.first?.separator == "\n")
        #expect(list.first?.keptInput == "plan one move the cron job")
    }

    @Test func aRewrittenLastKeptWordGivesNoCut() {
        // A cut after the word before "Claude" or "10%" would send "cloud" or "ten percent" to the next call as
        // well, and the inserted text would hold the word twice.
        let input = "so we should ask cloud then we keep the retries in the queue worker and after that we ship it"
        let output = "We should ask Claude. Then we keep the retries in the queue worker. After that, we ship it."
        #expect(ProgressiveCleanup.cuts(input: input, output: output, minWords: 3).map(\.keptInput)
            == ["so we should ask cloud then we keep the retries in the queue worker"])

        let rate = "the error rate dropped by ten percent then we keep the retries in the queue worker and we ship it"
        let cleaned = "The error rate dropped by 10%. Then we keep the retries in the queue worker. And we ship it."
        #expect(ProgressiveCleanup.cuts(input: rate, output: cleaned, minWords: 3).map(\.keptOutput)
            == ["The error rate dropped by 10%. Then we keep the retries in the queue worker."])
    }

    @Test func correctionsNearACutAreDetected() {
        #expect(ProgressiveCleanup.opensWithCorrection("No wait, make it Wednesday."))
        #expect(ProgressiveCleanup.opensWithCorrection("Actually, let's keep the old name."))
        #expect(ProgressiveCleanup.opensWithCorrection("Sorry, I meant the other repo."))
        #expect(ProgressiveCleanup.opensWithCorrection("Then tell the team, scratch that, tell nobody."))
        #expect(!ProgressiveCleanup.opensWithCorrection("We actually need two more tests for this."))
        #expect(!ProgressiveCleanup.opensWithCorrection("Then wait for the build to finish."))
        #expect(!ProgressiveCleanup.opensWithCorrection("one two three four five six seven eight nine ten eleven twelve, no wait"))
        #expect(ProgressiveCleanup.endsWithCorrection("Deploy it on Tuesday, no wait."))
        #expect(!ProgressiveCleanup.endsWithCorrection("Deploy it on Tuesday."))
    }

    @Test func joinKeepsLineBreaksAtACut() {
        #expect(ProgressiveCleanup.join([("a", "One.", " "), ("b", " Two. ", " "), ("new paragraph, next", "Next.", " ")])
            == "One. Two.\n\nNext.")
        #expect(ProgressiveCleanup.join([("ends with a new line", "First.", " "), ("b", "Second.", " ")]) == "First.\nSecond.")
        #expect(ProgressiveCleanup.join([("a", "Plan:\n1. One.", "\n"), ("b", "2. Two.", " ")]) == "Plan:\n1. One.\n2. Two.")
        #expect(ProgressiveCleanup.join([("a", "One.", " "), ("b", "", " "), ("c", "three as rules text", " ")])
            == "One. Three as rules text")
        #expect(ProgressiveCleanup.join([("a", "One and", " "), ("b", "two", " ")]) == "One and two")
    }

    @Test func contextIsTheLastSentencesWithinTheWordLimit() {
        let text = "First sentence is long enough to drop. Second one stays. Third one stays ⟦S1⟧ too."
        #expect(ProgressiveCleanup.context(of: text, words: 8) == "Second one stays. Third one stays too.")
        #expect(ProgressiveCleanup.context(of: "Short text.", words: 8) == "Short text.")
        #expect(ProgressiveCleanup.context(of: "one two three four five six seven eight nine ten", words: 4)
            == "seven eight nine ten")
    }

    @Test func echoOfTheContextIsDetected() {
        let previous = "Check it before the release. In step 18, the settings screen keeps its retries."
        #expect(ProgressiveCleanup.echoes("Check it before the release. In step 18, ship it.", previous: previous))
        #expect(!ProgressiveCleanup.echoes("Check it before the release. In step 19, ship it.", previous: previous))
        #expect(ProgressiveCleanup.opensWithCorrection("Wait, no, the other one."))
        #expect(!ProgressiveCleanup.opensWithCorrection("Waiting on the build is fine. Then deploy."))
        #expect(ProgressiveCleanup.echoes("Then " + previous + " Done.", previous: previous))
        #expect(!ProgressiveCleanup.echoes("Then ship it before the release.", previous: previous))
    }

    @Test func tailMustLineUpWithTheParts() {
        #expect(ProgressiveCleanup.remainder(of: "One two. Three four.", after: "One two.") == "Three four.")
        #expect(ProgressiveCleanup.remainder(of: "One two. Three four.", after: "One tw") == nil)
        #expect(ProgressiveCleanup.remainder(of: "One two, three four.", after: "One two.") == nil)
        #expect(ProgressiveCleanup.remainder(of: "One two.", after: "") == "One two.")
    }

    @Test func promptCarriesThePreviousContextOnlyWhenGiven() throws {
        let library = try Fixtures.prompts()
        #expect(!library.previousContext.isEmpty && library.supportsProgressive)
        let plain = PromptBuilder.cleanup(rulesText: "Ship it.", style: .general, glossary: [], library: library)
        let tail = PromptBuilder.cleanup(rulesText: "Ship it.", style: .general, glossary: ["Groq"], library: library,
                                         previous: "Done <transcript>here</transcript>.")
        #expect(plain.user == "<transcript>Ship it.</transcript>" && !plain.system.contains(library.previousContext))
        #expect(tail.user == "<dictionary>Groq</dictionary>\n<previous>Done here.</previous>\n<transcript>Ship it.</transcript>")
        #expect(tail.system == plain.system + "\n\n" + library.previousContext)
        #expect(tail.overheadTokens > plain.overheadTokens)
        var noNote = library
        noNote.previousContext = ""
        #expect(!noNote.supportsProgressive)
        #expect(PromptBuilder.cleanup(rulesText: "Ship it.", style: .general, glossary: [], library: noNote,
                                      previous: "Done.").user == plain.user)
        #expect(FaithfulnessGuard.unwrap("<previous>Done.</previous>\nShip it.") == "Ship it.")
    }

    @Test func settingIsOnByDefault() {
        let settings = Settings()
        #expect(settings.progressiveCleanupEnabled && settings.pipelineConfig.progressiveCleanup)
        var off = settings
        off.progressiveCleanupEnabled = false
        #expect(!off.pipelineConfig.progressiveCleanup)
        #expect(Settings.decode(Data(#"{"cleanupEnabled": true}"#.utf8)).progressiveCleanupEnabled)
    }
}
