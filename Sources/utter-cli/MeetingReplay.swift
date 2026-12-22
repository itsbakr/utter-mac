import Foundation
import Synchronization
import UtterCore

// `yapnip-cli meeting replay`: two aligned tracks through the Notetaker's pipeline as a recording feeds it.
// MeetingCliReplayPlan runs the meeting VAD and MeetingChunker over the files in the recorder's 100 ms batches;
// a MeetingStore in a private temporary folder holds the meeting, both tracks' PCM and the chunk queue;
// MeetingTranscriber routes each chunk through WhisperBudget and sends it through MeetingCallGate; the transcript
// is assembled as the meeting window shows it (TranscriptAssembler), and with --summarize SummaryEngine writes the
// summary through LLMScheduler once every chunk is settled. --realtime queues each chunk when the recorder would
// have closed it and times every line from the end of its speech. --answers keeps Whisper's answer for each chunk.

func meetingReplay(_ options: MeetingCliReplayOptions) async throws {
    let me = try readTrack(options.me)
    let them = try readTrack(options.them)
    let turns = try options.expect.map(readTurns)
    for (flag, path) in [("--save", options.save), ("--answers", options.answers)] {
        guard let path else { continue }
        let folder = URL(fileURLWithPath: path).deletingLastPathComponent()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw Failure(code: 2, message: "\(flag): no folder \(folder.path)")
        }
    }
    let meetingID = MeetingID()
    let tracks = [Track.me: me, .them: them]
    let plan = MeetingCliReplayPlan(meetingID: meetingID, tracks: tracks)
    let audio = [(Track.me, options.me, me), (.them, options.them, them)].map { track, path, pcm in
        MeetingCliReplayReport.Audio(track: track, file: URL(fileURLWithPath: path).lastPathComponent,
                                     seconds: pcm.duration, voicedSeconds: Double(plan.voicedMs[track] ?? 0) / 1_000)
    }
    var report = MeetingCliReplayReport(realtime: options.realtime, audio: audio, durationMs: plan.durationMs,
                                        maxCalls: options.maxCalls, summarize: options.summarize,
                                        chunks: plan.chunks.map { .init($0.job, readyMs: $0.readyMs) })
    let out = MeetingOutput(json: options.json)
    out.progress(report.header)
    guard report.plannedCalls <= options.maxCalls else {
        throw Failure(code: 2, message: "this replay needs \(report.plannedCalls) calls if nothing fails, more than "
            + "--max-calls \(options.maxCalls)")
    }
    let key = try requireKey()
    var answers: [MeetingCliAnswers.Answer] = []

    try await withMeetingScratch { folder in
        let files = MeetingFiles(base: folder)
        let store = try MeetingStore(files: files)
        try await store.insertMeeting(MeetingRecord(id: meetingID, title: "Replay", startedAt: Date(), source: .menu))
        try files.ensureFolder(meetingID)
        for (track, pcm) in tracks {
            try AppPaths.writeProtected(pcm.samples.map(\.littleEndian).withUnsafeBytes { Data($0) },
                                        to: files.pcm(meetingID, track))
        }

        let promptNames = try MeetingCliPrompts(directory: nil).names
        let gate = MeetingCallGate(client: GroqClient(apiKey: { key }), maxCalls: options.maxCalls,
                                   promptNames: promptNames) { out.progress($0) }
        let quota = QuotaTracker()
        let log = AnswerLog(gate: gate, chunks: plan.chunks.map(\.job))
        let transcriber = MeetingTranscriber(store: store, whisper: log, quota: quota,
                                             reader: MeetingPCMReader(files: files), options: MeetingTranscriberOptions())
        let engine = options.summarize
            ? SummaryEngine(store: store, scheduler: LLMScheduler(chat: gate, quota: quota, jobs: store)) : nil
        let saved = SavedTimes()
        let (advances, advance) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let begin = ContinuousClock.now

        let listener = Task {
            for await event in transcriber.events {
                switch event {
                case .saved(_, let lines):
                    saved.record(lines.compactMap(\.id), atMs: Int(elapsedMs(since: begin)))
                    advance.yield()
                case .gap:
                    out.progress("gap      a chunk failed five times; the transcript shows a gap line")
                case .waiting(let reason, let until) where gate.stopReason == nil:
                    out.progress("waiting  " + describe(reason)
                        + (until.map { " until \($0.formatted(date: .omitted, time: .standard))" } ?? ""))
                case .resumed where gate.stopReason == nil:
                    out.progress("resumed")
                default:
                    break
                }
            }
        }
        // As in the app, finished parts of a long meeting are summarized while the transcript grows.
        let mapper = Task {
            guard let engine else { return }
            for await _ in advances { await engine.transcriptAdvanced(meetingID) }
        }
        let runner = Task { await transcriber.run() }
        defer {
            runner.cancel()
            listener.cancel()
            mapper.cancel()
        }

        if options.realtime {
            for planned in plan.chunks where gate.stopReason == nil {
                try await Task.sleep(until: begin + .milliseconds(planned.readyMs), clock: .continuous)
                try await transcriber.enqueue([planned.job])
            }
            if gate.stopReason == nil {
                try await Task.sleep(until: begin + .milliseconds(plan.durationMs), clock: .continuous)
            }
        } else {
            try await transcriber.enqueue(plan.chunks.map(\.job))
        }
        let recordedMs = plan.durationMs
        _ = try await store.modifyMeeting(meetingID) { meeting in
            meeting.state = .transcribing
            meeting.recordedMs = recordedMs
            meeting.endedAt = Date()
        }

        // Until every chunk is settled, or the gate stopped the run and its last call came back.
        while try await transcriber.backlog(meetingID: meetingID).chunks > 0 {
            if gate.stopReason != nil, gate.inFlight == 0 { break }
            try await Task.sleep(for: .milliseconds(200))
        }
        let complete = try await transcriber.backlog(meetingID: meetingID).chunks == 0
        if complete { report.transcriptSeconds = elapsedMs(since: begin) / 1_000 }
        // Lines are saved before their event is sent: wait for the events (a stopped run: for the last save).
        for _ in 0..<30 {
            let ids = try await store.segments(meetingID: meetingID, includeHidden: true).compactMap(\.id)
            let sending = try await store.chunks(meetingID: meetingID).contains { $0.status == .sending }
            if !sending, saved.covers(ids) { break }
            try await Task.sleep(for: .milliseconds(100))
        }

        if let engine {
            advance.finish()
            await mapper.value
            if !complete {
                report.summaryError = "the transcript is not complete"
            } else {
                let waits = Task { await reportWaits(engine, out) }
                let start = ContinuousClock.now
                do {
                    let doc = try await engine.finish(meetingID)
                    report.summary = try await savedSummary(doc, store: store, meetingID: meetingID, since: start)
                } catch {
                    report.summaryError = gate.stopReason ?? describeSummaryError(error)
                }
                waits.cancel()
            }
        }
        runner.cancel()
        await runner.value

        let chunks = try await store.chunks(meetingID: meetingID)
        let segments = try await store.segments(meetingID: meetingID, includeHidden: true)
        let stored = Dictionary(chunks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let counts = Dictionary(grouping: segments, by: \.chunkID).mapValues(\.count)
        report.chunks = plan.chunks.map { planned in
            .init(stored[planned.job.id] ?? planned.job, readyMs: planned.readyMs, lines: counts[planned.job.id] ?? 0)
        }
        let items = TranscriptAssembler.items(segments: segments, marks: try await store.marks(meetingID: meetingID),
                                              chunks: chunks, showHidden: true)
        report.lines = MeetingCliReplayReport.lines(items, savedAtMs: options.realtime ? saved.all : [:])
        report.segments = segments
        report.turnCheck = turns.map { MeetingCliTurnCheck.check($0.turns, segments: segments) }
        report.calls = gate.calls
        report.stopped = complete ? nil : gate.stopReason ?? "the transcript did not finish"
        answers = log.answers
    }

    if let save = options.save {
        do {
            try AppPaths.writeProtected(try MeetingCliTranscriptFile.data(report.segments),
                                        to: URL(fileURLWithPath: save))
        } catch {
            throw Failure(code: 2, message: "cannot write \(save)")
        }
    }
    if let path = options.answers {
        do {
            try AppPaths.writeProtected(try MeetingCliAnswers(answers: answers).data(), to: URL(fileURLWithPath: path))
        } catch {
            throw Failure(code: 2, message: "cannot write \(path)")
        }
    }
    out.result(options.json ? String(decoding: try report.json(), as: UTF8.self) : report.body)
    if let stopped = report.stopped { throw Failure(code: 4, message: "stopped: \(stopped)") }
    if options.summarize, let error = report.summaryError { throw Failure(code: 4, message: "no summary: \(error)") }
}

