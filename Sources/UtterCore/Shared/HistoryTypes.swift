import Foundation

public struct HistoryRecord: Codable, Sendable, Identifiable, Equatable {
    public var id: TakeID
    public var createdAt: Date
    public var status: TakeStatus
    public var mode: DictationMode
    public var appBundleID: String?
    public var appName: String?
    public var domain: String?
    public var style: AppStyle
    /// Path relative to the Audio directory, nil once purged.
    public var audioFile: String?
    public var audioSeconds: Double
    public var voicedSeconds: Double
    public var uploadedSeconds: Double
    public var whisperPrompt: String?
    public var chunkTexts: [String]
    public var rawText: String?
    public var rulesText: String?
    public var llmOutput: String?
    public var finalText: String?
    /// Command Mode: the selection that was replaced.
    public var selectionOriginal: String?
    public var insertion: InsertionOutcome?
    public var pressEnter: Bool
    public var skipReason: SkipReason?
    public var fallbackReason: FallbackReason?
    public var failureReason: FailureReason?
    public var timings: StageTimings
    public var usage: TokenUsage?
    public var whisperModel: WhisperModel?
    public var cleanupModel: String?
    public var dictionaryUses: Int
    public var snippetUses: Int
    public var retryCount: Int
    /// Earliest time an automatic retry may run (429 cooldown), nil when not waiting.
    public var retryAfter: Date?
    /// Words of the final text, kept for the stats after text retention dropped the text itself.
    public var droppedTextWords: Int?
    /// True once Undo cleanup put the light text in place of the cleaned text; `finalText` then holds the
    /// light text (SPEC 7.7). Nil for every other take.
    public var cleanupUndone: Bool? = nil
    /// Words the mid-sentence snippet expansions differ from their triggers by, left out of the word counts
    /// (`TakeCounts.measure`). Nil on rows saved before it was kept.
    public var snippetWords: Int? = nil

    public init(id: TakeID, createdAt: Date = Date(), status: TakeStatus, mode: DictationMode,
                appBundleID: String? = nil, appName: String? = nil, domain: String? = nil, style: AppStyle,
                audioFile: String? = nil, audioSeconds: Double = 0, voicedSeconds: Double = 0, uploadedSeconds: Double = 0,
                whisperPrompt: String? = nil, chunkTexts: [String] = [], rawText: String? = nil, rulesText: String? = nil,
                llmOutput: String? = nil, finalText: String? = nil, selectionOriginal: String? = nil,
                insertion: InsertionOutcome? = nil, pressEnter: Bool = false, skipReason: SkipReason? = nil,
                fallbackReason: FallbackReason? = nil, failureReason: FailureReason? = nil,
                timings: StageTimings = StageTimings(), usage: TokenUsage? = nil, whisperModel: WhisperModel? = nil,
                cleanupModel: String? = nil, dictionaryUses: Int = 0, snippetUses: Int = 0,
                retryCount: Int = 0, retryAfter: Date? = nil) {
        self.id = id
        self.createdAt = createdAt
        self.status = status
        self.mode = mode
        self.appBundleID = appBundleID
        self.appName = appName
        self.domain = domain
        self.style = style
        self.audioFile = audioFile
        self.audioSeconds = audioSeconds
        self.voicedSeconds = voicedSeconds
        self.uploadedSeconds = uploadedSeconds
        self.whisperPrompt = whisperPrompt
        self.chunkTexts = chunkTexts
        self.rawText = rawText
        self.rulesText = rulesText
        self.llmOutput = llmOutput
        self.finalText = finalText
        self.selectionOriginal = selectionOriginal
        self.insertion = insertion
        self.pressEnter = pressEnter
        self.skipReason = skipReason
        self.fallbackReason = fallbackReason
        self.failureReason = failureReason
        self.timings = timings
        self.usage = usage
        self.whisperModel = whisperModel
        self.cleanupModel = cleanupModel
        self.dictionaryUses = dictionaryUses
        self.snippetUses = snippetUses
        self.retryCount = retryCount
        self.retryAfter = retryAfter
    }
}

extension HistoryRecord {
    /// Statuses whose retention applies as soon as the take is saved; failed and cancelled takes keep
    /// their text and audio 24 hours for a retry.
    public static let settledStatuses: Set<TakeStatus> = [.inserted, .copied, .noSpeech]

    /// Clears every field that holds dictated or selected text.
    public mutating func dropText() {
        if let finalText { droppedTextWords = TextTools.wordCount(finalText) }
        whisperPrompt = nil
        chunkTexts = []
        rawText = nil
        rulesText = nil
        llmOutput = nil
        finalText = nil
        selectionOriginal = nil
    }

    /// The record as it may be written under `retention`: with `.none` a settled take keeps no text.
    public func applyingTextRetention(_ retention: TextRetention) -> HistoryRecord {
        guard retention == .none, Self.settledStatuses.contains(status) else { return self }
        var record = self
        record.dropText()
        return record
    }

    /// True when the row has text, or audio a re-run can transcribe (`hasAudio`).
    public func canDeliverText(hasAudio: Bool) -> Bool {
        !(finalText ?? "").isEmpty || !(rawText ?? "").isEmpty || hasAudio
    }
}

public struct HistoryQuery: Sendable, Equatable {
    public var search: String?
    public var statuses: Set<TakeStatus>?
    public var appBundleID: String?
    public var since: Date?
    public var limit: Int
    public var offset: Int

    public init(search: String? = nil, statuses: Set<TakeStatus>? = nil, appBundleID: String? = nil,
                since: Date? = nil, limit: Int = 200, offset: Int = 0) {
        self.search = search
        self.statuses = statuses
        self.appBundleID = appBundleID
        self.since = since
        self.limit = limit
        self.offset = offset
    }
}

public struct LatencyPercentiles: Sendable, Equatable {
    public var p50Ms: Double
    public var p90Ms: Double
    public var count: Int

    public init(p50Ms: Double, p90Ms: Double, count: Int) {
        self.p50Ms = p50Ms
        self.p90Ms = p90Ms
        self.count = count
    }
}

public enum LengthBucket: String, Sendable, CaseIterable {
    case upTo15s, from15to60s, over60s
}

public struct AppCount: Sendable, Equatable {
    public var name: String
    public var count: Int

    public init(name: String, count: Int) {
        self.name = name
        self.count = count
    }
}

public struct UsageStats: Sendable, Equatable {
    public var takes: Int = 0
    public var words: Int = 0
    public var wordsPerMinute: Double = 0          // words over voiced time
    public var takesPerDay: [Date: Int] = [:]
    public var wordsPerDay: [Date: Int] = [:]
    public var topApps: [AppCount] = []
    public var styleCounts: [AppStyle: Int] = [:]
    public var llmSkipRate: Double = 0
    public var fallbackCounts: [FallbackReason: Int] = [:]
    public var dictionaryUses: Int = 0
    public var snippetUses: Int = 0
    public var minutesSavedVsTyping: Double = 0
    /// Total key-up to paste, per length bucket.
    public var totalLatency: [LengthBucket: LatencyPercentiles] = [:]
    public var whisperLatency: [LengthBucket: LatencyPercentiles] = [:]
    public var cleanupLatency: [LengthBucket: LatencyPercentiles] = [:]

    public init() {}
}
