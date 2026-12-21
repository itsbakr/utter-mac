import AVFoundation
import Foundation
import os
import Synchronization
import UtterCore

/// AVAudioEngine capture. Nonisolated so its render block never inherits main actor isolation.
///
/// Graph: input node to an `AVAudioSinkNode`. The sink runs on the render thread with about 10 ms
/// buffers (an input tap delivers 100 ms buffers on macOS, which makes levels bursty and loses up to
/// 100 ms at key-up), averages the channels into a preallocated ring and returns. Everything else runs
/// on the serial `utter.audio` queue: engine start and stop, a 20 ms drain timer, resampling to 16 kHz
/// Int16, VAD, chunk cuts, levels and appends to the take's `.pcm` file.
///
/// The graph stays prepared between takes (first sample about 45 ms after key-down instead of about
/// 130 ms), but the mic runs only during a take and the double-tap window. Bluetooth inputs get a
/// fresh graph per take, because a prepared input unit can hold a headset in its call profile.
///
/// Takes record from the effective device (SPEC 5.12): the microphone picked in Settings, the built-in mic
/// instead of a Bluetooth default, or the system default. CoreAudio listeners keep the device list current;
/// a take never changes device while its device still works.
final class AudioCapture: AudioRecorder, @unchecked Sendable {
    let events: AsyncStream<RecorderEvent>
    private let continuation: AsyncStream<RecorderEvent>.Continuation
    private let voiced = Mutex(false)
    private let duration = Mutex<TimeInterval>(0)
    /// The device list and the preference, read on the main actor at key-down.
    private let inputs = Mutex(InputState())

    private static let preRollSamples = 2_400          // 150 ms kept before a locking second press
    private static let preRollCapacity = 4_800         // 300 ms ring while the mic idles in the tap window
    private static let writeBatchSamples = 1_600       // about 100 ms per .pcm append
    private static let voicedRunSeconds: TimeInterval = 0.25
    private static let silentInputDBFS: Float = -70
    private static let silentInputFrames = 75          // 1.5 s
    private static let levelInterval: TimeInterval = 1.0 / 30
    private static let idleStopSeconds: TimeInterval = 2
    private static let drainInterval = DispatchTimeInterval.milliseconds(20)
    private static let needsMicrophone = "\(AppIdentity.name) needs the microphone"
    private static let unavailable = "Microphone unavailable"

    private let queue = DispatchQueue(label: "utter.audio", qos: .userInitiated)
    private let log = Logger(subsystem: AppIdentity.bundleID, category: "audio")
    private let hardCapSamples: Int

    // Everything below is confined to `queue`.
    private var engine: AVAudioEngine?
    private var ring: InputRing?
    /// What the current graph records from; nil without a graph.
    private var device: ResolvedInput?
    private var inputObserver: InputDevices.Observer?
    private var running = false
    private var drainTimer: DispatchSourceTimer?
    private var idleStop: DispatchWorkItem?
    private var rebuild: DispatchWorkItem?
    private var configObserver: (any NSObjectProtocol)?
    private let resampler = PCMResampler()
    private var scratch: [Float] = []
    private var preRoll = RecentSamples(capacity: AudioCapture.preRollCapacity)
    private var take: Take?
    /// Takes closed because `begin` arrived before their `finish` or `abort`; handed out first, oldest first.
    private var closedTakes: [RecordedTake] = []

    /// `hardCap` stops the mic if a take outlives the gesture cap (600 s) by a wide margin, for example
    /// after a missed key-up. The take is kept and `finish` still returns it.
    init(hardCap: TimeInterval = 630) {
        (events, continuation) = AsyncStream.makeStream(of: RecorderEvent.self)
        hardCapSamples = Int(hardCap * PCMAudio.sampleRate)
    }

    var hasVoicedAudio: Bool { voiced.withLock { $0 } }
    var currentDuration: TimeInterval { duration.withLock { $0 } }

    /// Every input, the default and the device takes record from now (SPEC 5.12).
    var inputStatus: InputDeviceStatus { currentStatus() }

