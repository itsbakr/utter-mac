import Foundation

public enum AudioRetention: String, Codable, Sendable, CaseIterable {
    case none, day1, days7, days30

    public var days: Int? {
        switch self {
        case .none: 0
        case .day1: 1
        case .days7: 7
        case .days30: 30
        }
    }
}

public enum TextRetention: String, Codable, Sendable, CaseIterable {
    case none, days30, days90, forever

    /// nil keeps text forever; 0 keeps no text after the take finishes.
    public var days: Int? {
        switch self {
        case .none: 0
        case .days30: 30
        case .days90: 90
        case .forever: nil
        }
    }
}

public struct StyleOverride: Codable, Sendable, Hashable, Identifiable {
    public enum Match: String, Codable, Sendable { case bundleID, domain }

    public var match: Match
    /// A bundle ID ("com.tinyspeck.slackmacgap") or a domain ("mail.google.com", subdomains included).
    public var value: String
    public var style: AppStyle

    public init(match: Match, value: String, style: AppStyle) {
        self.match = match
        self.value = value
        self.style = style
    }

    public var id: String { "\(match.rawValue):\(value)" }
}

public enum InsertionMethod: String, Codable, Sendable, CaseIterable {
    case paste            // clipboard and Cmd+V (default)
    case accessibility    // set kAXSelectedTextAttribute, falling back to paste
}

public struct Settings: Codable, Sendable, Equatable {
    // Trigger
    public var triggerSide: TriggerSide = .right
    public var minHoldMs: Int = 200
    public var tapMaxMs: Int = 300
    public var doubleTapWindowMs: Int = 350
    public var commandModeEnabled: Bool = true
    public var pasteLastEnabled: Bool = true
    public var pasteLastChord: KeyChord = .pasteLastDefault
    public var copyLastEnabled: Bool = true
    public var copyLastChord: KeyChord = .copyLastDefault
    /// "Use raw text for last take" (SPEC 7.7).
    public var undoCleanupEnabled: Bool = true
    public var undoCleanupChord: KeyChord = .undoCleanupDefault
    public var paused: Bool = false

    // Audio
    public var startMicAfterHold: Bool = false
    /// The microphone to record from; nil follows the system default input (SPEC 5.12).
    public var inputDeviceUID: String? = nil
    /// The chosen microphone's last known name, shown while it is not connected.
    public var inputDeviceName: String? = nil
    /// With the system default input, record from the built-in mic when the default is a Bluetooth headset,
    /// so the headset stays in high-quality playback.
    public var preferBuiltInMic: Bool = true
    public var uploadFormat: AudioUploadFormat = .flac
    public var maxTakeSeconds: Int = 600

    // Feedback
    public var soundsEnabled: Bool = true
    public var soundVolume: Double = 0.35
    public var pillEnabled: Bool = true
    public var pillRestingVisible: Bool = false
    /// Horizontal offset of the pill from the bottom centre, in points; nil is centred.
    public var pillOffsetX: Double? = nil
    public var pillHiddenUntil: Date? = nil

    // Models and cleanup
    public var whisperModel: WhisperModel = .turbo
    public var cleanupEnabled: Bool = true
    public var cleanupModel: String = GroqEndpoint.cleanupModel
    public var pressEnterEnabled: Bool = true
    /// Clean finished sentences of long takes while still recording (SPEC 5.11).
    public var progressiveCleanupEnabled: Bool = true

    // Styles and insertion
    public var styleOverrides: [StyleOverride] = []
    /// Bundle ID to insertion method; apps not listed use paste.
    public var insertionOverrides: [String: InsertionMethod] = [:]

    // Privacy
    public var denylistBundleIDs: [String] = Settings.defaultDenylist
    public var audioRetention: AudioRetention = .days7
    public var textRetention: TextRetention = .days90
    /// Teach Yapnip reads saved takes on this Mac for spelling suggestions (SPEC 9.11).
    public var suggestSpellingsEnabled: Bool = true

    // Quota (editable; the free plan is the default)
    public var limits: QuotaLimits = .freePlan
    /// Distinguishes old free-plan defaults from identical limits deliberately chosen after the change.
    private var limitsRevision = 2

    // System
    public var launchAtLogin: Bool = true
    public var onboardingCompleted: Bool = false
    public var typingWPMForStats: Int = 40

    // Notetaker (SPEC 14)
    public var notetaker = NotetakerSettings()

    public init() {}

    public static let defaultDenylist = [
        "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop",
        "com.apple.keychainaccess", "com.apple.Passwords", "com.lastpass.LastPass",
    ]

