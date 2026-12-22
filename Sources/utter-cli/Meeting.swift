import Foundation
import Synchronization
import UtterCore

// `yapnip-cli meeting` (SPEC 11.3, 14): replays two recorded tracks through the Notetaker's pipeline
// (MeetingReplay.swift), prints NOTETAKER.md 3.3's budget tables offline, and summarizes a saved transcript.
// Every Groq call goes through `MeetingCallGate`, which prints it and stops the run at --max-calls, a 429, a lost
// network or a key problem. Meetings never call the dictation cleanup model. The store and the audio copies live in
// a private temporary folder that is deleted when the command ends, also on Ctrl-C.

func meeting(_ arguments: [String]) async throws {
    let command: MeetingCliCommand
    do {
        command = try MeetingCliCommand.parse(arguments)
    } catch {
        throw Failure(code: 2, message: error.message)
    }
    switch command {
    case .budget(let options): print(MeetingCliBudget(options).report)
    case .replay(let options): try await meetingReplay(options)
    case .summarize(let options): try await meetingSummarize(options)
    }
}

// MARK: - summarize

func meetingSummarize(_ options: MeetingCliSummarizeOptions) async throws {
    let data: Data
    do {
        data = try Data(contentsOf: URL(fileURLWithPath: options.transcript))
    } catch {
        throw Failure(code: 2, message: "cannot read \(options.transcript)")
    }
    let meetingID = MeetingID()
    let chunkIDs = [Track.me: ChunkID(), .them: ChunkID()]
    let segments: [TranscriptSegment]
    do {
        segments = try MeetingCliTranscriptFile.segments(from: data, meetingID: meetingID, chunkIDs: chunkIDs)
    } catch {
        throw Failure(code: 2, message: "\(options.transcript): \(error.message)")
    }
    guard segments.contains(where: { $0.hidden == nil }) else {
        throw Failure(code: 2, message: "\(options.transcript) has no visible lines to summarize")
    }
    let prompts = try MeetingCliPrompts(directory: options.prompts)
    let endMs = segments.map(\.endMs).max() ?? 0
    let needed = MeetingCliReplayReport.summaryCalls(durationMs: endMs)
    guard needed <= options.maxCalls else {
        throw Failure(code: 2, message: "this summary needs \(needed) calls if nothing fails, more than --max-calls "
            + "\(options.maxCalls)")
    }
    let key = try requireKey()
    let out = MeetingOutput(json: options.json)
    var report = MeetingCliSummaryReport(file: URL(fileURLWithPath: options.transcript).lastPathComponent,
                                         segments: segments, prompts: prompts.replaced, maxCalls: options.maxCalls)
    out.progress(report.header)

    try await withMeetingScratch { folder in
        let store = try MeetingStore(files: MeetingFiles(base: folder))
        try await store.insertMeeting(MeetingRecord(id: meetingID, title: "Meeting", startedAt: Date(), endedAt: Date(),
                                                    recordedMs: endMs, state: .transcribing, source: .menu))
        for track in Track.allCases {
            let lines = segments.filter { $0.track == track }
            guard let chunkID = chunkIDs[track], let first = lines.first else { continue }
            let start = MeetingTimeline.sample(fromMs: first.startMs)
            let end = max(start, MeetingTimeline.sample(fromMs: lines.map(\.endMs).max() ?? first.startMs))
            var chunk = ChunkJob(id: chunkID, meetingID: meetingID, track: track, startSample: start, endSample: end,
                                 trimMap: .whole(start: start, count: end - start),
                                 voicedMs: MeetingTimeline.ms(fromSample: end - start))
            try await store.insertChunk(chunk)
            chunk.status = .done
            chunk.engine = .groq
            _ = try await store.completeChunk(chunk, segments: lines)
        }

        let gate = MeetingCallGate(client: GroqClient(apiKey: { key }), maxCalls: options.maxCalls,
                                   promptNames: prompts.names) { out.progress($0) }
        let scheduler = LLMScheduler(chat: gate, quota: QuotaTracker(), jobs: store)
        let engine = SummaryEngine(store: store, scheduler: scheduler, prompts: prompts.load)
        let waits = Task { await reportWaits(engine, out) }
        defer { waits.cancel() }
        let start = ContinuousClock.now
        do {
            let doc = try await engine.finish(meetingID)
            report.summary = try await savedSummary(doc, store: store, meetingID: meetingID, since: start)
        } catch {
            report.error = gate.stopReason ?? describeSummaryError(error)
        }
        report.calls = gate.calls
    }

    out.result(options.json ? String(decoding: try report.json(), as: UTF8.self) : report.body)
    if let error = report.error { throw Failure(code: 4, message: "no summary: \(error)") }
}

// MARK: - Shared

/// Where the meeting commands write, unbuffered so progress shows as it happens: progress (calls, waits) to
/// stdout, or to stderr when stdout carries JSON, and the result to stdout.
struct MeetingOutput: Sendable {
    let json: Bool