/// Sends each Whisper call through the gate and keeps Groq's answer with the chunk it was for, for --answers.
private final class AnswerLog: TranscriptionService, Sendable {
    private let gate: MeetingCallGate
    private let chunks: [ChunkJob]
    private let kept = Mutex<[MeetingCliAnswers.Answer]>([])

    init(gate: MeetingCallGate, chunks: [ChunkJob]) {
        self.gate = gate
        self.chunks = chunks
    }

    var answers: [MeetingCliAnswers.Answer] { kept.withLock { $0 } }

    func transcribe(_ request: TranscriptionRequest) async throws -> TranscriptionResponse {
        let response = try await gate.transcribe(request)
        let chunks = chunks
        kept.withLock { answers in
            guard let chunk = MeetingCliAnswers.chunk(for: request, in: chunks, answered: answers) else { return }
            answers.append(MeetingCliAnswers.Answer(chunk, response: response))
        }
        return response
    }
}

/// When each line was saved, in milliseconds on the replay's clock, by row ID.
private final class SavedTimes: Sendable {
    private let times = Mutex<[Int64: Int]>([:])

    func record(_ ids: [Int64], atMs ms: Int) {
        times.withLock { times in
            for id in ids where times[id] == nil { times[id] = ms }
        }
    }

    func covers(_ ids: [Int64]) -> Bool { times.withLock { times in ids.allSatisfy { times[$0] != nil } } }

    var all: [Int64: Int] { times.withLock { $0 } }
}

private func describe(_ reason: MeetingWaitReason) -> String {
    switch reason {
    case .hourlyLimit: "for Whisper's hourly budget"
    case .dailyLimit: "for Whisper's daily budget"
    case .offline: "for the network"
    case .keyProblem: "for a working key"
    }
}

private func readTrack(_ path: String) throws -> PCMAudio {
    do {
        return try AudioCodec.decode(contentsOf: URL(fileURLWithPath: path))
    } catch {
        throw Failure(code: 2, message: "cannot read \(path)")
    }
}

private func readTurns(_ path: String) throws -> MeetingCliTurns {
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
        throw Failure(code: 2, message: "cannot read \(path)")
    }
    do {
        return try MeetingCliTurns.read(data)
    } catch {
        throw Failure(code: 2, message: "\(path): \(error.message)")
    }
}
