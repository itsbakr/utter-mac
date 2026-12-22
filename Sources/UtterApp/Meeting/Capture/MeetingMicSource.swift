// Adapted from Yogurt `app/native/yogurt-audio/main.swift` at e48167c (`Mic`, `matchRate`, `restart`; MIT,
// Copyright (c) 2026 Frigade): a microphone next to a call app without voice processing, the input unit's client
// rate set to the hardware rate, and a restart of the same engine after a configuration change. Changed to Yapnip's
// sink-node path (dictation's `AudioCapture`) with a preallocated ring and host times.

import AudioToolbox
import AVFoundation
import Foundation
import os
import UtterCore

/// The Me source for a meeting: its own `AVAudioEngine`, the input node into an `AVAudioSinkNode` (about 10 ms
/// buffers) that averages channels into `ring` with the buffer's host time (NOTETAKER.md 2.4, SPEC 14.6). Confined
/// to the queue it is given; the sink block runs on the render thread and only copies.
///
/// Differences from dictation: it runs for the whole meeting on a separate engine, so dictation's prepared graph and
/// pre-roll stay untouched (two engines on one input are two HAL clients); voice processing is never turned on (it
/// ducks other apps' audio, the call included, and the call app runs its own; with the call app's voice processing
/// on, this raw mic can arrive about 29 dB quieter, which the meeting VAD threshold allows for); the client rate
/// follows the hardware rate, so an interface at 44.1 or 96 kHz starts instead of failing with -10868. A
/// configuration change (device switch, format change) reaches the owner through `onConfigurationChange`, which
/// restarts the same engine and rebuilds only when that fails. It never asks for microphone permission.
final class MeetingMicSource: @unchecked Sendable {
    struct Started: Sendable, Equatable {
        var sampleRate: Double
        var channels: Int
        /// The chosen microphone is missing or could not be selected: the system default input records.
        var usedDefault: Bool
        /// The recording device's transport (`AudioTransport` raw value), for diagnostics.
        var transport: String?
    }

    enum Failure: Error, Sendable, Equatable {
        case notAuthorized
        /// No input device, or a degenerate format seen in the middle of a device switch.
        case noInput
        /// `AVAudioEngine.start` failed with this code.
        case engine(code: Int)

        var code: String {
            switch self {
            case .notAuthorized: "not authorized"
            case .noInput: "no input"
            case .engine(let code): "engine \(code)"
            }
        }
    }

    private(set) var ring: MonoRing?
    private(set) var started: Started?
    var isRunning: Bool { engine?.isRunning ?? false }

    private let queue: DispatchQueue
    private let onConfigurationChange: @Sendable () -> Void
    private let log = Logger(subsystem: AppIdentity.bundleID, category: "meeting.mic")
    private var engine: AVAudioEngine?
    private var sink: AVAudioSinkNode?
    private var observer: (any NSObjectProtocol)?
    private var usedDefault = false
    /// The chosen microphone is selected on the engine; otherwise it follows the system default input.
    private var pinned = false
    private var transport: String?

    /// `onConfigurationChange` runs on `queue` when this source's engine reports a configuration change.
    init(queue: DispatchQueue, onConfigurationChange: @escaping @Sendable () -> Void) {
        self.queue = queue
        self.onConfigurationChange = onConfigurationChange
    }

    deinit { removeObserver() }

    // MARK: Lifecycle (queue)

    /// A fresh engine on the chosen microphone (nil follows the system default), falling back to the default when
    /// the chosen one is gone or cannot be selected.
    @discardableResult
    func start(microphoneUID: String?) throws -> Started {
        stop()
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { throw Failure.notAuthorized }
        let snapshot = InputDevices.snapshot()
        let newEngine = AVAudioEngine()
        var device: AudioInputDevice?
        if let uid = microphoneUID {
            // The device is set before any format is read, so the graph takes that device's format.
            if let chosen = snapshot.devices.first(where: { $0.uid == uid }), let id = InputDevices.deviceID(forUID: uid) {
                do {
                    try newEngine.inputNode.auAudioUnit.setDeviceID(id)
                    device = chosen
                } catch {
                    log.notice("the chosen microphone could not be selected; using the default")
                }
            } else {
                log.notice("the chosen microphone is not connected; using the default")
            }
        }
        pinned = device != nil
        usedDefault = microphoneUID != nil && device == nil
        if device == nil { device = snapshot.defaultDevice }
        transport = device?.transport.rawValue
        engine = newEngine
        do {
            return try connectAndStart(newEngine)
        } catch {
            stop()
            throw error
        }
    }