    public var gestureConfig: GestureConfig {
        GestureConfig(trigger: triggerSide,
                      minHold: Double(min(max(minHoldMs, 150), 300)) / 1000,
                      tapMax: Double(tapMaxMs) / 1000,
                      doubleTapWindow: Double(doubleTapWindowMs) / 1000,
                      maxTake: Double(maxTakeSeconds),
                      capWarningLead: 60,
                      commandModeEnabled: commandModeEnabled,
                      pasteLast: pasteLastEnabled ? pasteLastChord : nil,
                      copyLast: copyLastEnabled ? copyLastChord : nil,
                      undoCleanup: undoCleanupEnabled ? undoCleanupChord : nil,
                      toggleMeeting: notetaker.activeShortcut,
                      enabled: !paused)
    }

    public var pipelineConfig: PipelineConfig {
        PipelineConfig(whisperModel: whisperModel, uploadFormat: uploadFormat, cleanupEnabled: cleanupEnabled,
                       cleanupModel: cleanupModel, pressEnterEnabled: pressEnterEnabled,
                       progressiveCleanup: progressiveCleanupEnabled)
    }

    /// Decodes a stored blob over the defaults, so keys added in later versions keep their default values.
    public static func decode(_ data: Data) -> Settings {
        guard let defaults = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(Settings())) as? [String: Any],
              var stored = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return Settings() }
        // Before December 14, every save wrote all the old defaults, even for people who edited just one field.
        if stored["limitsRevision"] == nil, var limits = stored["limits"] as? [String: Any] {
            let previous = ["whisperRequestsPerMinute": 20, "whisperRequestsPerDay": 2_000,
                            "whisperAudioSecondsPerHour": 7_200, "whisperAudioSecondsPerDay": 28_800,
                            "chatRequestsPerMinute": 30, "chatRequestsPerDay": 1_000, "leanBelowRequests": 100]
            for (key, oldDefault) in previous where limits[key] as? Int == oldDefault {
                limits.removeValue(forKey: key)
            }
            stored["limits"] = limits
        }
        if let settings = decodeMerged(defaults, stored) { return settings }
        // One bad field must not reset everything: keep each stored key that decodes on its own.
        var kept: [String: Any] = [:]
        for (key, value) in stored where decodeMerged(defaults, [key: value]) != nil { kept[key] = value }
        return decodeMerged(defaults, kept) ?? Settings()
    }

    private static func decodeMerged(_ defaults: [String: Any], _ stored: [String: Any]) -> Settings? {
        guard let merged = try? JSONSerialization.data(withJSONObject: deepMerge(defaults, stored)) else { return nil }
        return try? JSONDecoder().decode(Settings.self, from: merged)
    }

    public func encoded() -> Data {
        (try? JSONEncoder().encode(self)) ?? Data()
    }

    private static func deepMerge(_ base: [String: Any], _ over: [String: Any]) -> [String: Any] {
        var out = base
        for (key, value) in over {
            if let b = base[key] as? [String: Any], let o = value as? [String: Any] {
                out[key] = deepMerge(b, o)
            } else {
                out[key] = value
            }
        }
        return out
    }
}

/// "Live transcript" uploads chunks as they close; "after the meeting" holds them until Stop (SPEC 14.9).
public enum MeetingTranscriptMode: String, Codable, Sendable, CaseIterable {
    case live, afterMeeting
}

/// Meeting audio retention (SPEC 14.15). Audio of a meeting with chunks still pending is never deleted.
public enum MeetingAudioRetention: String, Codable, Sendable, CaseIterable {
    case afterTranscript, days7, days30, keep

    /// 0 deletes once the transcript is complete; nil keeps it.
    public var days: Int? {
        switch self {
        case .afterTranscript: 0
        case .days7: 7
        case .days30: 30
        case .keep: nil
        }
    }
}

/// Meeting notes and transcript retention (SPEC 14.15). The notes are the product, so the default keeps them.
public enum MeetingNotesRetention: String, Codable, Sendable, CaseIterable {
    case days30, days90, year1, keep

    /// nil keeps them.
    public var days: Int? {
        switch self {
        case .days30: 30
        case .days90: 90
        case .year1: 365
        case .keep: nil
        }
    }
}

/// Settings > Notetaker (SPEC 14.16), with the choices made for the first version: notes start with the
/// meeting chord, live transcript, on-device speech first and audio kept for 7 days.
/// Each field decodes on its own, so a value this version does not know keeps the other fields.
public struct NotetakerSettings: Codable, Sendable, Equatable {
    // Shortcut
    public var shortcutEnabled = true
    public var shortcut: KeyChord = .toggleMeetingDefault

