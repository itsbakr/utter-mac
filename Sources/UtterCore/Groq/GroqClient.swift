import Foundation
import Synchronization

/// One keep-alive URLSession for Whisper and chat. Sendable; safe to share.
public final class GroqClient: TranscriptionService, CleanupService, Sendable {
    private let apiKey: @Sendable () -> String?
    private let baseURL: URL
    private let session: URLSession
    private let lastActivity = Mutex<Date?>(nil)

    /// `apiKey` is read per request (Keychain in the app, env or .env in yapnip-cli). It is never logged.
    public init(apiKey: @escaping @Sendable () -> String?, baseURL: URL = GroqEndpoint.baseURL,
                session: URLSession = GroqClient.makeSession()) {
        self.apiKey = apiKey
        self.baseURL = baseURL
        self.session = session
    }

    public static func makeSession(protocolClasses: [AnyClass]? = nil) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpAdditionalHeaders = ["User-Agent": AppIdentity.userAgent]
        config.httpMaximumConnectionsPerHost = 4
        config.waitsForConnectivity = false
        if let protocolClasses { config.protocolClasses = protocolClasses }
        return URLSession(configuration: config)
    }

    /// One retry without the prompt on `invalid_prompt`, and one immediate retry on a timeout,
    /// transport error or 5xx. A 429 is left to the caller, which knows the other model.
    public func transcribe(_ request: TranscriptionRequest) async throws -> TranscriptionResponse {
        guard let key = currentKey() else { throw GroqError.missingKey }
        var prompt = request.prompt.flatMap { $0.isEmpty ? nil : $0 }
        var retried = false
        while true {
            do {
                return try await transcribeOnce(request, prompt: prompt, key: key)
            } catch let error as GroqError {
                if error == .invalidPrompt, prompt != nil {
                    prompt = nil
                } else if error.isTransient, !retried, !Task.isCancelled {
                    retried = true
                } else {
                    throw error
                }
            }
        }
    }

    public func complete(_ request: ChatRequest) async throws -> ChatResponse {
        guard let key = currentKey() else { throw GroqError.missingKey }
        let body = GroqDTOs.ChatBody(
            model: request.model,
            messages: [.init(role: "system", content: request.system), .init(role: "user", content: request.user)],
            temperature: GroqEndpoint.cleanupTemperature,
            reasoningEffort: request.reasoningEffort
                ?? (request.model.contains("qwen") ? GroqEndpoint.cleanupReasoningEffort : nil),
            maxCompletionTokens: request.maxCompletionTokens,
            stream: false,
            responseFormat: request.responseFormat.map { .init(type: $0.rawValue) },
            includeReasoning: request.includeReasoning)
        var urlRequest = makeRequest("chat/completions", method: "POST", key: key, timeout: request.timeout)
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = try? JSONEncoder().encode(body)

        let reply = try await send(urlRequest, deadline: request.timeout,
                                   recoverRejectedJSON: request.recoverRejectedJSON && request.responseFormat == .jsonObject)
        if let generation = reply.rejectedJSON {
            return ChatResponse(text: generation, finishReason: ChatResponse.rejectedJSON, usage: nil,
                                latency: reply.latency, model: request.model, rateLimit: reply.rateLimit)
        }
        guard let dto = try? JSONDecoder().decode(GroqDTOs.Chat.self, from: reply.data),
              let choice = dto.choices.first else { throw GroqError.decoding }
        return ChatResponse(text: choice.message.content ?? "", finishReason: choice.finishReason,
                            usage: dto.usage.map { TokenUsage(promptTokens: $0.promptTokens,
                                                              completionTokens: $0.completionTokens) },
                            latency: reply.latency, model: request.model, rateLimit: reply.rateLimit)
    }

    /// Fire-and-forget GET /models when nothing was sent for `idleThreshold` seconds (warms DNS, TCP and TLS).
    public func prewarmIfIdle(idleThreshold: TimeInterval = 30) {
        let now = Date()
        let idle = lastActivity.withLock { last -> Bool in
            if let last, now.timeIntervalSince(last) < idleThreshold { return false }
            last = now
            return true
        }
        guard idle, let key = currentKey() else { return }
        let request = makeRequest("models", method: "GET", key: key, timeout: 5)
        let session = session
        Task.detached(priority: .utility) {
            _ = try? await withDeadline(5) { try await Self.fetch(session, request) }
        }
    }

    /// GET /models with `key` (or the stored key). True only on HTTP 200.
    public func testKey(_ key: String? = nil) async -> Bool {
        guard let key = Self.clean(key) ?? currentKey() else { return false }
        let request = makeRequest("models", method: "GET", key: key, timeout: 5)
        guard let reply = try? await send(request, deadline: 5) else { return false }
        return reply.status == 200
    }

    // MARK: - Requests

    private func transcribeOnce(_ request: TranscriptionRequest, prompt: String?, key: String) async throws
        -> TranscriptionResponse {
        var form = Multipart()
        form.addFile(name: "file", filename: request.audio.filename, mimeType: request.audio.format.mimeType,
                     data: request.audio.data)
        form.addField("model", request.model.rawValue)
        form.addField("language", GroqEndpoint.whisperLanguage)
        form.addField("temperature", String(GroqEndpoint.whisperTemperature))
        form.addField("response_format", request.responseFormat.rawValue)
        if request.wordTimestamps, request.responseFormat == .verboseJSON {
            form.addField("timestamp_granularities[]", "word")
            form.addField("timestamp_granularities[]", "segment")
        }
        if let prompt { form.addField("prompt", prompt) }
        var urlRequest = makeRequest("audio/transcriptions", method: "POST", key: key, timeout: request.timeout)
        urlRequest.setValue(form.contentType, forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = form.finalized()

        let reply = try await send(urlRequest, deadline: request.timeout)
        guard let dto = try? JSONDecoder().decode(GroqDTOs.Transcription.self, from: reply.data) else {
            throw GroqError.decoding
        }
        let segments = dto.segments.map { segments in
            segments.map { WhisperSegment(start: $0.start, end: $0.end, text: $0.text, noSpeechProbability: $0.noSpeechProb,
                                          averageLogProbability: $0.avgLogprob, compressionRatio: $0.compressionRatio) }
        }
        let words = dto.words.map { words in words.map { WhisperWord(text: $0.word, start: $0.start, end: $0.end) } }
        return TranscriptionResponse(text: dto.text, model: request.model, latency: reply.latency,
                                     rateLimit: reply.rateLimit, segments: segments, words: words)
    }

    private struct Reply: @unchecked Sendable {
        let data: Data
        let response: HTTPURLResponse
        var status: Int { response.statusCode }
        var latency: TimeInterval = 0
        var rateLimit: RateLimitSnapshot?
        var rejectedJSON: String?
    }

    /// Sends with a total deadline, maps transport failures and HTTP errors to `GroqError`.
    private func send(_ request: URLRequest, deadline: TimeInterval, recoverRejectedJSON: Bool = false) async throws
        -> Reply {
        lastActivity.withLock { $0 = Date() }
        let start = ContinuousClock.now
        let session = session
        var reply: Reply
        do {
            reply = try await withDeadline(deadline) { try await Self.fetch(session, request) }
        } catch {
            throw Self.map(error)
        }
        reply.latency = TextTools.milliseconds(since: start) / 1_000
        let rateLimit = RateLimitSnapshot.parse(headers: reply.response.allHeaderFields)
        reply.rateLimit = rateLimit
        if recoverRejectedJSON, reply.status == 400,
           let body = try? JSONDecoder().decode(GroqDTOs.ErrorEnvelope.self, from: reply.data),
           body.error.code == ChatResponse.rejectedJSON,
           let generation = body.error.failedGeneration, !generation.isEmpty {
            // The model output follows the response path so no generated text becomes part of a GroqError.
            reply.rejectedJSON = generation
            return reply
        }
        if let error = Self.error(status: reply.status, data: reply.data, rateLimit: rateLimit) { throw error }
        return reply
    }

    private static func fetch(_ session: URLSession, _ request: URLRequest) async throws -> Reply {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw GroqError.transport("no HTTP response") }
        return Reply(data: data, response: http)
    }

    private func makeRequest(_ path: String, method: String, key: String, timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: baseURL.appending(path: path))
        request.httpMethod = method
        request.timeoutInterval = max(1, timeout)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue(AppIdentity.userAgent, forHTTPHeaderField: "User-Agent")
        return request
    }

    private func currentKey() -> String? { Self.clean(apiKey()) }

    private static func clean(_ key: String?) -> String? {
        guard let key = key?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else { return nil }
        return key
    }

    // MARK: - Error mapping (SPEC 5.4)

    static func map(_ error: Error) -> GroqError {
        if let error = error as? GroqError { return error }
        if error is CancellationError { return .cancelled }
        if let error = error as? URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .dataNotAllowed: return .offline
            case .cancelled: return .cancelled
            case .timedOut: return .timeout
            default: return .transport("URLError \(error.code.rawValue)")
            }
        }
        return .transport(String(describing: type(of: error)))
    }

    static func error(status: Int, data: Data, rateLimit: RateLimitSnapshot) -> GroqError? {
        let body = try? JSONDecoder().decode(GroqDTOs.ErrorEnvelope.self, from: data)
        switch status {
        case 200..<300:
            return nil
        case 401:
            return .unauthorized
        case 429:
            let hinted = body?.error.message.flatMap(retryHint)
            return .rateLimited(retryAfter: rateLimit.cooldownAfterRateLimit ?? hinted)
        case 400 where body?.error.code == "invalid_prompt":
            return .invalidPrompt
        case 400..<500:
            let message = body?.error.message.map { String($0.prefix(200)) } ?? "HTTP \(status)"
            return .badRequest(status: status, message: message)
        case 500...:
            return .server(status: status)
        default:
            return .transport("HTTP \(status)")
        }
    }

    private static let retryHintPattern = TextPattern(#"try again in ([0-9hms.]+)"#, .caseInsensitive)

    /// Groq's 429 message ends with "Please try again in 1.2s."; used when no header says how long.
    private static func retryHint(_ message: String) -> TimeInterval? {
        guard let match = retryHintPattern.firstMatch(message), let range = Range(match.range(at: 1), in: message)
        else { return nil }
        return RateLimitSnapshot.parseDuration(String(message[range]).trimmingCharacters(in: CharacterSet(charactersIn: ".")))
    }
}

extension GroqError {
    /// Worth one immediate retry on the same model.
    var isTransient: Bool {
        switch self {
        case .timeout, .server, .transport, .offline: true
        default: false
        }
    }
}
