// Adapted from Yogurt `app/native/yogurt-audio/main.swift` at e48167c (`audioCapturePermission`,
// `requestAudioCapture`, lines 330 to 342; MIT, Copyright (c) 2026 Frigade) and AudioCap
// `AudioCap/ProcessTap/AudioRecordingPermission.swift` at 6f609e8 (BSD-2-Clause, notice below): TCCAccessPreflight
// and TCCAccessRequest for kTCCServiceAudioCapture through dlopen. Changed to read the C int result as Int32, to
// report "not asked" apart from "denied", and to answer once even if the callback repeats.
//
// AudioCap's notice, kept as its licence requires:
//
// Copyright (c) 2024 Guilherme Rambo
//
// Redistribution and use in source and binary forms, with or without modification, are permitted provided that the
// following conditions are met:
//
// - Redistributions of source code must retain the above copyright notice, this list of conditions and the
//   following disclaimer.
//
// - Redistributions in binary form must reproduce the above copyright notice, this list of conditions and the
//   following disclaimer in the documentation and/or other materials provided with the distribution.
//
// THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES,
// INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
// DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
// SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
// SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY,
// WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE
// USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

import AppKit
import AVFoundation
import Foundation
import os
import UtterCore
import UtterUI

/// System Audio Recording as TCC reports it.
enum AudioCaptureStatus: Sendable {
    case granted, denied, notAsked
    /// The private TCC call is missing: the "Test both sides" probe decides.
    case unknown
}

/// System Audio Recording, shown in System Settings as Privacy & Security > Screen & System Audio Recording >
/// System Audio Recording Only (NOTETAKER.md 2.3, SPEC 14.6). There is no public API to read it, and a denial gives
/// all-zero buffers while every Core Audio call returns noErr, so status comes from TCC's private preflight (fine for
/// a locally signed app outside the Mac App Store) and is confirmed by hearing something.
enum AudioCapturePermission {
    static let service = "kTCCServiceAudioCapture"

    /// The System Audio Recording Only row first, then older anchors of the same pane.
    static let settingsLinks = [
        "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AudioCapture",
        "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture",
        "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture",
    ]

    /// Never prompts.
    static func status() -> AudioCaptureStatus {
        guard let preflight = TCC.preflight else { return .unknown }
        return status(preflightResult: preflight(service as CFString, nil))
    }

    /// TCC's preflight answer: 0 granted, 1 denied, 2 not asked yet.
    static func status(preflightResult: Int32) -> AudioCaptureStatus {
        switch preflightResult {
        case 0: .granted
        case 1: .denied
        case 2: .notAsked
        default: .unknown
        }
    }

    /// Only from the setup card's Turn on: never at launch, in tests or in yapnip-cli. Without TCC's request call, a
    /// one-second probe tap shows the prompt instead (the first start of an aggregate device holding a tap asks).
    @MainActor
    static func request() async -> AudioCaptureStatus {
        guard let request = TCC.request else {
            await promptWithProbeTap()
            return status()
        }
        let answered = OSAllocatedUnfairLock(initialState: false)
        let granted = await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            request(service as CFString, nil) { granted in
                let first = answered.withLock { seen in
                    defer { seen = true }
                    return !seen
                }
                if first { done.resume(returning: granted) }
            }
        }
        let now = status()
        Logger(subsystem: AppIdentity.bundleID, category: "meeting.permission")
            .info("system audio request answered: \(granted, privacy: .public)")
        return now == .unknown ? (granted ? .granted : .denied) : now
    }

    /// Opens System Audio Recording Only in System Settings, falling back to older links of the pane.
    @MainActor
    static func openSettings() {
        for link in settingsLinks {
            if let url = URL(string: link), NSWorkspace.shared.open(url) { return }
        }
    }

    /// "Test both sides": a 3 s probe with a tap that does not leave Yapnip out while Yapnip plays a soft 600 ms
    /// chime, and the meeting mic asking the user to say hi. Any non-zero sample from the tap means system audio
    /// works; a voiced run of 0.25 s means the mic works. It ends early once both sides were heard. It never asks for
    /// the microphone, and builds the tap only when TCC says granted or cannot say; in that last case the system may
    /// show its prompt, during the setup step where the user expects it.
    static func verifyBothSides(microphoneUID: String?) async -> NotetakerTestResult {
        await verifyBothSides(microphoneUID: microphoneUID, levels: nil)
    }

    /// The same probe, also reporting both meters about 15 times a second (on a private queue) while it listens.
    static func verifyBothSides(microphoneUID: String?,
                                levels: (@Sendable (TrackLevels) -> Void)?) async -> NotetakerTestResult {
        let probe = BothSidesProbe(microphoneUID: microphoneUID, tapAllowed: status(), levels: levels)
        return await probe.run()
    }

    /// Builds and starts a tap for one second, which shows the System Audio Recording prompt when it was never
    /// answered, then tears it down.
    private static func promptWithProbeTap() async {
        let queue = DispatchQueue(label: "utter.meeting.permission", qos: .userInitiated)
        let tap = SystemAudioTap(queue: queue, onChange: { _ in })
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async {
                let built = (try? tap.build()) != nil
                queue.asyncAfter(deadline: .now() + (built ? 1 : 0)) {
                    tap.stop()
                    done.resume()
                }
            }
        }
    }
}

