// The microphone retry schedule follows Yogurt `app/native/yogurt-audio/main.swift` at e48167c (`retryMic`; MIT,
// Copyright (c) 2026 Frigade): 1, 2 and 4 s, then every 5 s.

import Foundation

/// The capture decisions that need no audio hardware, so tests can pin them down (NOTETAKER.md 2.2, 2.4 and 2.6,
/// SPEC 14.6): when to rebuild a deaf system audio tap, how long to wait before trying a microphone again, when to
/// try the chosen one again, how much the rings hold, and whether the sound goes to headphones.
public enum CaptureRules {
    /// Seconds of audio each source's ring holds: the audio queue can stall this long (a slow device call, a busy
    /// Mac) before anything is lost.
    public static let ringSeconds: Double = 10
    /// A ring overflow that lost at least this much is a dropout: a `gap` mark and a count in the health, however
    /// short.
    public static let dropoutMs = 300

    /// Whether `droppedSamples` overwritten in a ring at `sampleRate` make a dropout.
    public static func isDropout(droppedSamples: Int, sampleRate: Double) -> Bool {
        sampleRate > 0 && Double(droppedSamples) * 1_000 >= Double(dropoutMs) * sampleRate
    }

    /// Whether to try the chosen microphone again after the device list changed: only while the default stands in
    /// for it, and only when it has just come back. One that is connected but would not start is not tried again on
    /// every change (a tap rebuild changes the list too), only once it was gone and returns.
    public static func retryChosenMic(chosen: Bool, onDefault: Bool, wasConnected: Bool, isConnected: Bool) -> Bool {
        chosen && onDefault && !wasConnected && isConnected
    }

    /// The zero watchdog: exact zeros for 20 s while another process plays rebuilds, backing off 20, 60, 120 s;
    /// two deaf rebuilds make system audio `.silent`.
    ///
    /// A macOS 26 process tap can deliver exact zeros for minutes while audio plays, and only recreating both the tap
    /// and its aggregate device fixes it (Apple Developer Forums thread 825780). Real silence looks the same (a quiet
    /// call still runs its output), so rebuilds back off: each one costs the Them audio of the rebuild itself (the
    /// old chain is torn down before the new one starts, `buildMs` in the diagnostics), which the recorder pads with
    /// silence. No cheaper signal tells a deaf tap from a quiet call, so when TCC says System Audio Recording is
    /// granted (and a deaf tap is the rarer cause) the recorder passes `grantedSilentAfter`, and the `.silent`
    /// verdict also waits until zeros have played for 5 minutes. The recorder calls `observe` about once a second
    /// while the tap should be recording:
    /// - `zeroRun`: how long the tap has delivered nothing but exact zeros (or nothing at all), up to `at`. It keeps
    ///   counting across rebuilds and restarts from 0 only when a non-zero sample arrives.
    /// - `othersPlaying`: some process the tap does not exclude reports `IsRunningOutput` right now.
    /// - `at`: a monotonic time; only differences matter.
    ///
    /// The first rebuild comes after 20 s of zeros while others play without a break, the next 60 s after it, then
    /// every 120 s. A rebuild is deaf when 20 s of playing after it still bring only zeros; the second deaf rebuild in
    /// a row returns `.silent` (about 100 s into a deaf tap), or later, once zeros have played for `silentAfter`.
    /// Rebuilds go on every 120 s, and sound after any rebuild ends the episode: `.recovered` when the verdict was
    /// silent.
    public struct ZeroWatchdog: Sendable, Equatable {
        public enum Action: Sendable, Equatable {
            case none
            /// Tear down and recreate the tap and its aggregate device now.
            case rebuild
            /// Two rebuilds heard nothing while others played: system audio is `.silent`, the meeting goes on with
            /// the microphone.
            case silent
            /// Sound arrived after the silent verdict: system audio is `.ok` again.
            case recovered
        }

        /// Zeros while others play before the first rebuild, and the listening time that judges a rebuild deaf.
        public static let zeroLimit: TimeInterval = 20
        /// The wait before each rebuild of an episode: the first after `zeroLimit`, then since the previous rebuild.
        public static let backoff: [TimeInterval] = [20, 60, 120]
        public static let deafRebuildsForSilence = 2
        /// How long zeros must play before the verdict while the permission is known to be granted.
        public static let grantedSilentAfter: TimeInterval = 300

        /// Zeros while others play that the `.silent` verdict also waits for (0: the second deaf rebuild decides).
        public let silentAfter: TimeInterval

