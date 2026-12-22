import Foundation

/// The Notetaker's timings in the app (SPEC 14.9, 14.11, 14.15, 14.16), in one place so the glue and the tests
/// read the same values.
public enum MeetingAppTiming {
    /// `SummaryEngine.transcriptAdvanced` at most this often per meeting while lines arrive.
    public static let summaryCoalesce: TimeInterval = 5
    /// My thoughts save this long after the last keystroke.
    public static let notesAutosave: TimeInterval = 1
    /// The Hub's meeting search runs this long after the last keystroke.
    public static let searchDebounce: TimeInterval = 0.2
    /// A live meeting's `recordedMs` is written this often, so the summary's readiness and a crash see it.
    public static let recordedMsSave: TimeInterval = 10
    /// System Audio Recording and the microphone are read this often while a setup row or the Notetaker pane shows.
    public static let permissionPoll: TimeInterval = 1.5
    /// A deleted meeting stays restorable this long.
    public static let deleteUndo: TimeInterval = 5
    /// Quit waits at most this long for a live meeting's files to be closed.
    public static let quitWait: TimeInterval = 2
    /// Retention runs at launch, on a retention change and this often.
    public static let purgeInterval: TimeInterval = 3_600
    /// An open meeting window reloads at most this often while its meeting changes.
    public static let windowReload: TimeInterval = 0.4
}

/// Delays work until events stop (`restart`) or runs it once per window of events (`coalesce`), as a value: the
/// app sleeps until the returned time and runs the work only when `fire` says so. A restart debounce suits typing;
/// a coalescing one suits lines that keep arriving, which a restart would postpone forever.
public struct MeetingAppDebounce: Sendable, Equatable {
    public enum Mode: Sendable, Equatable {
        /// Each event moves the wake to `delay` after it.
        case restart
        /// The first event sets the wake; events before it join that run.
        case coalesce
    }

    public let delay: TimeInterval
    public let mode: Mode
    /// When the pending run wakes; nil when none is pending.
    public private(set) var due: Date?
    private var generation: UInt64 = 0

    public init(delay: TimeInterval, mode: Mode) {
        self.delay = max(0, delay)
        self.mode = mode
    }

    /// An event at `now`. Returns the wake to schedule and its token, or nil when a pending wake already covers it.
    public mutating func touch(at now: Date) -> (token: UInt64, at: Date)? {
        if mode == .coalesce, due != nil { return nil }
        generation &+= 1
        let wake = now.addingTimeInterval(delay)
        due = wake
        return (generation, wake)
    }

    /// The wake with `token` came. True when it is the latest one, which runs the work and clears the pending run.
    public mutating func fire(_ token: UInt64) -> Bool {
        guard due != nil, token == generation else { return false }
        due = nil
        return true
    }

    /// Drops the pending run.
    public mutating func cancel() {
        generation &+= 1
        due = nil
    }
}

/// Voice from the recorder reaches `CallDetector` and `MeetingSafety` at most once a second per track (SPEC 14.2,
/// 14.4); each new run of voice after a quiet second goes through at once.
public struct MeetingAppVoiceThrottle: Sendable, Equatable {
    public static let interval: TimeInterval = 1
    private var last: [Track: Date] = [:]

    public init() {}

    /// Whether voice on `track` at `date` is sent.
    public mutating func admit(_ track: Track, at date: Date) -> Bool {
        if let previous = last[track], date >= previous, date.timeIntervalSince(previous) < Self.interval {
            return false
        }
        last[track] = date
        return true
    }

    /// A new meeting starts every track afresh.
    public mutating func reset() {
        last = [:]
    }
}

/// At most one `CallProbe` read per app in flight (SPEC 14.2): a probe asked for while one runs for the same app is
/// dropped, and the detector asks again at its next interval.
public struct MeetingAppProbeGate: Sendable, Equatable {
    private var inFlight: Set<String> = []

    public init() {}

    /// True when a read for `bundleID` may start; it then counts as in flight until `end`.
    public mutating func begin(_ bundleID: String) -> Bool {
        inFlight.insert(bundleID).inserted
    }

    public mutating func end(_ bundleID: String) {
        inFlight.remove(bundleID)
    }

    public func isReading(_ bundleID: String) -> Bool { inFlight.contains(bundleID) }
}

/// Dictation takes during a meeting (SPEC 14.1, 14.5): every take's start and end reach the recorder, which marks
/// the span dictated only while it records.
public enum MeetingAppDictation {
    /// How a take ended.
    public enum End: Sendable, Equatable {
        case stop, cancel, discardedTap
    }

    /// A stopped take keeps 300 ms of audio after the key-up, so its dictated span runs that much longer.
    public static let stopTailNanos: UInt64 = 300_000_000

