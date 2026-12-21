import Foundation
import Synchronization

/// What `MeetingTranscriber` sends and how (SPEC 14.9, NOTETAKER.md 3.2 to 3.5). The app fills it from
/// `NotetakerSettings`, the dictionary and the open meetings, and passes changes with `update(options:)`.
public struct MeetingTranscriberOptions: Sendable, Equatable {
    /// Each track's preferred model; the other model is its fallback.
    public var themModel: WhisperModel
    public var meModel: WhisperModel
    /// On-device transcription may stand in for You as well as Them when Groq's budget is tight.
    public var allowOnDeviceForMe: Bool
    /// Try this Mac first on both tracks, using Whisper when local speech is unavailable or fails.
    public var preferOnDevice: Bool
    /// Disable Apple Speech entirely, including as a fallback.
    public var onDeviceEnabled: Bool
    /// The dictionary's Whisper prompt ("A, B, C."), at most 260 characters (`Lexicon.whisperPrompt`).
    public var glossary: String?
    /// Per meeting: "Meeting: <title>. With <names>.", at most 200 characters, from the calendar or a renamed
    /// speaker. Sent for both tracks.
    public var context: [MeetingID: String]
    /// Meetings in "after the meeting" mode: their chunks queue while recording and go once the app releases them
    /// at stop.
    public var held: Set<MeetingID>
    /// Per meeting, what the capture session reported of the output: true for headphones, false for speakers;
    /// absent when unknown. On speakers, a pair of lines whose audio cannot tell which came first is the mic's copy
    /// of the call (`EchoDedupe`).
    public var headphones: [MeetingID: Bool]

    public init(themModel: WhisperModel = .v3, meModel: WhisperModel = .turbo, allowOnDeviceForMe: Bool = false,
                preferOnDevice: Bool = false, onDeviceEnabled: Bool = true,
                glossary: String? = nil, context: [MeetingID: String] = [:], held: Set<MeetingID> = [],
                headphones: [MeetingID: Bool] = [:]) {
        self.themModel = themModel
        self.meModel = meModel
        self.allowOnDeviceForMe = allowOnDeviceForMe
        self.preferOnDevice = preferOnDevice
        self.onDeviceEnabled = onDeviceEnabled
        self.glossary = glossary
        self.context = context
        self.held = held
        self.headphones = headphones
    }

    public func model(for track: Track) -> WhisperModel { track == .them ? themModel : meModel }
}

/// Why the transcript is paused, for the meeting window's banner (NOTETAKER.md 3.7).
public enum MeetingWaitReason: Sendable, Equatable { case hourlyLimit, dailyLimit, offline, keyProblem }

/// What the transcriber reports to the app and the meeting window.
public enum MeetingTranscriptEvent: Sendable, Equatable {
    /// A chunk's lines were saved, with their row IDs; lines the hallucination guard dropped come hidden.
    case saved(MeetingID, [TranscriptSegment])
    /// Lines hidden after they were saved (echo copies, `EchoDedupe`).
    case hidden(MeetingID, [Int64], SegmentHidden)
    /// A chunk failed five times: the transcript shows a gap line with Retry.
    case gap(MeetingID, ChunkID)
    /// Nothing more goes to Groq until `until`; nil waits for the network or a working key (`wake()`).
    case waiting(reason: MeetingWaitReason, until: Date?)
    /// Sending again after a wait.
    case resumed
    /// The meeting has no pending chunk left.
    case caughtUp(MeetingID)
}

/// A meeting's transcription still to do ("Transcribing, 12 min left").
public struct MeetingBacklog: Sendable, Equatable {
    /// Chunks pending or sending.
    public var chunks: Int
    public var uploadSeconds: Double
    /// When the last of them should be done at the current pace; nil while the meeting is held, offline or
    /// waiting for a key, and when nothing is left.
    public var estimatedFinish: Date?

    public init(chunks: Int = 0, uploadSeconds: Double = 0, estimatedFinish: Date? = nil) {
        self.chunks = chunks
        self.uploadSeconds = uploadSeconds
        self.estimatedFinish = estimatedFinish
    }
}