    /// The same engine again after a configuration change, on the device's format now: milliseconds, where a new
    /// engine loses more of the mic. Throws when it does not start; the owner then calls `start`.
    @discardableResult
    func restart() throws -> Started {
        guard let engine else { throw Failure.noInput }
        if engine.isRunning, let started { return started }
        // An engine on the default input follows the new default after a change.
        if !pinned { transport = InputDevices.snapshot().defaultDevice?.transport.rawValue }
        return try connectAndStart(engine)
    }

    /// Stops the engine. The ring stays readable until the next start, so the owner can drain the last samples.
    func stop() {
        removeObserver()
        if let engine {
            engine.stop()
            if let sink {
                engine.disconnectNodeInput(sink)
                engine.detach(sink)
            }
        }
        engine = nil
        sink = nil
        started = nil
    }

    // MARK: Graph (queue)

    private func connectAndStart(_ engine: AVAudioEngine) throws -> Started {
        engine.stop()
        if let sink {
            engine.disconnectNodeInput(sink)
            engine.detach(sink)
            self.sink = nil
        }
        let input = engine.inputNode
        if let unit = input.audioUnit { Self.matchRate(unit, log: log) }
        let format = input.outputFormat(forBus: 0)
        // connect raises an uncatchable exception on a degenerate format seen mid device switch.
        guard format.sampleRate > 0, format.channelCount > 0, format.commonFormat == .pcmFormatFloat32,
              input.inputFormat(forBus: 0).sampleRate > 0
        else { throw Failure.noInput }
        let newRing = MonoRing(sampleRate: format.sampleRate)
        let newSink = Self.makeSink(newRing, channels: Int(format.channelCount), interleaved: format.isInterleaved)
        engine.attach(newSink)
        engine.connect(input, to: newSink, format: format)
        engine.prepare()
        do {
            try engine.start()
        } catch {
            engine.disconnectNodeInput(newSink)
            engine.detach(newSink)
            throw Failure.engine(code: (error as NSError).code)
        }
        sink = newSink
        ring = newRing
        observe(engine)
        let result = Started(sampleRate: format.sampleRate, channels: Int(format.channelCount), usedDefault: usedDefault,
                             transport: transport)
        started = result
        log.info("meeting mic running: \(Int(format.sampleRate), privacy: .public) Hz, \(format.channelCount, privacy: .public) ch")
        return result
    }

    /// The input unit keeps the last device's client rate (48 kHz) and will not convert, so a device at another
    /// rate fails to start with -10868; the client side is set to the hardware rate first.
    private static func matchRate(_ unit: AudioUnit, log: Logger) {
        var hardware = AudioStreamBasicDescription()
        var client = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioUnitGetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 1, &hardware,
                                   &size) == noErr, hardware.mSampleRate > 0 else { return }
        size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioUnitGetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, &client,
                                   &size) == noErr, client.mSampleRate != hardware.mSampleRate else { return }
        client.mSampleRate = hardware.mSampleRate
        let status = AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, &client, size)
        if status == noErr {
            log.notice("meeting mic follows the hardware rate: \(Int(hardware.mSampleRate), privacy: .public) Hz")
        } else {
            log.error("meeting mic rate not set: \(status, privacy: .public)")
        }
    }

    /// Built in a nonisolated static context so the render block carries no actor isolation.
    private static func makeSink(_ ring: MonoRing, channels: Int, interleaved: Bool) -> AVAudioSinkNode {
        AVAudioSinkNode { timestamp, frames, list in
            let time = timestamp.pointee
            let host = time.mFlags.contains(.hostTimeValid) ? time.mHostTime : mach_absolute_time()
            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
            if interleaved {
                ring.write(buffers, range: 0..<1, frames: Int(frames), channelsPerBuffer: channels, hostTime: host)
            } else {
                ring.write(buffers, range: 0..<min(channels, buffers.count), frames: Int(frames), channelsPerBuffer: 1,
                           hostTime: host)
            }
            return noErr
        }
    }

    private func observe(_ observed: AVAudioEngine) {
        removeObserver()
        let queue = queue
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: observed, queue: nil
        ) { [weak self] note in
            let source = (note.object as AnyObject?).map(ObjectIdentifier.init)
            guard let self else { return }
            queue.async { self.configurationChanged(source: source) }
        }
    }

    private func removeObserver() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }

    private func configurationChanged(source: ObjectIdentifier?) {
        guard let engine, source == ObjectIdentifier(engine) else { return }
        log.notice("meeting mic configuration changed")
        onConfigurationChange()
    }
}
