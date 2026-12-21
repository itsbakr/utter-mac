import Foundation

/// The You track's dictated and muted spans while a meeting records (SPEC 14.7): which Me frames are forced
/// unvoiced, how far Me VAD may leave, and the `dictated` and `mic_muted` marks, in the order they must be saved.
/// Pure. Its owner (the recorder, on its queue) passes host times in nanoseconds and `position`, which places a host
/// time on the timeline as the aligner does now: never before the recording's start, a time inside a pause at the
/// pause's position, a time before the timeline has an origin at its start.
///
/// Takes:
/// - A take's `dictated` mark goes out open (no end) once the take has recorded something: at its start while
///   recording (a start reported a little late already lies in the past), else at the first `tick` after the timeline
///   passes it (a take begun while paused records from the resume, one begun before the first audio from then). It
///   goes out again closed, with the same start, when the take ends, so the store replaces it in place; after a crash
///   inside a take the open mark still silences everything from its start until recovery closes it.
/// - A take that recorded nothing leaves no mark: one begun while paused, or in the same millisecond as a pause, that
///   ended before the resume. A mark that went out always closes at least a millisecond long.
/// - A take has at most one open mark. A start reported while a take is open belongs to it: a later one changes
///   nothing; an earlier one moves the take's start, or, once its mark is out (the store keys marks by their start,
///   so that mark cannot move), adds a closed mark from the earlier start up to the take's earliest mark.
/// - A pause closes the open take's mark at the pause, and the take carries on from the resume position with a new
///   mark; ended takes whose end has not come close at the pause too. `stopped` closes everything.
/// - A take still open `openTakeLimit` after its start lost its end, and closes there.
/// - Me frames from the start of a take not yet closed are forced unvoiced (`forcedRanges`) and held back
///   (`releaseLimit`); once it closes, its span is one of `knownRanges`, which frames leaving later are checked
///   against.
///
/// Mute: the span from mute to unmute, or to the stop, goes out as one closed `mic_muted` mark when it ends.
public struct MeetingMeSpans: Sendable {
    /// The longest take Settings offers is 15 minutes: one still open after 20 lost its end.
    public static let openTakeLimitNanos: UInt64 = 20 * 60 * 1_000_000_000
    /// A take's end further ahead of now than this is not believed.
    public static let futureLimitNanos: UInt64 = 5_000_000_000

    public let meetingID: MeetingID
    public let openTakeLimit: UInt64
    /// Dictated and muted spans closed so far, for diagnostics.
    public private(set) var dictatedSpans = 0
    public private(set) var mutedSpans = 0

    private struct Take: Sendable, Equatable {
        /// Where the take's current part starts (host nanoseconds): its earliest start, or the pause it carried over.
        var start: UInt64
        /// Its end, once reported.
        var end: UInt64?
        /// The start (ms) of the current part's open mark, once out.
        var openMs: Int?
        /// The earliest start (ms) of any mark out for the take, parts before a pause included.
        var firstMs: Int?
    }

    private var open: Take?
    /// Takes that ended, waiting for their end to come (a stopped take's span runs on 300 ms past the key-up).
    private var ended: [Take] = []
    private var dictatedRanges: [Range<Int>] = []
    private var mutedRanges: [Range<Int>] = []
    private var mutedSince: Int?
    private var isPaused = false
    private var isStopped = false

    public init(meetingID: MeetingID, openTakeLimit: UInt64 = MeetingMeSpans.openTakeLimitNanos) {
        self.meetingID = meetingID
        self.openTakeLimit = openTakeLimit
    }

    public var isMuted: Bool { mutedSince != nil }
    public var hasOpenTake: Bool { open != nil }
    /// Closed dictated and muted spans (timeline samples): frames leaving from now on are unvoiced inside them.
    public var knownRanges: [Range<Int>] { dictatedRanges + mutedRanges }

    // MARK: Takes

    /// A take began at `host` (its key-down or lock). While paused, a take that began before the pause closes the
    /// part it recorded at once and carries on from the resume.
    public mutating func takeStarted(at host: UInt64, now: UInt64, position: (UInt64) -> Int) -> [MeetingMark] {
        guard !isStopped else { return [] }
        // A key-down cannot come after the call that reports it.
        let host = min(host, now)
        guard var take = open else {
            open = Take(start: host)
            return isPaused ? splitOpenTake(at: now, position: position) : openMarks(now: now, position: position)
        }
        guard host < take.start else { return [] }
        if let firstMs = take.firstMs {
            let startMs = MeetingTimeline.ms(fromSample: position(host))
            guard startMs < firstMs else { return [] }
            dictatedRanges.append(MeetingTimeline.sample(fromMs: startMs)..<MeetingTimeline.sample(fromMs: firstMs))
            dictatedSpans += 1
            take.firstMs = startMs
            open = take
            return [mark(.dictated, startMs: startMs, endMs: firstMs)]
        }
        take.start = host
        open = take
        return isPaused ? splitOpenTake(at: now, position: position) : openMarks(now: now, position: position)
    }

