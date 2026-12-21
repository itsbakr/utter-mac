import Foundation

/// What the meeting window and the pill tell about where a recording's audio goes (SPEC 14.7).
public enum MeetingStorageProblem: Sendable, Equatable {
    /// The disk that holds the meetings is nearly full: about `minutesLeft` more minutes of recording fit.
    case low(minutesLeft: Int)
    /// Audio is not reaching the disk (it is full, or writing fails): `lostMs` of the meeting has not been saved so
    /// far, in whole 10 s steps (0 for the first seconds).
    case writeFailing(lostMs: Int)
    /// A track file was written, but its sync to disk failed.
    case syncFailed
    /// A track file could not be extended to the final recorded timeline.
    case finalSizeFailed
    /// The meeting's files were deleted while recording and could not be put back: what it records cannot be kept.
    case filesRemoved
}

/// Free space for meetings (SPEC 14.7): whether a meeting may start, and when a recording warns. Both tracks together
/// take 3.84 MB a minute.
public enum MeetingStorage {
    public static let bytesPerMinute = Int64(MeetingTimeline.sampleRate) * 2 * 2 * 60
    /// A meeting does not start with less free: macOS needs room too, and so do the database and the m4a files.
    public static let refuseBelowBytes: Int64 = 1_000_000_000
    /// A recording warns under `warnMinutes` of recording or this floor, whichever is larger.
    public static let floorBytes: Int64 = 500_000_000
    public static let warnMinutes = 30
    /// At start, a warning when fewer minutes than this fit above the warning line (the longest meeting cap).
    public static let startWantMinutes = 240

    /// Where a recording starts warning.
    public static var warnBelowBytes: Int64 { max(Int64(warnMinutes) * bytesPerMinute, floorBytes) }

    /// Whole minutes of recording `bytes` hold.
    public static func minutes(_ bytes: Int64) -> Int { Int(max(0, bytes) / bytesPerMinute) }

    public enum StartCheck: Sendable, Equatable {
        case ok
        /// The meeting can start, but only about `minutesLeft` minutes fit before the recording warns.
        case low(minutesLeft: Int)
        /// Under 1 GB free: the meeting does not start.
        case full
    }

    /// Whether a meeting may start with `availableBytes` free (nil when that could not be read, which never stops a
    /// start). `wantMinutes` is how long it may run: the meeting's length cap.
    public static func startCheck(availableBytes: Int64?, wantMinutes: Int = startWantMinutes) -> StartCheck {
        guard let available = availableBytes else { return .ok }
        if available < refuseBelowBytes { return .full }
        let fit = minutes(available - warnBelowBytes)
        return fit < wantMinutes ? .low(minutesLeft: fit) : .ok
    }

    /// Free space for important data on the volume that holds `url` or its nearest existing parent (purgeable space
    /// counted, as macOS frees it when asked); nil when it cannot be read. It can take a moment: never call it on the
    /// audio queue.
    public static func availableBytes(at url: URL) -> Int64? {
        var candidate = url
        for _ in 0..<8 {
            if FileManager.default.fileExists(atPath: candidate.path) {
                let values = try? candidate.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                return values?.volumeAvailableCapacityForImportantUsage
            }
            candidate = candidate.deletingLastPathComponent()
        }
        return nil
    }
}

/// What a recording tells about its storage: free space checked about once a minute, the track files' lost audio
/// checked every second, failed syncs, and files that were deleted. Reports the most urgent current problem.
public struct MeetingStorageWatch: Sendable, Equatable {
    /// Lost audio is reported in steps of this much.
    public static let lostStepMs = 10_000
    /// Writes that failed are trusted again after this long without a new loss.
    public static let clearAfterNanos: UInt64 = 30_000_000_000
    /// Low space clears only this far above the warning line, so a disk at the edge does not flap.
    public static let clearMarginBytes: Int64 = 100_000_000

    private var lowMinutes: Int?
    private var lostMs = 0
    private var lastLoss: UInt64?
    private var removed = false
    private var syncFailed = false
    private var finalSizeFailed = false

    public init() {}

    public var problem: MeetingStorageProblem? {
        failure ?? lowMinutes.map { .low(minutesLeft: $0) }
    }