    /// Whether takes record from a Bluetooth headset, whose input switches it to its call profile. True until
    /// the first device scan, so an unknown device never opens at key-down. Reads the lid state fresh.
    var effectiveInputIsBluetooth: Bool {
        let state = inputs.withLock { $0 }
        guard state.scanned else { return true }
        return state.status(clamshellClosed: Clamshell.isClosed).inUseIsBluetooth
    }

    /// The microphone picked in Settings (nil follows the system default) and the built-in preference. Applies
    /// from the next take; an idle prepared graph is rebuilt for the new device.
    func setInputPreference(selectedUID: String?, preferBuiltIn: Bool) {
        let changed = inputs.withLock { state -> Bool in
            guard state.selectedUID != selectedUID || state.preferBuiltIn != preferBuiltIn else { return false }
            state.selectedUID = selectedUID
            state.preferBuiltIn = preferBuiltIn
            return true
        }
        if changed { queue.async { [self] in inputsChanged(rescan: false) } }
    }

    /// Lists the devices again (Settings > Microphone appearing) and reports `.inputsChanged`.
    func refreshInputDevices() {
        queue.async { [self] in inputsChanged(rescan: true) }
    }

    func prepare() {
        queue.async { [self] in
            observeInputs()
            guard engine == nil, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
                  let current = resolveInput(), !current.isBluetooth else { return }
            do { try buildGraph(for: current) } catch { log.error("audio graph not prepared at launch") }
        }
    }

    func begin(take id: TakeID, pcmURL: URL) {
        queue.async { [self] in startTake(id, pcmURL: pcmURL) }
    }

