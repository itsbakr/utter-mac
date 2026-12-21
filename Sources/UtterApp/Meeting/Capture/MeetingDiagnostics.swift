import Foundation
import os
import UtterCore

/// One recorder session's capture health, for analysing a call after the fact (SPEC 14.7): formats, rates, tap
/// builds and rebuilds, mic starts, watchdog events, output routes, padding and drops per track, coarse levels.
/// Never audio, text, device names, UIDs or paths. Times are milliseconds since the session started (`atMs`) or on
/// the meeting timeline (`startMs`).
struct MeetingDiagnosticsReport: Codable, Sendable, Equatable {
    /// Events of each kind kept per session; older ones are dropped first.
    static let maxEvents = 200
    /// Six hours of 10 s level windows.
    static let maxLevelWindows = 2_160

    var session = UUID()
    var startedAt: Date
    var stoppedAt: Date?
    var appVersion: String?
    var systemVersion: String
    /// Where this session continued the timeline (after sleep), in samples.
    var resumeAtSample = 0
    var systemAudioRequested: Bool
    /// `AudioCaptureStatus` at start (granted, denied, notAsked, unknown), or off when system audio was not asked for.
    var permissionAtStart: String
    var systemAudio: SystemAudioStatus
    var microphoneChosen: Bool
    var tapBuilds: [TapBuild] = []
    var micStarts: [MicStart] = []
    var watchdog: [WatchdogEvent] = []
    var routes: [RouteChange] = []
    var me = TrackStats()
    var them = TrackStats()
    var levels: [LevelWindow] = []
    var pauses = 0
    var dictatedSpans = 0
    var mutedSpans = 0
    var gapMarks = 0
    var recordedMs = 0
    var syncs = 0
    var writeFailures = 0
    // Optional, so reports written before these existed still decode.
    /// Syncs that failed, the full sync at stop included.
    var syncFailures: Int?
    /// Tracks whose final file length could not be set at stop.
    var finalSizeFailures: Int?
    /// Ring overflows of 300 ms or more (each a `gap` mark).
    var dropouts: Int?
    /// Times a track file deleted or moved while recording was put back.
    var restores: Int?
    /// The fewest minutes of recording the free space held, when it ran low.
    var lowestMinutesLeft: Int?
    /// Spans of 60 s or more in which the mic delivered only exact zeros (`mic_silent` marks).
    var micSilentSpans: Int?

    struct TapBuild: Codable, Sendable, Equatable {
        var atMs: Int
        /// "start", "retry", "zero watchdog" or the device change that caused it.
        var reason: String
        /// The step that failed and its OSStatus; nil when the tap runs.
        var failedStep: String?
        var status: Int32?
        var sampleRate: Double?
        var tapRate: Double?
        var channels: Int?
        var interleaved: Bool?
        var outputTransport: String?
        var buildMs: Int
    }

    struct MicStart: Codable, Sendable, Equatable {
        var atMs: Int
        /// "start", "retry", "configuration change", "rebuild" (a new engine after a failed restart) or "allowed"
        /// (permission granted during the meeting).
        var reason: String
        /// Failed starts in a row before this one.
        var attempt: Int
        var failure: String?
        var sampleRate: Double?
        var channels: Int?
        var usedDefault: Bool?
        var transport: String?
        var startMs: Int
    }

    struct WatchdogEvent: Codable, Sendable, Equatable {
        var atMs: Int
        /// rebuild, silent or recovered.
        var action: String
        var zeroRunMs: Int
        var othersPlaying: Bool
    }

    struct RouteChange: Codable, Sendable, Equatable {
        var atMs: Int
        var headphones: Bool?
        var transport: String?
        var dataSource: String?
    }

    struct TrackStats: Codable, Sendable, Equatable {
        /// The file's length at stop, in samples.
        var samples = 0
        var voicedMs = 0
        /// Silence the aligner added for a late or missing source, and how many times.
        var paddedSamples = 0
        var pads = 0
        /// Overlap the aligner dropped for drift, and how many times.
        var droppedSamples = 0
        var drops = 0
        /// Source-rate samples the render ring overwrote because the queue fell behind.
        var ringOverflowSamples = 0
        /// Samples that never reached the file. Holes within the saved file read as silence.
        var lostSamples = 0
    }

    struct LevelWindow: Codable, Sendable, Equatable {
        var startMs: Int
        var me: LevelStats
        var them: LevelStats
    }

    /// One track's 20 ms VAD frames over a window.
    struct LevelStats: Codable, Sendable, Equatable {
        var peakDBFS: Float = -120
        var meanDBFS: Float = -120
        var voicedFrames = 0
        /// Frames of exact digital silence.
        var silentFrames = 0
        var frames = 0
    }

    init(startedAt: Date, systemAudioRequested: Bool, permissionAtStart: String, systemAudio: SystemAudioStatus,
         microphoneChosen: Bool, resumeAtSample: Int) {
        self.startedAt = startedAt
        self.systemAudioRequested = systemAudioRequested
        self.permissionAtStart = permissionAtStart
        self.systemAudio = systemAudio
        self.microphoneChosen = microphoneChosen
        self.resumeAtSample = resumeAtSample
        appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        let version = ProcessInfo.processInfo.operatingSystemVersion
        systemVersion = "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }

    /// Appends to a capped event list, dropping the oldest.
    static func append<T>(_ event: T, to list: inout [T], limit: Int = maxEvents) {
        list.append(event)
        if list.count > limit { list.removeFirst(list.count - limit) }
    }
}

/// Writes `diagnostics.json` in the meeting's folder (`MeetingFiles.diagnostics`), mode 0600, atomically. The file
/// holds every recorder session of the meeting (a resume after sleep adds one), so a report replaces only the
/// session with its own ID. Failures are logged and never reach the recording. A folder that is gone stays gone:
/// only the recorder, putting its files back, creates it again.
enum MeetingDiagnostics {
    /// Sessions kept per meeting.
    static let maxSessions = 50

    static func write(_ report: MeetingDiagnosticsReport, meetingID: MeetingID, files: MeetingFiles) {
        guard FileManager.default.fileExists(atPath: files.folder(meetingID).path) else {
            log.notice("meeting diagnostics not written: the meeting folder is gone")
            return
        }
        var document = load(files.diagnostics(meetingID)) ?? Document(version: Document.currentVersion, sessions: [])
        if let index = document.sessions.firstIndex(where: { $0.session == report.session }) {
            document.sessions[index] = report
        } else {
            document.sessions.append(report)
            if document.sessions.count > maxSessions {
                document.sessions.removeFirst(document.sessions.count - maxSessions)
            }
        }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf",
                                                                          negativeInfinity: "-inf", nan: "nan")
            try AppPaths.writeProtected(encoder.encode(document), to: files.diagnostics(meetingID))
        } catch {
            log.error("meeting diagnostics not written: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public)")
        }
    }

    /// Every session written for the meeting, oldest first; empty when there is no readable file.
    static func read(meetingID: MeetingID, files: MeetingFiles) -> [MeetingDiagnosticsReport] {
        load(files.diagnostics(meetingID))?.sessions ?? []
    }

    private static let log = Logger(subsystem: AppIdentity.bundleID, category: "meeting.diagnostics")

    private struct Document: Codable {
        static let currentVersion = 1
        var version: Int
        var sessions: [MeetingDiagnosticsReport]
    }

    private static func load(_ url: URL) -> Document? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "inf",
                                                                        negativeInfinity: "-inf", nan: "nan")
        return try? decoder.decode(Document.self, from: data)
    }
}
