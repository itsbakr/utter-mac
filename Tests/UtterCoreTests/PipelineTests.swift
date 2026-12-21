import Foundation
import Synchronization
import Testing
@testable import UtterCore

@Suite struct PipelineTests {
    private func pipeline(_ cleaner: some CleanupService, quota: QuotaTracker = QuotaTracker(),
                          prompts: PromptLibrary? = nil) throws -> DictationPipeline {
        DictationPipeline(cleaner: cleaner, quota: quota, prompts: try prompts ?? Fixtures.prompts())
    }

    private let longTake = "Um, so I think we should move the cron job to the edge function and, uh, keep the retries in the queue worker."

    // MARK: - Dictation

    @Test func shortCleanTakeSkipsTheLLM() async throws {
        let cleaner = StubCleaner(text: "unused")
        let result = try await pipeline(cleaner).finish(transcript: Fixtures.assembly("Run the test suite again."),
                                                        context: Fixtures.context(), lexicon: .empty, config: PipelineConfig())
        #expect(result.skipReason == .shortAndClean)
        #expect(result.outcome == .text("Run the test suite again."))
        #expect(result.finalText == "Run the test suite again.")
        #expect(cleaner.requests.isEmpty)
        #expect(result.cleanupModel == nil && result.timings.rulesMs != nil && result.timings.whisperMs == 250)
    }

    @Test func cleanupRunsAndIsFinalized() async throws {
        let cleaner = StubCleaner(text: "I think we should move the cron job to the edge function and keep the retries in the queue worker.")
        let stages = Mutex<[PipelineStage]>([])
        let result = try await pipeline(cleaner).finish(
            transcript: Fixtures.assembly(longTake), context: Fixtures.context(), lexicon: Fixtures.devLexicon,
            config: PipelineConfig(), onStage: { stage in stages.withLock { $0.append(stage) } })
        #expect(result.fallbackReason == nil && result.skipReason == nil)
        #expect(result.finalText.hasPrefix("I think we should move the cron job"))
        #expect(result.usage?.promptTokens == 700 && result.cleanupModel == GroqEndpoint.cleanupModel)
        #expect(stages.withLock { $0 } == [.cleaning])
        let request = try #require(cleaner.requests.first)
        #expect(request.user.contains("<transcript>So I think we should move the cron job"))
        #expect(request.user.hasPrefix("<dictionary>Supabase</dictionary>\n"))
        #expect(request.timeout == DictationPipeline.cleanupTimeout(words: 21))
        #expect(request.maxCompletionTokens == 400)
    }

    @Test func cleanup429InsertsTheRulesTextQuicklyAndNotifiesOnce() async throws {
        let thrownAt = Mutex<ContinuousClock.Instant?>(nil)
        let cleaner = StubCleaner { _ in
            thrownAt.withLock { $0 = .now }
            throw GroqError.rateLimited(retryAfter: 30)
        }
        let quota = QuotaTracker()
        let p = try pipeline(cleaner, quota: quota)
        let result = await p.finish(transcript: Fixtures.assembly(longTake), context: Fixtures.context(), lexicon: .empty,
                                    config: PipelineConfig())
        let elapsed = ContinuousClock.now - (thrownAt.withLock { $0 } ?? .now)
        #expect(elapsed < .milliseconds(100))
        #expect(result.fallbackReason == .rateLimited)
        #expect(result.finalText == "So I think we should move the cron job to the edge function and keep the retries in the queue worker.")
        #expect(result.notice?.kind == .cleanupFallback)

        // The next take is gated by the cooldown: no request and no second notice.
        let second = await p.finish(transcript: Fixtures.assembly(longTake), context: Fixtures.context(), lexicon: .empty,
                                    config: PipelineConfig())
        #expect(second.fallbackReason == .cooldown && second.notice == nil)
        #expect(cleaner.requests.count == 1)
    }

    @Test func timeoutFallsBackToTheRulesText() async throws {
        let cleaner = StubCleaner { request in
            try await Task.sleep(for: .seconds(10))
            return ChatResponse(text: "late", usage: nil, latency: 10, model: request.model, rateLimit: nil)
        }
        let start = ContinuousClock.now
        let result = try await pipeline(cleaner).finish(transcript: Fixtures.assembly(longTake), context: Fixtures.context(),
                                                        lexicon: .empty, config: PipelineConfig())
        #expect(result.fallbackReason == .timeout)
        #expect(result.finalText.hasPrefix("So I think"))
        #expect(ContinuousClock.now - start < .seconds(2))
    }

