import Foundation
import UtterCore

/// Settings copy and pop-up options (DESIGN 14): units in words, one fact and its consequence per caption.
public enum SettingsText {
    /// The toolbar subtitle says what the pane holds.
    public static func subtitle(_ pane: HubSettingsPane) -> String {
        switch pane {
        case .general: "Startup, sounds, recording, the pill and the resting bar"
        case .shortcuts: "The trigger key, and shortcuts that work in every app"
        case .models: "Your Groq key, speech and cleanup models"
        case .notetaker: "Meeting notes: the shortcut, call offers, consent and what Notetaker keeps"
        case .privacy: "What \(AppIdentity.name) keeps, for how long, and what leaves your Mac"
        case .permissions: "What macOS lets \(AppIdentity.name) do"
        }
    }

    // MARK: Pop-up options

    public static func audioRetention(_ value: AudioRetention) -> String {
        switch value {
        case .none: "Don't keep"
        case .day1: "1 day"
        case .days7: "7 days"
        case .days30: "30 days"
        }
    }

    public static func textRetention(_ value: TextRetention) -> String {
        switch value {
        case .none: "Don't keep"
        case .days30: "30 days"
        case .days90: "90 days"
        case .forever: "Forever"
        }
    }

    public static func trigger(_ side: TriggerSide) -> String {
        switch side {
        case .right: "Right Option ⌥"
        case .left: "Left Option ⌥"
        case .either: "Either Option ⌥"
        }
    }

    /// Longest take choices in seconds; a stored value outside the list keeps its own entry.
    public static func maxTakeOptions(current: Int) -> [(value: Int, title: String)] {
        var values = [120, 300, 600, 900]
        if !values.contains(current) { values.append(current) }
        return values.sorted().map { ($0, minutes($0)) }
    }

    /// "10 minutes", "1 minute", "90 seconds".
    public static func minutes(_ seconds: Int) -> String {
        guard seconds % 60 == 0 else { return HubFormat.count(seconds, "second", "seconds") }
        return HubFormat.count(seconds / 60, "minute", "minutes")
    }

    /// Typing speed choices for time saved and the pace gauge; a stored value outside the list keeps its entry.
    public static func typingOptions(current: Int) -> [(value: Int, title: String)] {
        var values = [20, 30, 40, 50, 60, 70, 80, 100, 120]
        if !values.contains(current) { values.append(current) }
        return values.sorted().map { ($0, HubFormat.count($0, "word a minute", "words a minute")) }
    }

    /// Double-tap window choices, 250 to 600 ms in 25 ms steps.
    public static let doubleTapOptions: [(value: Int, title: String)] =
        stride(from: 250, through: 600, by: 25).map { ($0, "\($0) ms") }

    /// "Hide both for a while": the pop-up value is seconds; 0 is shown, -1 is the current hide.
    public static let hideDurations: [Int] = [900, 3_600, 4 * 3_600]

    public static func hideOptions(hiddenUntil: Date?, now: Date) -> [(value: Int, title: String)] {
        var options: [(value: Int, title: String)] = [(0, "Don't hide")]
        if let hiddenUntil, hiddenUntil > now {
            options.insert((-1, "Until \(HubFormat.time(hiddenUntil))"), at: 0)
            options[1].title = "Show now"
        }
        options += [(900, "15 minutes"), (3_600, "1 hour"), (4 * 3_600, "4 hours")]
        return options
    }

    public static func whisper(_ model: WhisperModel) -> (title: String, detail: String) {
        switch model {
        case .turbo: ("Large v3 Turbo", "Fast, about 0.35 s a take")
        case .v3: ("Large v3", "Slower, a little more accurate")
        }
    }

    public static func upload(_ format: AudioUploadFormat) -> String {
        switch format {
        case .flac: "FLAC, smaller"
        case .wav: "WAV"
        }
    }

    /// "qwen3.8 27B" from "qwen/qwen3.8-27b".
    public static func modelName(_ id: String) -> String {
        let name = id.split(separator: "/").last.map(String.init) ?? id
        guard let dash = name.lastIndex(of: "-") else { return name }
        let size = name[name.index(after: dash)...]
        guard size.last == "b", size.dropLast().allSatisfy({ $0.isNumber || $0 == "." }) else { return name }
        return "\(name[..<dash]) \(size.dropLast())B"
    }