    func progress(_ text: String) {
        (json ? FileHandle.standardError : FileHandle.standardOutput).write(Data((text + "\n").utf8))
    }

    func result(_ text: String) {
        FileHandle.standardOutput.write(Data((text + "\n").utf8))
    }
}

/// Runs `body` with a new private temporary folder (mode 0700) and deletes the folder when `body` ends, or when
/// Ctrl-C stops the command.
func withMeetingScratch(_ body: (URL) async throws -> Void) async throws {
    let folder = FileManager.default.temporaryDirectory
        .appending(path: "yapnip-meeting-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
    signal(SIGINT, SIG_IGN)
    let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
    interrupt.setEventHandler {
        try? FileManager.default.removeItem(at: folder)
        FileHandle.standardError.write(Data("interrupted\n".utf8))
        exit(130)
    }
    interrupt.resume()
    defer {
        interrupt.cancel()
        signal(SIGINT, SIG_DFL)
        try? FileManager.default.removeItem(at: folder)
    }
    try await body(folder)
}

/// The summary's prompts: the bundled ones, and with `--prompts DIR` the files found there in their place.
struct MeetingCliPrompts: Sendable {
    /// The prompts a summary sends.
    static let summaryNames = [MeetingPrompts.partSummary, MeetingPrompts.groupSummary, MeetingPrompts.finalSummary,
                               MeetingPrompts.title]

    /// A system prompt's text to its name, bundled and replacement texts alike, for the call lines.
    private(set) var names: [String: String] = [:]
    private var prompts: [String: MeetingPrompt] = [:]
    /// The names of the prompts read from `--prompts`.
    private(set) var replaced: [String] = []

    /// `directory` is laid out like `Resources/Prompts/meeting`, or like `Resources/Prompts` with a `meeting`
    /// folder. A missing folder, a blank file or a folder with none of the summary's prompts is a usage error.
    init(directory: String?) throws {
        var folder: URL?
        if let directory {
            let url = URL(fileURLWithPath: directory, isDirectory: true)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw Failure(code: 2, message: "no prompts folder at \(directory)")
            }
            let nested = url.appending(path: "meeting", directoryHint: .isDirectory)
            folder = FileManager.default.fileExists(atPath: nested.path) ? nested : url
        }
        for name in Self.summaryNames {
            let bundled: MeetingPrompt
            do {
                bundled = try MeetingPrompts.load(name)
            } catch {
                throw Failure(code: 4, message: "the bundled prompt \(name) is missing")
            }
            names[bundled.text] = name
            prompts[name] = bundled
            guard let folder, FileManager.default.fileExists(atPath: folder.appending(path: name + ".md").path) else {
                continue
            }
            let replacement: MeetingPrompt
            do {
                replacement = try MeetingPrompts.load(name, directory: folder)
            } catch {
                throw Failure(code: 2, message: "\(name).md in \(folder.path) is blank or unreadable")
            }
            names[replacement.text] = name
            prompts[name] = replacement
            replaced.append(name)
        }
        if let directory, replaced.isEmpty {
            throw Failure(code: 2, message: "no summary prompts in \(directory): expected one or more of "
                + Self.summaryNames.map { $0 + ".md" }.joined(separator: ", "))
        }
    }

    func load(_ name: String) throws -> MeetingPrompt {
        guard let prompt = prompts[name] else { return try MeetingPrompts.load(name) }
        return prompt
    }
}

/// Groq for the meeting commands. Prints every Whisper and chat call when it ends, refuses the call past
/// `--max-calls`, and stops all work at a 429, a lost network or a key problem: from then on every call fails as a
/// missing key, which the transcriber and the LLM scheduler both meet by stopping at once (no retry, no backoff, no
/// attempt counted), and `stopReason` says why. Only the meeting chat models go through.
final class MeetingCallGate: TranscriptionService, ChatService, Sendable {
    private struct State {
        var sent = 0
        var inFlight = 0
        var calls: [MeetingCliCall] = []
        var stop: String?
    }

    private enum Admission {
        case send
        case refuse(String?)
    }

    private let client: GroqClient
    private let maxCalls: Int
    private let promptNames: [String: String]
    private let report: @Sendable (String) -> Void
    private let state = Mutex(State())

    init(client: GroqClient, maxCalls: Int, promptNames: [String: String], report: @escaping @Sendable (String) -> Void) {
        self.client = client
        self.maxCalls = maxCalls
        self.promptNames = promptNames
        self.report = report
    }

    var calls: [MeetingCliCall] { state.withLock { $0.calls } }
    var stopReason: String? { state.withLock { $0.stop } }
    var inFlight: Int { state.withLock { $0.inFlight } }

