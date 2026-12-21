import Foundation
import Synchronization
import Testing
@testable import UtterCore

// The Notetaker end to end for MeetingIntegrationTests: the real recorder path (aligner, track processor, chunker),
// the real transcriber, store and engines, with Groq the only thing stood in for. Speech is synthetic: square-wave
// tones whose amplitude names the line, so the stub Whisper knows what each upload holds and a test can tell if a
// dictated span ever left the Mac.

// MARK: - Audio

/// One stretch of synthetic speech on a track, in meeting time.
struct MeetingIntegrationSpan: Sendable {
    var track: Track
    var startMs: Int
    var endMs: Int
    var amplitude: Int16

    var startSample: Int { MeetingTimeline.sample(fromMs: startMs) }
    var endSample: Int { MeetingTimeline.sample(fromMs: endMs) }
}

/// A dictation take on the You track; `endMs` nil when a crash cut it off.
struct MeetingIntegrationTake: Sendable {
    var startMs: Int
    var endMs: Int?
}

enum MeetingIntegrationAudio {
    /// Half a period of the 200 Hz square wave, in samples.
    static let halfPeriod = 40

    /// The samples of `[from, to)` on the meeting timeline: silence, with each span's square wave where it falls.
    /// Every sample of a tone is plus or minus its amplitude, so FLAC keeps it exactly and the VAD hears speech.
    static func render(_ spans: [MeetingIntegrationSpan], from: Int, to: Int) -> [Int16] {
        var out = [Int16](repeating: 0, count: max(0, to - from))
        out.withUnsafeMutableBufferPointer { buffer in
            for span in spans where span.startSample < to && span.endSample > from {
                // Half a period at a time: each run of samples shares one value.
                var index = max(span.startSample, from)
                let end = min(span.endSample, to)
                while index < end {
                    let runEnd = min(end, (index / halfPeriod + 1) * halfPeriod)
                    let value = (index / halfPeriod) % 2 == 0 ? span.amplitude : -span.amplitude
                    UnsafeMutableBufferPointer(rebasing: buffer[(index - from)..<(runEnd - from)]).update(repeating: value)
                    index = runEnd
                }
            }
        }
        return out
    }

    /// A run of samples at one amplitude in an upload, in upload samples.
    struct Tone: Sendable, Equatable {
        var amplitude: Int16
        var start: Int
        var end: Int
    }

    /// The tones of an upload in order; silence (zeros) separates them.
    static func tones(in samples: [Int16]) -> [Tone] {
        var tones: [Tone] = []
        samples.withUnsafeBufferPointer { buffer in
            var current: Tone?
            for index in 0..<buffer.count {
                let sample = buffer[index]
                let magnitude = sample == .min ? Int16.max : abs(sample)
                if let open = current, open.amplitude == magnitude {
                    current?.end = index + 1
                    continue
                }
                if let open = current { tones.append(open) }
                current = magnitude == 0 ? nil : Tone(amplitude: magnitude, start: index, end: index + 1)
            }
            if let open = current { tones.append(open) }
        }
        return tones
    }

    /// The upload as samples, through a temporary file.
    static func decode(_ audio: EncodedAudio) throws -> [Int16] {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("utter-integration-\(UUID().uuidString).flac")
        defer { try? FileManager.default.removeItem(at: url) }
        try audio.data.write(to: url)
        return try AudioCodec.decode(contentsOf: url).samples
    }

    /// Appends samples to a track file as the recorder does (Int16 little endian, which every Mac is).
    static func append(_ samples: [Int16], to url: URL) throws {
        guard !samples.isEmpty else { return }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try samples.withUnsafeBytes { try handle.write(contentsOf: Data($0)) }
    }
}

// MARK: - Groq stand-ins

/// Whisper for the integration tests. It decodes each FLAC upload, finds its tones and answers verbose_json-like
/// segments (upload seconds) for the tones the script names; other tones (music) give no segment. An upload with a
/// failing tone gets a server error; one with a held tone waits for `release` (or for its task to be cancelled, as
/// a quit would). Every upload is kept.
final class MeetingIntegrationWhisper: TranscriptionService {
    struct Upload: Sendable {
        var model: WhisperModel
        var seconds: Double
        var tones: [Int16]
    }