/// Transcribes meeting chunks on this Mac or with Whisper and saves their lines.
///
/// The queue is the store's `chunks` table, so it survives a quit or a crash: a new transcriber on the same store
/// resumes the backlog. One request is in flight per track (two in total). The recording takes priority, then
/// `unfinishedChunks()` order. Local speech can continue past a chunk awaiting cloud fallback. Each chunk
/// is cut from the PCM with its `TrimMap` (dictated spans read as silence). Local recognition uses the PCM directly.
/// A failed or empty local result for speech can fall back to Whisper. `WhisperBudget` keeps reserves for dictation
/// before sending FLAC to Groq with `verbose_json` and word times. Only these uploads are billed through
/// `QuotaTracker.recordWhisper`. The lines map back to meeting time, split where the
/// track's turns ran together in the upload (`ChunkLines`), pass `HallucinationGuard` (dropped lines are kept hidden
/// as `hallucination`), and are checked for echo against the other track: a pair of lines that repeat each other is
/// ordered by both tracks' audio around it (`EchoDedupe.audioLagMs`).
///
/// A 429 records a cooldown and routes again. Offline and key problems pause Groq until `wake()` (offline
/// also tries again every minute) and count no attempt; any other failure backs off and counts one, and the fifth
/// makes the chunk `failed` with a gap line. Recording never waits on any of this.
///
/// A meeting deleted meanwhile takes its chunks with it (the store's rows are the queue): a chunk sent for it that
/// fails, or whose lines find no meeting row to be saved under, is dropped without an attempt counted, a backoff
/// or a gap; `enqueue` drops chunks of a meeting that has no row; and the transcriber forgets the meeting without a
/// `caughtUp`, which comes only for a meeting that still has its rows.
///
/// `update(limits:)` takes the plan's Whisper limits from Settings while it runs.
public actor MeetingTranscriber {
    private let store: any TranscriptStore
    private let whisper: any TranscriptionService
    private let quota: QuotaTracker
    private let reader: MeetingPCMReader
    private var budget: WhisperBudget
    private let clock: any MeetingClock
    private let local: (any LocalTranscriber)?
    private var options: MeetingTranscriberOptions

    public nonisolated let events: AsyncStream<MeetingTranscriptEvent>
    private nonisolated let sink: AsyncStream<MeetingTranscriptEvent>.Continuation
    private nonisolated let doorbell = Doorbell()

    private var running = false
    /// The meeting of the latest enqueue: the one recording, sent first.
    private var live: MeetingID?
    /// Meetings seen, for `retry` without a meeting.
    private var meetings: Set<MeetingID> = []
    private var failedChunks: [ChunkID: MeetingID] = [:]
    /// The request in flight per track, counted against the budget until Groq bills it.
    private var busy: [Track: InFlight] = [:]
    /// Tracks whose next chunk waits for the budget, and until when.
    private var blocked: [Track: Date] = [:]
    private var hold: Hold?
    private var announced: Announcement?
    /// Pending upload seconds last written per meeting; a meeting leaves when it is caught up.
    private var pendingSeconds: [MeetingID: Double] = [:]
    /// Backoffs that the store may have failed to save, so a broken write never spins the loop.
    private var backoffs: [ChunkID: Date] = [:]
    /// A failed local recognition is eligible for Whisper immediately, then for Apple Speech again after a delay.
    private var localRetryAfter: [ChunkID: Date] = [:]

    public init(store: any TranscriptStore, whisper: any TranscriptionService, quota: QuotaTracker,
                reader: MeetingPCMReader, budget: WhisperBudget = .init(), clock: any MeetingClock = SystemMeetingClock(),
                local: (any LocalTranscriber)? = nil, options: MeetingTranscriberOptions) {
        self.store = store
        self.whisper = whisper
        self.quota = quota
        self.reader = reader
        self.budget = budget
        self.clock = clock
        self.local = local
        self.options = options
        (events, sink) = AsyncStream.makeStream(of: MeetingTranscriptEvent.self,
                                                bufferingPolicy: .bufferingNewest(Self.eventBuffer))
    }

    deinit { sink.finish() }

    /// Inserts the chunks (status `pending`) and wakes the queue. Their meeting becomes the one sent first. Chunks of
    /// a meeting with no row (deleted meanwhile) are dropped; other store failures throw.
    public func enqueue(_ chunks: [ChunkJob]) async throws {
        defer { doorbell.ring() }
        var queued: MeetingID?
        for chunk in chunks {
            do {
                try await store.insertChunk(chunk)
            } catch MeetingStoreError.notFound {
                continue
            }
            meetings.insert(chunk.meetingID)
            queued = chunk.meetingID
        }
        if let queued { live = queued }
    }

    public func update(options: MeetingTranscriberOptions) {
        if options.preferOnDevice != self.options.preferOnDevice || options.onDeviceEnabled != self.options.onDeviceEnabled {
            localRetryAfter.removeAll()
        }
        self.options = options
        doorbell.ring()
    }

    /// New Whisper limits (Settings): the next chunk is routed within them, and a wait for the old ones is looked at
    /// again now.
    public func update(limits: QuotaLimits) {
        guard limits != budget.limits else { return }
        budget.limits = limits
        doorbell.ring()
    }

    /// The loop, until the task is cancelled. Requests still in flight are cancelled with it and their chunks go
    /// back to `pending`. A second concurrent call returns at once.
    public func run() async {
        guard !running else { return }
        running = true
        await withDiscardingTaskGroup { group in
            while !Task.isCancelled {
                let plan = await pass()
                for (chunk, route) in plan.starts {
                    group.addTask { await self.process(chunk, route: route) }
                }
                guard !Task.isCancelled else { break }
                await rest(until: plan.wake)
            }
            group.cancelAll()
        }
        running = false
    }

    /// The network is back, the key or settings changed, or local speech assets finished installing.
    public func wake() {
        hold = nil
        localRetryAfter.removeAll()
        doorbell.ring()
    }

    /// A gap line's Retry: the failed chunk goes back to `pending` with no attempts. `meetingID` finds a chunk that
    /// failed before this transcriber started; without it, the meetings this transcriber has seen are searched.
    /// Nothing happens when the chunk is not found or did not fail.
    public func retry(_ chunkID: ChunkID, meetingID: MeetingID? = nil) async throws {
        let candidates = meetingID.map { [$0] } ?? failedChunks[chunkID].map { [$0] } ?? Array(meetings)
        for id in candidates {
            guard var chunk = try await store.chunks(meetingID: id).first(where: { $0.id == chunkID }) else { continue }
            guard chunk.status == .failed else { return }
            chunk.status = .pending
            chunk.attempts = 0
            chunk.retryAfter = nil
            chunk.failure = nil
            try await store.updateChunk(chunk)
            failedChunks[chunkID] = nil
            backoffs[chunkID] = nil
            meetings.insert(id)
            doorbell.ring()
            return
        }
        // Its meeting no longer has it: deleted meanwhile.
        if let known = failedChunks[chunkID], candidates.contains(known) { failedChunks[chunkID] = nil }
    }

    /// The meeting's pending chunks and when they should be done: each track's queue up to the meeting's last
    /// chunk, after any wait for the budget or a backoff, at about 1 s plus 0.04 s per uploaded second a request.
    public func backlog(meetingID: MeetingID) async throws -> MeetingBacklog {
        meetings.insert(meetingID)
        let mine = try await store.chunks(meetingID: meetingID).filter { !$0.status.isSettled }
        guard !mine.isEmpty else { return MeetingBacklog() }
        var backlog = MeetingBacklog(chunks: mine.count, uploadSeconds: mine.reduce(0) { $0 + $1.uploadSeconds })
        guard hold == nil, !options.held.contains(meetingID) else { return backlog }
        let all = try await store.unfinishedChunks()
        let now = clock.now()
        var finish = now
        for track in Track.allCases {
            let queue = order(all, track: track)
            guard let last = queue.lastIndex(where: { $0.meetingID == meetingID }) else { continue }
            var time = max(now, blocked[track] ?? now)
            for chunk in queue[...last] {
                time = max(time, notBefore(chunk) ?? time)
                time = time.addingTimeInterval(Self.requestEstimate(uploadSeconds: chunk.uploadSeconds))
            }
            finish = max(finish, time)
        }
        backlog.estimatedFinish = finish
        return backlog
    }

    // MARK: - The loop

    private struct InFlight {
        let model: WhisperModel?
        let billed: Double
    }

    private enum Hold: Equatable {
        case offline(until: Date)
        case key
    }

    private struct Announcement: Equatable {
        let reason: MeetingWaitReason
        let until: Date?

        var isHold: Bool { reason == .offline || reason == .keyProblem }
    }

    private enum Outcome {
        case saved([TranscriptSegment])
        case skipped
        case rateLimited
        case localUnavailable
        case offline
        case keyProblem
        case failed(String)
        case cancelled
        /// The meeting was deleted while its chunk was out: nothing is saved and nothing is counted.
        case gone
    }

    private struct Plan {
        var starts: [(ChunkJob, WhisperRoute)] = []
        var wake: Date?
    }

    /// One look at the queue: keeps the pending seconds current, starts a chunk on each idle track that may send,
    /// and returns when to look again (nil: when something happens).
    private func pass() async -> Plan {
        var plan = Plan()
        let now = clock.now()
        // Only tracks idle before the store is read: a request that ends while this pass waits on the store is
        // still in `all` as unfinished, and its ring brings the next pass.
        let idle = [Track.them, .me].filter { busy[$0] == nil }
        if case .offline(let until) = hold, now >= until { hold = nil }
        let all: [ChunkJob]
        do {
            all = try await store.unfinishedChunks()
        } catch {
            plan.wake = now.addingTimeInterval(Self.storeRetry)
            return plan
        }
        let unfinished = Set(all.map(\.id))
        backoffs = backoffs.filter { unfinished.contains($0.key) }
        localRetryAfter = localRetryAfter.filter { unfinished.contains($0.key) && $0.value > now }
        for chunk in all { meetings.insert(chunk.meetingID) }
        await keepPendingSeconds(all)

        var waits: [(until: Date, reason: MeetingWaitReason)] = []
        var waitingForGroq: Hold?
        for track in idle {
            let queue = order(all, track: track)
            guard let chunk = queue.first(where: { (notBefore($0) ?? .distantPast) <= now }) else {
                blocked[track] = nil
                if let soonest = queue.compactMap({ notBefore($0) }).min() { plan.wake = Self.earliest(plan.wake, soonest) }
                continue
            }
            var localJob: ChunkJob?
            if let hold {
                blocked[track] = nil
                if await canTranscribeOnDevice(chunk) {
                    localJob = chunk
                } else {
                    waitingForGroq = hold
                    if let retry = localRetryAfter[chunk.id] { plan.wake = Self.earliest(plan.wake, retry) }
                }
            } else {
                let (route, reason) = await route(chunk, now: now)
                switch route {
                case .wait(let until):
                    let retry = min(until, localRetryAfter[chunk.id] ?? until)
                    blocked[track] = retry
                    waits.append((retry, reason ?? .hourlyLimit))
                    plan.wake = Self.earliest(plan.wake, retry)
                case .groq(let model):
                    blocked[track] = nil
                    busy[track] = InFlight(model: model, billed: WhisperBudget.billed(chunk.uploadSeconds))
                    plan.starts.append((chunk, route))
                    continue
                case .local:
                    blocked[track] = nil
                    localJob = chunk
                }
            }
            // If one chunk repeatedly produces no local text and Groq is blocked, keep recognizing new speech.
            if localJob == nil, localRetryAfter[chunk.id] != nil,
               let next = queue.first(where: { localRetryAfter[$0.id] == nil && (notBefore($0) ?? .distantPast) <= now }),
               await canTranscribeOnDevice(next) {
                localJob = next
            }
            if let localJob {
                busy[track] = InFlight(model: nil, billed: 0)
                plan.starts.append((localJob, .local))
            }
        }
        if case .offline(let until) = waitingForGroq {
            announce(.offline, until: nil)
            plan.wake = Self.earliest(plan.wake, until)
        } else if waitingForGroq == .key {
            announce(.keyProblem, until: nil)
        } else if let soonest = waits.min(by: { $0.until < $1.until }) {
            announce(waits.allSatisfy { $0.reason == .dailyLimit } ? .dailyLimit : .hourlyLimit, until: soonest.until)
        } else if let announced, !announced.isHold || all.isEmpty {
            // A budget wait is over once nothing waits for the budget; an offline or key wait ends with a success.
            resume()
        }
        return plan
    }

    /// Waits for the doorbell or the deadline, whichever comes first.
    private func rest(until deadline: Date?) async {
        let doorbell = doorbell
        let clock = clock
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await doorbell.wait() }
            if let deadline { group.addTask { try? await clock.sleep(until: deadline) } }
            _ = await group.next()
            group.cancelAll()
        }
    }

    /// A track's sendable chunks: the live meeting first, then the store's order; held meetings wait.
    private func order(_ all: [ChunkJob], track: Track) -> [ChunkJob] {
        let mine = all.filter { $0.track == track && !options.held.contains($0.meetingID) }
        guard let live else { return mine }
        return mine.filter { $0.meetingID == live } + mine.filter { $0.meetingID != live }
    }

    private func notBefore(_ chunk: ChunkJob) -> Date? {
        switch (chunk.retryAfter, backoffs[chunk.id]) {
        case let (stored?, memory?): max(stored, memory)
        case let (stored, memory): stored ?? memory
        }
    }

    /// The budget's route for the chunk, the requests in flight counted as billed. A wait comes with its reason
    /// (daily when every model is out for the day, hourly otherwise: the rolling hour, the minute or a 429) and the
    /// time the sooner model frees up, from the rolling hour's own requests when the hour is what blocks.
    private func route(_ chunk: ChunkJob, now: Date) async -> (WhisperRoute, MeetingWaitReason?) {
        if options.preferOnDevice, await canTranscribeOnDevice(chunk) { return (.local, nil) }
        var usage: [WhisperModel: WhisperUsage] = [:]
        var flying: [WhisperModel: Double] = [:]
        for model in WhisperModel.allCases {
            var current = await quota.whisperUsage(model: model, at: now)
            for flight in busy.values where flight.model == model {
                flying[model, default: 0] += flight.billed
                current.billedSecondsLastHour += flight.billed
                current.billedSecondsToday += flight.billed
                current.requestsLastHour += 1
                current.requestsLastMinute += 1
                current.requestsInFlight += 1
            }
            usage[model] = current
        }
        let preferred = options.model(for: chunk.track)
        let billed = WhisperBudget.billed(chunk.uploadSeconds)
        let route = budget.route(track: chunk.track, billedSeconds: billed, preferred: preferred, usage: usage,
                                localAvailable: false, now: now)
        guard case .wait(let estimate) = route else { return (route, nil) }
        if !options.preferOnDevice, await canTranscribeOnDevice(chunk) { return (.local, nil) }
        var until: Date?
        var daily = true
        for model in [preferred, preferred.other] {
            guard let block = budget.block(model: model, billedSeconds: billed,
                                           usage: usage[model] ?? WhisperUsage(model: model), now: now) else { continue }
            var free = block.until
            switch block {
            case .daily:
                break
            case .hourlyAudio:
                daily = false
                // Requests in flight are not in the tracker yet: their answer rings the loop anyway.
                let room = budget.meetingHourSeconds(model) - billed - flying[model, default: 0]
                let exact = await quota.whisperHourFrees(model: model, toSeconds: room, at: now)
                if exact > now { free = exact }
            case .cooldown, .requestsPerMinute:
                daily = false
            }
            until = min(until ?? free, free)
        }
        return (.wait(until: until ?? estimate), daily ? .dailyLimit : .hourlyLimit)
    }

    private func canTranscribeOnDevice(_ chunk: ChunkJob) async -> Bool {
        guard let local, options.onDeviceEnabled, localRetryAfter[chunk.id] == nil,
              options.preferOnDevice || chunk.track == .them || options.allowOnDeviceForMe else { return false }
        return await local.isAvailable()
    }

    private func keepPendingSeconds(_ all: [ChunkJob]) async {
        var totals: [MeetingID: Double] = [:]
        for chunk in all { totals[chunk.meetingID, default: 0] += chunk.uploadSeconds }
        for (id, seconds) in totals where pendingSeconds[id] != seconds {
            guard (try? await store.setPendingSeconds(seconds, meetingID: id)) != nil else { continue }
            pendingSeconds[id] = seconds
        }
        for id in Array(pendingSeconds.keys) where totals[id] == nil {
            // A meeting deleted meanwhile took its chunks with it: it is forgotten quietly.
            guard let rows = try? await store.chunks(meetingID: id) else { continue }
            if rows.isEmpty {
                forget(id)
                continue
            }
            guard (try? await store.setPendingSeconds(0, meetingID: id)) != nil else { continue }
            pendingSeconds[id] = nil
            sink.yield(.caughtUp(id))
        }
    }

    /// Drops what the transcriber keeps for a deleted meeting.
    private func forget(_ id: MeetingID) {
        pendingSeconds[id] = nil
        meetings.remove(id)
        failedChunks = failedChunks.filter { $0.value != id }
        if live == id { live = nil }
    }

    private func announce(_ reason: MeetingWaitReason, until: Date?) {
        if let announced, announced.reason == reason, Self.isClose(announced.until, until) { return }
        announced = Announcement(reason: reason, until: until)
        sink.yield(.waiting(reason: reason, until: until))
    }

    private func resume() {
        guard announced != nil else { return }
        announced = nil
        sink.yield(.resumed)
    }

    // MARK: - One chunk

    private func process(_ chunk: ChunkJob, route: WhisperRoute) async {
        var (sent, outcome) = await attempt(chunk, route: route)
        // A chunk whose meeting was deleted meanwhile fails in any step (the folder goes first, so even its audio
        // read can): nothing is counted for it.
        if case .failed = outcome, await !hasRow(sent) { outcome = .gone }
        await settle(sent, outcome)
        busy[chunk.track] = nil
        doorbell.ring()
    }

    /// False once the chunk's meeting was deleted, taking its chunks; true when the store cannot tell.
    private func hasRow(_ chunk: ChunkJob) async -> Bool {
        guard let rows = try? await store.chunks(meetingID: chunk.meetingID) else { return true }
        return rows.contains { $0.id == chunk.id }
    }

    private func attempt(_ original: ChunkJob, route: WhisperRoute) async -> (ChunkJob, Outcome) {
        var chunk = original
        chunk.status = .sending
        let silenced: [Range<Int>]
        let tail: String?
        do {
            try await store.updateChunk(chunk)
            silenced = try await store.marks(meetingID: chunk.meetingID)
                .filter { $0.kind == .dictated && ($0.track ?? chunk.track) == chunk.track }
                .map { $0.sampleRange(openEnd: chunk.endSample) }
            tail = try await previousTail(of: chunk)
        } catch {
            return (chunk, .failed("store"))
        }
        let prepared: Prepared?
        do {
            prepared = try await Self.prepare(chunk, reader: reader, silenced: silenced, encode: route != .local)
        } catch {
            return (chunk, .failed("audio"))
        }
        guard await hasRow(chunk) else { return (chunk, .gone) }
        guard let prepared else {
            chunk.status = .skipped
            return (chunk, .skipped)
        }
        let context = Self.clip(options.context[chunk.meetingID], to: Self.contextMaxCharacters)
        let glossary = Self.glossary(options.glossary)
        let whisperSegments: [WhisperSegment]
        var whisperWords: [WhisperWord]?
        switch route {
        case .groq(let model):
            guard let encoded = prepared.encoded else { return (chunk, .failed("audio")) }
            let prompt = TranscriptionSession.composePrompt(
                glossary: glossary, tail: [context, tail].compactMap { $0 }.joined(separator: " "))
            let request = TranscriptionRequest(audio: encoded, model: model, prompt: prompt,
                                               timeout: Self.timeout(forAudioSeconds: prepared.audio.duration),
                                               responseFormat: .verboseJSON, wordTimestamps: true)
            do {
                let response = try await whisper.transcribe(request)
                await quota.recordWhisper(model: model, audioSeconds: prepared.audio.duration,
                                          rateLimit: response.rateLimit, at: clock.now())
                chunk.status = .done
                chunk.engine = .groq
                chunk.model = model
                chunk.billedSeconds = WhisperBudget.billed(prepared.audio.duration)
                chunk.whisperPrompt = prompt
                whisperSegments = response.segments
                    ?? [WhisperSegment(start: 0, end: prepared.audio.duration, text: response.text)]
                whisperWords = response.words
            } catch {
                return (chunk, await outcome(for: error, model: model))
            }
        case .local:
            guard options.onDeviceEnabled, let local else { return (chunk, .localUnavailable) }
            do {
                whisperSegments = try await local.transcribe(prepared.audio)
                guard !Task.isCancelled else { return (chunk, .cancelled) }
                guard whisperSegments.contains(where: { TextTools.hasAlphanumeric($0.text) }) else {
                    return (chunk, .localUnavailable)
                }
                chunk.status = .local
                chunk.engine = .apple
                chunk.model = nil
                chunk.billedSeconds = nil
                chunk.whisperPrompt = nil
            } catch {
                return (chunk, Task.isCancelled ? .cancelled : .localUnavailable)
            }
        case .wait:
            return (original, .rateLimited)
        }
        chunk.retryAfter = nil
        chunk.failure = nil
        do {
            let speaker = try await store.recentSegments(meetingID: chunk.meetingID, track: chunk.track,
                                                         beforeMs: .max, limit: 1).last?.speaker
            let lines = Self.lines(whisperSegments, words: whisperWords, chunk: chunk, frames: prepared.frames,
                                   guardGlossary: Self.guardGlossary(glossary, context: context), context: context,
                                   tail: tail, speaker: speaker)
            return (chunk, .saved(try await store.completeChunk(chunk, segments: lines)))
        } catch MeetingStoreError.notFound {
            return (chunk, .gone)
        } catch {
            return (chunk, .failed("store"))
        }
    }

    private func outcome(for error: any Error, model: WhisperModel) async -> Outcome {
        guard let error = error as? GroqError else { return error is CancellationError ? .cancelled : .failed("error") }
        switch error {
        case .rateLimited(let retryAfter):
            await quota.recordRateLimited(model: model.rawValue, retryAfter: retryAfter, at: clock.now())
            return .rateLimited
        case .offline: return .offline
        case .missingKey, .unauthorized: return .keyProblem
        case .cancelled: return .cancelled
        case .timeout: return .failed("timeout")
        case .server(let status), .badRequest(let status, _): return .failed("HTTP \(status)")
        case .invalidPrompt: return .failed("invalid prompt")
        case .transport: return .failed("network")
        case .decoding: return .failed("unreadable answer")
        }
    }

    private func settle(_ sent: ChunkJob, _ outcome: Outcome) async {
        var chunk = sent
        let now = clock.now()
        switch outcome {
        case .saved(let saved):
            backoffs[chunk.id] = nil
            if !saved.isEmpty { sink.yield(.saved(chunk.meetingID, saved)) }
            await hideEchoes(saved, chunk: chunk)
            // Saving a local chunk need not clear a network or key wait on the other track.
            if hold == nil, announced?.isHold == true { resume() }
        case .gone:
            backoffs[chunk.id] = nil
            failedChunks[chunk.id] = nil
        case .skipped:
            backoffs[chunk.id] = nil
            try? await store.updateChunk(chunk)
        case .rateLimited, .cancelled, .localUnavailable:
            if case .localUnavailable = outcome {
                localRetryAfter[chunk.id] = now.addingTimeInterval(Self.offlineRetry)
            }
            chunk.status = .pending
            try? await store.updateChunk(chunk)
        case .offline:
            chunk.status = .pending
            try? await store.updateChunk(chunk)
            hold = .offline(until: now.addingTimeInterval(Self.offlineRetry))
        case .keyProblem:
            chunk.status = .pending
            try? await store.updateChunk(chunk)
            hold = .key
        case .failed(let reason):
            chunk.attempts += 1
            chunk.failure = reason
            if chunk.attempts >= Self.maxAttempts {
                chunk.status = .failed
                chunk.retryAfter = nil
                backoffs[chunk.id] = nil
                failedChunks[chunk.id] = chunk.meetingID
                try? await store.updateChunk(chunk)
                sink.yield(.gap(chunk.meetingID, chunk.id))
            } else {
                let until = now.addingTimeInterval(Self.backoff(afterAttempts: chunk.attempts))
                chunk.status = .pending
                chunk.retryAfter = until
                backoffs[chunk.id] = until
                try? await store.updateChunk(chunk)
            }
        }
    }

    /// Echo checks against the other track's lines within 1.5 s of the new ones, whichever arrived first. Lines
    /// that repeat each other are ordered by both tracks' audio where it can tell.
    private func hideEchoes(_ saved: [TranscriptSegment], chunk: ChunkJob) async {
        let new = saved.filter { $0.hidden == nil }
        guard let first = new.map(\.startMs).min(), let last = new.map(\.endMs).max() else { return }
        do {
            let neighbours = try await store.recentSegments(meetingID: chunk.meetingID, track: chunk.track.other,
                                                            beforeMs: last + Self.echoWindowMs + 1,
                                                            limit: Self.echoNeighbourLimit)
                .filter { $0.endMs >= first - Self.echoWindowMs }
            let pairs = EchoDedupe.pairs(new: new, neighbours: neighbours)
            var lags: [EchoDedupe.Pair: Int] = [:]
            if !pairs.isEmpty {
                let marks = try await store.marks(meetingID: chunk.meetingID)
                lags = await Self.audioLags(pairs, lines: new + neighbours, meetingID: chunk.meetingID, reader: reader,
                                            marks: marks)
            }
            let ids = EchoDedupe.echoIDs(new: new, neighbours: neighbours, headphones: options.headphones[chunk.meetingID],
                                         lagMs: lags)
            guard !ids.isEmpty else { return }
            try await store.setHidden(.echo, segmentIDs: ids)
            sink.yield(.hidden(chunk.meetingID, ids, .echo))
        } catch {
            return
        }
    }

    /// Each pair's audio lag (`EchoDedupe.audioLagMs`), read off the actor from both tracks' PCM over the pair (at
    /// most its first 8 s) and half a second around it, dictated spans silent. A pair whose audio cannot be read or
    /// cannot tell is left out.
    @concurrent
    private static func audioLags(_ pairs: [EchoDedupe.Pair], lines: [TranscriptSegment], meetingID: MeetingID,
                                  reader: MeetingPCMReader, marks: [MeetingMark]) async -> [EchoDedupe.Pair: Int] {
        var byID: [Int64: TranscriptSegment] = [:]
        for line in lines { if let id = line.id { byID[id] = line } }
        var lags: [EchoDedupe.Pair: Int] = [:]
        for pair in pairs {
            guard let me = byID[pair.me], let them = byID[pair.them] else { continue }
            let start = min(me.startMs, them.startMs)
            let end = min(max(me.endMs, them.endMs), start + lagSpanMs)
            let range = MeetingTimeline.sample(fromMs: max(0, start - lagMarginMs))
                ..< MeetingTimeline.sample(fromMs: end + lagMarginMs)
            func frames(_ track: Track) throws -> [VADFrame] {
                let silenced = marks.filter { $0.kind == .dictated && ($0.track ?? track) == track }
                    .map { $0.sampleRange(openEnd: range.upperBound) }
                let samples = try reader.read(meetingID, track, range: range, silenced: silenced)
                return VoiceActivityDetector.analyze(PCMAudio(samples: samples),
                                                     absoluteThreshold: VoiceActivityDetector.meetingAbsoluteThreshold)
            }
            guard let mine = try? frames(.me), let theirs = try? frames(.them),
                  let lag = EchoDedupe.audioLagMs(me: mine, them: theirs) else { continue }
            lags[pair] = lag
        }
        return lags
    }

    /// The last 40 words of the same track's previous chunk (its newest visible lines before this chunk).
    private func previousTail(of chunk: ChunkJob) async throws -> String? {
        let recent = try await store.recentSegments(meetingID: chunk.meetingID, track: chunk.track,
                                                    beforeMs: chunk.startMs, limit: TranscriptionSession.tailWords)
        guard let newest = recent.last else { return nil }
        let text = recent.filter { $0.chunkID == newest.chunkID }.map(\.text).joined(separator: " ")
        let tail = TranscriptJoiner.tail(of: text, words: TranscriptionSession.tailWords)
        return tail.isEmpty ? nil : tail
    }

    // MARK: - Audio and lines

    private struct Prepared: Sendable {
        let audio: PCMAudio
        let encoded: EncodedAudio?
        let frames: [VADFrame]
    }

    /// The upload off the actor: the islands read from the PCM with dictated spans silenced, the meeting VAD over
    /// it, and FLAC. Nil for fully available audio with no speech. An incomplete read is retried as an audio error
    /// so a file being restored after it was moved or removed has time to return.
    @concurrent
    private static func prepare(_ chunk: ChunkJob, reader: MeetingPCMReader, silenced: [Range<Int>], encode: Bool) async throws
        -> Prepared? {
        let samples = try chunk.trimMap.upload { range in
            let read = try reader.read(chunk.meetingID, chunk.track, range: range, silenced: silenced)
            guard read.count == range.count else { throw CocoaError(.fileReadUnknown) }
            return read
        }
        guard !samples.isEmpty else { return nil }
        let audio = PCMAudio(samples: samples)
        let frames = VoiceActivityDetector.analyze(audio, absoluteThreshold: VoiceActivityDetector.meetingAbsoluteThreshold)
        guard VoiceActivityDetector.longestVoicedRun(frames) >= minVoicedRun else { return nil }
        return Prepared(audio: audio, encoded: encode ? try AudioCodec.encode(audio, as: .flac) : nil, frames: frames)
    }

    /// Whisper's answer as meeting lines (`ChunkLines`: split by word times where one track's turns ran together,
    /// each line starting where its speech does), each line through `HallucinationGuard` with the voiced audio under
    /// it (names in the meeting context count as glossary terms), a line that repeats the meeting context dropped, and
    /// a line said four or more times in a row kept once. Only the first line is checked against the previous chunk's
    /// words and for a share of glossary words: Whisper reads its prompt back at the start of its answer, and a later
    /// line such as "Ana and Ben." or "Ben?" was said in the call. Dropped lines are kept hidden as `hallucination`
    /// with their text.
    static func lines(_ segments: [WhisperSegment], words: [WhisperWord]?, chunk: ChunkJob, frames: [VADFrame],
                      guardGlossary: String?, context: String?, tail: String?, speaker: String?) -> [TranscriptSegment] {
        var lines: [TranscriptSegment] = []
        for line in ChunkLines.lines(segments: segments, words: words, trimMap: chunk.trimMap, frames: frames) {
            let text = line.text
            guard TextTools.hasAlphanumeric(text) else { continue }
            let first = lines.isEmpty
            var kept = HallucinationGuard.filter(text, voicedSeconds: line.voicedSeconds, glossaryPrompt: guardGlossary,
                                                 previousTail: first ? tail : nil, termShare: first)
            if isContextEcho(text, context: context) { kept = "" }
            lines.append(TranscriptSegment(meetingID: chunk.meetingID, chunkID: chunk.id, track: chunk.track,
                                           startMs: line.startMs, endMs: line.endMs, text: kept.isEmpty ? text : kept,
                                           engine: chunk.engine ?? .groq, speaker: speaker,
                                           hidden: kept.isEmpty ? .hallucination : nil))
        }
        // Whisper's loops can span segments: the same line four or more times in a row is kept once.
        var index = 0
        while index < lines.count {
            guard lines[index].hidden == nil else {
                index += 1
                continue
            }
            let key = TextTools.phraseKey(lines[index].text)
            var end = index + 1
            while end < lines.count, lines[end].hidden == nil, TextTools.phraseKey(lines[end].text) == key { end += 1 }
            if !key.isEmpty, end - index >= loopRepeats {
                for repeated in (index + 1)..<end { lines[repeated].hidden = .hallucination }
            }
            index = end
        }
        return lines
    }

    /// Whisper repeating the meeting context: the whole of it, or three or more of its words in a row.
    private static func isContextEcho(_ text: String, context: String?) -> Bool {
        guard let context else { return false }
        let key = MeetingTextMatch.normalize(text)
        let contextKey = MeetingTextMatch.normalize(context)
        guard !key.isEmpty, !contextKey.isEmpty else { return false }
        if key == contextKey { return true }
        return key.split(separator: " ").count >= 3 && (" " + contextKey + " ").contains(" " + key + " ")
    }

    // MARK: - Prompt

    /// The dictionary prompt cut to 260 characters, dropping terms from the end.
    private static func glossary(_ glossary: String?) -> String? {
        var terms = HallucinationGuard.glossaryTerms(glossary)
        func render() -> String { terms.joined(separator: ", ") + "." }
        while !terms.isEmpty, render().unicodeScalars.count > GroqEndpoint.whisperGlossaryMaxCharacters {
            terms.removeLast()
        }
        return terms.isEmpty ? nil : render()
    }

    /// The glossary with the context's names added, so an echo of the names counts as a prompt echo.
    private static func guardGlossary(_ glossary: String?, context: String?) -> String? {
        let terms = HallucinationGuard.glossaryTerms(glossary) + names(in: context)
        return terms.isEmpty ? nil : terms.joined(separator: ", ") + "."
    }

    /// "Meeting: Weekly sync. With Ana, Ben and Cleo." to ["Ana", "Ben", "Cleo"].
    private static func names(in context: String?) -> [String] {
        guard let context, let with = context.range(of: "With ", options: .backwards) else { return [] }
        var list = context[with.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        if list.hasSuffix(".") { list.removeLast() }
        return list.replacingOccurrences(of: " and ", with: ", ").components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// `text` cut to `limit` characters at a word boundary.
    private static func clip(_ text: String?, to limit: Int) -> String? {
        guard var text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        guard text.unicodeScalars.count > limit else { return text }
        var words = text.split(separator: " ")
        while !words.isEmpty, words.joined(separator: " ").unicodeScalars.count > limit { words.removeLast() }
        text = words.joined(separator: " ")
        return text.isEmpty ? nil : text
    }

    // MARK: - Constants

    private static let maxAttempts = 5
    private static let contextMaxCharacters = 200
    private static let minVoicedRun: TimeInterval = 0.25
    private static let loopRepeats = 4
    private static let echoWindowMs = 1_500
    private static let echoNeighbourLimit = 200
    /// The audio a pair's lag is read from: its first 8 s, and half a second on each side.
    private static let lagSpanMs = 8_000
    private static let lagMarginMs = 500
    private static let offlineRetry: TimeInterval = 60
    private static let storeRetry: TimeInterval = 5
    private static let eventBuffer = 1_000

    /// 10 s, 30 s, 90 s, then 270 s between failed attempts.
    private static func backoff(afterAttempts attempts: Int) -> TimeInterval {
        10 * pow(3, Double(min(max(attempts, 1), 4) - 1))
    }

    /// Meetings are not waiting at a cursor: a slow answer is worth more than a retry.
    private static func timeout(forAudioSeconds seconds: Double) -> TimeInterval { 10 + 0.25 * seconds }

    private static func requestEstimate(uploadSeconds: Double) -> TimeInterval { 1 + 0.04 * uploadSeconds }

    private static func earliest(_ a: Date?, _ b: Date) -> Date { a.map { min($0, b) } ?? b }

    /// Two wait times a banner would show the same (within a minute).
    private static func isClose(_ a: Date?, _ b: Date?) -> Bool {
        switch (a, b) {
        case (nil, nil): true
        case let (a?, b?): abs(a.timeIntervalSince(b)) < 60
        default: false
        }
    }
}

/// Wakes the transcriber's loop. A ring while nobody waits is kept for the next wait, so none is lost.
private final class Doorbell: Sendable {
    private struct State {
        var rung = false
        var waiter: CheckedContinuation<Void, Never>?
    }

    private let state = Mutex(State())

    func ring() {
        let waiter = state.withLock { state -> CheckedContinuation<Void, Never>? in
            guard let waiter = state.waiter else {
                state.rung = true
                return nil
            }
            state.waiter = nil
            return waiter
        }
        waiter?.resume()
    }

    /// Returns at the next ring (at once when one came since the last wait) or when the task is cancelled.
    func wait() async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let now = state.withLock { state -> Bool in
                    guard !state.rung, !Task.isCancelled else {
                        state.rung = false
                        return true
                    }
                    state.waiter = continuation
                    return false
                }
                if now { continuation.resume() }
            }
        } onCancel: {
            ring()
        }
    }
}