/// TCC's private calls, looked up once.
private enum TCC {
    /// `TCCAccessPreflight` returns a C int; reading only 32 bits avoids undefined upper bits on arm64.
    typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int32
    typealias Request = @convention(c) (CFString, CFDictionary?, @escaping @Sendable @convention(block) (Bool) -> Void)
        -> Void

    nonisolated(unsafe) static let handle: UnsafeMutableRawPointer? =
        dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)

    static let preflight: Preflight? = {
        guard let handle, let symbol = dlsym(handle, "TCCAccessPreflight") else { return nil }
        return unsafeBitCast(symbol, to: Preflight.self)
    }()

    static let request: Request? = {
        guard let handle, let symbol = dlsym(handle, "TCCAccessRequest") else { return nil }
        return unsafeBitCast(symbol, to: Request.self)
    }()
}

/// One "Test both sides" run, confined to its own queue: a tap that hears Yapnip too, the meeting mic, the chime.
private final class BothSidesProbe: @unchecked Sendable {
    private static let duration: TimeInterval = 3
    private static let voicedRunNeeded: TimeInterval = 0.25
    private static let tick = DispatchTimeInterval.milliseconds(20)

    private let microphoneUID: String?
    private let tapAllowed: AudioCaptureStatus
    private let levels: (@Sendable (TrackLevels) -> Void)?
    private let queue = DispatchQueue(label: "utter.meeting.probe", qos: .userInitiated)
    private let log = Logger(subsystem: AppIdentity.bundleID, category: "meeting.permission")

    // Confined to `queue`.
    private var tap: SystemAudioTap?
    private var mic: MeetingMicSource?
    private var player: AVAudioPlayer?
    private var timer: DispatchSourceTimer?
    private var done: CheckedContinuation<NotetakerTestResult, Never>?
    private var began = Date()
    private var scratch: [Float] = []
    private let meResampler = PCMResampler()
    private let themResampler = PCMResampler()
    private var polls = 0
    private var meProcessor = MeetingTrackProcessor(track: .me)
    private var themProcessor = MeetingTrackProcessor(track: .them)
    private var meSample = 0
    private var themSample = 0
    private var runs = VoicedRunTracker()
    private var heardThem = false
    private var meter = TrackLevels()
    private var them: NotetakerTestResult.Side = .testing
    private var you: NotetakerTestResult.Side = .testing

    init(microphoneUID: String?, tapAllowed: AudioCaptureStatus, levels: (@Sendable (TrackLevels) -> Void)?) {
        self.microphoneUID = microphoneUID
        self.tapAllowed = tapAllowed
        self.levels = levels
    }

    func run() async -> NotetakerTestResult {
        await withCheckedContinuation { (continuation: CheckedContinuation<NotetakerTestResult, Never>) in
            queue.async { self.start(continuation) }
        }
    }