    /// Returns as soon as the take is closed; the engine stops afterwards (30 to 60 ms) on the same
    /// queue, so a following `begin` still finds it stopped.
    func finish() async throws -> RecordedTake {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<RecordedTake, any Error>) in
            queue.async { [self] in
                done.resume(with: Result { try finishTake() })
                if take == nil { stopIO() }
            }
        }
    }

    func abort(keepAudio: Bool) async -> RecordedTake? {
        await withCheckedContinuation { (done: CheckedContinuation<RecordedTake?, Never>) in
            queue.async { [self] in
                done.resume(returning: abortTake(keepAudio: keepAudio))
                if take == nil { stopIO() }
            }
        }
    }

    func discardKeepingEngine() {
        queue.async { [self] in
            guard let current = take else { return }
            drain()
            // The end of the tap seeds the ring, so a quick locking press still gets 150 ms before it.
            preRoll.append(Array(current.chunk.suffix(Self.preRollCapacity)))
            discard(current)
            if running { scheduleIdleStop() }
        }
    }

    func stopEngine() {
        queue.async { [self] in
            cancelIdleStop()
            guard take == nil else {
                log.notice("stopEngine ignored while a take is recording")
                return
            }
            stopIO()
        }
    }

    // MARK: Take lifecycle (queue)

    private func startTake(_ id: TakeID, pcmURL: URL) {
        cancelIdleStop()
        if running { drain() }
        if let open = take {
            closedTakes.append(close(open))
            if closedTakes.count > 2 { closedTakes.removeFirst() }
            log.notice("take began before the previous one was finished")
        }
        let current = resolveInput()
        let recording = running ? device : current
        let newTake = Take(id: id, pcmURL: pcmURL, deviceName: recording?.name ?? device?.name)
        newTake.file = Self.createPCMFile(at: pcmURL)
        if newTake.file == nil { log.error("could not create the take's pcm file") }
        take = newTake
        setProbes(duration: 0, voiced: false)
        noteMissingChoice(for: newTake)

        if running {
            ingest(preRoll.suffix(Self.preRollSamples), into: newTake)
            preRoll.removeAll()
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            break
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
            fail(newTake, Self.needsMicrophone)
            return
        default:
            fail(newTake, Self.needsMicrophone)
            return
        }
        let started = Date()
        do {
            try startIO(for: current)
            log.info("mic started in \(Int(Date().timeIntervalSince(started) * 1_000), privacy: .public) ms")
        } catch {
            log.error("mic failed to start: \(error.localizedDescription, privacy: .public)")
            fail(newTake, Self.unavailable)
        }
    }

    private func finishTake() throws -> RecordedTake {
        if !closedTakes.isEmpty { return closedTakes.removeFirst() }
        guard let current = take else { throw AudioCaptureError.noActiveTake }
        if running {
            drain()
            ingest(resampler.flush(), into: current, cutChunks: false)
        }
        if let failure = current.failure, current.total == 0 {
            discard(current)
            throw AudioCaptureError.microphone(failure)
        }
        return close(current)
    }

    private func abortTake(keepAudio: Bool) -> RecordedTake? {
        let recorded: RecordedTake
        if !closedTakes.isEmpty {
            recorded = closedTakes.removeFirst()
        } else if let current = take {
            if running { drain() }
            guard current.total > 0 else {
                discard(current)
                return nil
            }
            recorded = close(current)
        } else {
            return nil
        }
        if keepAudio { return recorded }
        try? FileManager.default.removeItem(at: recorded.pcmURL)
        return nil
    }

    private func close(_ current: Take) -> RecordedTake {
        write(current)
        try? current.file?.close()
        current.file = nil
        if take === current {
            take = nil
            setProbes(duration: 0, voiced: false)
        }
        let rate = PCMAudio.sampleRate
        let tail = AudioChunk(index: current.chunksEmitted, isFinal: true, audio: PCMAudio(samples: current.chunk),
                              startOffset: Double(current.chunkStart) / rate)
        return RecordedTake(id: current.id, pcmURL: current.pcmURL, duration: Double(current.total) / rate,
                            voicedDuration: current.runs.voicedDuration, longestVoicedRun: current.runs.longestRun,
                            tail: tail, chunksEmitted: current.chunksEmitted, inputDeviceName: current.deviceName)
    }

    private func discard(_ current: Take) {
        try? current.file?.close()
        current.file = nil
        try? FileManager.default.removeItem(at: current.pcmURL)
        if take === current {
            take = nil
            setProbes(duration: 0, voiced: false)
        }
    }

    private func fail(_ current: Take, _ message: String) {
        guard current.failure == nil else { return }
        current.failure = message
        continuation.yield(.failed(current.id, message: message))
    }

    // MARK: Samples (queue)

    private func drain() {
        guard running, let ring else { return }
        let dropped = ring.drain(into: &scratch)
        if dropped > 0 { log.error("audio queue fell behind, \(dropped, privacy: .public) samples dropped") }
        if !scratch.isEmpty {
            let samples = scratch.withUnsafeBufferPointer { resampler.convert($0, sampleRate: ring.sampleRate) }
            if let take { ingest(samples, into: take) } else { preRoll.append(samples) }
        }
        if let take, !take.started, !take.silenceChecked, Date().timeIntervalSince(take.began) > 1.5 {
            // The device delivers nothing at all: tell the user the same way as a muted mic.
            take.silenceChecked = true
            continuation.yield(.silentInput(take.id, deviceName: take.deviceName))
        }
    }

    private func ingest(_ samples: [Int16], into current: Take, cutChunks: Bool = true) {
        guard !samples.isEmpty, !current.capped, current.failure == nil else { return }
        if !current.started {
            current.started = true
            continuation.yield(.started(current.id))
        }
        current.chunk.append(contentsOf: samples)
        current.unwritten.append(contentsOf: samples)
        current.total += samples.count
        if current.unwritten.count >= Self.writeBatchSamples { write(current) }

        let frames = current.vad.feed(samples[...])
        for frame in frames { observe(frame, in: current) }
        if cutChunks {
            for cut in current.planner.feed(frames) {
                emitChunk(of: current, endingAt: cut * VoiceActivityDetector.frameSamples)
            }
        }
        setProbes(duration: Double(current.total) / PCMAudio.sampleRate,
                  voiced: current.runs.longestRun >= Self.voicedRunSeconds)
        if current.total >= hardCapSamples {
            current.capped = true
            log.notice("take reached the recorder's hard cap; mic stopped")
            stopIO()
        }
    }

    private func observe(_ frame: VADFrame, in current: Take) {
        current.runs.add(frame)
        if !current.silenceChecked {
            if frame.rmsDBFS >= Self.silentInputDBFS {
                current.silenceChecked = true
            } else {
                current.quietFrames += 1
                if current.quietFrames >= Self.silentInputFrames {
                    current.silenceChecked = true
                    continuation.yield(.silentInput(current.id, deviceName: current.deviceName))
                }
            }
        }
        current.levelPeak = max(current.levelPeak, current.meter.level(forDBFS: frame.rmsDBFS))
        current.levelClock += VoiceActivityDetector.frameDuration
        if current.levelClock >= Self.levelInterval {
            current.levelClock -= Self.levelInterval
            continuation.yield(.level(current.levelPeak))
            current.levelPeak = 0
        }
    }

    private func emitChunk(of current: Take, endingAt sample: Int) {
        let length = sample - current.chunkStart
        guard length > 0, length <= current.chunk.count else { return }
        let audio = PCMAudio(samples: Array(current.chunk[..<length]))
        current.chunk.removeFirst(length)
        let chunk = AudioChunk(index: current.chunksEmitted, isFinal: false, audio: audio,
                               startOffset: Double(current.chunkStart) / PCMAudio.sampleRate)
        current.chunksEmitted += 1
        current.chunkStart = sample
        continuation.yield(.chunkReady(current.id, chunk))
    }

    private func write(_ current: Take) {
        defer { current.unwritten.removeAll(keepingCapacity: true) }
        guard let file = current.file, !current.unwritten.isEmpty else { return }
        do {
            // Raw Int16 in host order, which is little-endian on every Mac.
            try file.write(contentsOf: current.unwritten.withUnsafeBytes { Data($0) })
        } catch {
            log.error("pcm append failed: \(error.localizedDescription, privacy: .public)")
            try? file.close()
            current.file = nil
        }
    }

    private func setProbes(duration seconds: TimeInterval, voiced isVoiced: Bool) {
        duration.withLock { $0 = seconds }
        voiced.withLock { $0 = isVoiced }
    }

    // MARK: Engine (queue)

    private func startIO(for current: ResolvedInput?) throws {
        if engine == nil || current != device { try buildGraph(for: current) }
        do {
            try startPreparedEngine()
        } catch {
            // A graph prepared for an input that changed while idle can fail to start; retry once fresh.
            rescanInputs()
            try buildGraph(for: resolveInput())
            try startPreparedEngine()
        }
        running = true
        startDrainTimer()
    }

    private func startPreparedEngine() throws {
        guard let engine, let ring else { throw AudioCaptureError.microphone(Self.unavailable) }
        ring.reset()
        resampler.reset()
        try engine.start()
    }

    private func stopIO() {
        stopDrainTimer()
        cancelIdleStop()
        guard running else { return }
        running = false
        engine?.stop()
        ring?.reset()
        resampler.reset()
        preRoll.removeAll()
        if device?.isBluetooth != false {
            teardownGraph()
        } else {
            engine?.prepare()
        }
    }

    private func buildGraph(for current: ResolvedInput?) throws {
        teardownGraph()
        let newEngine = AVAudioEngine()
        let input = newEngine.inputNode
        if let current, current.pinned {
            // The device is set before any format is read, so the graph takes that device's format.
            do {
                guard let uid = current.uid, let id = InputDevices.deviceID(forUID: uid) else {
                    throw AudioCaptureError.microphone(Self.unavailable)
                }
                try input.auAudioUnit.setDeviceID(id)
            } catch {
                log.error("the chosen microphone could not be selected; using the system default")
                let fallback = resolveDefault()
                try buildGraph(for: fallback)
                if let name = fallback?.name { continuation.yield(.deviceSwitched(take?.id, name: name)) }
                return
            }
        }
        let format = input.outputFormat(forBus: 0)
        // installTap and connect raise uncatchable exceptions on a degenerate mid-switch format.
        guard format.sampleRate > 0, format.channelCount > 0, format.commonFormat == .pcmFormatFloat32,
              input.inputFormat(forBus: 0).sampleRate > 0
        else { throw AudioCaptureError.microphone(Self.unavailable) }
        let newRing = InputRing(format: format)
        let sink = Self.makeSink(newRing)
        newEngine.attach(sink)
        newEngine.connect(input, to: sink, format: format)
        newEngine.prepare()
        engine = newEngine
        ring = newRing
        device = current
        scratch.reserveCapacity(newRing.capacity)
        observeConfiguration(of: newEngine)
        log.info("audio graph ready: \(Int(format.sampleRate), privacy: .public) Hz, \(format.channelCount, privacy: .public) ch")
    }

    private func teardownGraph() {
        removeConfigObserver()
        engine?.stop()
        engine = nil
        ring = nil
        device = nil
    }

    /// Built in a nonisolated static context so the render block carries no actor isolation.
    private static func makeSink(_ ring: InputRing) -> AVAudioSinkNode {
        AVAudioSinkNode { _, frames, list in
            ring.write(list, frames: Int(frames))
            return noErr
        }
    }

    private func startDrainTimer() {
        stopDrainTimer()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.drainInterval, repeating: Self.drainInterval,
                       leeway: .milliseconds(5))
        timer.setEventHandler { [weak self] in self?.drain() }
        timer.resume()
        drainTimer = timer
    }

    private func stopDrainTimer() {
        drainTimer?.cancel()
        drainTimer = nil
    }

    private func scheduleIdleStop() {
        cancelIdleStop()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.take == nil else { return }
            self.log.notice("mic idle after a tap with no follow-up; stopping")
            self.stopIO()
        }
        idleStop = item
        queue.asyncAfter(deadline: .now() + Self.idleStopSeconds, execute: item)
    }

    private func cancelIdleStop() {
        idleStop?.cancel()
        idleStop = nil
    }

    // MARK: Input devices (queue)

    private func observeInputs() {
        guard inputObserver == nil else { return }
        inputObserver = InputDevices.observe(on: queue) { [weak self] in self?.inputsChanged(rescan: true) }
        inputsChanged(rescan: true)
    }

    /// CoreAudio is read outside the Mutex, so a key-down read never waits on it.
    private func rescanInputs() {
        let snapshot = InputDevices.snapshot()
        inputs.withLock { state in
            state.snapshot = snapshot
            state.scanned = true
        }
    }

    /// The last scan with the lid read now: closing or opening it fires no device change, so the scan's value can
    /// be stale. Read outside the Mutex, so the lock is never held for the IORegistry call.
    private func currentStatus() -> InputDeviceStatus {
        let lidClosed = Clamshell.isClosed
        return inputs.withLock { $0.status(clamshellClosed: lidClosed) }
    }

    /// The device the next graph should record from, nil when the Mac has no input at all.
    private func resolveInput() -> ResolvedInput? {
        if !inputs.withLock({ $0.scanned }) { rescanInputs() }
        let status = currentStatus()
        if let chosen = status.choice.device { return ResolvedInput(chosen, pinned: true) }
        return status.defaultDevice.map { ResolvedInput($0, pinned: false) }
    }

    private func resolveDefault() -> ResolvedInput? {
        inputs.withLock { $0.snapshot.defaultDevice }.map { ResolvedInput($0, pinned: false) }
    }

    /// Mid-take: the device the take was using while it is still connected, pinned so a new default does not
    /// take over; otherwise the regular choice.
    private func inputForResume() -> ResolvedInput? {
        let devices = inputs.withLock { $0.snapshot.devices }
        if let device, let uid = device.uid, let same = devices.first(where: { $0.uid == uid }) {
            return ResolvedInput(same, pinned: true)
        }
        return resolveInput()
    }

    /// A take that starts without the picked microphone reports the fallback; the coordinator shows it once per
    /// disconnect.
    private func noteMissingChoice(for current: Take) {
        let status = currentStatus()
        guard status.choice.reason == .selectedMissing else { return }
        continuation.yield(.deviceSwitched(current.id, name: status.inUse?.name ?? "the system microphone"))
    }

    /// Hot-plug, a new default input or a new preference. An idle prepared graph built for another device is
    /// dropped and rebuilt for the new one; a running take keeps its device.
    private func inputsChanged(rescan: Bool) {
        if rescan { rescanInputs() }
        if !running, take == nil, resolveInput() != device {
            if engine != nil { teardownGraph() }
            scheduleRebuild()
        }
        continuation.yield(.inputsChanged)
    }

    // MARK: Device changes (queue)

    private func observeConfiguration(of observed: AVAudioEngine) {
        removeConfigObserver()
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: observed, queue: nil
        ) { [weak self] note in
            let source = (note.object as AnyObject?).map(ObjectIdentifier.init)
            guard let self else { return }
            self.queue.async { self.configurationChanged(source: source) }
        }
    }

    private func removeConfigObserver() {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = nil
    }

    private func configurationChanged(source: ObjectIdentifier?) {
        guard let engine, source == ObjectIdentifier(engine) else { return }
        log.notice("audio configuration changed")
        guard running else {
            teardownGraph()
            scheduleRebuild()
            return
        }
        if !engine.isRunning { resumeAfterChange(attempt: 1) }
    }

    /// Coalesces a burst of idle device changes into one rebuild of the prepared graph.
    private func scheduleRebuild() {
        rebuild?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.engine == nil, !self.running else { return }
            self.rescanInputs()
            guard let current = self.resolveInput(), !current.isBluetooth,
                  AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return }
            try? self.buildGraph(for: current)
        }
        rebuild = item
        queue.asyncAfter(deadline: .now() + 0.5, execute: item)
    }

    /// The engine stops itself when its device changes. The old stream is flushed into the take, a
    /// fresh graph picks up the device's format, and the take continues in the same file: on the same device
    /// while it is still connected, otherwise on the fallback, with one "Mic disconnected" notice.
    private func resumeAfterChange(attempt: Int) {
        guard running else { return }
        drain()
        let tail = resampler.flush()
        if let take { ingest(tail, into: take) }
        rescanInputs()
        let next = inputForResume()
        do {
            try buildGraph(for: next)
            try startPreparedEngine()
            if let take, let name = device?.name, name != take.deviceName {
                if !take.switchNoticeSent {
                    take.switchNoticeSent = true
                    continuation.yield(.deviceSwitched(take.id, name: name))
                }
                take.deviceName = name
            }
            log.notice("capture resumed after a device change")
        } catch {
            if attempt < 2 {
                queue.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.resumeAfterChange(attempt: attempt + 1) }
                return
            }
            log.error("capture could not resume after a device change")
            if let take { fail(take, Self.unavailable) }
            stopIO()
        }
    }

    private static func createPCMFile(at url: URL) -> FileHandle? {
        let files = FileManager.default
        try? files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
        guard files.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        else { return nil }
        return try? FileHandle(forWritingTo: url)
    }
}

