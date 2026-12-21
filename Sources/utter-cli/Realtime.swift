import Foundation
import UtterCore

// `transcribe --realtime`: replays a recording at 1x through the live session, chunk cuts at the moments the
// recorder would make them, and times release like the app (SPEC 11.3). With progressive cleanup (SPEC 5.11),
// prefix parts are cleaned during the replay exactly as while recording.

enum ProgressiveMode: String {
    case on, off
    /// One replay: the progressive release, then one full cleanup of the same transcript for comparison.
    case both
}

struct RealtimeChunk {
    var chunk: AudioChunk
    /// Seconds from the start of the take at which the recorder emits the chunk.
    var readyAt: Double
}

/// The planner fed frame by frame, as while recording: each cut with the moment it was decided.
func realtimeChunks(_ audio: PCMAudio) -> [RealtimeChunk] {
    var planner = ChunkPlanner()
    var cuts: [(sample: Int, at: Double)] = []
    for (i, frame) in VoiceActivityDetector.analyze(audio).enumerated() {
        for cut in planner.feed([frame]) {
            let sample = cut * VoiceActivityDetector.frameSamples
            guard sample > (cuts.last?.sample ?? 0), sample < audio.samples.count else { continue }
            cuts.append((sample, Double(i + 1) * VoiceActivityDetector.frameDuration))
        }
    }
    let bounds = [0] + cuts.map(\.sample) + [audio.samples.count]
    return (0..<(bounds.count - 1)).map { i in
        let chunk = AudioChunk(index: i, isFinal: i == bounds.count - 2,
                               audio: PCMAudio(samples: Array(audio.samples[bounds[i]..<bounds[i + 1]])),
                               startOffset: Double(bounds[i]) / PCMAudio.sampleRate)
        return RealtimeChunk(chunk: chunk, readyAt: i < cuts.count ? cuts[i].at : audio.duration)
    }
}

func elapsedMs(since start: ContinuousClock.Instant) -> Double {
    let d = ContinuousClock.now - start
    return Double(d.components.seconds) * 1_000 + Double(d.components.attoseconds) / 1e15
}

/// Every chat token a result spent, prefix parts included.
func tokens(_ result: DictationResult) -> Int {
    let unused = result.progressive.map { $0.used ? 0 : $0.prefixTokens } ?? 0
    return (result.usage?.totalTokens ?? 0) + unused
}

func describeRealtime(_ result: DictationResult, keyUpMs: Double, prefix: String, into report: inout Report) {
    report.add("\(prefix) final", result.finalText)
    report.add("\(prefix) llm output", result.llmOutput)
    report.add("\(prefix) fallback", result.fallbackReason?.rawValue)
    report.add("\(prefix) key-up ms", ms(keyUpMs))
    report.add("\(prefix) cleanup ms", ms(result.timings.cleanupMs))
    report.add("\(prefix) tokens", tokens(result))
    if let progressive = result.progressive {
        report.add("\(prefix) progressive", [
            "parts": progressive.parts, "used": progressive.used, "prefix words": progressive.prefixWords,
            "tail words": progressive.tailWords, "prefix tokens": progressive.prefixTokens,
            "waited ms": Int(progressive.waitedMs), "fallback": progressive.fallback?.rawValue ?? "-",
        ] as [String: Any])
    }
}

func replayRealtime(_ options: Options, groq: CountingGroq, quota: QuotaTracker, pipeline: DictationPipeline,
                    lexicon: Lexicon, style: AppStyle) async throws {
    let config = options.config
    for path in options.positional {
        let url = URL(fileURLWithPath: path)
        let pcm: PCMAudio
        do { pcm = try AudioCodec.decode(contentsOf: url) } catch {
            throw Failure(code: 2, message: "cannot read \(path)")
        }
        let frames = VoiceActivityDetector.analyze(pcm)
        let voiced = frames.isEmpty ? pcm.duration : VoiceActivityDetector.voicedDuration(frames)
        var report = Report()
        report.add("file", url.lastPathComponent)
        report.add("audio s", String(format: "%.1f", pcm.duration))
        guard frames.isEmpty || VoiceActivityDetector.longestVoicedRun(frames) >= 0.25 else {
            report.add("result", "no speech, no API call")
            report.print(json: options.json)
            continue
        }

        let chunks = realtimeChunks(pcm)
        let useProgressive = config.progressiveCleanup && config.cleanupEnabled && pipeline.supportsProgressive
        var tuning = ProgressiveCleanup.Tuning()
        if let ratio = options.maxTokenRatio { tuning.maxTokenRatio = ratio }
        let progressive = useProgressive
            ? ProgressiveCleanup(pipeline: pipeline, lexicon: lexicon, config: config, tuning: tuning) : nil
        await progressive?.setStyle(style)
        var onCommit: (@Sendable (String) -> Void)?
        if let progressive { onCommit = { text in Task { await progressive.commit(text) } } }
        let session = TranscriptionSession(takeID: TakeID(), transcriber: groq, quota: quota, config: config,
                                           glossaryPrompt: lexicon.whisperPrompt(), onCommit: onCommit)

        let start = ContinuousClock.now
        for item in chunks.dropLast() {
            try? await Task.sleep(until: start + .seconds(item.readyAt), clock: .continuous)
            await session.submit(item.chunk)
        }
        try? await Task.sleep(until: start + .seconds(pcm.duration), clock: .continuous)

        // Release: from here on everything is on the user's clock.
        let keyUp = ContinuousClock.now
        progressive?.freeze()
        let assembly: TranscriptAssembly
        do {
            assembly = try await session.finish(tail: chunks[chunks.count - 1].chunk, voicedSeconds: voiced)
        } catch {
            report.add("error", "\(error)")
            report.print(json: options.json)
            if case GroqError.rateLimited = error { throw Failure(code: 4, message: "Whisper rate limited, stopping") }
            continue
        }
        let whisperMs = elapsedMs(since: keyUp)
        let context = DictationContext(takeID: TakeID(), mode: .dictation, target: options.target, style: style)
        let result = await pipeline.finish(transcript: assembly, context: context, lexicon: lexicon, config: config,
                                           progressive: progressive)
        let keyUpMs = elapsedMs(since: keyUp)

        report.add("chunks", chunks.count)
        report.add("chunk ready s", chunks.dropLast().map { String(format: "%.1f", $0.readyAt) }.joined(separator: ", "))
        report.add("requests", assembly.requests)
        report.add("style", style.rawValue)
        report.add("raw", assembly.text)
        report.add("rules text", result.rulesText)
        report.add("whisper ms", ms(whisperMs))
        describeRealtime(result, keyUpMs: keyUpMs, prefix: options.progressive == .off ? "off" : "on", into: &report)

        if options.progressive == .both {
            if result.progressive != nil {
                // One full cleanup of the same transcript, as the old path would have run it at release.
                let offStart = ContinuousClock.now
                let off = await pipeline.finish(transcript: assembly, context: context, lexicon: lexicon, config: config)
                describeRealtime(off, keyUpMs: whisperMs + elapsedMs(since: offStart), prefix: "off",
                                 into: &report)
                report.add("same text", off.finalText == result.finalText)
            } else {
                report.add("off", "progressive never started: the release is the old path")
            }
        }
        report.print(json: options.json)
        if [.rateLimited, .cooldown, .tokensPerMinute].contains(result.fallbackReason) {
            throw Failure(code: 4, message: "cleanup rate limited, stopping")
        }
    }
    let calls = groq.calls.withLock { $0 }
    FileHandle.standardError.write(Data("Groq calls: \(calls.whisper) Whisper, \(calls.chat) chat\n".utf8))
}