    private struct State {
        var uploads: [Upload] = []
        var failing: Set<Int16> = []
        var held: Set<Int16> = []
        var parked: [UUID: CheckedContinuation<Void, Never>] = [:]
        var arrivals: [(amplitude: Int16, continuation: CheckedContinuation<Void, Never>)] = []
    }

    let script: [Int16: String]
    private let state = Mutex(State())

    init(script: [Int16: String]) {
        self.script = script
    }

    var uploads: [Upload] { state.withLock { $0.uploads } }

    /// Uploads that held the tone.
    func uploads(of amplitude: Int16) -> Int { uploads.filter { $0.tones.contains(amplitude) }.count }

    /// Every tone ever uploaded.
    var heard: Set<Int16> { Set(uploads.flatMap(\.tones)) }

    func fail(_ amplitudes: Set<Int16>) { state.withLock { $0.failing = amplitudes } }

    func hold(_ amplitude: Int16) { state.withLock { _ = $0.held.insert(amplitude) } }

    /// Lets every held upload answer.
    func release() {
        let parked = state.withLock { state in
            state.held.removeAll()
            defer { state.parked.removeAll() }
            return Array(state.parked.values)
        }
        for continuation in parked { continuation.resume() }
    }

    /// Returns once an upload holding the tone has come in.
    func arrival(of amplitude: Int16) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let seen = state.withLock { state -> Bool in
                guard !state.uploads.contains(where: { $0.tones.contains(amplitude) }) else { return true }
                state.arrivals.append((amplitude, continuation))
                return false
            }
            if seen { continuation.resume() }
        }
    }

    func transcribe(_ request: TranscriptionRequest) async throws -> TranscriptionResponse {
        let tones = MeetingIntegrationAudio.tones(in: try MeetingIntegrationAudio.decode(request.audio))
        let amplitudes = tones.map(\.amplitude)
        let (held, failing, arrived) = state.withLock { state in
            state.uploads.append(Upload(model: request.model, seconds: request.audio.duration, tones: amplitudes))
            let arrived = state.arrivals.filter { amplitudes.contains($0.amplitude) }.map(\.continuation)
            state.arrivals.removeAll { amplitudes.contains($0.amplitude) }
            return (amplitudes.contains(where: state.held.contains), amplitudes.contains(where: state.failing.contains),
                    arrived)
        }
        for continuation in arrived { continuation.resume() }
        if held { await park(amplitudes) }
        try Task.checkCancellation()
        if failing { throw GroqError.server(status: 500) }
        let segments = tones.compactMap { tone -> WhisperSegment? in
            guard let text = script[tone.amplitude] else { return nil }
            let rate = Double(MeetingTimeline.sampleRate)
            return WhisperSegment(start: Double(tone.start) / rate, end: Double(tone.end) / rate, text: " " + text)
        }
        return TranscriptionResponse(text: segments.map(\.text).joined(), model: request.model, latency: 0.2,
                                     rateLimit: nil, segments: segments)
    }

    private func park(_ amplitudes: [Int16]) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let parked = state.withLock { state -> Bool in
                    guard !Task.isCancelled, amplitudes.contains(where: state.held.contains) else { return false }
                    state.parked[id] = continuation
                    return true
                }
                if !parked { continuation.resume() }
            }
        } onCancel: {
            state.withLock { $0.parked.removeValue(forKey: id) }?.resume()
        }
    }
}

/// The meeting LLM calls for the integration tests: canned JSON read off the prompt each engine built. Summary
/// calls (part, group, summary, title) answer through `SummaryEngineFakeModel`; an enhancement gives every item an
/// addition citing its first excerpt line; an ask answers plainly. Keeps every call; a held kind of call ("summary")
/// waits for `release`.
final class MeetingIntegrationLLM: LLMScheduling {
    private struct State {
        var calls: [LLMCall] = []
        var held: Set<String> = []
        var parked: [CheckedContinuation<Void, Never>] = []
        var arrivals: [(kind: String, continuation: CheckedContinuation<Void, Never>)] = []
    }

