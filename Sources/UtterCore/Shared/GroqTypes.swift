import Foundation

public enum WhisperModel: String, Codable, Sendable, CaseIterable {
    case turbo = "whisper-large-v3-turbo"
    case v3 = "whisper-large-v3"

    /// The fallback on a 429: Groq keeps separate limits per model.
    public var other: WhisperModel { self == .turbo ? .v3 : .turbo }
}

public enum GroqEndpoint {
    public static let baseURL = URL(string: "https://api.groq.com/openai/v1")!
    public static let cleanupModel = "qwen/qwen3.8-27b"
    /// Server-enforced limit on the Whisper `prompt` field (HTTP 400 `invalid_prompt` above it).
    public static let whisperPromptMaxCharacters = 896
    /// Limit the dictionary portion so it leaves room for context from previous chunks.
    /// Cleanup can still use the full dictionary to find relevant terms.
    public static let whisperGlossaryMaxCharacters = 260
}

/// Errors never carry the API key, request headers or transcript text.
public enum GroqError: Error, Sendable, Equatable {
    case missingKey
    case unauthorized
    case rateLimited(retryAfter: TimeInterval?)
    case invalidPrompt
    case badRequest(status: Int, message: String)
    case server(status: Int)
    case timeout
    case offline
    case transport(String)
    case cancelled
    case decoding
}

public struct RateLimitSnapshot: Sendable, Codable, Equatable {
    public var limitRequests: Int?
    public var remainingRequests: Int?
    public var resetRequests: TimeInterval?
    public var limitTokens: Int?
    public var remainingTokens: Int?
    public var resetTokens: TimeInterval?
    public var retryAfter: TimeInterval?
    public var receivedAt: Date

    public init(limitRequests: Int? = nil, remainingRequests: Int? = nil, resetRequests: TimeInterval? = nil,
                limitTokens: Int? = nil, remainingTokens: Int? = nil, resetTokens: TimeInterval? = nil,
                retryAfter: TimeInterval? = nil, receivedAt: Date = Date()) {
        self.limitRequests = limitRequests
        self.remainingRequests = remainingRequests
        self.resetRequests = resetRequests
        self.limitTokens = limitTokens
        self.remainingTokens = remainingTokens
        self.resetTokens = resetTokens
        self.retryAfter = retryAfter
        self.receivedAt = receivedAt
    }
}

public struct TokenUsage: Sendable, Codable, Equatable {
    public var promptTokens: Int
    public var completionTokens: Int
    public var totalTokens: Int { promptTokens + completionTokens }

    public init(promptTokens: Int, completionTokens: Int) {
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
    }
}

/// Whisper's `response_format`. Dictation sends `json` (SPEC 0.2); meetings need `verbose_json` for segment times.
public enum WhisperResponseFormat: String, Codable, Sendable {
    case json
    case verboseJSON = "verbose_json"
}

public struct TranscriptionRequest: Sendable {
    public var audio: EncodedAudio
    public var model: WhisperModel
    /// Dictionary terms (at most 260 characters) plus the previous chunk's tail; at most 896 characters, nil to omit.
    public var prompt: String?
    public var timeout: TimeInterval
    public var responseFormat: WhisperResponseFormat
    /// Meetings only: a `verbose_json` answer also gives each word's times (`timestamp_granularities[]` word and
    /// segment), so meeting lines can follow the turns (SPEC 14.9). Ignored for `json`; dictation leaves it off and
    /// its form is unchanged.
    public var wordTimestamps: Bool

    public init(audio: EncodedAudio, model: WhisperModel, prompt: String?, timeout: TimeInterval,
                responseFormat: WhisperResponseFormat = .json, wordTimestamps: Bool = false) {
        self.audio = audio
        self.model = model
        self.prompt = prompt
        self.timeout = timeout
        self.responseFormat = responseFormat
        self.wordTimestamps = wordTimestamps
    }
}

/// One segment of a `verbose_json` answer. Times are seconds from the start of the uploaded audio.
public struct WhisperSegment: Codable, Sendable, Equatable {
    public var start: TimeInterval
    public var end: TimeInterval
    public var text: String
    public var noSpeechProbability: Double?
    public var averageLogProbability: Double?
    public var compressionRatio: Double?

