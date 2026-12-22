import Foundation

/// Whisper for one take: progressive chunks while recording, the tail at release, joined text at the end.
public actor TranscriptionSession {
    struct ChunkResult: Sendable {
        var index: Int
        /// Whisper's text before the hallucination guard (shown in History).
        var raw: String
        /// After the guard; empty when the chunk was silence or a hallucination.
        var text: String
        var model: WhisperModel?
    }

    private struct Prepared: Sendable {
        var audio: EncodedAudio?
        var voicedSeconds: TimeInterval?
        var encodeMs: Double
    }

    static let maxInFlight = 2
    static let tailWords = 40

    private let takeID: TakeID
    private let transcriber: any TranscriptionService
    private let quota: QuotaTracker
    private let config: PipelineConfig
    private let glossaryPrompt: String?
    private let onCommit: (@Sendable (String) -> Void)?

    private var tasks: [Int: Task<ChunkResult, Error>] = [:]
    private var arrived: [Int: ChunkResult] = [:]
    private var inFlight = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var cancelled = false
    private var requests = 0
    private var uploadedSeconds = 0.0
    private var usedFallback = false
    private var firstPrompt: String?
    private var finishStarted: ContinuousClock.Instant?
    /// Chunks joined in index order up to the first one still in flight (SPEC 5.5, 5.11).
    private var committed = ""
    private var committedChunks = 0

    /// Trim and encode time of the tail, set by `finish`.
    public private(set) var tailEncodeMs: Double?

    /// `onCommit` sees the committed text each time it grows while recording (progressive cleanup, SPEC 5.11).
    /// It runs on the session's executor, so it must return quickly.
    public init(takeID: TakeID, transcriber: any TranscriptionService, quota: QuotaTracker,
                config: PipelineConfig, glossaryPrompt: String?,
                onCommit: (@Sendable (String) -> Void)? = nil) {
        self.takeID = takeID
        self.transcriber = transcriber
        self.quota = quota
        self.config = config
        self.glossaryPrompt = glossaryPrompt.flatMap { $0.isEmpty ? nil : $0 }
        self.onCommit = onCommit
    }

    /// Non-final chunk: trimmed, encoded and uploaded in the background (at most 2 requests in flight).
    public func submit(_ chunk: AudioChunk) {
        guard !cancelled, finishStarted == nil, tasks[chunk.index] == nil else { return }
        tasks[chunk.index] = Task { try await self.process(chunk, takeVoiced: nil, isOnlyChunk: false) }
    }

    /// Sends the tail, waits for every chunk, joins and guards. Throws `GroqError` when speech failed
    /// (or `AudioCodecError` when the audio could not be encoded).
    public func finish(tail: AudioChunk, voicedSeconds: TimeInterval) async throws -> TranscriptAssembly {
        let start = ContinuousClock.now
        finishStarted = start
        guard !cancelled else { throw GroqError.cancelled }
        var last = tail
        last.index = max(tail.index, (tasks.keys.max() ?? -1) + 1)
        last.isFinal = true
        let isOnly = tasks.isEmpty
        tasks[last.index] = Task { try await self.process(last, takeVoiced: voicedSeconds, isOnlyChunk: isOnly) }

        var results: [ChunkResult] = []
        var failure: Error?
        for index in tasks.keys.sorted() {
            guard let task = tasks[index] else { continue }
            do {
                results.append(try await task.value)
            } catch {
                failure = failure ?? error
            }
        }
        if let failure { throw Self.mapped(failure) }
        if cancelled { throw GroqError.cancelled }
        return assembly(results, postReleaseMs: TextTools.milliseconds(since: start))
    }

    /// Cancels in-flight uploads. Texts that already arrived are kept for `partialAssembly()`.
    public func cancel() {
        cancelled = true
        for task in tasks.values { task.cancel() }
        let pending = waiters
        waiters.removeAll()
        inFlight += pending.count
        for waiter in pending { waiter.resume() }
    }

    public func partialAssembly() -> TranscriptAssembly? {
        guard !arrived.isEmpty else { return nil }
        return assembly(arrived.keys.sorted().compactMap { arrived[$0] }, postReleaseMs: 0)
    }

    /// Waits until every chunk submitted so far has finished (yapnip-cli uses it to time the tail alone).
    public func drain() async {
        for task in tasks.values { _ = try? await task.value }
    }

    /// Retry, Undo and yapnip-cli: plans chunks offline and runs them like a live take.
    public static func transcribe(_ audio: PCMAudio, transcriber: any TranscriptionService, quota: QuotaTracker,
                                  config: PipelineConfig, glossaryPrompt: String?) async throws -> TranscriptAssembly {
        let session = TranscriptionSession(takeID: TakeID(), transcriber: transcriber, quota: quota, config: config,
                                           glossaryPrompt: glossaryPrompt)
        let chunks = split(audio)
        for chunk in chunks.dropLast() { await session.submit(chunk) }
        let frames = VoiceActivityDetector.analyze(audio)
        let voiced = frames.isEmpty ? audio.duration : VoiceActivityDetector.voicedDuration(frames)
        return try await session.finish(tail: chunks[chunks.count - 1], voicedSeconds: voiced)
    }

    /// Cuts `audio` at the offline plan of `ChunkPlanner`; always at least one (final) chunk.
    public static func split(_ audio: PCMAudio) -> [AudioChunk] {
        let cuts = Array(Set(ChunkPlanner.plan(audio).filter { $0 > 0 && $0 < audio.samples.count })).sorted()
        let bounds = [0] + cuts + [audio.samples.count]
        return (0..<(bounds.count - 1)).map { i in
            AudioChunk(index: i, isFinal: i == bounds.count - 2,
                       audio: PCMAudio(samples: Array(audio.samples[bounds[i]..<bounds[i + 1]])),
                       startOffset: Double(bounds[i]) / PCMAudio.sampleRate)
        }
    }

    /// Whisper deadline: 3 s plus 0.05 s per uploaded second.
    static func timeout(forAudioSeconds seconds: Double) -> TimeInterval { 3 + 0.05 * seconds }

    // MARK: - One chunk

    private func process(_ chunk: AudioChunk, takeVoiced: TimeInterval?, isOnlyChunk: Bool) async throws -> ChunkResult {
        await acquireSlot()
        defer { releaseSlot() }
        guard !cancelled else { throw GroqError.cancelled }

        let prepared = try await Self.prepare(chunk, format: config.uploadFormat, checkVoiced: !isOnlyChunk)
        if chunk.isFinal { tailEncodeMs = prepared.encodeMs }
        guard let audio = prepared.audio else {
            return remember(ChunkResult(index: chunk.index, raw: "", text: "", model: nil))
        }
        let previousTail = newestText(before: chunk.index).map { TranscriptJoiner.tail(of: $0, words: Self.tailWords) }
        let prompt = Self.composePrompt(glossary: glossaryPrompt, tail: previousTail)
        if firstPrompt == nil { firstPrompt = prompt }
        uploadedSeconds += audio.duration

        let response = try await transcribeWithFallback(audio, prompt: prompt)
        // A single-chunk take uses the recorder's figure for the whole take; chunks use their own VAD.
        let voiced = (isOnlyChunk ? takeVoiced : nil) ?? prepared.voicedSeconds ?? takeVoiced ?? audio.duration
        let text = HallucinationGuard.filter(response.text, voicedSeconds: voiced, glossaryPrompt: glossaryPrompt,
                                             previousTail: previousTail)
        return remember(ChunkResult(index: chunk.index, raw: response.text.trimmingCharacters(in: .whitespaces),
                                    text: text, model: response.model))
    }

    private func remember(_ result: ChunkResult) -> ChunkResult {
        arrived[result.index] = result
        publishCommitted()
        return result
    }

    /// Joins newly contiguous chunks onto the committed text. `TranscriptJoiner.join` only ever appends,
    /// so the committed text is always a prefix of the final transcript. Stops at release.
    private func publishCommitted() {
        guard let onCommit, finishStarted == nil, !cancelled else { return }
        let order = tasks.keys.sorted()
        var grew = false
        while committedChunks < order.count, let next = arrived[order[committedChunks]] {
            committed = TranscriptJoiner.join([committed, next.text])
            committedChunks += 1
            grew = true
        }
        if grew { onCommit(committed) }
    }

    /// Trims silence and encodes off the actor. nil audio means there is nothing worth uploading.
    @concurrent
    private static func prepare(_ chunk: AudioChunk, format: AudioUploadFormat, checkVoiced: Bool) async throws -> Prepared {
        let start = ContinuousClock.now
        let frames = VoiceActivityDetector.analyze(chunk.audio)
        if checkVoiced, !frames.isEmpty, VoiceActivityDetector.longestVoicedRun(frames) < 0.25 {
            return Prepared(audio: nil, voicedSeconds: 0, encodeMs: TextTools.milliseconds(since: start))
        }
        let trimmed = frames.isEmpty ? chunk.audio : SilenceTrimmer.trim(chunk.audio, frames: frames)
        guard !trimmed.samples.isEmpty else {
            return Prepared(audio: nil, voicedSeconds: 0, encodeMs: TextTools.milliseconds(since: start))
        }
        let encoded = try AudioCodec.encode(trimmed, as: format)
        return Prepared(audio: encoded, voicedSeconds: frames.isEmpty ? nil : VoiceActivityDetector.voicedDuration(frames),
                        encodeMs: TextTools.milliseconds(since: start))
    }

    /// Turbo 429 tries v3 once (separate limits). When both are limited, waits up to 3 s once, else throws.
    private func transcribeWithFallback(_ audio: EncodedAudio, prompt: String?) async throws -> TranscriptionResponse {
        let preferred = config.whisperModel
        var model = preferred
        if await quota.cooldownRemaining(model: preferred.rawValue) != nil,
           await quota.cooldownRemaining(model: preferred.other.rawValue) == nil {
            model = preferred.other
        }
        var triedOther = model != preferred
        var waited = false
        var retryAfter: [WhisperModel: TimeInterval] = [:]
        while true {
            guard !cancelled, !Task.isCancelled else { throw GroqError.cancelled }
            requests += 1
            let request = TranscriptionRequest(audio: audio, model: model, prompt: prompt,
                                               timeout: Self.timeout(forAudioSeconds: audio.duration))
            do {
                let response = try await transcriber.transcribe(request)
                await quota.recordWhisper(model: model, audioSeconds: audio.duration, rateLimit: response.rateLimit)
                if model != preferred { usedFallback = true }
                return response
            } catch GroqError.rateLimited(let after) {
                await quota.recordRateLimited(model: model.rawValue, retryAfter: after)
                if let after { retryAfter[model] = after }
                if !triedOther {
                    triedOther = true
                    model = model.other
                    continue
                }
                let soonest = retryAfter.min { $0.value < $1.value }
                if !waited, let soonest, soonest.value <= 3 {
                    waited = true
                    try? await Task.sleep(for: .seconds(soonest.value))
                    model = soonest.key
                    continue
                }
                throw GroqError.rateLimited(retryAfter: soonest?.value ?? after)
            }
        }
    }

    /// Glossary plus the previous chunk's words, at most 896 characters, dropping glossary terms from the end first.
    static func composePrompt(glossary: String?, tail: String?,
                              maxCharacters: Int = GroqEndpoint.whisperPromptMaxCharacters) -> String? {
        let tail = tail?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var terms = HallucinationGuard.glossaryTerms(glossary)
        func render() -> String {
            let head = terms.isEmpty ? "" : terms.joined(separator: ", ") + "."
            return [head, tail].filter { !$0.isEmpty }.joined(separator: " ")
        }
        var prompt = render()
        while prompt.unicodeScalars.count > maxCharacters, !terms.isEmpty {
            terms.removeLast()
            prompt = render()
        }
        if prompt.unicodeScalars.count > maxCharacters {
            var words = tail.split(separator: " ")
            while !words.isEmpty, words.joined(separator: " ").unicodeScalars.count > maxCharacters { words.removeFirst() }
            prompt = words.joined(separator: " ")
        }
        return prompt.isEmpty ? nil : prompt
    }

    private func newestText(before index: Int) -> String? {
        arrived.keys.filter { $0 < index }.sorted().reversed()
            .compactMap { arrived[$0]?.text }.first { !$0.isEmpty }
    }

    private func assembly(_ results: [ChunkResult], postReleaseMs: Double) -> TranscriptAssembly {
        TranscriptAssembly(text: TranscriptJoiner.join(results.map(\.text)),
                           chunkTexts: results.map(\.raw).filter { !$0.isEmpty },
                           model: results.last(where: { $0.model != nil })?.model ?? config.whisperModel,
                           requests: requests, uploadedSeconds: uploadedSeconds, postReleaseMs: postReleaseMs,
                           whisperPrompt: firstPrompt, usedFallbackModel: usedFallback)
    }

    // MARK: - In-flight limit

    private func acquireSlot() async {
        if inFlight < Self.maxInFlight || cancelled {
            inFlight += 1
            return
        }
        await withCheckedContinuation { waiters.append($0) }   // releaseSlot hands its slot over
    }

    private func releaseSlot() {
        if waiters.isEmpty {
            inFlight -= 1
        } else {
            waiters.removeFirst().resume()
        }
    }

    static func mapped(_ error: Error) -> Error {
        if error is GroqError || error is AudioCodecError { return error }
        return GroqClient.map(error)
    }
}

extension FailureReason {
    /// History failure for a speech error; nil for a cancellation.
    public init?(error: Error) {
        if error is AudioCodecError {
            self = .audio
            return
        }
        switch GroqClient.map(error) {
        case .cancelled: return nil
        case .missingKey: self = .missingKey
        case .unauthorized: self = .unauthorized
        case .rateLimited: self = .speechRateLimited
        case .timeout: self = .timeout
        case .offline, .transport: self = .offline
        case .server, .badRequest, .invalidPrompt, .decoding: self = .server
        }
    }
}