    private let state = Mutex(State())

    var calls: [LLMCall] { state.withLock { $0.calls } }

    /// The kind of each call, from its key ("<meeting>/part/0" is "part").
    var kinds: [String] { calls.map(Self.kind) }

    func calls(_ kind: String) -> [LLMCall] { calls.filter { Self.kind($0) == kind } }

    func hold(_ kind: String) { state.withLock { _ = $0.held.insert(kind) } }

    func release() {
        let parked = state.withLock { state in
            state.held.removeAll()
            defer { state.parked.removeAll() }
            return state.parked
        }
        for continuation in parked { continuation.resume() }
    }

    /// Returns once a call of the kind has come in.
    func arrival(of kind: String) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let seen = state.withLock { state -> Bool in
                guard !state.calls.contains(where: { Self.kind($0) == kind }) else { return true }
                state.arrivals.append((kind, continuation))
                return false
            }
            if seen { continuation.resume() }
        }
    }

    func perform(_ call: LLMCall) async throws -> ChatResponse {
        let kind = Self.kind(call)
        let (held, arrived) = state.withLock { state in
            state.calls.append(call)
            let arrived = state.arrivals.filter { $0.kind == kind }.map(\.continuation)
            state.arrivals.removeAll { $0.kind == kind }
            return (state.held.contains(kind), arrived)
        }
        for continuation in arrived { continuation.resume() }
        if held {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let parked = state.withLock { state -> Bool in
                    guard state.held.contains(kind) else { return false }
                    state.parked.append(continuation)
                    return true
                }
                if !parked { continuation.resume() }
            }
        }
        return ChatResponse(text: Self.answer(call), finishReason: "stop",
                            usage: TokenUsage(promptTokens: call.estimatedInputTokens, completionTokens: 120),
                            latency: 0.2, model: call.request.model, rateLimit: nil)
    }

    static func kind(_ call: LLMCall) -> String {
        let parts = call.key.split(separator: "/")
        return parts.count > 1 ? String(parts[1]) : ""
    }

    static func answer(_ call: LLMCall) -> String {
        if SummaryEngineFakeModel.kind(call.request) != nil {
            return SummaryEngineFakeModel.answer(call.request, bullets: 4)
        }
        switch kind(call) {
        case "enhance": return enhancement(call)
        default: return #"{"answer": "The excerpts cover it.", "citations": [], "enough": true}"#
        }
    }

    /// The item IDs of an enhancement call, in the order of its items block.
    static func itemIDs(_ call: LLMCall) -> [String] {
        let user = call.request.user
        guard let start = user.range(of: "<items>\n"), let end = user.range(of: "\n</items>") else { return [] }
        return user[start.upperBound..<end.lowerBound].split(separator: "\n").compactMap { row in
            row.split(separator: " ").first.map(String.init)
        }
    }

    /// An addition for every item, citing the first line of its excerpts.
    private static func enhancement(_ call: LLMCall) -> String {
        let rows = call.request.user.components(separatedBy: "\n")
        let entries = itemIDs(call).map { id -> String in
            let header = rows.firstIndex { row in
                row.hasPrefix("For ") && row.dropFirst(4).dropLast().components(separatedBy: ", ").contains(id)
            }
            let first = header.flatMap { rows.indices.contains($0 + 1) ? rows[$0 + 1] : nil } ?? ""
            let stamp = first.hasPrefix("[") ? String(first.dropFirst().prefix { $0 != "]" }) : "0:00"
            return #"{"id": "\#(id)", "addition": "The transcript backs this line.", "cites": ["\#(stamp)"]}"#
        }
        return #"{"items": [\#(entries.joined(separator: ", "))]}"#
    }
}