    public static func keyStatus(_ state: GroqKeyState) -> (text: String, symbol: String, tone: ChipTone) {
        if state.keychainDenied { return ("Keychain locked", "exclamationmark.triangle.fill", .warn) }
        switch state.status {
        case .testing: return ("Testing", "ellipsis", .neutral)
        case .valid: return ("Connected", "checkmark", .good)
        case .invalid: return ("Not accepted", "xmark", .danger)
        case .saveFailed: return ("Not saved", "exclamationmark.triangle.fill", .warn)
        case .importFailed: return ("No key in .env", "exclamationmark.triangle.fill", .warn)
        case .saved, .imported: return ("Saved", "checkmark", .good)
        case .removed, .none:
            return state.hasKey ? ("Saved", "checkmark", .good) : ("Needed", "exclamationmark.triangle.fill", .warn)
        }
    }

    /// Why Yapnip needs the permission, in one sentence.
    static func permissionWhy(_ permission: SettingsPermission) -> String {
        switch permission {
        case .microphone: "Records while you hold the trigger key, and never at any other time."
        case .accessibility: "Notices the trigger key, reads the text field you are in and pastes into it."
        case .inputMonitoring: "Only asked for if the key listener still fails with Accessibility on."
        }
    }

    static func permissionTitle(_ permission: SettingsPermission) -> String {
        switch permission {
        case .microphone: "Microphone"
        case .accessibility: "Accessibility"
        case .inputMonitoring: "Input Monitoring"
        }
    }

    // MARK: Notetaker

    /// The rows of Settings > Notetaker in pane order. Each one is a search entry, which gives the row its symbol
    /// and tile, so a search result always lands on a row that exists.
    enum NotetakerRow: String, CaseIterable {
        case shortcut = "Meeting shortcut"
        case offer = "Offer to take notes when a call starts"
        case neverOffer = "Never offer for these apps"
        case remind = "Remind me every time"
        case consentMessage = "Consent message"
        case footer = "Footer on copies and exports"
        case speech = "Prefer on-device transcription"
        case transcriptTiming = "Transcript timing"
        case lengthCap = "Stop notes after"
        case silence = "Stop after silence"
        case systemAudio = "System Audio Recording"
        case test = "Test both sides"
        case microphone = "Meeting microphone"
        case budget = "Groq budget for meetings"
        case audio = "Meeting audio"
        case notes = "Meeting notes and transcripts"
        case deleteAll = "Delete all meetings"

        var entry: SettingsSearchEntry {
            SettingsSearchEntry.all.first { $0.pane == .notetaker && $0.title == rawValue }
                ?? SettingsSearchEntry(rawValue, "", pane: .notetaker, symbol: "person.2.wave.2.fill", tile: .indigo)
        }
    }

    /// "45 minutes", "1 hour", "1 hour 30 minutes", "2 hours".
    static func duration(minutes: Int) -> String {
        let hours = minutes / 60
        let rest = minutes % 60
        guard hours > 0 else { return HubFormat.count(minutes, "minute", "minutes") }
        let whole = HubFormat.count(hours, "hour", "hours")
        return rest == 0 ? whole : "\(whole) \(HubFormat.count(rest, "minute", "minutes"))"
    }

    /// "Stop notes after": the length caps in minutes; a stored value outside the list keeps its own entry.
    static func lengthCapOptions(current: Int) -> [(value: Int, title: String)] {
        minuteOptions(NotetakerSettings.lengthCapChoices, current: current)
    }

    /// "Stop after silence", in minutes; a stored value outside the list keeps its own entry.
    static func silenceOptions(current: Int) -> [(value: Int, title: String)] {
        minuteOptions(NotetakerSettings.silenceChoices, current: current)
    }

    private static func minuteOptions(_ choices: [Int], current: Int) -> [(value: Int, title: String)] {
        var values = choices
        if current > 0, !values.contains(current) { values.append(current) }
        return values.sorted().map { ($0, duration(minutes: $0)) }
    }

    static func transcriptMode(_ mode: MeetingTranscriptMode) -> String {
        switch mode {
        case .live: "While you talk"
        case .afterMeeting: "After the meeting"
        }
    }

    static func meetingAudioRetention(_ value: MeetingAudioRetention) -> String {
        switch value {
        case .afterTranscript: "Until transcribed"
        case .days7: "7 days"
        case .days30: "30 days"
        case .keep: "Forever"
        }
    }