        /// Rebuilds in the current episode of zeros.
        public private(set) var rebuilds = 0
        /// Rebuilds of this episode that heard nothing while others played.
        public private(set) var deafRebuilds = 0
        public private(set) var isSilent = false

        private var lastRebuild: Date?
        private var lastRebuildJudged = true
        private var playingSince: Date?

        public init(silentAfter: TimeInterval = 0) {
            self.silentAfter = silentAfter.isFinite ? max(0, silentAfter) : 0
        }

        public mutating func observe(zeroRun: TimeInterval, othersPlaying: Bool, at now: Date) -> Action {
            let zeros = zeroRun.isFinite ? max(0, zeroRun) : 0
            if othersPlaying {
                if playingSince == nil { playingSince = now }
            } else {
                playingSince = nil
            }
            if let rebuilt = lastRebuild, zeros < now.timeIntervalSince(rebuilt) {
                // Something non-zero arrived after the last rebuild: it worked.
                let wasSilent = isSilent
                endEpisode()
                return wasSilent ? .recovered : .none
            }
            let playingFor = playingSince.map { now.timeIntervalSince($0) } ?? 0
            let deafFor = min(zeros, playingFor)
            if let rebuilt = lastRebuild, !lastRebuildJudged,
               min(now.timeIntervalSince(rebuilt), playingFor) >= Self.zeroLimit {
                lastRebuildJudged = true
                deafRebuilds += 1
            }
            if deafRebuilds >= Self.deafRebuildsForSilence, !isSilent, deafFor >= silentAfter {
                isSilent = true
                return .silent
            }
            guard deafFor >= Self.zeroLimit else { return .none }
            if let rebuilt = lastRebuild {
                let wait = Self.backoff[min(rebuilds, Self.backoff.count - 1)]
                guard now.timeIntervalSince(rebuilt) >= wait else { return .none }
            }
            rebuilds += 1
            lastRebuild = now
            lastRebuildJudged = false
            return .rebuild
        }

        private mutating func endEpisode() {
            rebuilds = 0
            deafRebuilds = 0
            isSilent = false
            lastRebuild = nil
            lastRebuildJudged = true
        }
    }

    /// The wait before start attempt `attempt + 1` of a microphone (or tap) that failed `attempt` times in a row:
    /// 1, 2 and 4 s, then every 5 s for as long as the recording runs. Call apps can hold the device while they set
    /// up, so the mic usually comes back within a few tries.
    public static func micRetryDelay(attempt: Int) -> TimeInterval {
        switch attempt {
        case ...1: 1
        case 2: 2
        case 3: 4
        default: 5
        }
    }

    /// Whether the default output is headphones, so the mic hears none of the call (NOTETAKER.md 2.6); nil when
    /// that cannot be told.
    ///
    /// - `dataSource`: the output's `kAudioDevicePropertyDataSource` as four characters: built-in outputs report
    ///   `hdpn` for the headphone jack and `ispk` (or `espk`) for speakers.
    /// - `transport`: `kAudioDevicePropertyTransportType` as four characters (`blue`, `blea`, `bltn`, `usb`, `hdmi`,
    ///   `dprt`, `airp`), or an `AudioTransport` raw value.
    /// - `name`: the device name.
    ///
    /// A data source decides first. Then a name that says speaker means speakers (a Bluetooth speaker, a soundbar),
    /// and one that says headphones, a headset, buds or AirPods means headphones. Bluetooth output otherwise counts
    /// as headphones; displays, TVs and AirPlay count as speakers; anything else is unknown.
    public static func isHeadphones(dataSource: String?, transport: String?, name: String?) -> Bool? {
        switch normalized(dataSource) {
        case "hdpn": return true
        case "ispk", "espk": return false
        default: break
        }
        let lowered = name?.lowercased() ?? ""
        if speakerWords.contains(where: { lowered.contains($0) }) { return false }
        if headphoneWords.contains(where: { lowered.contains($0) }) { return true }
        let kind = normalized(transport)
        if bluetoothTransports.contains(kind) { return true }
        if speakerTransports.contains(kind) { return false }
        return nil
    }

    static let speakerWords = ["speaker", "soundbar", "sound bar", "homepod"]
    static let headphoneWords = ["headphone", "headset", "earphone", "buds", "airpods"]
    static let bluetoothTransports: Set<String> = ["blue", "blea", "bluetooth", "bluetoothle"]
    static let speakerTransports: Set<String> = ["hdmi", "dprt", "airp", "displayport", "airplay"]

    private static func normalized(_ code: String?) -> String {
        (code ?? "").trimmingCharacters(in: .whitespaces).lowercased()
    }
}