// MARK: - Events

/// The transcriber's events as they arrive, with waits on them.
actor MeetingIntegrationEvents {
    private(set) var all: [MeetingTranscriptEvent] = []
    private var waiters: [(id: Int, test: @Sendable ([MeetingTranscriptEvent]) -> Bool,
                           continuation: CheckedContinuation<Void, Never>)] = []
    private var nextWaiter = 0

    func append(_ event: MeetingTranscriptEvent) {
        all.append(event)
        let ready = waiters.filter { $0.test(all) }
        waiters.removeAll { waiter in ready.contains { $0.id == waiter.id } }
        for waiter in ready { waiter.continuation.resume() }
    }

    func wait(until test: @escaping @Sendable ([MeetingTranscriptEvent]) -> Bool) async {
        guard !test(all) else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            nextWaiter += 1
            waiters.append((nextWaiter, test, continuation))
        }
    }

    var count: Int { all.count }

    /// Returns once more than `count` events have come.
    func more(than count: Int) async {
        await wait { $0.count > count }
    }

    /// The meeting's latest event that follows its lines is `caughtUp`: nothing was saved or failed since.
    func caughtUp(_ id: MeetingID) -> Bool {
        for event in all.reversed() {
            switch event {
            case .caughtUp(id): return true
            case .saved(id, _), .hidden(id, _, _), .gap(id, _): return false
            default: continue
            }
        }
        return false
    }

    func gaps(_ id: MeetingID) -> [ChunkID] {
        all.compactMap { event -> ChunkID? in
            guard case .gap(id, let chunk) = event else { return nil }
            return chunk
        }
    }

    func savedLines(_ id: MeetingID) -> [TranscriptSegment] {
        all.flatMap { event -> [TranscriptSegment] in
            guard case .saved(id, let lines) = event else { return [] }
            return lines
        }
    }

    func caughtUpCount(_ id: MeetingID) -> Int { all.filter { $0 == .caughtUp(id) }.count }
}

// MARK: - Rig

/// A temporary meetings folder with the real `MeetingStore`, a manual clock, a quota tracker and the stand-ins for
/// Groq. `start` runs a transcriber's loop and collects its events until `stop`.
final class MeetingIntegrationRig: Sendable {
    let files: MeetingFiles
    let clock: ManualMeetingClock
    let store: MeetingStore
    let quota: QuotaTracker
    let whisper: MeetingIntegrationWhisper
    let llm = MeetingIntegrationLLM()
    let events = MeetingIntegrationEvents()
    private let running = Mutex<[Task<Void, Never>]>([])

    init(script: [Int16: String], quota: QuotaTracker = QuotaTracker()) throws {
        files = MeetingSamples.temporaryFiles()
        clock = ManualMeetingClock(start: MeetingSamples.start)
        store = try MeetingStore(files: files, clock: clock)
        self.quota = quota
        whisper = MeetingIntegrationWhisper(script: script)
    }

    /// A rig for `body`, cleaned up after it whether it throws or not.
    static func run(script: [Int16: String], quota: QuotaTracker = QuotaTracker(),
                    _ body: (MeetingIntegrationRig) async throws -> Void) async throws {
        let rig = try MeetingIntegrationRig(script: script, quota: quota)
        do {
            try await body(rig)
        } catch {
            await rig.cleanUp()
            throw error
        }
        await rig.cleanUp()
    }

    func transcriber(_ options: MeetingTranscriberOptions = .init()) -> MeetingTranscriber {
        MeetingTranscriber(store: store, whisper: whisper, quota: quota, reader: MeetingPCMReader(files: files),
                           clock: clock, options: options)
    }

    /// Runs the transcriber's loop and copies its events into `events`.
    func start(_ transcriber: MeetingTranscriber) {
        let events = events
        let pump = Task { for await event in transcriber.events { await events.append(event) } }
        let loop = Task { await transcriber.run() }
        running.withLock { $0 += [pump, loop] }
    }