    public init(start: TimeInterval, end: TimeInterval, text: String, noSpeechProbability: Double? = nil,
                averageLogProbability: Double? = nil, compressionRatio: Double? = nil) {
        self.start = start
        self.end = end
        self.text = text
        self.noSpeechProbability = noSpeechProbability
        self.averageLogProbability = averageLogProbability
        self.compressionRatio = compressionRatio
    }
}

/// One word of a `verbose_json` answer that asked for word times (`TranscriptionRequest.wordTimestamps`). Times are
/// seconds from the start of the uploaded audio; `text` is the word as Whisper wrote it. Word times may overlap a
/// little where one word ends and the next begins.
public struct WhisperWord: Codable, Sendable, Equatable {
    public var text: String
    public var start: TimeInterval
    public var end: TimeInterval

    public init(text: String, start: TimeInterval, end: TimeInterval) {
        self.text = text
        self.start = start
        self.end = end
    }
}

public struct TranscriptionResponse: Sendable {
    public var text: String
    public var model: WhisperModel
    /// Request start to last byte, seconds.
    public var latency: TimeInterval
    public var rateLimit: RateLimitSnapshot?
    /// The segments of a `verbose_json` answer; nil for `json`.
    public var segments: [WhisperSegment]?
    /// The words of a `verbose_json` answer that asked for word times, in order; nil when the answer has none or
    /// they could not be read (the segments still are).
    public var words: [WhisperWord]?

    public init(text: String, model: WhisperModel, latency: TimeInterval, rateLimit: RateLimitSnapshot?,
                segments: [WhisperSegment]? = nil, words: [WhisperWord]? = nil) {
        self.text = text
        self.model = model
        self.latency = latency
        self.rateLimit = rateLimit
        self.segments = segments
        self.words = words
    }
}

/// Chat `response_format`. `jsonObject` makes the model answer one JSON object.
public enum ChatResponseFormat: String, Codable, Sendable {
    case jsonObject = "json_object"
}

public struct ChatRequest: Sendable {
    public var model: String
    public var system: String
    public var user: String
    public var maxCompletionTokens: Int
    public var timeout: TimeInterval
    /// `reasoning_effort`. Nil sends "none" to qwen (cleanup, as measured) and nothing to other models; meetings
    /// send "low" to gpt-oss, whose reasoning cannot be turned off.
    public var reasoningEffort: String?
    public var responseFormat: ChatResponseFormat?
    /// `include_reasoning`: false keeps gpt-oss reasoning out of the answer. Nil sends nothing.
    public var includeReasoning: Bool?
    /// Summary calls can read a rejected JSON generation through their usual output validation and repair.
    var recoverRejectedJSON = false

    public init(model: String, system: String, user: String, maxCompletionTokens: Int, timeout: TimeInterval,
                reasoningEffort: String? = nil, responseFormat: ChatResponseFormat? = nil, includeReasoning: Bool? = nil) {
        self.model = model
        self.system = system
        self.user = user
        self.maxCompletionTokens = maxCompletionTokens
        self.timeout = timeout
        self.reasoningEffort = reasoningEffort
        self.responseFormat = responseFormat
        self.includeReasoning = includeReasoning
    }

    /// A meeting call to gpt-oss: low reasoning, no reasoning text in the answer, JSON when asked for
    /// (verified on Groq on 8 Dec 2026: 0.33 s, valid JSON, no reasoning field).
    public static func meeting(model: String, system: String, user: String, maxCompletionTokens: Int,
                               timeout: TimeInterval, json: Bool = true) -> ChatRequest {
        ChatRequest(model: model, system: system, user: user, maxCompletionTokens: maxCompletionTokens, timeout: timeout,
                    reasoningEffort: GroqEndpoint.meetingReasoningEffort, responseFormat: json ? .jsonObject : nil,
                    includeReasoning: false)
    }
}

public struct ChatResponse: Sendable {
    public var text: String
    /// `choices[0].finish_reason`; "length" means the output was cut off. A recovered HTTP 400 carries its error code.
    public var finishReason: String?
    public var usage: TokenUsage?
    public var latency: TimeInterval
    public var model: String
    public var rateLimit: RateLimitSnapshot?

    static let rejectedJSON = "json_validate_failed"

    public init(text: String, finishReason: String? = nil, usage: TokenUsage?, latency: TimeInterval, model: String,
                rateLimit: RateLimitSnapshot?) {
        self.text = text
        self.finishReason = finishReason
        self.usage = usage
        self.latency = latency
        self.model = model
        self.rateLimit = rateLimit
    }
}