    @Test func guardRejectionKeepsTheRulesText() async throws {
        let cleaner = StubCleaner(text: "Sure, here's a plan: move the cron job to the edge and add a retry queue worker.")
        let result = try await pipeline(cleaner).finish(transcript: Fixtures.assembly(longTake), context: Fixtures.context(),
                                                        lexicon: .empty, config: PipelineConfig())
        #expect(result.fallbackReason == .guardAnswer)
        #expect(result.llmOutput?.hasPrefix("Sure") == true)
        #expect(result.finalText.hasPrefix("So I think"))
        #expect(result.notice == nil)
    }

    @Test func truncatedOutputFallsBack() async throws {
        let cleaner = StubCleaner(text: "I think we should move", finishReason: "length")
        let result = try await pipeline(cleaner).finish(transcript: Fixtures.assembly(longTake), context: Fixtures.context(),
                                                        lexicon: .empty, config: PipelineConfig())
        #expect(result.fallbackReason == .truncated)
    }

    @Test func snippetPlaceholdersAreRestored() async throws {
        let snippet = Snippet(trigger: "my calendly link", expansion: "https://calendly.com/alex/30min")
        let lexicon = Lexicon(entries: [], snippets: [snippet])
        let result = try await pipeline(StubCleaner.echo()).finish(
            transcript: Fixtures.assembly("Um, book a slot at my calendly link before Friday."),
            context: Fixtures.context(), lexicon: lexicon, config: PipelineConfig())
        #expect(result.finalText == "Book a slot at https://calendly.com/alex/30min before Friday.")
        #expect(result.snippetsUsed == [snippet.id])
        // Three spoken words stand for one link: not edits of what was said.
        #expect(result.snippetWords == 3)
        #expect(result.rulesText.contains("https://calendly.com"))
    }

    @Test func wholeTakeSnippetSkipsTheLLM() async throws {
        let snippet = Snippet(trigger: "my calendly link", expansion: "https://calendly.com/alex/30min")
        let cleaner = StubCleaner(text: "unused")
        let result = try await pipeline(cleaner).finish(
            transcript: Fixtures.assembly("My calendly link."), context: Fixtures.context(style: .chat),
            lexicon: Lexicon(snippets: [snippet]), config: PipelineConfig())
        #expect(result.finalText == snippet.expansion && result.skipReason == .wholeTakeSnippet)
        #expect(cleaner.requests.isEmpty)
    }

    @Test func pressEnter() async throws {
        let cleaner = StubCleaner.echo()
        let result = try await pipeline(cleaner).finish(
            transcript: Fixtures.assembly("Fix the failing test, press enter."), context: Fixtures.context(),
            lexicon: .empty, config: PipelineConfig())
        #expect(result.pressEnter && result.finalText == "Fix the failing test.")

        let only = try await pipeline(cleaner).finish(transcript: Fixtures.assembly("Press enter."), context: Fixtures.context(),
                                                      lexicon: .empty, config: PipelineConfig())
        #expect(only.outcome == .pressEnterOnly && only.pressEnter && only.finalText.isEmpty)
        #expect(cleaner.requests.isEmpty)
    }