    /// Cancels every loop and waits until they stopped; held uploads are cancelled with them.
    func stop() async {
        let tasks = running.withLock { tasks in
            defer { tasks.removeAll() }
            return tasks
        }
        for task in tasks { task.cancel() }
        for task in tasks { await task.value }
    }

    func cleanUp() async {
        whisper.release()
        llm.release()
        await stop()
        try? FileManager.default.removeItem(at: files.base)
    }

    /// A new meeting row, recording, started at the clock's time, with its folder and empty track files.
    func newMeeting(_ title: String = "Garden committee", startedAt: Date? = nil) async throws -> MeetingID {
        let meeting = MeetingRecord(title: title, startedAt: startedAt ?? clock.now(), state: .recording, source: .menu)
        try await store.insertMeeting(meeting)
        try files.ensureFolder(meeting.id)
        for track in Track.allCases { try files.createProtectedFile(files.pcm(meeting.id, track)) }
        return meeting.id
    }

    /// Returns once every chunk of the meeting is settled and the loop has reported the meeting caught up since its
    /// last lines. The transcriber writes a chunk's status before the event that follows it, so between two checks
    /// it waits for the next event. No clock and no wall-time bound: the suite's time limit is what catches a hang.
    func drain(_ id: MeetingID) async throws {
        while true {
            let seen = await events.count
            let chunks = try await store.chunks(meetingID: id)
            if chunks.isEmpty { return }
            if chunks.allSatisfy(\.status.isSettled), await events.caughtUp(id) { return }
            await events.more(than: seen)
        }
    }

    /// Yields until `condition` holds (same rule as `drain`).
    func until(_ condition: () async throws -> Bool) async rethrows {
        while try await !condition() { await Task.yield() }
    }

    /// The meeting's visible lines by start time.
    func lines(_ id: MeetingID) async throws -> [TranscriptSegment] {
        try await store.segments(meetingID: id, includeHidden: false)
    }
}

// MARK: - Recorder

/// What `MeetingRecorder` does with captured audio, for a synthetic meeting: each track's buffers placed on the
/// timeline by `TrackAligner` (Them's first buffer comes late, as a tap starts after the mic), appended to the track
/// file, then through `MeetingTrackProcessor` (frames of dictated spans forced unvoiced) into the track's
/// `MeetingChunker`, whose closed chunks go to the transcriber. A take's dictated mark is saved open when the take
/// starts and closed when it ends, and your frames from its start wait until then, as the recorder holds them; the
/// recorded time goes on the meeting row. Pause and stop flush both chunkers; the stop closes a take still open.
/// Takes here never span a pause (the recorder would close the take at the pause and open it again at the resume).
struct MeetingIntegrationRecorder {
    let rig: MeetingIntegrationRig
    let meetingID: MeetingID
    let transcriber: MeetingTranscriber
    let spans: [MeetingIntegrationSpan]
    let takes: [MeetingIntegrationTake]
    /// Them's first buffer arrives this late; the aligner pads the gap with silence.
    var themStartMs = 500
    /// Audio per step; whole 20 ms frames, so the processor never holds a partial frame across a pause.
    var stepMs = 500
    /// Wait for the transcriber after each queued chunk, like a fast network (off when a chunk is held or fails).
    var settleEachChunk = true
    /// Runs after each settled chunk: the app's reaction to new lines (`SummaryEngine.transcriptAdvanced`).
    var afterLines: (@Sendable () async -> Void)?

    private(set) var positionMs = 0
    /// Every chunk queued, in order.
    private(set) var queued: [ChunkJob] = []
    private var aligner = TrackAligner()
    private var processors: [Track: MeetingTrackProcessor] = [.me: .init(track: .me), .them: .init(track: .them)]
    private var chunkers: [Track: MeetingChunker]
    private var written: [Track: Int] = [.me: 0, .them: 0]
    private var opened: Set<Int> = []
    private var closed: Set<Int> = []
    /// Your frames from the start of an open take, not yet given to the chunker.
    private var heldMe: [VADFrame] = []
    private var heldMeStart = 0
    private var pausedNanos: UInt64 = 0

