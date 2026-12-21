import Foundation

/// Settings snapshot the pipeline needs, built from `Settings` at key-down.
public struct PipelineConfig: Sendable, Equatable {
    public var whisperModel: WhisperModel
    public var uploadFormat: AudioUploadFormat
    public var cleanupEnabled: Bool
    public var cleanupModel: String
    public var pressEnterEnabled: Bool
    /// Clean finished sentences of long takes while the speaker is still talking (SPEC 5.11).
    public var progressiveCleanup: Bool

    public init(whisperModel: WhisperModel = .turbo, uploadFormat: AudioUploadFormat = .flac,
                cleanupEnabled: Bool = true, cleanupModel: String = GroqEndpoint.cleanupModel,
                pressEnterEnabled: Bool = true, progressiveCleanup: Bool = true) {
        self.whisperModel = whisperModel
        self.uploadFormat = uploadFormat
        self.cleanupEnabled = cleanupEnabled
        self.cleanupModel = cleanupModel
        self.pressEnterEnabled = pressEnterEnabled
        self.progressiveCleanup = progressiveCleanup
    }
}

public struct TranscriptAssembly: Sendable, Equatable {
    /// Joined text after the hallucination guard; empty means no speech.
    public var text: String
    public var chunkTexts: [String]
    public var model: WhisperModel
    public var requests: Int
    /// Seconds uploaded (after trimming); Groq bills at least 10 s per request.
    public var uploadedSeconds: Double
    /// Milliseconds from `finish(tail:)` to the joined text.
    public var postReleaseMs: Double
    public var whisperPrompt: String?
    public var usedFallbackModel: Bool

    public init(text: String, chunkTexts: [String], model: WhisperModel, requests: Int, uploadedSeconds: Double,
                postReleaseMs: Double, whisperPrompt: String?, usedFallbackModel: Bool) {
        self.text = text
        self.chunkTexts = chunkTexts
        self.model = model
        self.requests = requests
        self.uploadedSeconds = uploadedSeconds
        self.postReleaseMs = postReleaseMs
        self.whisperPrompt = whisperPrompt
        self.usedFallbackModel = usedFallbackModel
    }
}

public enum SkipReason: String, Codable, Sendable {
    case shortAndClean      // 25 words or fewer and no markers
    case styleRaw
    case cleanupDisabled
    case wholeTakeSnippet
    case pressEnterOnly
    case leanMode
}

public enum FallbackReason: String, Codable, Sendable {
    case timeout
    case rateLimited
    case cooldown
    case tokensPerMinute
    case serverError
    case transport
    case guardLength
    case guardAnswer
    case guardProtectedToken
    case guardPlaceholder
    case emptyOutput
    case truncated          // finish_reason "length"
}

public enum FailureReason: String, Codable, Sendable {
    case offline
    case speechRateLimited
    case timeout
    case unauthorized
    case missingKey
    case server
    case interrupted        // quit or crash during the take
    case audio
}

public enum TakeStatus: String, Codable, Sendable, CaseIterable {
    case recording, processing, inserted, copied, cancelled, failed, noSpeech
}

public enum InsertionOutcome: String, Codable, Sendable {
    case pasted
    case insertedAX
    case copiedNoField
    case copiedSecureInput
    case copiedNoPermission
    case copiedOnly         // paste-last fallback, recovered takes
    case pressedReturnOnly
    case failed
}

/// Milliseconds unless noted. Nil means the stage did not run.
public struct StageTimings: Codable, Sendable, Equatable {
    public var recordSeconds: Double = 0
    public var finalizeMs: Double?      // key-up to tail PCM ready
    public var encodeMs: Double?        // trim and encode of the tail
    public var whisperMs: Double?       // post-release wait for Whisper (tail plus pending chunks)
    public var whisperRequests: Int = 0
    public var rulesMs: Double?
    public var cleanupMs: Double?
    public var guardMs: Double?
    public var insertMs: Double?        // insert call to Cmd+V posted
    public var totalMs: Double?         // key-up to Cmd+V posted
    /// Prefix parts cleaned while recording and used for the text; nil when the take had one cleanup (SPEC 5.11).
    public var prefixCleanups: Int?