enum AudioCaptureError: Error, CustomStringConvertible {
    case noActiveTake
    case microphone(String)

    var description: String {
        switch self {
        case .noActiveTake: "No take is recording"
        case .microphone(let message): message
        }
    }
}

/// One take's state, confined to the recorder queue.
private final class Take {
    let id: TakeID
    let pcmURL: URL
    let began = Date()
    var deviceName: String?
    var file: FileHandle?
    var unwritten: [Int16] = []
    /// Samples since the last progressive cut; the tail once the take ends.
    var chunk: [Int16] = []
    var chunkStart = 0
    var total = 0
    var chunksEmitted = 0
    var vad = VoiceActivityDetector()
    var runs = VoicedRunTracker()
    var planner = ChunkPlanner()
    var meter = LevelMeter()
    var levelClock: TimeInterval = 0
    var levelPeak: Float = 0
    var started = false
    var quietFrames = 0
    var silenceChecked = false
    var failure: String?
    var capped = false
    var switchNoticeSent = false

    init(id: TakeID, pcmURL: URL, deviceName: String?) {
        self.id = id
        self.pcmURL = pcmURL
        self.deviceName = deviceName
        unwritten.reserveCapacity(4_096)
    }
}

/// The device a graph records from. A pinned graph selects it by ID; otherwise the engine follows the
/// system default input, which was this device when the graph was built.
private struct ResolvedInput: Equatable {
    var uid: String?
    var name: String?
    var isBluetooth: Bool
    var pinned: Bool

