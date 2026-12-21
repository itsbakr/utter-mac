import Foundation
import Synchronization
@testable import UtterCore

/// Scripted Whisper: `handler` sees each request and its 0-based call number.
final class StubTranscriber: TranscriptionService {
    typealias Handler = @Sendable (TranscriptionRequest, Int) async throws -> TranscriptionResponse

    private let handler: Handler
    private let log = Mutex<[TranscriptionRequest]>([])

    init(_ handler: @escaping Handler) { self.handler = handler }

    /// Always answers `text` on any model.
    convenience init(text: String) {
        self.init { request, _ in
            TranscriptionResponse(text: text, model: request.model, latency: 0.01, rateLimit: nil)
        }
    }

    var requests: [TranscriptionRequest] { log.withLock { $0 } }

    func transcribe(_ request: TranscriptionRequest) async throws -> TranscriptionResponse {
        let call = log.withLock { log in
            log.append(request)
            return log.count - 1
        }
        return try await handler(request, call)
    }
}

/// Scripted chat completions.
final class StubCleaner: CleanupService {
    typealias Handler = @Sendable (ChatRequest) async throws -> ChatResponse

    private let handler: Handler
    private let log = Mutex<[ChatRequest]>([])

    init(_ handler: @escaping Handler) { self.handler = handler }

    /// Answers `text` with the given finish reason.
    convenience init(text: String, finishReason: String = "stop") {
        self.init { request in
            ChatResponse(text: text, finishReason: finishReason, usage: TokenUsage(promptTokens: 700, completionTokens: 40),
                         latency: 0.01, model: request.model, rateLimit: nil)
        }
    }

    /// Echoes the transcript back as the "cleaned" text.
    static func echo() -> StubCleaner {
        StubCleaner { request in
            let user = request.user
            let start = user.range(of: "<transcript>")?.upperBound ?? user.startIndex
            let end = user.range(of: "</transcript>")?.lowerBound ?? user.endIndex
            return ChatResponse(text: String(user[start..<end]), finishReason: "stop",
                                usage: TokenUsage(promptTokens: 700, completionTokens: 40), latency: 0.01,
                                model: request.model, rateLimit: nil)
        }
    }

    var requests: [ChatRequest] { log.withLock { $0 } }

    func complete(_ request: ChatRequest) async throws -> ChatResponse {
        log.withLock { $0.append(request) }
        return try await handler(request)
    }
}

enum Fixtures {
    static func url(_ name: String) -> URL? {
        Bundle.module.url(forResource: "Fixtures", withExtension: nil)?.appending(path: name)
    }

    static func decode<T: Decodable>(_ type: T.Type, _ name: String) throws -> T {
        guard let url = url(name) else { throw CocoaError(.fileNoSuchFile) }
        return try JSONDecoder().decode(type, from: Data(contentsOf: url))
    }

    /// The prompts shipped in the UtterCore bundle.
    static func prompts() throws -> PromptLibrary { try PromptLibrary.load() }

    static func assembly(_ text: String, model: WhisperModel = .turbo) -> TranscriptAssembly {
        TranscriptAssembly(text: text, chunkTexts: [text], model: model, requests: 1, uploadedSeconds: 5,
                           postReleaseMs: 250, whisperPrompt: nil, usedFallbackModel: false)
    }

    static func context(style: AppStyle = .general, bundleID: String? = "com.conductor.app",
                        mode: DictationMode = .dictation) -> DictationContext {
        DictationContext(takeID: TakeID(), mode: mode,
                         target: TargetApp(bundleID: bundleID, name: "App", pid: 1,
                                           traits: StyleResolver.traits(bundleID: bundleID)),
                         style: style)
    }

    /// A tone burst long enough to count as speech for any reasonable VAD.
    static func speech(seconds: Double) -> PCMAudio {
        let count = Int(seconds * PCMAudio.sampleRate)
        return PCMAudio(samples: (0..<count).map { i in
            Int16(8_000 * sin(Double(i) * 2 * .pi * 220 / PCMAudio.sampleRate))
        })
    }

    static let devLexicon = Lexicon(entries: [
        DictionaryEntry(term: "Supabase", heardAs: ["super base", "supa base"], starred: true),
        DictionaryEntry(term: "Claude Code", heardAs: ["clawed code", "cloud code"]),
        DictionaryEntry(term: "Groq", heardAs: ["grok"]),
        DictionaryEntry(term: "useEffect"),
        DictionaryEntry(term: "Next.js"),
        DictionaryEntry(term: "Conductor"),
        DictionaryEntry(term: "Slack"),
        DictionaryEntry(term: "Tailwind"),
    ])
}