/// Groq free plan, per model and per org. Editable in Settings.
public struct QuotaLimits: Codable, Sendable, Equatable {
    public var whisperRequestsPerMinute = 10
    public var whisperRequestsPerDay = 100
    public var whisperAudioSecondsPerHour = 1_800
    public var whisperAudioSecondsPerDay = 7_200
    public var chatRequestsPerMinute = 10
    public var chatRequestsPerDay = 100
    public var chatTokensPerMinute = 8_000
    public var chatTokensPerDay = 200_000
    /// Lean mode starts at this share of daily chat tokens, or below `leanBelowRequests` remaining requests.
    public var leanAtTokenShare = 0.8
    public var leanBelowRequests = 10

    public init() {}
    public static let freePlan = QuotaLimits()
}

public struct QuotaSummary: Sendable, Equatable {
    public var takesToday: Int
    public var whisperRequestsToday: Int
    public var whisperAudioSecondsToday: Double
    public var chatRequestsToday: Int
    public var chatTokensToday: Int
    public var leanMode: Bool
    public var cooldowns: [String: Date]   // model ID to cooldown end
    public var requestBudgets: [String: RequestBudget]
    public var whisperUsage: [WhisperModel: WhisperUsage]

    public init(takesToday: Int = 0, whisperRequestsToday: Int = 0, whisperAudioSecondsToday: Double = 0,
                chatRequestsToday: Int = 0, chatTokensToday: Int = 0, leanMode: Bool = false,
                cooldowns: [String: Date] = [:], requestBudgets: [String: RequestBudget] = [:],
                whisperUsage: [WhisperModel: WhisperUsage] = [:]) {
        self.takesToday = takesToday
        self.whisperRequestsToday = whisperRequestsToday
        self.whisperAudioSecondsToday = whisperAudioSecondsToday
        self.chatRequestsToday = chatRequestsToday
        self.chatTokensToday = chatTokensToday
        self.leanMode = leanMode
        self.cooldowns = cooldowns
        self.requestBudgets = requestBudgets
        self.whisperUsage = whisperUsage
    }
}

/// Answer of `QuotaTracker.chatGate`.
public enum ChatGate: Sendable, Equatable {
    case allow
    case allowLean          // lean mode: call only for corrections, spoken formatting or Email
    case skip(FallbackReason)
}

/// Request constants, each chosen by measurement against Groq (SPEC 0.2, 5.4, 6.2).
extension GroqEndpoint {
    public static let whisperLanguage = "en"
    public static let whisperTemperature = 0
    /// `verbose_json` scores carried no usable signal (no_speech_prob was 0 even on silence) and `text` was no faster.
    public static let whisperResponseFormat = "json"
    /// Groq bills every Whisper request as at least this many seconds of audio.
    public static let whisperBilledMinimumSeconds: Double = 10
    /// Warm DNS, TCP and TLS with GET /models after this much idle time (cold 1,258 ms against about 270 ms warm).
    public static let prewarmIdleSeconds: TimeInterval = 30

    /// The settings `Resources/Prompts/cleanup_base.md` was measured with.
    public static let cleanupTemperature = 0
    public static let cleanupReasoningEffort = "none"
    /// `max_completion_tokens = min(ceiling, max(floor, 2 x estimated transcript tokens))`.
    public static let cleanupCompletionTokensFloor = 400
    public static let cleanupCompletionTokensCeiling = 4_096
}

/// Notetaker models (SPEC 14.14). Meetings never call `cleanupModel`, whose budget is dictation's.
extension GroqEndpoint {
    /// Titles, What did I miss? and Suggest questions, and the part maps and group merges gpt-oss-120b has no room
    /// for (`LLMScheduler`).
    public static let meetingSmallModel = "openai/gpt-oss-20b"
    /// Part maps and group merges while it has room, the final summary, enhanced notes, Ask and skills.
    public static let meetingLargeModel = "openai/gpt-oss-120b"
    public static let meetingChatModels = [meetingSmallModel, meetingLargeModel]
    public static let meetingReasoningEffort = "low"
    /// Every meeting call keeps input plus `max_completion_tokens` at or under this, 90% of a minute's 8,000.
    public static let meetingCallTokenCeiling = 7_200
    /// Meeting input at most this many estimated tokens per call.
    public static let meetingInputTokenCeiling = 6_000
}