    static func meetingNotesRetention(_ value: MeetingNotesRetention) -> String {
        switch value {
        case .days30: "30 days"
        case .days90: "90 days"
        case .year1: "1 year"
        case .keep: "Forever"
        }
    }
}

/// One searchable setting: its title, the words it is found by, and its pane.
public struct SettingsSearchEntry: Identifiable, Sendable, Equatable {
    public var title: String
    public var detail: String
    public var pane: HubSettingsPane
    public var symbol: String
    public var tile: HubTile

    public var id: String { "\(pane.rawValue).\(title)" }

    public init(_ title: String, _ detail: String, pane: HubSettingsPane, symbol: String, tile: HubTile) {
        self.title = title
        self.detail = detail
        self.pane = pane
        self.symbol = symbol
        self.tile = tile
    }

    /// Every word of `query` starts a word of the title or the detail, case and accent insensitive.
    public func matches(_ query: String) -> Bool {
        let tokens = Self.words(query)
        guard !tokens.isEmpty else { return false }
        let haystack = Self.words(title + " " + detail + " " + pane.title)
        return tokens.allSatisfy { token in haystack.contains { $0.hasPrefix(token) } }
    }

    static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }

    /// Every row of every pane, in pane order.
    public static let all: [SettingsSearchEntry] = [
        .init("Launch at login", "startup open login item", pane: .general, symbol: "power", tile: .mint),
        .init("Pause \(AppIdentity.name)", "ignore trigger key off", pane: .general, symbol: "pause.fill", tile: .amber),
        .init("Start, stop and cancel sounds", "cues audio feedback", pane: .general, symbol: "speaker.wave.2.fill", tile: .rose),
        .init("Volume", "sounds loudness play", pane: .general, symbol: "slider.horizontal.3", tile: .slate),
        .init("Microphone", "input device airpods headset built-in recording", pane: .general, symbol: "mic.fill", tile: .coral),
        .init("Longest take", "cap minutes length recording", pane: .general, symbol: "timer", tile: .blue),
        .init("Start the mic after the minimum hold", "first syllable recording", pane: .general, symbol: "hand.tap.fill", tile: .violet),
        .init("Show the pill while dictating", "pill overlay", pane: .general, symbol: "capsule.fill", tile: .violet),
        .init("Show the \(AppIdentity.name) bar when idle", "resting bar flow bar hover click", pane: .general, symbol: "rectangle.bottomhalf.inset.filled", tile: .slate),
        .init("Hide both for a while", "pill bar hide hour", pane: .general, symbol: "eye.slash.fill", tile: .amber),
        .init("Typing speed", "words per minute insights time saved pace", pane: .general, symbol: "keyboard.fill", tile: .coral),
        .init("Trigger key", "option right left hold talk", pane: .shortcuts, symbol: "option", tile: .violet),
        .init("Minimum hold", "tap milliseconds", pane: .shortcuts, symbol: "hand.tap.fill", tile: .blue),
        .init("Double-tap for hands-free", "lock window milliseconds", pane: .shortcuts, symbol: "lock.fill", tile: .coral),
        .init("Command Mode", "shift selection edit rewrite", pane: .shortcuts, symbol: "wand.and.stars", tile: .rose),
        .init("Paste last take", "shortcut chord control option v", pane: .shortcuts, symbol: "doc.on.clipboard.fill", tile: .violet),
        .init("Copy last take", "shortcut chord control option c", pane: .shortcuts, symbol: "doc.on.doc.fill", tile: .blue),
        .init("Undo cleanup", "raw text shortcut control option z", pane: .shortcuts, symbol: "arrow.uturn.backward", tile: .coral),
        .init("New Scratchpad note", "notes shortcut control option n", pane: .shortcuts, symbol: "square.and.pencil", tile: .teal),
        .init("Start or stop notes", "meeting notetaker shortcut control option m", pane: .shortcuts,
              symbol: "person.2.wave.2.fill", tile: .indigo),
        .init("Groq API key", "personal key keychain test", pane: .models, symbol: "key.fill", tile: .amber),
        .init("Speech model", "whisper large v3 turbo", pane: .models, symbol: "waveform", tile: .blue),
        .init("Upload format", "flac wav audio", pane: .models, symbol: "waveform.badge.mic", tile: .blue),
        .init("AI cleanup", "qwen fillers false starts", pane: .models, symbol: "wand.and.stars", tile: .coral),
        .init("Clean long takes while you speak", "progressive cleanup parts", pane: .models,
              symbol: "text.line.first.and.arrowtriangle.forward", tile: .violet),
        .init("Press enter sends Return", "return key end", pane: .models, symbol: "return", tile: .slate),
        .init("Groq usage by model", "quota tokens requests headroom lean mode", pane: .models, symbol: "gauge.with.dots.needle.33percent", tile: .mint),
        .init("Free plan limits", "quota limits edit requests tokens audio", pane: .models, symbol: "speedometer", tile: .mint),
        .init("Meeting shortcut", "start stop notes control option m", pane: .notetaker, symbol: "command", tile: .violet),
        .init("Offer to take notes when a call starts", "call detection card zoom meet teams facetime", pane: .notetaker,
              symbol: "bell.badge.fill", tile: .coral),
        .init("Never offer for these apps", "call apps detection", pane: .notetaker, symbol: "hand.raised.fill", tile: .slate),
        .init("Remind me every time", "consent tell people card", pane: .notetaker, symbol: "person.wave.2.fill", tile: .amber),
        .init("Consent message", "heads up copy tell people", pane: .notetaker, symbol: "text.bubble.fill", tile: .amber),
        .init("Footer on copies and exports", "notes taken with \(AppIdentity.name) markdown signature", pane: .notetaker,
              symbol: "signature", tile: .slate),
        .init("Prefer on-device transcription", "Apple Speech English download local Whisper Groq fallback",
              pane: .notetaker, symbol: "laptopcomputer", tile: .mint),
        .init("Transcript timing", "live transcript after the meeting", pane: .notetaker, symbol: "text.alignleft", tile: .blue),
        .init("Stop notes after", "length cap hours", pane: .notetaker, symbol: "timer", tile: .blue),
        .init("Stop after silence", "quiet minutes auto stop", pane: .notetaker, symbol: "speaker.slash.fill", tile: .slate),
        .init("System Audio Recording", "permission call sound them", pane: .notetaker, symbol: "speaker.wave.2.fill", tile: .mint),
        .init("Test both sides", "check verify system audio microphone you them", pane: .notetaker,
              symbol: "checkmark.seal.fill", tile: .mint),
        .init("Meeting microphone", "input device headset notes", pane: .notetaker, symbol: "mic.fill", tile: .coral),
        .init("Groq budget for meetings", "whisper minutes tokens quota", pane: .notetaker,
              symbol: "gauge.with.dots.needle.33percent", tile: .mint),
        .init("Meeting audio", "retention keep days recordings", pane: .notetaker, symbol: "waveform", tile: .blue),
        .init("Meeting notes and transcripts", "retention keep", pane: .notetaker, symbol: "doc.text.fill", tile: .violet),
        .init("Delete all meetings", "erase notes transcripts audio", pane: .notetaker, symbol: "trash.fill", tile: .rose),
        .init("Audio of each take", "retention keep days replay", pane: .privacy, symbol: "waveform", tile: .blue),
        .init("Text of each take", "retention keep days history", pane: .privacy, symbol: "text.alignleft", tile: .violet),
        .init("Suggest spellings from my history", "teach \(AppIdentity.name) dictionary learning", pane: .privacy, symbol: "sparkles", tile: .mint),
        .init("Never dictate into", "denylist password managers apps", pane: .privacy, symbol: "hand.raised.fill", tile: .indigo),
        .init("What leaves your Mac", "groq data sent privacy", pane: .privacy, symbol: "bolt.fill", tile: .amber),
        .init("Delete all history", "erase takes audio", pane: .privacy, symbol: "clock.fill", tile: .blue),
        .init("Delete all notes", "erase scratchpad", pane: .privacy, symbol: "square.and.pencil", tile: .teal),
        .init("Microphone permission", "allow record privacy", pane: .permissions, symbol: "mic.fill", tile: .coral),
        .init("Accessibility permission", "allow paste trigger key", pane: .permissions, symbol: "accessibility", tile: .blue),
        .init("Input Monitoring permission", "allow key listener", pane: .permissions, symbol: "keyboard.fill", tile: .violet),
        .init("Secure input", "password field hidden keys", pane: .permissions, symbol: "lock.fill", tile: .rose),
        .init("Groq key in your Keychain", "keychain access", pane: .permissions, symbol: "key.fill", tile: .amber),
    ]
}