    init(_ device: AudioInputDevice, pinned: Bool) {
        uid = device.uid
        name = device.name
        isBluetooth = device.transport == .bluetooth
        self.pinned = pinned
    }
}

/// The last device scan and the Settings preference, behind the recorder's Mutex.
private struct InputState {
    var snapshot = InputDeviceSnapshot()
    var selectedUID: String?
    var preferBuiltIn = true
    var scanned = false

    func status(clamshellClosed: Bool? = nil) -> InputDeviceStatus {
        var current = snapshot
        if let clamshellClosed { current.clamshellClosed = clamshellClosed }
        return InputDeviceStatus(snapshot: current, choice: InputDeviceChooser.choose(current, selectedUID: selectedUID,
                                                                                       preferBuiltIn: preferBuiltIn))
    }
}

/// Hand-off from the render thread: a preallocated mono Float ring of one second. The Mutex is an
/// uncontended unfair lock held for a copy on either side; the render side never allocates.
private final class InputRing: @unchecked Sendable {
    let sampleRate: Double
    let capacity: Int
    private let channels: Int
    private let interleaved: Bool
    private let storage: UnsafeMutablePointer<Float>
    private let state = Mutex(Cursor())

    private struct Cursor {
        var start = 0
        var count = 0
        var dropped = 0
    }

