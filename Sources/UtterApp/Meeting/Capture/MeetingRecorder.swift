// The microphone retries follow Yogurt `app/native/yogurt-audio/main.swift` at e48167c (`retryMic`; MIT, Copyright
// (c) 2026 Frigade): tried again after 1, 2 and 4 s, then every 5 s for the whole recording, and a chosen mic that
// keeps failing gives way to the default.

import AudioToolbox
import AVFoundation
import CoreAudio
import Foundation
import os
import UtterCore

/// What the meeting window and the pill need to know about capture right now.
struct MeetingCaptureHealth: Sendable, Equatable {
    var systemAudio: SystemAudioStatus
    var micRunning: Bool
    /// The default output is headphones (true), speakers (false) or unknown.
    var headphones: Bool?
    /// Tap rebuilds after the first successful build (device changes and the zero watchdog).
    var rebuilds: Int
    /// The most urgent trouble saving audio, if any.
    var storage: MeetingStorageProblem? = nil
    /// You are not being recorded: no microphone access, the mic stopped for 10 s, or only exact zeros for 60 s
    /// while not muted. Nil when fine.
    var mic: MeetingMicProblem? = nil
    /// Times the audio queue fell a whole ring (10 s) behind and lost 300 ms or more, each also a `gap` mark.
    var dropouts = 0
    /// Times a track file deleted or moved away while recording was put back.
    var restoredFiles = 0
}

enum MeetingRecorderEvent: Sendable {
    case vad(TrackVADBatch)
    case mark(MeetingMark)
    case health(MeetingCaptureHealth)
    case recordedMs(Int)
    /// Playback can read through this sample after the pipeline has seen the preceding marks.
    case playbackBarrier(endSample: Int, CheckedContinuation<Int, Never>)
}

struct MeetingRecordingResult: Sendable {
    /// The timeline's length at stop, including any time a file could not save.
    var recordedMs: Int
    /// Voiced time this recorder heard per track, after dictated and muted spans.
    var voicedMs: [Track: Int]
    /// Each file's length in samples, earlier sessions of a resumed meeting included.
    var samples: [Track: Int]
    /// The storage problem still present at stop, even if the health stream has not reached the UI.
    var storageProblem: MeetingStorageProblem? = nil
}

/// Both sources on one timeline: the tap (or nothing when system audio is off or denied) and the mic, PCM files,
/// VAD and levels per track, pause, mute and dictated spans. Work runs on `utter.meeting.audio` (NOTETAKER.md 2.1 to
/// 2.5, SPEC 14.7).
///
/// The recording must never lose a meeting, and must say when it cannot record. Audio reaches disk before anything
/// is sent: each track is written to its raw Int16 file (`MeetingTrackFile`) in 100 ms batches and synced every
/// 10 s, so a kill loses at most the last 100 ms, and fully synced (`F_FULLFSYNC`) at stop. A batch the disk refuses
/// is lost, the next one tries again, the lost span is marked `not_saved` and the health says writes are failing;
/// free space is checked once a minute (off the queue) and the health warns under 30 minutes of recording or 500 MB.
/// A track file deleted or moved away while recording is put back from the open file within 10 s (and at stop), as
/// long as the meetings database is still there. A ProcessInfo activity keeps the Mac from idle sleep and App Nap
/// while it records. Capture problems degrade and never stop the recording: a mic that fails is retried after 1, 2
/// and 4 s, then every 5 s, the default stands in for a chosen mic that keeps failing, and the chosen one is tried
/// again when it comes back; a mic that has not run for 10 s, or has sent only exact zeros for 60 s, is a problem in
/// the health (the zeros a `mic_silent` mark); a tap that fails to build is retried on the same schedule and rebuilt
/// (debounced) on device changes and by the zero watchdog; a source that delivers nothing is padded with silence (a
/// `gap` mark once that lasts 3 s); a deaf tap makes system audio `.silent` and the meeting goes on with the mic. The
/// rings hold 10 s, so a stalled queue (device calls run on it) loses nothing for that long; an overflow that loses
/// 300 ms or more is a dropout, with a `gap` mark. Nothing here asks for a permission: a source whose permission is
/// missing at start is left out, and starts once the permission is granted during the meeting.
///
/// Every 20 ms the rings are drained, resampled to 16 kHz and placed by host time (`TrackAligner`). What is appended
/// to a file is exactly what its `MeetingTrackProcessor` sees, so the VAD batches match what `MeetingChunker.plan`
/// finds when it reads the files back, and no VAD batch leaves before the samples it covers are in the file.
///
/// Event order: `resumed` first when the recorder continues a meeting at `resumeAtSample`. A `dictated` mark always
/// comes before any Me VAD batch it covers, since the file keeps dictated audio and the upload zeroes it from the
/// marks: Me batches wait about 1.5 s, and for as long as a take is open, so a take reported late is still applied
/// before its frames leave. `MeetingMeSpans` keeps the takes and the mute: a take's mark goes out open (no `endMs`)
/// once the take has recorded something and again, with the same start, closed when it ends, so the store replaces
/// it in place: after a crash inside a take the open mark still silences everything from its start
/// (`MeetingMark.sampleRange(openEnd:)`) until recovery closes it. The other spans (`mic_muted`, `mic_silent`,
/// `system_silent`, `gap`) hold only silence in the files, so a crash loses nothing there, and are marked when they
/// close; a `not_saved` span goes out when it is found and again as it grows. Frames inside a lost span leave
/// unvoiced. At pause every frame recorded so far leaves, then the `paused` mark. Both streams finish after `stop`.
final class MeetingRecorder: @unchecked Sendable {
    let events: AsyncStream<MeetingRecorderEvent>
    let levels: AsyncStream<TrackLevels>

    private static let drainInterval = DispatchTimeInterval.milliseconds(20)
    private static let housekeepingTicks = 50          // 1 s
    private static let permissionTicks = 250           // 5 s
    private static let levelWindowTicks = 500          // 10 s of diagnostics levels
    private static let syncNanos: UInt64 = 10_000_000_000
    private static let diagnosticsNanos: UInt64 = 60_000_000_000
    /// A silent or missing source is padded up to this far behind now, well past any buffering of a live source.
    private static let catchUpLagNanos: UInt64 = 1_000_000_000
    /// No buffer from either source this long after start: the timeline starts at the start anyway.
    private static let anchorAfterNanos: UInt64 = 1_000_000_000
    /// Me frames wait this long before they leave, for a dictation start reported late.
    private static let meHoldBackNanos: UInt64 = 1_500_000_000
    private static let vadBatchFrames = 5              // 100 ms per VAD event
    private static let frameMs = VoiceActivityDetector.frameSamples / MeetingTimeline.samplesPerMs
    private static let levelNanos: UInt64 = 60_000_000 // about 15 meter updates a second
    private static let recordedMsStep = 250
    private static let gapMarkSamples = MeetingTimeline.sample(fromMs: 3_000)
    private static let dropoutSamples = MeetingTimeline.sample(fromMs: CaptureRules.dropoutMs)
    /// A host time further ahead of now than this is not believed.
    private static let futureLimitNanos: UInt64 = 5_000_000_000
    /// Free space is read this often, on `capacityQueue`.
    private static let capacityCheckNanos: UInt64 = 60_000_000_000
    /// The watchdog asks the HAL whether others play only once the tap has been at zero this long.
    private static let othersPlayingCheckAfter: TimeInterval = 2