    func transcribe(_ request: TranscriptionRequest) async throws -> TranscriptionResponse {
        let model = request.model.rawValue
        let audio = request.audio.duration
        try admit(model)
        let start = ContinuousClock.now
        do {
            let response = try await client.transcribe(request)
            finish(MeetingCliCall(service: .whisper, model: model, audioSeconds: audio,
                                  billedSeconds: WhisperBudget.billed(audio), status: "ok", ok: true,
                                  ms: Int(elapsedMs(since: start))))
            return response
        } catch {
            throw fail(error, MeetingCliCall(service: .whisper, model: model, audioSeconds: audio,
                                             status: MeetingCliCall.status(for: error), ok: false,
                                             ms: Int(elapsedMs(since: start))))
        }
    }

    func complete(_ request: ChatRequest) async throws -> ChatResponse {
        guard GroqEndpoint.meetingChatModels.contains(request.model) else {
            halt("refused  \(request.model): meetings use gpt-oss only")
            throw GroqError.missingKey
        }
        let prompt = promptNames[request.system]
        let json = request.responseFormat != nil
        try admit(request.model)
        let start = ContinuousClock.now
        do {
            let response = try await client.complete(request)
            finish(MeetingCliCall(service: .chat, model: request.model, prompt: prompt, json: json,
                                  promptTokens: response.usage?.promptTokens,
                                  completionTokens: response.usage?.completionTokens,
                                  status: response.finishReason == "length" ? "ok, cut off" : "ok", ok: true,
                                  ms: Int(elapsedMs(since: start))))
            return response
        } catch {
            throw fail(error, MeetingCliCall(service: .chat, model: request.model, prompt: prompt, json: json,
                                             status: MeetingCliCall.status(for: error), ok: false,
                                             ms: Int(elapsedMs(since: start))))
        }
    }

    /// Counts the call, or refuses it once the run has stopped or reached `--max-calls`.
    private func admit(_ model: String) throws {
        let maxCalls = maxCalls
        let admission: Admission = state.withLock { state in
            if state.stop != nil { return .refuse(nil) }
            guard state.sent < maxCalls else {
                state.stop = "--max-calls \(maxCalls) reached"
                return .refuse("refused  \(model): --max-calls \(maxCalls) reached, nothing more is sent")
            }
            state.sent += 1
            state.inFlight += 1
            return .send
        }
        guard case .refuse(let line) = admission else { return }
        if let line { report(line) }
        throw GroqError.missingKey
    }

    private func finish(_ call: MeetingCliCall) {
        state.withLock { state in
            state.inFlight -= 1
            state.calls.append(call)
        }
        report(call.line)
    }

    /// Records a failed call. A 429, a lost network or a key problem stops the run: the error the caller gets is
    /// then a missing key, so nothing waits or retries.
    private func fail(_ error: any Error, _ call: MeetingCliCall) -> any Error {
        let stop: String? = switch error as? GroqError {
        case .rateLimited?: "Groq rate limited \(call.model) (\(call.status))"
        case .offline?: "offline"
        case .missingKey?, .unauthorized?: "the key did not work (\(call.status))"
        default: nil
        }
        state.withLock { state in
            state.inFlight -= 1
            state.calls.append(call)
            if let stop, state.stop == nil { state.stop = stop }
        }
        report(call.line)
        return stop == nil ? error : GroqError.missingKey
    }

    private func halt(_ line: String) {
        state.withLock { state in
            if state.stop == nil { state.stop = line }
        }
        report(line)
    }
}

/// Prints the summary's waits for Groq until the task is cancelled.
func reportWaits(_ engine: SummaryEngine, _ out: MeetingOutput) async {
    for await (_, stage) in engine.progress {
        if case .waitingForGroq(let until) = stage {
            out.progress("waiting  for Groq's minute until \(until.formatted(date: .omitted, time: .standard))")
        }
    }
}

/// The summary as the reports show it, with the title the engine gave the meeting and the checked action items.
func savedSummary(_ doc: MeetingSummaryDoc, store: MeetingStore, meetingID: MeetingID,
                  since start: ContinuousClock.Instant) async throws -> MeetingCliSummary {
    let items = try await store.actionItems(meetingID: meetingID)
    let title = try await store.meeting(meetingID)?.title ?? ""
    return MeetingCliSummary(title: title, markdown: SummaryMarkdown.render(doc, items: items), actionItems: items,
                             seconds: elapsedMs(since: start) / 1_000)
}

func describeSummaryError(_ error: any Error) -> String {
    switch error {
    case SummaryError.nothingToSummarize: "no lines to summarize"
    case SummaryError.malformed: "no answer could be read (JSON twice, then Markdown)"
    case LLMSchedulerError.dailyBudget(let model): "the day's budget for \(model) is spent"
    case LLMSchedulerError.tooLarge(let tokens):
        "a call of \(tokens) estimated tokens is over the \(GroqEndpoint.meetingCallTokenCeiling) a call may use"
    case LLMSchedulerError.modelNotAllowed(let model): "\(model) is not a meeting model"
    default: MeetingCliCall.status(for: error)
    }
}