    init(format: AVAudioFormat) {
        sampleRate = format.sampleRate
        capacity = max(1, Int(format.sampleRate))
        channels = Int(format.channelCount)
        interleaved = format.isInterleaved
        storage = .allocate(capacity: capacity)
        storage.initialize(repeating: 0, count: capacity)
    }

    deinit { storage.deallocate() }

    /// Render thread: averages every channel into the ring, overwriting the oldest audio if the queue
    /// has fallen a full second behind.
    func write(_ list: UnsafePointer<AudioBufferList>, frames: Int) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        let planes = interleaved ? 1 : min(channels, buffers.count)
        let floatsPerPlane = interleaved ? frames * channels : frames
        guard frames > 0, planes > 0, let first = buffers[0].mData?.assumingMemoryBound(to: Float.self) else { return }
        for plane in 0..<planes {
            guard buffers[plane].mData != nil,
                  Int(buffers[plane].mDataByteSize) >= floatsPerPlane * MemoryLayout<Float>.size else { return }
        }
        let scale = 1 / Float(interleaved ? channels : planes)
        state.withLock { cursor in
            for frame in 0..<frames {
                var sum: Float = 0
                if interleaved {
                    for channel in 0..<channels { sum += first[frame * channels + channel] }
                } else if planes == 1 {
                    sum = first[frame]
                } else {
                    for plane in 0..<planes {
                        sum += buffers[plane].mData.map { $0.assumingMemoryBound(to: Float.self)[frame] } ?? 0
                    }
                }
                storage[(cursor.start + cursor.count) % capacity] = sum * scale
                if cursor.count < capacity {
                    cursor.count += 1
                } else {
                    cursor.start = (cursor.start + 1) % capacity
                    cursor.dropped += 1
                }
            }
        }
    }

    /// Recorder queue: moves everything buffered into `out` and returns how many samples were overwritten.
    func drain(into out: inout [Float]) -> Int {
        out.removeAll(keepingCapacity: true)
        return state.withLock { cursor in
            let first = min(cursor.count, capacity - cursor.start)
            out.append(contentsOf: UnsafeBufferPointer(start: storage + cursor.start, count: first))
            if first < cursor.count {
                out.append(contentsOf: UnsafeBufferPointer(start: storage, count: cursor.count - first))
            }
            let dropped = cursor.dropped
            cursor = Cursor()
            return dropped
        }
    }

    func reset() { state.withLock { $0 = Cursor() } }
}

/// The most recent samples, up to a fixed count.
private struct RecentSamples {
    let capacity: Int
    private var samples: [Int16] = []

    init(capacity: Int) { self.capacity = capacity }

    mutating func append(_ more: [Int16]) {
        samples.append(contentsOf: more)
        if samples.count > capacity { samples.removeFirst(samples.count - capacity) }
    }

    mutating func removeAll() { samples.removeAll(keepingCapacity: true) }

    func suffix(_ count: Int) -> [Int16] { Array(samples.suffix(count)) }
}