    private let meetingID: MeetingID
    private let files: MeetingFiles
    private let systemAudioWanted: Bool
    private let resumeAtSample: Int
    private let queue = DispatchQueue(label: "utter.meeting.audio", qos: .userInitiated)
    /// Free space reads, which can take a moment, stay off the audio queue.
    private let capacityQueue = DispatchQueue(label: "utter.meeting.storage", qos: .utility)
    /// Device list notices land here and only hop to `queue`: no HAL calls inside a listener.
    private let deviceListenerQueue = DispatchQueue(label: "utter.meeting.devices.listeners")
    private let log = Logger(subsystem: AppIdentity.bundleID, category: "meeting.audio")
    private let eventsContinuation: AsyncStream<MeetingRecorderEvent>.Continuation
    private let levelsContinuation: AsyncStream<TrackLevels>.Continuation

    // Everything below is confined to `queue`.
    private var phase = MeetingCapturePhase.idle
    private var aligner = TrackAligner()
    private var meProcessor = MeetingTrackProcessor(track: .me)
    private var themProcessor = MeetingTrackProcessor(track: .them)
    private var trackFiles: [Track: MeetingTrackFile] = [:]
    private var streams: [Track: SourceStream] = [.me: SourceStream(), .them: SourceStream()]
    private var scratch: [Float] = []
    private var mic: MeetingMicSource?
    private var tap: SystemAudioTap?
    private var routeObserver: OutputRouteProbe.Observer?
    private var timer: DispatchSourceTimer?
    private var ticks = 0
    private var startNanos: UInt64 = 0
    private var pausedAtNanos: UInt64 = 0
    private var pausedNanos: UInt64 = 0
    private var lastSyncNanos: UInt64 = 0
    private var lastDiagnosticsNanos: UInt64 = 0
    private var lastLevelNanos: UInt64 = 0
    private var lastRecordedMs = -1
    private var health: MeetingCaptureHealth
    private var lastHealth: MeetingCaptureHealth?
    private var hadTapBuild = false
    private var activity: MeetingRecordingActivity?
    // Microphone: the one chosen in Settings, and the one to start now (nil, the default, after the chosen one kept
    // failing).
    private let chosenMicUID: String?
    private var micUID: String?
    /// The chosen mic is the one running.
    private var onChosenMic = false
    private var chosenConnected = false
    private var deviceObserver: InputDevices.Observer?
    private var micAllowed = true
    private var micAttempts = 0
    private var micRetry: DispatchWorkItem?
    private var micWatch = MeetingMicWatch()
    private var micSilentSince: Int?
    // Storage: free space, failing writes, removed files, lost spans.
    private var storageWatch = MeetingStorageWatch()
    private var lostAudio: MeetingLostAudio
    /// Lost spans per track until the frames they cover have left, and those not marked yet.
    private var lostRanges: [Track: [Range<Int>]] = [:]
    private var unmarkedLost: [Range<Int>] = []
    private var lastCapacityNanos: UInt64 = 0
    private var capacityPending = false
    private var loggedFailures = 0
    private var failureLogs = 0
    // System audio and the zero watchdog (recording time: pauses left out).
    private var tapAttempts = 0
    private var tapRetry: DispatchWorkItem?
    private var watchdog = CaptureRules.ZeroWatchdog()
    private var lastSoundRecNanos: UInt64?
    private var lastSoundHostNanos: UInt64?
    private var silentSince: Int?
    // Dictation takes and the mute.
    private var spans: MeetingMeSpans
    // Padding while a source should deliver, for gap marks.
    private var outageStart: [Track: Int] = [:]
    // VAD frames on their way out.
    private var heldMe: [VADFrame] = []
    private var heldMeStart = 0
    private var pendingThem: [VADFrame] = []
    private var pendingThemStart = 0
    private var releasedVoicedMs: [Track: Int] = [.me: 0, .them: 0]
    // Meters and diagnostics.
    private var meter = TrackLevels()
    private var meterChanged = false
    private var report: MeetingDiagnosticsReport
    private var window: [Track: MeetingDiagnosticsReport.LevelStats] = [:]
    private var windowPower: [Track: Double] = [:]
    private var windowStartMs = 0
    private var result: MeetingRecordingResult?

    init(meetingID: MeetingID, files: MeetingFiles, microphoneUID: String?, systemAudio: Bool,
         resumeAtSample: Int = 0) {
        self.meetingID = meetingID
        self.files = files
        systemAudioWanted = systemAudio
        self.resumeAtSample = max(0, resumeAtSample)
        chosenMicUID = microphoneUID
        micUID = microphoneUID
        spans = MeetingMeSpans(meetingID: meetingID)
        lostAudio = MeetingLostAudio(meetingID: meetingID)
        (events, eventsContinuation) = AsyncStream.makeStream(of: MeetingRecorderEvent.self)
        (levels, levelsContinuation) = AsyncStream.makeStream(of: TrackLevels.self,
                                                              bufferingPolicy: .bufferingNewest(1))
        health = MeetingCaptureHealth(systemAudio: systemAudio ? .ok : .off, micRunning: false, headphones: nil,
                                      rebuilds: 0)
        report = MeetingDiagnosticsReport(startedAt: Date(), systemAudioRequested: systemAudio,
                                          permissionAtStart: systemAudio ? "unknown" : "off",
                                          systemAudio: health.systemAudio, microphoneChosen: microphoneUID != nil,
                                          resumeAtSample: max(0, resumeAtSample))
    }

    deinit {
        // Only reached when the owner never called `stop`: nothing else holds the recorder, so nothing runs on the
        // queue with it. Stops capture and keeps what was recorded.
        timer?.cancel()
        micRetry?.cancel()
        tapRetry?.cancel()
        routeObserver?.cancel()
        mic?.stop()
        tap?.stop()
        for file in trackFiles.values { file.close() }
        activity?.end()
        levelsContinuation.finish()
        eventsContinuation.finish()
    }

    // MARK: Public calls

    /// Creates or reopens both files, then starts the sources on the queue (mic first, then the tap). Throws when
    /// the files cannot be created, and `MeetingCaptureStartError.notIdle` when the recorder already started or
    /// stopped (nothing new records then).
    func start() throws {
        try queue.sync(execute: { try openFiles() })
        queue.async { [self] in startSources() }
    }

    func pause() { queue.async { [self] in pauseRecording() } }
    func resume() { queue.async { [self] in resumeRecording() } }

    /// Muted, the mic's audio is never kept: the Me file gets silence and a `mic_muted` mark covers the span.
    func setMicMuted(_ muted: Bool) { queue.async { [self] in setMuted(muted) } }

    /// A dictation take began at `hostTime` (mach host time of the key-down or the lock): its `dictated` mark goes
    /// out open once it has recorded something. A second start before the end belongs to the same take.
    func dictation(started hostTime: UInt64) {
        let nanos = AudioConvertHostTimeToNanos(hostTime)
        queue.async { [self] in
            guard phase.isLive else { return }
            emitMarks(spans.takeStarted(at: nanos, now: Self.nowNanos(), position: timelineSample))
        }
    }