    @Test func noSpeechAndCleanupOff() async throws {
        let p = try pipeline(StubCleaner(text: "x"))
        #expect(await p.finish(transcript: Fixtures.assembly(""), context: Fixtures.context(), lexicon: .empty,
                               config: PipelineConfig()).outcome == .noSpeech)
        #expect(await p.finish(transcript: Fixtures.assembly("Um."), context: Fixtures.context(), lexicon: .empty,
                               config: PipelineConfig()).outcome == .noSpeech)
        let off = await p.finish(transcript: Fixtures.assembly(longTake), context: Fixtures.context(), lexicon: .empty,
                                 config: PipelineConfig(cleanupEnabled: false))
        #expect(off.skipReason == .cleanupDisabled)
        let raw = await p.finish(transcript: Fixtures.assembly(longTake), context: Fixtures.context(style: .raw),
                                 lexicon: .empty, config: PipelineConfig())
        #expect(raw.skipReason == .styleRaw)
        let noPrompts = try pipeline(StubCleaner(text: "x"), prompts: .empty)
        #expect(await noPrompts.finish(transcript: Fixtures.assembly(longTake), context: Fixtures.context(), lexicon: .empty,
                                       config: PipelineConfig()).skipReason == .cleanupDisabled)
    }

    @Test func postFormatAppliesToSkippedTakes() async throws {
        let p = try pipeline(StubCleaner(text: "x"))
        let chat = await p.finish(transcript: Fixtures.assembly("Sounds good, I'll push it tonight."),
                                  context: Fixtures.context(style: .chat, bundleID: "com.tinyspeck.slackmacgap"),
                                  lexicon: .empty, config: PipelineConfig())
        #expect(chat.finalText == "Sounds good, I'll push it tonight")
        let terminal = StubCleaner(text: "Build it.\nThen ship it.")
        let code = try await pipeline(terminal).finish(
            transcript: Fixtures.assembly("Okay so build it and then ship it."),
            context: Fixtures.context(style: .code, bundleID: "com.apple.Terminal"), lexicon: .empty, config: PipelineConfig())
        #expect(code.finalText == "Build it. Then ship it.")
    }

    @Test func leanModeSkipsCleanTakes() async throws {
        let quota = QuotaTracker()
        await quota.recordChat(model: GroqEndpoint.cleanupModel, usage: TokenUsage(promptTokens: 170_000, completionTokens: 0),
                               rateLimit: nil, at: Date().addingTimeInterval(-300))
        let cleaner = StubCleaner.echo()
        let result = try await pipeline(cleaner, quota: quota).finish(
            transcript: Fixtures.assembly(longTake), context: Fixtures.context(), lexicon: .empty, config: PipelineConfig())
        #expect(result.skipReason == .leanMode && cleaner.requests.isEmpty)
        let correction = try await pipeline(cleaner, quota: quota).finish(
            transcript: Fixtures.assembly("Send it Tuesday, no wait, Wednesday."), context: Fixtures.context(),
            lexicon: .empty, config: PipelineConfig())
        #expect(correction.skipReason == nil && cleaner.requests.count == 1)
    }

    // MARK: - Command Mode

    @Test func commandWithSelection() async throws {
        let cleaner = StubCleaner(text: "Fix the README typo.")
        let library = try Fixtures.prompts()
        let result = try await pipeline(cleaner).command(
            instruction: Fixtures.assembly("Um, make it shorter."), selection: "Fix the typo that is in the README file.",
            context: Fixtures.context(mode: .command), lexicon: .empty, config: PipelineConfig())
        #expect(result.outcome == .text("Fix the README typo.") && result.mode == .command)
        let request = try #require(cleaner.requests.first)
        #expect(request.system == library.command && request.timeout == 6)
        #expect(request.user.contains("<instruction>Make it shorter.</instruction>"))
    }

    @Test func commandWithoutSelectionWrites() async throws {
        let cleaner = StubCleaner(text: "Fix typo in README")
        let result = try await pipeline(cleaner).command(
            instruction: Fixtures.assembly("Write a commit message for a typo fix."), selection: nil,
            context: Fixtures.context(mode: .command), lexicon: .empty, config: PipelineConfig())
        let library = try Fixtures.prompts()
        #expect(result.finalText == "Fix typo in README")
        #expect(cleaner.requests.first?.system == library.commandWrite)
    }

    @Test func commandFailuresLeaveTheSelection() async throws {
        let failing = StubCleaner { _ in throw GroqError.rateLimited(retryAfter: 5) }
        let result = try await pipeline(failing).command(
            instruction: Fixtures.assembly("Make it shorter."), selection: "Some text here.",
            context: Fixtures.context(mode: .command), lexicon: .empty, config: PipelineConfig())
        #expect(result.outcome == .failed(.speechRateLimited) && result.notice?.kind == .commandFailed)

        let answering = StubCleaner(text: "Sure, here is a shorter version.")
        let answered = try await pipeline(answering).command(
            instruction: Fixtures.assembly("Make it shorter."), selection: "Some text here.",
            context: Fixtures.context(mode: .command), lexicon: .empty, config: PipelineConfig())
        #expect(answered.outcome == .failed(.server))

        let tooLong = try await pipeline(StubCleaner(text: "x")).command(
            instruction: Fixtures.assembly("Make it shorter."), selection: String(repeating: "a", count: 6_001),
            context: Fixtures.context(mode: .command), lexicon: .empty, config: PipelineConfig())
        #expect(tooLong.notice?.kind == .selectionTooLong)
    }

    // MARK: - Transcription session

    private func session(_ transcriber: StubTranscriber, quota: QuotaTracker = QuotaTracker(),
                         prompt: String? = "Supabase, Groq.") -> TranscriptionSession {
        TranscriptionSession(takeID: TakeID(), transcriber: transcriber, quota: quota, config: PipelineConfig(),
                             glossaryPrompt: prompt)
    }

    private func chunk(_ index: Int, seconds: Double = 1, final: Bool = false) -> AudioChunk {
        AudioChunk(index: index, isFinal: final, audio: Fixtures.speech(seconds: seconds), startOffset: Double(index) * 30)
    }

    @Test func singleTakeUsesOneRequestWithTheGlossaryPrompt() async throws {
        let whisper = StubTranscriber(text: " Ship the Supabase fix.")
        let quota = QuotaTracker()
        let assembly = try await session(whisper, quota: quota).finish(tail: chunk(0, final: true), voicedSeconds: 1)
        #expect(assembly.text == "Ship the Supabase fix.")
        #expect(assembly.requests == 1 && assembly.model == .turbo && !assembly.usedFallbackModel)
        #expect(assembly.whisperPrompt == "Supabase, Groq.")
        let request = try #require(whisper.requests.first)
        #expect(request.prompt == "Supabase, Groq." && request.model == .turbo)
        #expect(request.timeout == TranscriptionSession.timeout(forAudioSeconds: request.audio.duration))
        #expect(await quota.summary().whisperRequestsToday == 1)
    }

    @Test func turbo429FallsBackToV3() async throws {
        let whisper = StubTranscriber { request, _ in
            if request.model == .turbo { throw GroqError.rateLimited(retryAfter: 40) }
            return TranscriptionResponse(text: "From v3.", model: request.model, latency: 0.3, rateLimit: nil)
        }
        let quota = QuotaTracker()
        let assembly = try await session(whisper, quota: quota).finish(tail: chunk(0, final: true), voicedSeconds: 1)
        #expect(assembly.text == "From v3." && assembly.model == .v3 && assembly.usedFallbackModel)
        #expect(assembly.requests == 2)
        #expect(await quota.cooldownRemaining(model: WhisperModel.turbo.rawValue) != nil)

        // The next take goes straight to v3 while turbo cools down.
        _ = try await session(whisper, quota: quota).finish(tail: chunk(0, final: true), voicedSeconds: 1)
        #expect(whisper.requests.map(\.model) == [.turbo, .v3, .v3])
    }

    @Test func bothModelsLimitedSavesForRetry() async throws {
        let whisper = StubTranscriber { _, _ in throw GroqError.rateLimited(retryAfter: 30) }
        do {
            _ = try await session(whisper).finish(tail: chunk(0, final: true), voicedSeconds: 1)
            Issue.record("expected a rate limit")
        } catch {
            #expect(error as? GroqError == .rateLimited(retryAfter: 30))
            #expect(FailureReason(error: error) == .speechRateLimited)
        }
        #expect(whisper.requests.count == 2)
    }

    @Test func shortRetryAfterWaitsOnce() async throws {
        let whisper = StubTranscriber { request, call in
            if call < 2 { throw GroqError.rateLimited(retryAfter: 0.2) }
            return TranscriptionResponse(text: "Waited.", model: request.model, latency: 0.3, rateLimit: nil)
        }
        let assembly = try await session(whisper).finish(tail: chunk(0, final: true), voicedSeconds: 1)
        #expect(assembly.text == "Waited." && whisper.requests.count == 3)
    }

    @Test func offlineFailsTheTake() async throws {
        let whisper = StubTranscriber { _, _ in throw GroqError.offline }
        do {
            _ = try await session(whisper).finish(tail: chunk(0, final: true), voicedSeconds: 1)
            Issue.record("expected offline")
        } catch {
            #expect(FailureReason(error: error) == .offline)
        }
        #expect(FailureReason(error: GroqError.cancelled) == nil)
        #expect(FailureReason(error: GroqError.missingKey) == .missingKey)
        #expect(FailureReason(error: AudioCodecError.unreadable) == .audio)
    }

    @Test func hallucinationGuardRunsPerChunk() async throws {
        let whisper = StubTranscriber(text: "Thank you.")
        let assembly = try await session(whisper).finish(tail: chunk(0, final: true), voicedSeconds: 0.1)
        #expect(assembly.text.isEmpty && assembly.chunkTexts == ["Thank you."])
    }

    @Test func progressiveChunksJoinWithTailPromptsAndTwoInFlight() async throws {
        let active = Mutex((now: 0, peak: 0))
        let whisper = StubTranscriber { request, call in
            active.withLock { $0.now += 1; $0.peak = max($0.peak, $0.now) }
            try await Task.sleep(for: .milliseconds(150))
            active.withLock { $0.now -= 1 }
            let texts = ["We should move the cron job", "the cron job to the edge and", "then redeploy it."]
            let index = request.prompt?.contains("edge and") == true ? 2 : (request.prompt?.contains("cron job") == true ? 1 : 0)
            _ = call
            return TranscriptionResponse(text: texts[index], model: request.model, latency: 0.15, rateLimit: nil)
        }
        let s = session(whisper)
        await s.submit(chunk(0))
        await s.drain()   // chunk 0 finishes while the user keeps talking
        await s.submit(chunk(1))
        await s.drain()
        let assembly = try await s.finish(tail: chunk(2, final: true), voicedSeconds: 3)
        #expect(assembly.text == "We should move the cron job to the edge and then redeploy it.")
        #expect(assembly.requests == 3 && assembly.chunkTexts.count == 3)
        let prompts = whisper.requests.map { $0.prompt ?? "" }
        #expect(prompts[0] == "Supabase, Groq.")
        #expect(prompts[1] == "Supabase, Groq. We should move the cron job")
        #expect(prompts[2].hasSuffix(" to the edge and"))   // the guarded text of chunk 1
        #expect(active.withLock { $0.peak } <= 2)
    }

    @Test func atMostTwoRequestsInFlight() async throws {
        let active = Mutex((now: 0, peak: 0))
        let whisper = StubTranscriber { request, _ in
            active.withLock { $0.now += 1; $0.peak = max($0.peak, $0.now) }
            try await Task.sleep(for: .milliseconds(100))
            active.withLock { $0.now -= 1 }
            return TranscriptionResponse(text: "part", model: request.model, latency: 0.1, rateLimit: nil)
        }
        let s = session(whisper, prompt: nil)
        for i in 0..<4 { await s.submit(chunk(i)) }
        let assembly = try await s.finish(tail: chunk(4, final: true), voicedSeconds: 5)
        #expect(assembly.requests == 5)
        #expect(active.withLock { $0.peak } == 2)
    }

    @Test func cancelKeepsTextsThatArrived() async throws {
        let whisper = StubTranscriber { request, call in
            if call > 0 { try await Task.sleep(for: .seconds(10)) }
            return TranscriptionResponse(text: "First part arrived.", model: request.model, latency: 0.01, rateLimit: nil)
        }
        let s = session(whisper)
        await s.submit(chunk(0))
        var waited = 0
        while await s.partialAssembly() == nil, waited < 50 {
            try await Task.sleep(for: .milliseconds(10))
            waited += 1
        }
        await s.submit(chunk(1))
        try await Task.sleep(for: .milliseconds(50))
        await s.cancel()
        let partial = try #require(await s.partialAssembly())
        #expect(partial.text == "First part arrived.")
        await #expect(throws: GroqError.cancelled) { try await s.finish(tail: chunk(2, final: true), voicedSeconds: 2) }
    }

    @Test func offlineTranscribePlansChunks() async throws {
        let whisper = StubTranscriber(text: "Hello there.")
        let assembly = try await TranscriptionSession.transcribe(
            Fixtures.speech(seconds: 2), transcriber: whisper, quota: QuotaTracker(), config: PipelineConfig(),
            glossaryPrompt: nil)
        #expect(assembly.text == "Hello there." && assembly.requests >= 1)
        #expect(TranscriptionSession.split(PCMAudio()).count == 1)
    }

    @Test func promptCompositionDropsGlossaryTermsFirst() {
        let glossary = (0..<150).map { "Term\($0)" }.joined(separator: ", ") + "."
        let tail = String(repeating: "word ", count: 40).trimmingCharacters(in: .whitespaces)
        let prompt = TranscriptionSession.composePrompt(glossary: glossary, tail: tail) ?? ""
        #expect(prompt.unicodeScalars.count <= 896)
        #expect(prompt.hasPrefix("Term0, Term1") && prompt.hasSuffix(tail))
        #expect(TranscriptionSession.composePrompt(glossary: nil, tail: nil) == nil)
        #expect(TranscriptionSession.composePrompt(glossary: "A, B.", tail: nil) == "A, B.")
        let huge = String(repeating: "longword ", count: 200)
        #expect((TranscriptionSession.composePrompt(glossary: "A.", tail: huge)?.unicodeScalars.count ?? 0) <= 896)
    }
}