    /// Problems still worth reporting after recording stops. Low space only estimates future recording time.
    public var failure: MeetingStorageProblem? {
        if removed { return .filesRemoved }
        if finalSizeFailed { return .finalSizeFailed }
        if lastLoss != nil { return .writeFailing(lostMs: lostMs / Self.lostStepMs * Self.lostStepMs) }
        return syncFailed ? .syncFailed : nil
    }

    /// Free space now (nil when it could not be read, which changes nothing).
    public mutating func observe(availableBytes: Int64?) {
        guard let available = availableBytes else { return }
        let line = MeetingStorage.warnBelowBytes
        let low = available < line || (lowMinutes != nil && available < line + Self.clearMarginBytes)
        lowMinutes = low ? MeetingStorage.minutes(available) : nil
    }

    /// Audio lost so far (the track that lost most), at `now` (host nanoseconds). A loss that grew is a failing
    /// write; 30 s without one, writing works again.
    public mutating func observe(lostMs: Int, at now: UInt64) {
        if lostMs > self.lostMs {
            self.lostMs = lostMs
            lastLoss = now
        } else if let last = lastLoss, now >= last, now - last >= Self.clearAfterNanos {
            lastLoss = nil
        }
    }

    /// Whether the meeting's files are gone and could not be put back.
    public mutating func observe(filesRemoved: Bool) { removed = filesRemoved }

    /// A successful later sync clears the warning because it covers the previous writes.
    public mutating func observe(syncFailed: Bool) { self.syncFailed = syncFailed }

    public mutating func observe(finalSizeFailed: Bool) { self.finalSizeFailed = finalSizeFailed }
}

/// Audio that never reached the files, as `not_saved` marks for both tracks (the same disk fails both files):
/// losses under a second apart are one span. A span goes out when it is first seen, again with the same start and a
/// later end every 10 s while it grows, and once more when it stops growing, so the store keeps one row per span and
/// a crash loses at most the last 10 s of it.
public struct MeetingLostAudio: Sendable {
    /// Losses closer than this are one span.
    public static let joinSamples = MeetingTimeline.sampleRate
    /// A growing span goes out again after it grew this much.
    public static let updateSamples = 10 * MeetingTimeline.sampleRate

    public let meetingID: MeetingID
    private var span: Range<Int>?
    /// The end the span had when it last went out; nil before it first did.
    private var savedEnd: Int?

    public init(meetingID: MeetingID) { self.meetingID = meetingID }

    /// Losses (timeline samples, either track) found since the last call, about once a second; the marks to save.
    public mutating func add(_ ranges: [Range<Int>]) -> [MeetingMark] {
        var marks: [MeetingMark] = []
        var grew = false
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) where !range.isEmpty {
            guard let current = span else {
                span = range
                grew = true
                continue
            }
            if range.lowerBound > current.upperBound + Self.joinSamples {
                marks += close()
                span = range
                grew = true
            } else if range.upperBound < current.lowerBound - Self.joinSamples {
                // Older than the span: its own mark.
                marks.append(mark(range))
            } else {
                // Once a span went out its start is its key, so it never moves.
                let start = savedEnd == nil ? min(current.lowerBound, range.lowerBound) : current.lowerBound
                let end = max(current.upperBound, range.upperBound)
                grew = grew || end > current.upperBound || start < current.lowerBound
                span = start..<end
            }
        }
        if let current = span {
            if let saved = savedEnd {
                if current.upperBound - saved >= Self.updateSamples || (!grew && current.upperBound != saved) {
                    marks.append(save(current))
                }
            } else {
                marks.append(save(current))
            }
        }
        return marks
    }

    /// At stop: the open span's last end.
    public mutating func finish() -> [MeetingMark] { close() }

    private mutating func close() -> [MeetingMark] {
        defer {
            span = nil
            savedEnd = nil
        }
        guard let current = span, current.upperBound != savedEnd else { return [] }
        return [mark(current)]
    }

    private mutating func save(_ range: Range<Int>) -> MeetingMark {
        savedEnd = range.upperBound
        return mark(range)
    }

    private func mark(_ range: Range<Int>) -> MeetingMark {
        let endMs = (range.upperBound + MeetingTimeline.samplesPerMs - 1) / MeetingTimeline.samplesPerMs
        return MeetingMark(meetingID: meetingID, kind: .notSaved,
                           startMs: MeetingTimeline.ms(fromSample: range.lowerBound), endMs: endMs)
    }
}