    /// The host time, in nanoseconds, that ends a take's dictated span.
    public static func endNanos(_ end: End, at nanos: UInt64) -> UInt64 {
        end == .stop ? nanos &+ stopTailNanos : nanos
    }
}

/// "Yapnip, start notes" and "Yapnip, stop notes" (SPEC 14.1): what a matched take does.
public enum MeetingAppVoiceCommand {
    public enum Action: Sendable, Equatable {
        case start
        case stop
        /// The pill says why nothing happened.
        case notice(String)
    }

    public static let alreadyTakingNotes = "Already taking notes"
    public static let notTakingNotes = "Not taking notes"

    public static func action(_ command: MeetingVoiceCommand, live: Bool) -> Action {
        switch (command, live) {
        case (.startNotes, false): .start
        case (.startNotes, true): .notice(alreadyTakingNotes)
        case (.stopNotes, true): .stop
        case (.stopNotes, false): .notice(notTakingNotes)
        }
    }
}

/// Meeting retention in the app (SPEC 14.15).
public enum MeetingAppRetention {
    /// A change to either retention setting runs the purge at once.
    public static func purgeNeeded(old: NotetakerSettings, new: NotetakerSettings) -> Bool {
        old.audioRetention != new.audioRetention || old.notesRetention != new.notesRetention
    }

    /// Audio kept only for gaps is named this many days before `MeetingRetention.gapAudioDays` deletes it.
    public static let gapWarningDays = 7

    /// A meeting whose audio waits for its transcript this long after it ended gets the warning (SPEC 14.15).
    /// Audio kept for `gaps` (failed parts, `MeetingStore.gaps`) goes `MeetingRetention.gapAudioDays` after the
    /// meeting, so such a meeting is named in the `gapWarningDays` before, while Retry can still use it.
    public static func warnsPending(_ meeting: MeetingRecord, gaps: Int = 0, now: Date) -> Bool {
        let days = now.timeIntervalSince(MeetingRetention.endDate(meeting)) / 86_400
        if gaps > 0, days >= Double(MeetingRetention.gapAudioDays - gapWarningDays) { return true }
        return days > Double(MeetingRetention.pendingWarningDays)
    }
}

/// What the transcriber is told about meetings (SPEC 14.9).
public enum MeetingAppTranscript {
    /// Whisper's meeting context is at most this many characters.
    public static let contextLimit = 200

    /// "Meeting: Pricing review. With Ana, Ben." from the title and the renamed speakers only (never calendar notes),
    /// at most 200 characters: names that do not fit are left out, then the title is cut. Nil when there is
    /// nothing to say. `title` nil leaves the title out (an automatic title says nothing about the call).
    public static func context(title: String?, speakers: [String]) -> String? {
        let cleanTitle = title.map(oneLine).flatMap { $0.isEmpty ? nil : $0 }
        var names: [String] = []
        for name in speakers.map(oneLine) where !name.isEmpty && !names.contains(name) { names.append(name) }
        func text(_ title: String?, _ names: [String]) -> String? {
            var parts: [String] = []
            if let title { parts.append("Meeting: \(title).") }
            if !names.isEmpty { parts.append("With \(names.joined(separator: ", ")).") }
            return parts.isEmpty ? nil : parts.joined(separator: " ")
        }
        while !names.isEmpty, let full = text(cleanTitle, names), full.count > contextLimit { names.removeLast() }
        guard let result = text(cleanTitle, names) else { return nil }
        guard result.count > contextLimit, let cleanTitle else { return result }
        // The title alone is too long: cut it at a word, keeping "Meeting: " and the final period.
        let room = contextLimit - "Meeting: .".count
        var cut = String(cleanTitle.prefix(room))
        if let space = cut.lastIndex(of: " "), cut.distance(from: cut.startIndex, to: space) > room / 2 {
            cut = String(cut[..<space])
        }
        return "Meeting: \(cut.trimmingCharacters(in: .whitespaces))."
    }

    /// The transcriber's options from Settings > Notetaker, the dictionary's Whisper prompt, each meeting's context
    /// and the meetings held for "after the meeting".
    public static func options(settings: NotetakerSettings, glossary: String?, context: [MeetingID: String],
                               held: Set<MeetingID>) -> MeetingTranscriberOptions {
        MeetingTranscriberOptions(themModel: settings.themModel, meModel: settings.meModel,
                                  allowOnDeviceForMe: settings.allowOnDeviceForMe,
                                  preferOnDevice: settings.preferOnDevice, onDeviceEnabled: settings.preferOnDevice,
                                  glossary: glossary.flatMap { $0.isEmpty ? nil : $0 }, context: context, held: held)
    }

    private static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }
}