    /// The open take ended at `hostTime` (mach host time; may be a little in the future). Its `dictated` mark goes
    /// out closed once that time has passed.
    func dictation(ended hostTime: UInt64) {
        let nanos = AudioConvertHostTimeToNanos(hostTime)
        queue.async { [self] in
            guard phase.isLive else { return }
            emitMarks(spans.takeEnded(at: nanos, now: Self.nowNanos(), position: timelineSample))
        }
    }

    /// Takes a playback boundary on the recorder's queue, after emitting any dictated marks due by this point.
    func playbackSampleLimit() async -> Int {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                let endSample = max(aligner.sampleCount(.me), aligner.sampleCount(.them))
                guard phase.isLive else {
                    continuation.resume(returning: endSample)
                    return
                }
                emitMarks(spans.tick(now: Self.nowNanos(), position: timelineSample))
                if case .terminated = eventsContinuation.yield(.playbackBarrier(endSample: endSample, continuation)) {
                    continuation.resume(returning: 0)
                }
            }
        }
    }

    /// Ends the recording: the last audio, the closing marks and VAD, both files padded to the stop time and synced,
    /// diagnostics written, both streams finished. Later calls return the same result.
    func stop() async -> MeetingRecordingResult {
        await withCheckedContinuation { (done: CheckedContinuation<MeetingRecordingResult, Never>) in
            queue.async { [self] in done.resume(returning: finish()) }
        }
    }

    // MARK: Start (queue)

    /// Throws `notIdle` when the recorder already started or stopped.
    private func openFiles() throws {
        let next = try phase.started()
        try files.ensureFolder(meetingID)
        var opened: [Track: MeetingTrackFile] = [:]
        do {
            for track in Track.allCases {
                opened[track] = try MeetingTrackFile.open(files.pcm(meetingID, track), files: files)
            }
            // Continue after the longer file: never truncate, never leave the tracks unequal.
            let begin = max(resumeAtSample, opened.values.map(\.appendedSamples).max() ?? 0)
            for file in opened.values { try file.pad(to: begin) }
            trackFiles = opened
            aligner = TrackAligner(startSample: begin)
            heldMeStart = begin
            pendingThemStart = begin
            windowStartMs = MeetingTimeline.ms(fromSample: begin)
            report.resumeAtSample = begin
        } catch {
            for file in opened.values { file.close() }
            throw error
        }
        startNanos = Self.nowNanos()
        lastSyncNanos = startNanos
        lastDiagnosticsNanos = startNanos
        report.startedAt = Date()
        activity = MeetingRecordingActivity()
        phase = next
    }

    private func startSources() {
        guard phase.isLive else { return }
        if aligner.startSample > 0 { emitPoint(.resumed, at: aligner.startSample) }
        // Mic first: it makes Yapnip a HAL client, so the tap can leave Yapnip out by its process object as well.
        mic = MeetingMicSource(queue: queue) { [weak self] in self?.micConfigurationChanged() }
        if let chosen = chosenMicUID {
            chosenConnected = InputDevices.deviceID(forUID: chosen) != nil
            deviceObserver = InputDevices.observe(on: deviceListenerQueue) { [weak self] in
                guard let recorder = self else { return }
                recorder.queue.async { recorder.devicesChanged() }
            }
        }
        startMic(reason: "start")
        if systemAudioWanted {
            let permission = AudioCapturePermission.status()
            report.permissionAtStart = "\(permission)"
            // Granted, zeros are likelier a quiet call than a deaf tap: the silent verdict waits longer.
            if permission == .granted {
                watchdog = CaptureRules.ZeroWatchdog(silentAfter: CaptureRules.ZeroWatchdog.grantedSilentAfter)
            }
            if permission == .denied || permission == .notAsked {
                // Never prompt in the middle of a call: mic only, and the window offers the fix.
                health.systemAudio = .denied
                log.notice("system audio not allowed; recording the mic only")
            } else {
                startTap()
            }
        }
        report.systemAudio = health.systemAudio
        routeObserver = OutputRouteProbe.observe(on: queue) { [weak self] in self?.routeChanged() }
        routeChanged()
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now() + Self.drainInterval, repeating: Self.drainInterval, leeway: .milliseconds(5))
        source.setEventHandler { [weak self] in self?.tick() }
        source.resume()
        timer = source
        checkCapacity(now: startNanos)
        emitHealth()
        writeDiagnostics()
        log.info("meeting recording started at sample \(self.aligner.startSample, privacy: .public), system audio \(self.health.systemAudio.rawValue, privacy: .public)")
    }

    /// Starts what was not allowed at start once its permission is granted (checked every 5 s).
    private func recheckPermissions() {
        if systemAudioWanted, tap == nil, health.systemAudio == .denied, AudioCapturePermission.status() == .granted {
            log.notice("system audio allowed during the meeting; starting the tap")
            watchdog = CaptureRules.ZeroWatchdog(silentAfter: CaptureRules.ZeroWatchdog.grantedSilentAfter)
            startTap()
            report.systemAudio = health.systemAudio
        }
        if !micAllowed, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized {
            log.notice("microphone allowed during the meeting; starting it")
            micAllowed = true
            micAttempts = 0
            startMic(reason: "allowed")
        }
    }

    // MARK: Microphone (queue)

    private func startMic(reason: String) {
        guard phase.isLive, let mic else { return }
        micRetry?.cancel()
        micRetry = nil
        let began = Self.nowNanos()
        do {
            let started = try mic.start(microphoneUID: micUID)
            noteMicStart(reason: reason, began: began, started: started, failure: nil)
            micAttempts = 0
            streams[.me]?.reset()
            health.micRunning = true
            onChosenMic = micUID != nil && !started.usedDefault
        } catch {
            let failure = (error as? MeetingMicSource.Failure) ?? .noInput
            noteMicStart(reason: reason, began: began, started: nil, failure: failure.code)
            health.micRunning = false
            onChosenMic = false
            if failure == .notAuthorized {
                micAllowed = false
                log.error("meeting mic not authorized; recording without it")
            } else {
                scheduleMicRetry()
            }
        }
        emitHealth()
    }

    private func scheduleMicRetry() {
        micAttempts += 1
        if micAttempts >= 2, micUID != nil {
            // A chosen mic that keeps failing gives way to the default, until it comes back (`devicesChanged`).
            micUID = nil
            log.notice("the chosen microphone will not start; using the default")
        }
        let delay = CaptureRules.micRetryDelay(attempt: micAttempts)
        if micAttempts <= 3 || micAttempts % 12 == 0 {
            log.notice("meeting mic retry \(self.micAttempts, privacy: .public) in \(delay, privacy: .public) s")
        }
        let work = DispatchWorkItem { [weak self] in self?.startMic(reason: "retry") }
        micRetry = work
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// A device came or went, or the default input changed: a chosen mic that has just come back is tried again
    /// while the default stands in for it.
    private func devicesChanged() {
        guard phase.isLive, let chosen = chosenMicUID else { return }
        let connected = InputDevices.deviceID(forUID: chosen) != nil
        defer { chosenConnected = connected }
        guard micAllowed, CaptureRules.retryChosenMic(chosen: true, onDefault: !onChosenMic,
                                                      wasConnected: chosenConnected, isConnected: connected)
        else { return }
        log.notice("the chosen microphone is back; switching to it")
        flushSource(.me)
        micUID = chosen
        micAttempts = 0
        startMic(reason: "chosen back")
    }

    /// The engine stopped for a device or format change: what it delivered is written out, then the same engine
    /// restarts, and a new engine only when that fails.
    private func micConfigurationChanged() {
        guard phase.isLive, let mic, micAllowed else { return }
        flushSource(.me)
        let began = Self.nowNanos()
        do {
            let started = try mic.restart()
            noteMicStart(reason: "configuration change", began: began, started: started, failure: nil)
            micAttempts = 0
            streams[.me]?.reset()
            health.micRunning = true
            emitHealth()
        } catch {
            let failure = (error as? MeetingMicSource.Failure) ?? .noInput
            noteMicStart(reason: "configuration change", began: began, started: nil, failure: failure.code)
            startMic(reason: "rebuild")
        }
    }

    private func noteMicStart(reason: String, began: UInt64, started: MeetingMicSource.Started?, failure: String?) {
        let entry = MeetingDiagnosticsReport.MicStart(
            atMs: sessionMs(began), reason: reason, attempt: micAttempts, failure: failure,
            sampleRate: started?.sampleRate, channels: started?.channels, usedDefault: started?.usedDefault,
            transport: started?.transport, startMs: Int((Self.nowNanos() &- began) / 1_000_000))
        MeetingDiagnosticsReport.append(entry, to: &report.micStarts)
    }

    // MARK: System audio (queue)

    private func startTap() {
        let newTap = SystemAudioTap(queue: queue) { [weak self] change in self?.buildTap(reason: change.rawValue) }
        newTap.startListening()
        tap = newTap
        health.systemAudio = .ok
        buildTap(reason: "start")
    }

    /// Builds (or rebuilds) the tap after writing out what the old chain delivered. Failures are retried on the
    /// mic's schedule: 1, 2 and 4 s, then every 5 s.
    private func buildTap(reason: String) {
        guard phase.isLive, let tap else { return }
        tapRetry?.cancel()
        tapRetry = nil
        flushSource(.them)
        let began = Self.nowNanos()
        // The zero watchdog counts from the first build; later builds keep the count going.
        if lastSoundRecNanos == nil { noteSound(now: began) }
        var entry = MeetingDiagnosticsReport.TapBuild(atMs: sessionMs(began), reason: reason, buildMs: 0)
        do {
            let format = try tap.build()
            streams[.them]?.reset()
            if hadTapBuild { health.rebuilds += 1 }
            hadTapBuild = true
            tapAttempts = 0
            entry.sampleRate = format.sampleRate
            entry.tapRate = format.tapRate
            entry.channels = format.channels
            entry.interleaved = format.interleaved
            entry.outputTransport = format.outputTransport
            if reason != "start" { log.notice("tap rebuilt: \(reason, privacy: .public)") }
        } catch {
            let failure = error as? SystemAudioTap.Failure
            let step = failure?.step.rawValue ?? "unknown"
            let status = failure?.status ?? 0
            entry.failedStep = step
            entry.status = status
            tapAttempts += 1
            let delay = CaptureRules.micRetryDelay(attempt: tapAttempts)
            if tapAttempts <= 3 || tapAttempts % 12 == 0 {
                log.error("tap failed at \(step, privacy: .public): \(status, privacy: .public); retry \(self.tapAttempts, privacy: .public) in \(delay, privacy: .public) s")
            }
            let work = DispatchWorkItem { [weak self] in self?.buildTap(reason: "retry") }
            tapRetry = work
            queue.asyncAfter(deadline: .now() + delay, execute: work)
        }
        entry.buildMs = Int((Self.nowNanos() &- began) / 1_000_000)
        MeetingDiagnosticsReport.append(entry, to: &report.tapBuilds)
        emitHealth()
    }

    /// The tap delivered something other than exact zeros.
    private func noteSound(now: UInt64) {
        lastSoundRecNanos = recordingNanos(now)
        lastSoundHostNanos = now
    }

    /// NOTETAKER.md 2.2: exact zeros for 20 s while another process plays rebuild the chain (backing off), and two
    /// deaf rebuilds make system audio `.silent` until sound comes back.
    private func observeWatchdog(now: UInt64) {
        guard phase == .recording, tap != nil, let lastSound = lastSoundRecNanos else { return }
        let rec = recordingNanos(now)
        let zeroRun = Double(rec &- min(rec, lastSound)) / 1_000_000_000
        let playing = zeroRun >= Self.othersPlayingCheckAfter && SystemAudioTap.othersPlaying()
        let action = watchdog.observe(zeroRun: zeroRun, othersPlaying: playing,
                                      at: Date(timeIntervalSinceReferenceDate: Double(rec) / 1_000_000_000))
        guard action != .none else { return }
        let event = MeetingDiagnosticsReport.WatchdogEvent(atMs: sessionMs(now), action: "\(action)",
                                                           zeroRunMs: Int(zeroRun * 1_000), othersPlaying: playing)
        MeetingDiagnosticsReport.append(event, to: &report.watchdog)
        switch action {
        case .none:
            break
        case .rebuild:
            buildTap(reason: "zero watchdog")
        case .silent:
            log.error("system audio silent after \(self.watchdog.rebuilds, privacy: .public) rebuilds; mic only")
            health.systemAudio = .silent
            report.systemAudio = .silent
            silentSince = timelineSample(lastSoundHostNanos ?? now)
            outageStart[.them] = nil
            emitHealth()
        case .recovered:
            log.notice("system audio heard again")
            closeSilentSpan(at: timelineSample(lastSoundHostNanos ?? now))
            health.systemAudio = .ok
            report.systemAudio = .ok
            emitHealth()
        }
    }

    private func closeSilentSpan(at end: Int) {
        guard let start = silentSince else { return }
        silentSince = nil
        guard end > start else { return }
        emitMark(.systemSilent, track: .them, from: start, to: end)
    }

    // MARK: Pause, mute, route (queue)

    private func pauseRecording() {
        guard phase == .recording else { return }
        let now = Self.nowNanos()
        emitMarks(spans.tick(now: now, position: timelineSample))
        drainSources(now: now, cutoff: now)
        for track in Track.allCases { flushTail(track) }
        closeMicSilent(at: timelineSample(now))
        micWatch.pause()
        health.mic = nil
        emitHealth()
        aligner.pause(hostNanos: now)
        phase = .paused
        pausedAtNanos = now
        report.pauses += 1
        // Nothing after `now` is recorded: takes end here, and an open take carries on from the resume position,
        // where its mark goes out open again once it records.
        emitMarks(spans.paused(at: now, position: timelineSample))
        syncFiles()
        releaseVAD(now: now, flush: true)
        emitPoint(.paused, at: timelineSample(now))
        meter = .silent
        meterChanged = false
        levelsContinuation.yield(.silent)
    }

    private func resumeRecording() {
        guard phase == .paused else { return }
        let now = Self.nowNanos()
        // Audio captured while paused is never kept.
        discardRings(now: now)
        for stream in streams.values { stream.reset() }
        aligner.resume(hostNanos: now)
        pausedNanos &+= now &- pausedAtNanos
        phase = .recording
        // A take still open records from here on: its mark goes out open, at the resume position, once it has.
        emitMarks(spans.resumed(at: now, position: timelineSample))
    }

    /// Muted, the Me file gets silence and `MeetingMeSpans` marks the span `mic_muted` when it ends.
    private var muted: Bool { spans.isMuted }

    private func setMuted(_ newValue: Bool) {
        guard phase.isLive, newValue != muted else { return }
        let now = Self.nowNanos()
        if newValue {
            if phase == .recording {
                drainSources(now: now, cutoff: now, only: .me)
                flushTail(.me)
            }
            closeMicSilent(at: timelineSample(now))
            spans.muted(at: now, position: timelineSample)
            meter.me = 0
            meterChanged = true
        } else {
            if let ring = mic?.ring { _ = ring.drain(into: &scratch) }
            streams[.me]?.reset()
            emitMarks(spans.unmuted(at: now, position: timelineSample))
        }
        outageStart[.me] = nil
    }

    private func routeChanged() {
        guard phase.isLive else { return }
        let route = OutputRouteProbe.route()
        health.headphones = route.headphones
        let change = MeetingDiagnosticsReport.RouteChange(atMs: sessionMs(Self.nowNanos()), headphones: route.headphones,
                                                          transport: route.transport, dataSource: route.dataSource)
        var last = report.routes.last
        last?.atMs = change.atMs
        if last != change { MeetingDiagnosticsReport.append(change, to: &report.routes) }
        emitHealth()
    }

    // MARK: The drain (queue)

    private func tick() {
        guard phase.isLive else { return }
        let now = Self.nowNanos()
        ticks += 1
        if phase == .recording {
            if !aligner.hasOrigin, now &- startNanos >= Self.anchorAfterNanos { aligner.anchor(hostNanos: startNanos) }
            // Takes that have ended become exact spans, and takes that have recorded get their open mark, before
            // the audio they cover is processed.
            emitMarks(spans.tick(now: now, position: timelineSample))
            drainSources(now: now)
            catchUp(now: now)
            releaseVAD(now: now, flush: false)
            emitMeter(now: now)
            emitRecordedMs()
        } else {
            emitMarks(spans.tick(now: now, position: timelineSample))
            discardRings(now: now)
            releaseVAD(now: now, flush: true)
        }
        if ticks % Self.housekeepingTicks == 0 { housekeeping(now: now) }
        if ticks % Self.permissionTicks == 0 { recheckPermissions() }
        if ticks % Self.levelWindowTicks == 0 { closeLevelWindow() }
    }

    /// Drains the rings, resamples and places both sources in host-time order (the earlier first, so meeting time 0
    /// is the first buffer from either). With a cutoff, audio captured after it is dropped.
    private func drainSources(now: UInt64, cutoff: UInt64? = nil, only: Track? = nil) {
        var batches: [(track: Track, samples: [Int16], host: UInt64, dropout: Bool)] = []
        for track in Track.allCases where only == nil || only == track {
            guard let batch = drain(track, now: now, cutoff: cutoff) else { continue }
            batches.append((track, batch.samples, batch.host, batch.dropout))
        }
        batches.sort { $0.host < $1.host }
        for batch in batches {
            place(batch.samples, track: batch.track, hostNanos: batch.host, dropout: batch.dropout)
        }
    }

    /// The ring's audio resampled, stamped with its host time; `dropout` when the ring overflowed by 300 ms or more
    /// first (the batch's host time moved on by what was lost, so placing it pads the hole).
    private func drain(_ track: Track, now: UInt64, cutoff: UInt64?)
        -> (samples: [Int16], host: UInt64, dropout: Bool)? {
        guard let ring = ring(for: track), let stream = streams[track] else { return nil }
        let batch = ring.drain(into: &scratch)
        if batch.dropped > 0 {
            stats(track) { $0.ringOverflowSamples += batch.dropped }
            log.error("meeting \(track.rawValue, privacy: .public) ring overflowed: \(batch.dropped, privacy: .public) samples")
        }
        let dropout = CaptureRules.isDropout(droppedSamples: batch.dropped, sampleRate: ring.sampleRate)
        guard batch.count > 0 else { return nil }
        if track == .them, batch.peak > 0 { noteSound(now: now) }
        if track == .me, muted { return nil }
        let duration = UInt64(Double(batch.count) / ring.sampleRate * 1_000_000_000)
        var host = AudioConvertHostTimeToNanos(batch.hostTime)
        if batch.hostTime == 0 || host > now &+ Self.futureLimitNanos { host = now &- min(now, duration) }
        if track == .me, batch.peak > 0 { heardMe(at: host, now: now) }
        var count = scratch.count
        if let cutoff {
            guard host < cutoff else { return nil }
            count = min(count, Int((Double(cutoff - host) * ring.sampleRate / 1_000_000_000).rounded(.up)))
        }
        let converted = stream.convert(scratch[..<count], sampleRate: ring.sampleRate, hostNanos: host)
        return converted.samples.isEmpty ? nil : (converted.samples, converted.host, dropout)
    }

    /// Writes out everything a source delivered, its converter's tail included: before a restart or a rebuild.
    private func flushSource(_ track: Track) {
        guard phase == .recording else { return }
        if let batch = drain(track, now: Self.nowNanos(), cutoff: nil) {
            place(batch.samples, track: track, hostNanos: batch.host, dropout: batch.dropout)
        }
        flushTail(track)
    }

    /// Places what the converter still holds; its next batch starts a fresh stream.
    private func flushTail(_ track: Track) {
        guard let tail = streams[track]?.flush(), !tail.samples.isEmpty, phase == .recording else { return }
        place(tail.samples, track: track, hostNanos: tail.host)
    }

    /// Empties the rings without keeping anything (while paused), still listening for the watchdog.
    private func discardRings(now: UInt64) {
        for track in Track.allCases {
            guard let ring = ring(for: track) else { continue }
            let batch = ring.drain(into: &scratch)
            if track == .them, batch.peak > 0 { noteSound(now: now) }
        }
    }

    private func ring(for track: Track) -> MonoRing? { track == .me ? mic?.ring : tap?.ring }

    /// Pads a source that has fallen more than the catch-up lag behind now, so its file keeps in step.
    private func catchUp(now: UInt64) {
        guard aligner.hasOrigin, now > Self.catchUpLagNanos else { return }
        for track in Track.allCases { place([], track: track, hostNanos: now - Self.catchUpLagNanos) }
    }

    /// `dropout`: the samples follow a ring overflow that lost 300 ms or more, padded here.
    private func place(_ samples: [Int16], track: Track, hostNanos: UInt64, dropout: Bool = false) {
        let before = aligner.sampleCount(track)
        let out = aligner.place(samples, track: track, hostNanos: hostNanos)
        let padded = max(0, out.count - samples.count)
        if padded > 0 {
            stats(track) {
                $0.paddedSamples += padded
                $0.pads += 1
            }
        } else if out.count < samples.count {
            stats(track) {
                $0.droppedSamples += samples.count - out.count
                $0.drops += 1
            }
        }
        if samples.isEmpty {
            if padded > 0, expectsAudio(track), outageStart[track] == nil { outageStart[track] = before }
        } else if let start = outageStart[track] ?? (padded > 0 ? before : nil) {
            outageStart[track] = nil
            closeOutage(track, from: start, to: before + padded, dropout: dropout)
        }
        guard !out.isEmpty else { return }
        append(out, track: track, at: before)
    }

    /// Whether silence on the track means something is wrong, rather than mute or the user's choice. You are expected
    /// even without microphone access: those spans are not recorded, and say so.
    private func expectsAudio(_ track: Track) -> Bool {
        track == .me ? !muted : tap != nil && health.systemAudio == .ok
    }

    /// A `gap` mark for padding that lasted 3 s while the track was expected, or for the hole of a dropout.
    private func closeOutage(_ track: Track, from start: Int, to end: Int, dropout: Bool = false) {
        if dropout, end - start >= Self.dropoutSamples {
            health.dropouts += 1
            report.dropouts = (report.dropouts ?? 0) + 1
            log.error("meeting \(track.rawValue, privacy: .public) audio dropped: \(MeetingTimeline.ms(fromSample: end - start), privacy: .public) ms")
            emitHealth()
        } else {
            guard expectsAudio(track), end - start >= Self.gapMarkSamples else { return }
        }
        report.gapMarks += 1
        emitMark(.gap, track: track, from: start, to: end)
    }

    /// Appends to the track's file and runs its VAD over exactly those samples.
    private func append(_ samples: [Int16], track: Track, at start: Int) {
        trackFiles[track]?.append(samples)
        collectLost(track)
        let result = track == .me
            ? meProcessor.process(samples, startSample: start, unvoiced: spans.forcedRanges(position: timelineSample))
            : themProcessor.process(samples, startSample: start, unvoiced: [])
        let batch = result.batch
        noteLevels(batch.frames, track: track)
        if let level = result.level {
            meter[track] = track == .me && muted ? 0 : level
            meterChanged = true
        }
        guard !batch.frames.isEmpty else { return }
        let size = VoiceActivityDetector.frameSamples
        if track == .me {
            if heldMe.isEmpty || heldMeStart + heldMe.count * size != batch.startSample {
                if !heldMe.isEmpty { releaseMe(count: heldMe.count) }
                heldMeStart = batch.startSample
            }
            heldMe.append(contentsOf: batch.frames)
        } else {
            if pendingThem.isEmpty || pendingThemStart + pendingThem.count * size != batch.startSample {
                if !pendingThem.isEmpty { releaseThem(count: pendingThem.count) }
                pendingThemStart = batch.startSample
            }
            pendingThem.append(contentsOf: batch.frames)
        }
    }

    // MARK: Spans and marks (queue)

    /// Saves marks in the order they came.
    private func emitMarks(_ marks: [MeetingMark]) {
        for mark in marks { emit(.mark(mark)) }
    }

    /// The mic delivered something other than exact zeros at `host`: a `mic_silent` span ends there.
    private func heardMe(at host: UInt64, now: UInt64) {
        micWatch.heard(at: now)
        if let start = micSilentSince { closeMicSilent(at: max(start, timelineSample(host))) }
    }

    private func closeMicSilent(at end: Int) {
        guard let start = micSilentSince else { return }
        micSilentSince = nil
        guard end > start else { return }
        report.micSilentSpans = (report.micSilentSpans ?? 0) + 1
        emitMark(.micSilent, track: .me, from: start, to: end)
    }

    /// A span from timeline samples: the start rounded down and the end up to whole milliseconds, so the range
    /// `MeetingMark.sampleRange` gives back covers every sample.
    private func emitMark(_ kind: MeetingMarkKind, track: Track?, from start: Int, to end: Int) {
        let startMs = MeetingTimeline.ms(fromSample: max(0, start))
        let endMs = (max(start, end) + MeetingTimeline.samplesPerMs - 1) / MeetingTimeline.samplesPerMs
        emit(.mark(MeetingMark(meetingID: meetingID, kind: kind, track: track, startMs: startMs, endMs: endMs)))
    }

    /// A mark at one position of the timeline, for both tracks (`paused`, `resumed`).
    private func emitPoint(_ kind: MeetingMarkKind, at sample: Int) {
        let ms = MeetingTimeline.ms(fromSample: max(0, sample))
        emit(.mark(MeetingMark(meetingID: meetingID, kind: kind, startMs: ms, endMs: ms)))
    }

    /// The timeline sample for a host time, never before this recording's start.
    private func timelineSample(_ hostNanos: UInt64) -> Int {
        max(aligner.startSample, aligner.position(hostNanos: hostNanos) ?? aligner.startSample)
    }

    // MARK: VAD out (queue)

    /// Them frames leave in 100 ms batches once their samples are in the file. Me frames leave once in the file,
    /// older than the hold-back and before any open or still-running take, with every dictated span known by then
    /// applied. `flush` (pause and stop, after the files were synced) releases everything but an open take.
    private func releaseVAD(now: UInt64, flush: Bool) {
        let size = VoiceActivityDetector.frameSamples
        let themReady = flush
            ? pendingThem.count : max(0, min(pendingThem.count, (written(.them) - pendingThemStart) / size))
        if themReady >= Self.vadBatchFrames || (flush && themReady > 0) { releaseThem(count: themReady) }
        guard !heldMe.isEmpty else { return }
        let limit = spans.releaseLimit(
            flush ? Int.max : min(written(.me), timelineSample(now &- min(now, Self.meHoldBackNanos))),
            position: timelineSample)
        let releasable = max(0, min(heldMe.count, (limit - heldMeStart) / size))
        if releasable >= Self.vadBatchFrames || (flush && releasable > 0) { releaseMe(count: releasable) }
    }

    /// Samples of the track already handed to the file system.
    private func written(_ track: Track) -> Int { trackFiles[track]?.fileSamples ?? 0 }

    private func releaseThem(count: Int) {
        var frames = Array(pendingThem.prefix(count))
        Self.unvoice(&frames, from: pendingThemStart, in: lostRanges[.them] ?? [])
        let batch = TrackVADBatch(track: .them, startSample: pendingThemStart, frames: frames)
        releasedVoicedMs[.them, default: 0] += frames.filter(\.voiced).count * Self.frameMs
        pendingThem.removeFirst(count)
        pendingThemStart = batch.endSample
        emit(.vad(batch))
        lostRanges[.them]?.removeAll { $0.upperBound <= pendingThemStart }
    }

    private func releaseMe(count: Int) {
        var frames = Array(heldMe.prefix(count))
        Self.unvoice(&frames, from: heldMeStart, in: spans.knownRanges + (lostRanges[.me] ?? []))
        let batch = TrackVADBatch(track: .me, startSample: heldMeStart, frames: frames)
        releasedVoicedMs[.me, default: 0] += frames.filter(\.voiced).count * Self.frameMs
        heldMe.removeFirst(count)
        heldMeStart = batch.endSample
        emit(.vad(batch))
        pruneRanges()
    }

    /// Spans that end before every frame still to come no longer matter.
    private func pruneRanges() {
        spans.prune(below: min(heldMeStart, meProcessor.nextFrameStart))
        lostRanges[.me]?.removeAll { $0.upperBound <= heldMeStart }
    }

    /// Frames leaving inside known spans (dictated, muted, or audio that never reached the file) are not voice.
    private static func unvoice(_ frames: inout [VADFrame], from start: Int, in ranges: [Range<Int>]) {
        guard !ranges.isEmpty else { return }
        let size = VoiceActivityDetector.frameSamples
        for index in frames.indices where frames[index].voiced {
            let frameStart = start + index * size
            if MeetingTrackProcessor.overlaps(frameStart..<(frameStart + size), ranges) { frames[index].voiced = false }
        }
    }

    // MARK: Output (queue)

    private func emit(_ event: MeetingRecorderEvent) { eventsContinuation.yield(event) }

    private func emitHealth() {
        guard health != lastHealth else { return }
        lastHealth = health
        emit(.health(health))
    }

    private func emitMeter(now: UInt64) {
        guard meterChanged, now &- lastLevelNanos >= Self.levelNanos else { return }
        meterChanged = false
        lastLevelNanos = now
        if muted { meter.me = 0 }
        levelsContinuation.yield(meter)
    }

    private func emitRecordedMs() {
        let ms = MeetingTimeline.ms(fromSample: max(aligner.sampleCount(.me), aligner.sampleCount(.them)))
        guard ms / Self.recordedMsStep != lastRecordedMs / Self.recordedMsStep else { return }
        lastRecordedMs = ms
        emit(.recordedMs(ms))
    }

    // MARK: Housekeeping (queue)

    private func housekeeping(now: UInt64) {
        // A mic engine that stopped without a configuration change notice.
        if let mic, health.micRunning, !mic.isRunning, micRetry == nil { micConfigurationChanged() }
        let expired = spans.expireOpenTake(now: now, position: timelineSample)
        if expired.expired { log.error("a dictation take had no end after 20 minutes; closing it") }
        emitMarks(expired.marks)
        observeWatchdog(now: now)
        observeMic(now: now)
        observeStorage(now: now)
        if now &- lastSyncNanos >= Self.syncNanos { syncFiles() }
        if now &- lastDiagnosticsNanos >= Self.diagnosticsNanos { writeDiagnostics() }
    }

    /// The mic watch, once a second while recording: a problem in the health, and the start of a `mic_silent` span.
    private func observeMic(now: UInt64) {
        guard phase == .recording,
              micWatch.observe(allowed: micAllowed, running: mic?.isRunning ?? false, muted: muted, at: now)
        else { return }
        let problem = micWatch.problem
        if problem == .silent, micSilentSince == nil {
            micSilentSince = timelineSample(micWatch.quietSince ?? now)
        } else if problem != .silent {
            closeMicSilent(at: timelineSample(now))
        }
        log.notice("meeting mic problem: \(problem.map { "\($0)" } ?? "none", privacy: .public)")
        health.mic = problem
        emitHealth()
    }

    /// Lost audio becomes `not_saved` marks and a failing-writes problem; free space is read once a minute while live.
    private func observeStorage(now: UInt64) {
        emitMarks(lostAudio.add(unmarkedLost))
        unmarkedLost.removeAll()
        let lostSamples = trackFiles.values.map(\.lostSamples).max() ?? 0
        let lostMs = (lostSamples + MeetingTimeline.samplesPerMs - 1) / MeetingTimeline.samplesPerMs
        storageWatch.observe(lostMs: lostMs, at: now)
        let failures = trackFiles.values.reduce(0) { $0 + $1.failures }
        if failures > loggedFailures {
            loggedFailures = failures
            failureLogs += 1
            if failureLogs <= 3 || failureLogs % 60 == 0 {
                let code = trackFiles.values.map(\.lastError).max() ?? 0
                log.error("pcm writes failing: \(failures, privacy: .public) batches, \(lostMs, privacy: .public) ms lost, errno \(code, privacy: .public)")
            }
        }
        if phase.isLive, now &- lastCapacityNanos >= Self.capacityCheckNanos { checkCapacity(now: now) }
        updateStorageHealth()
    }

    /// The track file's new lost spans, taken as soon as a write lost them, before any frame they cover can leave.
    private func collectLost(_ track: Track) {
        guard let file = trackFiles[track], file.hasLost else { return }
        let lost = file.takeLost()
        lostRanges[track, default: []] += lost
        unmarkedLost += lost
    }

    /// Reads the free space off the queue; the answer comes back to it.
    private func checkCapacity(now: UInt64) {
        guard !capacityPending else { return }
        capacityPending = true
        lastCapacityNanos = now
        let base = files.base
        capacityQueue.async { [weak self] in
            let available = MeetingStorage.availableBytes(at: base)
            guard let recorder = self else { return }
            recorder.queue.async { recorder.capacityChecked(available) }
        }
    }

    private func capacityChecked(_ available: Int64?) {
        capacityPending = false
        guard phase.isLive else { return }
        storageWatch.observe(availableBytes: available)
        if case .low(let minutes)? = storageWatch.problem {
            report.lowestMinutesLeft = min(report.lowestMinutesLeft ?? minutes, minutes)
        }
        updateStorageHealth()
    }

    private func updateStorageHealth() {
        let problem = storageWatch.problem
        guard problem != health.storage else { return }
        if Self.code(problem) != Self.code(health.storage) {
            log.notice("meeting storage: \(Self.code(problem), privacy: .public)")
        }
        health.storage = problem
        emitHealth()
    }

    private static func code(_ problem: MeetingStorageProblem?) -> String {
        switch problem {
        case nil: "none"
        case .low?: "low"
        case .writeFailing?: "write failing"
        case .syncFailed?: "sync failed"
        case .finalSizeFailed?: "final size failed"
        case .filesRemoved?: "files removed"
        }
    }

    /// Track files deleted or moved away are put back while the meetings database is there (a meeting deleted with
    /// everything else is not brought back); otherwise the health says they are gone.
    private func checkFilesAtPath() {
        let allowed = FileManager.default.fileExists(atPath: files.database.path)
        var missing = false
        for (track, file) in trackFiles {
            switch file.restoreIfMissing(allowed: allowed, prepare: { try files.ensureFolder(meetingID) }) {
            case .present:
                break
            case .restored:
                health.restoredFiles += 1
                report.restores = (report.restores ?? 0) + 1
                log.error("meeting \(track.rawValue, privacy: .public) file was deleted or moved; put back")
            case .missing:
                missing = true
            }
        }
        storageWatch.observe(filesRemoved: missing)
        updateStorageHealth()
        emitHealth()
    }

    private func syncFiles() {
        lastSyncNanos = Self.nowNanos()
        checkFilesAtPath()
        for (track, file) in trackFiles {
            file.sync()
            collectLost(track)
        }
        report.syncs += 1
        storageWatch.observe(syncFailed: trackFiles.values.contains(where: \.syncFailed))
        observeStorage(now: lastSyncNanos)
    }

    private func noteLevels(_ frames: [VADFrame], track: Track) {
        guard !frames.isEmpty else { return }
        var stats = window[track] ?? MeetingDiagnosticsReport.LevelStats()
        var power = windowPower[track] ?? 0
        for frame in frames {
            stats.frames += 1
            if frame.voiced { stats.voicedFrames += 1 }
            if frame.rmsDBFS <= -120 { stats.silentFrames += 1 }
            stats.peakDBFS = max(stats.peakDBFS, frame.rmsDBFS)
            power += pow(10, Double(frame.rmsDBFS) / 10)
        }
        window[track] = stats
        windowPower[track] = power
    }

    private func closeLevelWindow() {
        func finished(_ track: Track) -> MeetingDiagnosticsReport.LevelStats {
            var stats = window[track] ?? MeetingDiagnosticsReport.LevelStats()
            if stats.frames > 0, let power = windowPower[track], power > 0 {
                stats.meanDBFS = max(-120, Float(10 * log10(power / Double(stats.frames))))
            }
            return stats
        }
        let entry = MeetingDiagnosticsReport.LevelWindow(startMs: windowStartMs, me: finished(.me), them: finished(.them))
        if entry.me.frames > 0 || entry.them.frames > 0 {
            MeetingDiagnosticsReport.append(entry, to: &report.levels, limit: MeetingDiagnosticsReport.maxLevelWindows)
        }
        window.removeAll()
        windowPower.removeAll()
        windowStartMs = MeetingTimeline.ms(fromSample: max(aligner.sampleCount(.me), aligner.sampleCount(.them)))
    }

    private func stats(_ track: Track, _ change: (inout MeetingDiagnosticsReport.TrackStats) -> Void) {
        if track == .me { change(&report.me) } else { change(&report.them) }
    }

    private func writeDiagnostics() {
        lastDiagnosticsNanos = Self.nowNanos()
        for track in Track.allCases {
            let lost = trackFiles[track]?.lostSamples ?? 0
            stats(track) { $0.lostSamples = lost }
        }
        report.writeFailures = trackFiles.values.reduce(0) { $0 + $1.failures }
        let syncFailures = trackFiles.values.reduce(0) { $0 + $1.syncFailures }
        if syncFailures > 0 { report.syncFailures = syncFailures }
        let finalSizeFailures = trackFiles.values.filter(\.finalSizeFailed).count
        if finalSizeFailures > 0 { report.finalSizeFailures = finalSizeFailures }
        report.dictatedSpans = spans.dictatedSpans
        report.mutedSpans = spans.mutedSpans
        report.recordedMs = MeetingTimeline.ms(fromSample: max(aligner.sampleCount(.me), aligner.sampleCount(.them)))
        MeetingDiagnostics.write(report, meetingID: meetingID, files: files)
    }

    // MARK: Stop (queue)

    private func finish() -> MeetingRecordingResult {
        if let result { return result }
        let now = Self.nowNanos()
        timer?.cancel()
        timer = nil
        micRetry?.cancel()
        micRetry = nil
        tapRetry?.cancel()
        tapRetry = nil
        routeObserver?.cancel()
        routeObserver = nil
        deviceObserver = nil
        guard phase.isLive else {
            phase = .stopped
            return close(MeetingRecordingResult(recordedMs: 0, voicedMs: [.me: 0, .them: 0],
                                                samples: [.me: 0, .them: 0]))
        }
        // Sources stop first so nothing more arrives; their rings keep the last audio.
        mic?.stop()
        tap?.stop()
        if phase == .recording {
            emitMarks(spans.tick(now: now, position: timelineSample))
            drainSources(now: now)
            for track in Track.allCases { flushTail(track) }
        }
        // Every span closes at the stop, marks before the VAD they cover.
        emitMarks(spans.stopped(at: now, position: timelineSample))
        let stopPosition = timelineSample(now)
        closeSilentSpan(at: stopPosition)
        closeMicSilent(at: stopPosition)
        // Both tracks end together; the padding goes through the VAD like everything else in the files.
        let padding = aligner.finish(hostNanos: now)
        for track in Track.allCases {
            guard let pad = padding[track], !pad.isEmpty else { continue }
            append(pad, track: track, at: aligner.sampleCount(track) - pad.count)
        }
        for (track, start) in outageStart { closeOutage(track, from: start, to: aligner.sampleCount(track)) }
        outageStart.removeAll()
        // Everything reaches the files before the last VAD leaves: files deleted since the last sync come back
        // first, and the last losses are marked.
        checkFilesAtPath()
        for (track, file) in trackFiles {
            file.close()
            collectLost(track)
        }
        phase = .stopped
        storageWatch.observe(syncFailed: trackFiles.values.contains(where: \.syncFailed))
        storageWatch.observe(finalSizeFailed: trackFiles.values.contains(where: \.finalSizeFailed))
        observeStorage(now: now)
        emitMarks(lostAudio.finish())
        releaseVAD(now: now, flush: true)
        let samples = trackFiles.mapValues(\.fileSamples)
        let recordedMs = MeetingTimeline.ms(fromSample: max(aligner.sampleCount(.me), aligner.sampleCount(.them)))
        closeLevelWindow()
        report.stoppedAt = Date()
        for track in Track.allCases {
            let voiced = releasedVoicedMs[track] ?? 0
            let count = samples[track] ?? 0
            stats(track) {
                $0.samples = count
                $0.voicedMs = voiced
            }
        }
        writeDiagnostics()
        emit(.recordedMs(recordedMs))
        log.info("meeting recording stopped: \(recordedMs, privacy: .public) ms, \(self.health.rebuilds, privacy: .public) rebuilds")
        return close(MeetingRecordingResult(recordedMs: recordedMs, voicedMs: releasedVoicedMs, samples: samples,
                                            storageProblem: storageWatch.failure))
    }

    private func close(_ final: MeetingRecordingResult) -> MeetingRecordingResult {
        result = final
        activity?.end()
        activity = nil
        mic = nil
        tap = nil
        levelsContinuation.yield(.silent)
        levelsContinuation.finish()
        eventsContinuation.finish()
        return final
    }

    // MARK: Time

    private static func nowNanos() -> UInt64 { AudioConvertHostTimeToNanos(AudioGetCurrentHostTime()) }

    /// Host nanoseconds since start with pauses taken out, for the zero watchdog.
    private func recordingNanos(_ now: UInt64) -> UInt64 {
        let pausedNow = phase == .paused ? now &- pausedAtNanos : 0
        return now &- startNanos &- pausedNanos &- pausedNow
    }

    private func sessionMs(_ now: UInt64) -> Int { Int((now &- startNanos) / 1_000_000) }
}