    public init() {}
}

public enum DictationOutcome: Sendable, Equatable {
    case text(String)
    case pressEnterOnly
    case noSpeech
    case failed(FailureReason)
}

public struct DictationResult: Sendable {
    public var takeID: TakeID
    public var mode: DictationMode
    public var outcome: DictationOutcome
    public var rawTranscript: String
    public var chunkTexts: [String]
    public var rulesText: String
    public var llmOutput: String?
    /// The text to insert (equals the `.text` payload); empty when nothing should be inserted.
    public var finalText: String
    public var pressEnter: Bool
    public var skipReason: SkipReason?
    public var fallbackReason: FallbackReason?
    /// Quiet notice for the pill, already rate limited by the quota tracker.
    public var notice: Notice?
    public var timings: StageTimings
    public var usage: TokenUsage?
    public var whisperModel: WhisperModel?
    public var cleanupModel: String?
    public var dictionaryEntriesUsed: [UUID]
    public var snippetsUsed: [UUID]
    /// `RulesResult.snippetWords`, kept with the take for its word counts.
    public var snippetWords = 0
    /// What progressive cleanup did for this take; nil when it was off or never started (SPEC 5.11).
    public var progressive: ProgressiveReport?
    /// The text the rules pass alone gives (the fallback text): set only when the LLM output was used, so
    /// Undo cleanup can put it in place of `finalText` (SPEC 7.7). Nil for skipped, fallback and Command Mode takes.
    public var lightText: String?

    public init(takeID: TakeID, mode: DictationMode, outcome: DictationOutcome, rawTranscript: String = "",
                chunkTexts: [String] = [], rulesText: String = "", llmOutput: String? = nil, finalText: String = "",
                pressEnter: Bool = false, skipReason: SkipReason? = nil, fallbackReason: FallbackReason? = nil,
                notice: Notice? = nil, timings: StageTimings = StageTimings(), usage: TokenUsage? = nil,
                whisperModel: WhisperModel? = nil, cleanupModel: String? = nil,
                dictionaryEntriesUsed: [UUID] = [], snippetsUsed: [UUID] = []) {
        self.takeID = takeID
        self.mode = mode
        self.outcome = outcome
        self.rawTranscript = rawTranscript
        self.chunkTexts = chunkTexts
        self.rulesText = rulesText
        self.llmOutput = llmOutput
        self.finalText = finalText
        self.pressEnter = pressEnter
        self.skipReason = skipReason
        self.fallbackReason = fallbackReason
        self.notice = notice
        self.timings = timings
        self.usage = usage
        self.whisperModel = whisperModel
        self.cleanupModel = cleanupModel
        self.dictionaryEntriesUsed = dictionaryEntriesUsed
        self.snippetsUsed = snippetsUsed
    }
}

public struct InsertionRequest: Sendable {
    public var text: String
    public var pressEnter: Bool
    /// Key-down context: caret text for spacing, traits for paste timing, secure input.
    public var context: DictationContext?
    /// Command Mode: paste over the current selection, no smart spacing.
    public var replaceSelection: Bool
    /// False for copy-only paths; true restores the user's clipboard after the paste.
    public var restoreClipboard: Bool
    /// The take being inserted, kept with the insertion record for Undo cleanup (SPEC 7.7).
    public var takeID: TakeID?

    public init(text: String, pressEnter: Bool = false, context: DictationContext? = nil,
                replaceSelection: Bool = false, restoreClipboard: Bool = true, takeID: TakeID? = nil) {
        self.text = text
        self.pressEnter = pressEnter
        self.context = context
        self.replaceSelection = replaceSelection
        self.restoreClipboard = restoreClipboard
        self.takeID = takeID
    }
}