    /// The open take ended at `host` (a stopped take's end lies 300 ms ahead): its mark closes once that has come.
    public mutating func takeEnded(at host: UInt64, now: UInt64, position: (UInt64) -> Int) -> [MeetingMark] {
        guard !isStopped, var take = open else { return [] }
        open = nil
        take.end = max(take.start, min(host, now &+ Self.futureLimitNanos))
        ended.append(take)
        return closeEnded(now: now, cut: false, position: position)
    }

    /// Every drain while recording, before the audio it drains is placed: takes whose end has come close, and takes
    /// that have started recording get their open mark.
    public mutating func tick(now: UInt64, position: (UInt64) -> Int) -> [MeetingMark] {
        guard !isStopped else { return [] }
        return closeEnded(now: now, cut: false, position: position) + openMarks(now: now, position: position)
    }

    /// The take still open `openTakeLimit` after its start ends there. `expired` tells whether one did.
    public mutating func expireOpenTake(now: UInt64, position: (UInt64) -> Int)
        -> (expired: Bool, marks: [MeetingMark]) {
        guard !isStopped, var take = open, now > take.start, now - take.start > openTakeLimit else {
            return (false, [])
        }
        open = nil
        take.end = take.start + openTakeLimit
        ended.append(take)
        return (true, closeEnded(now: now, cut: false, position: position))
    }

    // MARK: Pause and stop

    /// Paused at `now`: ended takes close here, and the open take's part closes here while the take carries on.
    public mutating func paused(at now: UInt64, position: (UInt64) -> Int) -> [MeetingMark] {
        guard !isStopped, !isPaused else { return [] }
        let marks = closeEnded(now: now, cut: true, position: position) + splitOpenTake(at: now, position: position)
        isPaused = true
        return marks
    }

    /// Resumed at `now`: an open take's mark goes out once it records again (the next `tick`).
    public mutating func resumed(at now: UInt64, position: (UInt64) -> Int) -> [MeetingMark] {
        guard !isStopped, isPaused else { return [] }
        isPaused = false
        return openMarks(now: now, position: position)
    }

    /// Stopped at `now`: every take and the mute close here. Later calls do nothing.
    public mutating func stopped(at now: UInt64, position: (UInt64) -> Int) -> [MeetingMark] {
        guard !isStopped else { return [] }
        var marks = closeEnded(now: now, cut: true, position: position)
        if let take = open {
            marks += close(take, at: now, position: position).marks
            open = nil
        }
        if let since = mutedSince {
            marks += closeMuted(from: since, to: position(now))
            mutedSince = nil
        }
        isStopped = true
        return marks
    }

    // MARK: Mute

    /// Muted at `now`: the Me file holds silence from here until `unmuted`.
    public mutating func muted(at now: UInt64, position: (UInt64) -> Int) {
        guard !isStopped, mutedSince == nil else { return }
        mutedSince = position(now)
    }

    public mutating func unmuted(at now: UInt64, position: (UInt64) -> Int) -> [MeetingMark] {
        guard let since = mutedSince else { return [] }
        mutedSince = nil
        return closeMuted(from: since, to: position(now))
    }

    // MARK: Frames

    /// Timeline samples whose Me frames are forced unvoiced: closed spans, and the ones still open (a take not yet
    /// closed, a mute not yet ended) from their start on.
    public func forcedRanges(position: (UInt64) -> Int) -> [Range<Int>] {
        var ranges = dictatedRanges + mutedRanges
        if let since = mutedSince { ranges.append(since..<Int.max) }
        for take in ended { ranges.append(Self.partStart(take, position: position)..<Int.max) }
        if let open { ranges.append(Self.partStart(open, position: position)..<Int.max) }
        return ranges
    }

    /// How far Me frames may leave: `limit`, or the start of the earliest take not yet closed, so a take's mark always
    /// goes out before any frame it covers.
    public func releaseLimit(_ limit: Int, position: (UInt64) -> Int) -> Int {
        var result = limit
        for take in ended { result = min(result, Self.partStart(take, position: position)) }
        if let open { result = min(result, Self.partStart(open, position: position)) }
        return result
    }