/// One source's resampling to 16 kHz with host-time bookkeeping, confined to the recorder queue. The first output
/// sample of a batch is stamped with the batch's host time minus what the converter still held from earlier input,
/// so the converter's latency is never taken for lateness.
private final class SourceStream {
    private let resampler = PCMResampler()
    private var rate: Double = 0
    private var inputSamples = 0
    private var outputSamples = 0
    private var nextHost: UInt64 = 0

    func convert(_ samples: ArraySlice<Float>, sampleRate: Double, hostNanos: UInt64)
        -> (samples: [Int16], host: UInt64) {
        guard !samples.isEmpty, sampleRate > 0 else { return ([], hostNanos) }
        if rate != sampleRate {
            // A source flushes before it changes rate; this only keeps a stale converter out.
            reset()
            rate = sampleRate
        }
        let heldOutput = max(0, Double(inputSamples) * PCMAudio.sampleRate / rate - Double(outputSamples))
        let held = UInt64(heldOutput / PCMAudio.sampleRate * 1_000_000_000)
        let first = hostNanos &- min(hostNanos, held)
        let out = samples.withUnsafeBufferPointer { resampler.convert($0, sampleRate: rate) }
        inputSamples += samples.count
        outputSamples += out.count
        nextHost = first &+ UInt64(Double(out.count) / PCMAudio.sampleRate * 1_000_000_000)
        return (out, first)
    }

    /// What the converter still holds, stamped where the last output ended.
    func flush() -> (samples: [Int16], host: UInt64) {
        guard rate > 0, inputSamples > 0 else { return ([], nextHost) }
        let out = resampler.flush()
        let host = nextHost
        reset()
        return (out, host)
    }

    func reset() {
        resampler.reset()
        inputSamples = 0
        outputSamples = 0
    }
}