    private static let hostStart: UInt64 = 9_000_000_000_000
    /// A take a crash cut off runs on in the file until the recording stops.
    private static let openTakeEndMs = 1_000_000_000

    init(rig: MeetingIntegrationRig, meetingID: MeetingID, transcriber: MeetingTranscriber,
         spans: [MeetingIntegrationSpan], takes: [MeetingIntegrationTake] = []) {
        self.rig = rig
        self.meetingID = meetingID
        self.transcriber = transcriber
        // The mic keeps recording through a take: its speech is in the file and only the mark keeps it back.
        self.spans = spans + takes.map { take in
            MeetingIntegrationSpan(track: .me, startMs: take.startMs, endMs: take.endMs ?? Self.openTakeEndMs,
                                   amplitude: MeetingIntegrationScript.dictated)
        }
        self.takes = takes
        chunkers = [.me: MeetingChunker(meetingID: meetingID, track: .me),
                    .them: MeetingChunker(meetingID: meetingID, track: .them)]
    }

    /// Records up to `endMs` of meeting time.
    mutating func record(until endMs: Int) async throws {
        while positionMs < endMs {
            let to = min(endMs, positionMs + stepMs)
            for (index, take) in takes.enumerated() where take.startMs < to && !opened.contains(index) {
                try await rig.store.addMark(MeetingMark(meetingID: meetingID, kind: .dictated, track: .me,
                                                        startMs: take.startMs))
                opened.insert(index)
            }
            for track in [Track.me, .them] where track == .me || to > themStartMs {
                let from = track == .them ? max(positionMs, themStartMs) : positionMs
                let samples = MeetingIntegrationAudio.render(spans.filter { $0.track == track },
                                                             from: MeetingTimeline.sample(fromMs: from),
                                                             to: MeetingTimeline.sample(fromMs: to))
                try await write(aligner.place(samples, track: track, hostNanos: host(from)), track: track, until: to)
            }
            for (index, take) in takes.enumerated() where !closed.contains(index) {
                guard opened.contains(index), let end = take.endMs, end <= to else { continue }
                try await rig.store.addMark(MeetingMark(meetingID: meetingID, kind: .dictated, track: .me,
                                                        startMs: take.startMs, endMs: end))
                closed.insert(index)
            }
            try await releaseMe()
            positionMs = to
            _ = try await rig.store.modifyMeeting(meetingID) { $0.recordedMs = to }
        }
    }

    /// Pause, then resume `ms` of wall time later: both chunkers flush, the timeline does not move. The pause is a
    /// point mark, as the recorder saves it.
    mutating func pause(forMs ms: Int) async throws {
        aligner.pause(hostNanos: host(positionMs))
        try await rig.store.addMark(MeetingMark(meetingID: meetingID, kind: .paused, startMs: positionMs,
                                                endMs: positionMs))
        try await flush()
        pausedNanos += UInt64(ms) * 1_000_000
        aligner.resume(hostNanos: host(positionMs))
    }

    /// Stop: a take still open closes here, both tracks padded to the stop time, both chunkers flushed, the meeting
    /// row transcribing.
    mutating func stop() async throws {
        for (index, take) in takes.enumerated() where opened.contains(index) && !closed.contains(index) {
            try await rig.store.addMark(MeetingMark(meetingID: meetingID, kind: .dictated, track: .me,
                                                    startMs: take.startMs, endMs: positionMs))
            closed.insert(index)
        }
        let padding = aligner.finish(hostNanos: host(positionMs))
        for track in [Track.me, .them] { try await write(padding[track] ?? [], track: track, until: positionMs) }
        try await releaseMe()
        try await flush()
        let recorded = positionMs
        _ = try await rig.store.modifyMeeting(meetingID) {
            $0.state = .transcribing
            $0.recordedMs = recorded
            $0.endedAt = $0.startedAt.addingTimeInterval(Double(recorded) / 1_000)
        }
    }