    // Call detection
    /// "Offer to take notes when a call starts". Offers appear only once setup is complete.
    public var offerWhenCallStarts = true
    /// Apps picked with "Never offer for {App}" on an offer card.
    public var neverOfferBundleIDs: [String] = []
    /// The one-time "Yapnip can take notes in calls" card was shown (before setup).
    public var setupNudgeShown = false

    // Consent
    /// "I'll tell people when I take notes", required once before the first start.
    public var consentAcknowledged = false
    /// The consent card on every start; off leaves a one-line banner in the meeting window for the first minute.
    public var remindEveryTime = true
    public var consentMessage = NotetakerSettings.defaultConsentMessage
    /// "Notes taken with Yapnip" at the end of copies and exports.
    public var exportFooter = false

    // Setup
    /// When "Test both sides" last heard both tracks; nil until it passes.
    public var bothSidesVerifiedAt: Date? = nil

    // Transcript
    public var transcriptMode: MeetingTranscriptMode = .live
    /// Use on-device speech recognition for both tracks when the language assets are available.
    public var preferOnDevice = true
    /// Apple's live words while the meeting window is open (v1.1).
    public var liveWords = false
    public var themModel: WhisperModel = .v3
    public var meModel: WhisperModel = .turbo
    /// When Groq is preferred, also allow on-device fallback for You if Groq runs out of quota.
    public var allowOnDeviceForMe = false

    // Microphone
    /// The meeting microphone; nil follows the system default input.
    public var microphoneUID: String? = nil
    /// Its last known name, shown while it is not connected.
    public var microphoneName: String? = nil

    // Safety stops
    public var lengthCapMinutes = 120
    public var stopAfterSilenceMinutes = 15

    // Retention
    public var audioRetention: MeetingAudioRetention = .days7
    public var notesRetention: MeetingNotesRetention = .keep

    public static let defaultConsentMessage =
        "Heads up: I'm using Yapnip to take notes on this call. Tell me if you'd rather I didn't."
    public static let lengthCapChoices = [30, 60, 120, 180, 240]
    public static let silenceChoices = [10, 15, 30, 60]

    public init() {}

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = NotetakerSettings()
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? c.decodeIfPresent(T.self, forKey: key)) ?? fallback
        }
        shortcutEnabled = value(.shortcutEnabled, d.shortcutEnabled)
        shortcut = value(.shortcut, d.shortcut)
        offerWhenCallStarts = value(.offerWhenCallStarts, d.offerWhenCallStarts)
        neverOfferBundleIDs = value(.neverOfferBundleIDs, d.neverOfferBundleIDs)
        setupNudgeShown = value(.setupNudgeShown, d.setupNudgeShown)
        consentAcknowledged = value(.consentAcknowledged, d.consentAcknowledged)
        remindEveryTime = value(.remindEveryTime, d.remindEveryTime)
        // Upgrade the previous default without changing anyone's customized message.
        let previousDefault = "Heads up: I'm using Utter to take notes on this call. Tell me if you'd rather I didn't."
        let message = value(.consentMessage, d.consentMessage)
        consentMessage = message == previousDefault ? d.consentMessage : message
        exportFooter = value(.exportFooter, d.exportFooter)
        bothSidesVerifiedAt = try? c.decodeIfPresent(Date.self, forKey: .bothSidesVerifiedAt)
        transcriptMode = value(.transcriptMode, d.transcriptMode)
        preferOnDevice = value(.preferOnDevice, d.preferOnDevice)
        liveWords = value(.liveWords, d.liveWords)
        themModel = value(.themModel, d.themModel)
        meModel = value(.meModel, d.meModel)
        allowOnDeviceForMe = value(.allowOnDeviceForMe, d.allowOnDeviceForMe)
        microphoneUID = try? c.decodeIfPresent(String.self, forKey: .microphoneUID)
        microphoneName = try? c.decodeIfPresent(String.self, forKey: .microphoneName)
        lengthCapMinutes = value(.lengthCapMinutes, d.lengthCapMinutes)
        stopAfterSilenceMinutes = value(.stopAfterSilenceMinutes, d.stopAfterSilenceMinutes)
        audioRetention = value(.audioRetention, d.audioRetention)
        notesRetention = value(.notesRetention, d.notesRetention)
    }

    /// The model a track's chunks try first.
    public func model(for track: Track) -> WhisperModel { track == .me ? meModel : themModel }

    /// The meeting chord, when it is on.
    public var activeShortcut: KeyChord? { shortcutEnabled ? shortcut : nil }
}