    /// Spans that end at or before `floor` no longer matter to any frame still to leave.
    public mutating func prune(below floor: Int) {
        dictatedRanges.removeAll { $0.upperBound <= floor }
        mutedRanges.removeAll { $0.upperBound <= floor }
    }

    // MARK: Internals

    /// The open mark of every take not yet closed that has started recording.
    private mutating func openMarks(now: UInt64, position: (UInt64) -> Int) -> [MeetingMark] {
        guard !isPaused, !isStopped else { return [] }
        let reached = position(now)
        var starts: [Int] = []
        for index in ended.indices {
            if let startMs = Self.open(&ended[index], reached: reached, position: position) { starts.append(startMs) }
        }
        if var take = open {
            if let startMs = Self.open(&take, reached: reached, position: position) { starts.append(startMs) }
            open = take
        }
        return starts.map { mark(.dictated, startMs: $0, endMs: nil) }
    }

    /// Marks the take's current part open when the timeline has passed its start; returns the mark's start.
    private static func open(_ take: inout Take, reached: Int, position: (UInt64) -> Int) -> Int? {
        guard take.openMs == nil else { return nil }
        let from = position(take.start)
        guard reached > from else { return nil }
        let startMs = MeetingTimeline.ms(fromSample: from)
        take.openMs = startMs
        take.firstMs = min(take.firstMs ?? startMs, startMs)
        return startMs
    }

    /// Closes the open take's part at `time` and carries the take on from there (a pause).
    private mutating func splitOpenTake(at time: UInt64, position: (UInt64) -> Int) -> [MeetingMark] {
        guard var take = open else { return [] }
        let closed = close(take, at: time, position: position)
        if let startMs = closed.startMs { take.firstMs = min(take.firstMs ?? startMs, startMs) }
        take.start = time
        take.openMs = nil
        open = take
        return closed.marks
    }

    private mutating func closeEnded(now: UInt64, cut: Bool, position: (UInt64) -> Int) -> [MeetingMark] {
        guard !ended.isEmpty else { return [] }
        var marks: [MeetingMark] = []
        var waiting: [Take] = []
        for take in ended {
            let end = take.end ?? now
            if end <= now {
                marks += close(take, at: end, position: position).marks
            } else if cut {
                marks += close(take, at: now, position: position).marks
            } else {
                waiting.append(take)
            }
        }
        ended = waiting
        return marks
    }

    /// The take's current part becomes a dictated span up to `end`: its open mark closes there, or, when none went
    /// out, one closed mark covers the part if it holds audio. Returns the marks and the start of the one closed.
    private mutating func close(_ take: Take, at end: UInt64, position: (UInt64) -> Int)
        -> (marks: [MeetingMark], startMs: Int?) {
        let from = Self.partStart(take, position: position)
        var to = max(from, position(end))
        // A mark that went out closes at least a millisecond after its start.
        if let openMs = take.openMs { to = max(to, MeetingTimeline.sample(fromMs: openMs) + 1) }
        guard to > from else { return ([], nil) }
        dictatedRanges.append(from..<to)
        dictatedSpans += 1
        let startMs = take.openMs ?? MeetingTimeline.ms(fromSample: from)
        return ([mark(.dictated, startMs: startMs, endMs: Self.endMs(to))], startMs)
    }

    private mutating func closeMuted(from since: Int, to end: Int) -> [MeetingMark] {
        guard end > since else { return [] }
        mutedRanges.append(since..<end)
        mutedSpans += 1
        return [mark(.micMuted, startMs: MeetingTimeline.ms(fromSample: since), endMs: Self.endMs(end))]
    }

    /// Where the take's current part starts on the timeline: its start placed now, or its open mark when earlier.
    private static func partStart(_ take: Take, position: (UInt64) -> Int) -> Int {
        let from = position(take.start)
        guard let openMs = take.openMs else { return from }
        return min(from, MeetingTimeline.sample(fromMs: openMs))
    }

    /// A span's end rounded up to a whole millisecond, so `MeetingMark.sampleRange` covers every sample.
    private static func endMs(_ sample: Int) -> Int {
        (sample + MeetingTimeline.samplesPerMs - 1) / MeetingTimeline.samplesPerMs
    }

    private func mark(_ kind: MeetingMarkKind, startMs: Int, endMs: Int?) -> MeetingMark {
        MeetingMark(meetingID: meetingID, kind: kind, track: .me, startMs: startMs, endMs: endMs)
    }
}