    private func host(_ ms: Int) -> UInt64 { Self.hostStart + pausedNanos + UInt64(ms) * 1_000_000 }

    /// The recorder's forced-unvoiced ranges: each take from its start, to its end once that is known.
    private func dictated(until ms: Int) -> [Range<Int>] {
        takes.enumerated().filter { opened.contains($0.offset) }.map { _, take in
            let start = MeetingTimeline.sample(fromMs: take.startMs)
            guard let end = take.endMs, end <= ms else { return start..<Int.max }
            return start..<MeetingTimeline.sample(fromMs: end)
        }
    }

    private mutating func write(_ samples: [Int16], track: Track, until ms: Int) async throws {
        guard !samples.isEmpty, let start = written[track] else { return }
        try MeetingIntegrationAudio.append(samples, to: rig.files.pcm(meetingID, track))
        written[track] = start + samples.count
        let unvoiced = track == .me ? dictated(until: ms) : []
        guard let batch = processors[track]?.process(samples, startSample: start, unvoiced: unvoiced).batch,
              !batch.frames.isEmpty else { return }
        guard track == .me else {
            try await enqueue(chunkers[track]?.append(batch) ?? [])
            return
        }
        if heldMe.isEmpty { heldMeStart = batch.startSample }
        heldMe += batch.frames
        try await releaseMe()
    }

    /// Gives your chunker the held frames before the earliest open take (all of them when none is open).
    private mutating func releaseMe() async throws {
        let size = VoiceActivityDetector.frameSamples
        let open = takes.indices.filter { opened.contains($0) && !closed.contains($0) }.map { takes[$0].startMs }.min()
        let count = open.map { max(0, min(heldMe.count, (MeetingTimeline.sample(fromMs: $0) - heldMeStart) / size)) }
            ?? heldMe.count
        guard count > 0 else { return }
        let batch = TrackVADBatch(track: .me, startSample: heldMeStart, frames: Array(heldMe.prefix(count)))
        heldMe.removeFirst(count)
        heldMeStart = batch.endSample
        try await enqueue(chunkers[.me]?.append(batch) ?? [])
    }

    private mutating func flush() async throws {
        try await enqueue([Track.me, .them].compactMap { chunkers[$0]?.flush() })
    }

    private mutating func enqueue(_ jobs: [ChunkJob]) async throws {
        guard !jobs.isEmpty else { return }
        try await transcriber.enqueue(jobs)
        queued += jobs
        guard settleEachChunk else { return }
        try await rig.drain(meetingID)
        await afterLines?()
    }
}

// MARK: - Script

/// A synthetic meeting's lines: each gets its own amplitude, so its tone tells the stub Whisper what was said.
struct MeetingIntegrationScript {
    struct Line {
        var track: Track
        var startMs: Int
        var endMs: Int
        var text: String?
        var amplitude: Int16
    }

    private(set) var lines: [Line] = []
    private var nextAmplitude: Int16 = 3_000

    /// Speech of `text` (nil: sound Whisper finds no words in, such as hold music).
    @discardableResult
    mutating func say(_ track: Track, _ startMs: Int, _ endMs: Int, _ text: String?) -> Int16 {
        let amplitude = nextAmplitude
        nextAmplitude += 50
        lines.append(Line(track: track, startMs: startMs, endMs: endMs, text: text, amplitude: amplitude))
        return amplitude
    }

    var spans: [MeetingIntegrationSpan] {
        lines.map { MeetingIntegrationSpan(track: $0.track, startMs: $0.startMs, endMs: $0.endMs, amplitude: $0.amplitude) }
    }

    var whisperScript: [Int16: String] {
        Dictionary(lines.compactMap { line in line.text.map { (line.amplitude, $0) } }, uniquingKeysWith: { a, _ in a })
    }

    func line(_ amplitude: Int16) -> Line? { lines.first { $0.amplitude == amplitude } }

    /// The amplitude of dictated speech: it must never be uploaded.
    static let dictated: Int16 = 12_000
}