    private func start(_ continuation: CheckedContinuation<NotetakerTestResult, Never>) {
        done = continuation
        began = Date()
        switch tapAllowed {
        case .granted, .unknown:
            let newTap = SystemAudioTap(queue: queue, onChange: { _ in })
            do {
                try newTap.build(excludingUtter: false)
                tap = newTap
            } catch let failure as SystemAudioTap.Failure {
                log.error("probe tap failed at \(failure.step.rawValue, privacy: .public): \(failure.status, privacy: .public)")
                them = .blocked("System audio didn't start. Try the test again.")
            } catch {
                them = .blocked("System audio didn't start. Try the test again.")
            }
        case .denied, .notAsked:
            them = .blocked(Self.turnOnSystemAudio)
        }
        let newMic = MeetingMicSource(queue: queue, onConfigurationChange: {})
        do {
            try newMic.start(microphoneUID: microphoneUID)
            mic = newMic
        } catch MeetingMicSource.Failure.notAuthorized {
            you = .blocked("Allow the microphone for \(AppIdentity.name) in Privacy & Security.")
        } catch {
            let code = (error as? MeetingMicSource.Failure)?.code ?? "unknown"
            log.error("probe mic failed: \(code, privacy: .public)")
            you = .blocked("The microphone didn't start. Pick another one in Settings.")
        }
        if tap != nil { playChime() }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.tick, repeating: Self.tick, leeway: .milliseconds(5))
        timer.setEventHandler { [weak self] in self?.poll() }
        timer.resume()
        self.timer = timer
    }

    /// Two soft notes, 600 ms in all, through Yapnip's own output (which this tap hears).
    private func playChime() {
        let notes = [ToneSynth.Segment(hz: 660, seconds: 0.3), ToneSynth.Segment(hz: 880, seconds: 0.3)]
        let wav = WAV.wrap(ToneSynth.samples(notes).withUnsafeBufferPointer { Data(buffer: $0) },
                           sampleRate: ToneSynth.sampleRate)
        guard let chime = try? AVAudioPlayer(data: wav) else { return }
        chime.volume = 0.6
        chime.prepareToPlay()
        chime.play()
        player = chime
    }

    private func poll() {
        if let ring = tap?.ring {
            let batch = ring.drain(into: &scratch)
            if batch.peak > 0 { heardThem = true }
            if !scratch.isEmpty {
                let samples = scratch.withUnsafeBufferPointer { themResampler.convert($0, sampleRate: ring.sampleRate) }
                let result = themProcessor.process(samples, startSample: themSample, unvoiced: [])
                themSample += samples.count
                if let level = result.level { meter.them = level }
            }
        }
        if let ring = mic?.ring {
            _ = ring.drain(into: &scratch)
            if !scratch.isEmpty {
                let samples = scratch.withUnsafeBufferPointer { meResampler.convert($0, sampleRate: ring.sampleRate) }
                let result = meProcessor.process(samples, startSample: meSample, unvoiced: [])
                meSample += samples.count
                result.batch.frames.forEach { runs.add($0) }
                if let level = result.level { meter.me = level }
            }
        }
        polls += 1
        if polls % 3 == 0 { levels?(meter) }
        let elapsed = Date().timeIntervalSince(began)
        let micDone = mic == nil || runs.longestRun >= Self.voicedRunNeeded
        let tapDone = tap == nil || heardThem
        if elapsed >= Self.duration || (micDone && tapDone && elapsed >= 1) { finish() }
    }

    private func finish() {
        timer?.cancel()
        timer = nil
        player?.stop()
        player = nil
        tap?.stop()
        mic?.stop()
        if tap != nil { them = heardThem ? .working : .blocked(Self.turnOnSystemAudio) }
        if mic != nil {
            you = runs.longestRun >= Self.voicedRunNeeded
                ? .working : .blocked("No voice heard. Say hi again, or pick another microphone.")
        }
        tap = nil
        mic = nil
        levels?(.silent)
        log.info("both sides test: them \(self.them == .working, privacy: .public), you \(self.you == .working, privacy: .public)")
        done?.resume(returning: NotetakerTestResult(you: you, them: them))
        done = nil
    }

    private static var turnOnSystemAudio: String { "Turn on \(AppIdentity.name) under System Audio Recording Only." }
}
