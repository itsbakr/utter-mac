// Adapted from Yogurt `app/native/yogurt-audio/main.swift` at e48167c (`yogurtProcesses`, `SystemAudio`; MIT,
// Copyright (c) 2026 Frigade): a global tap with the app's own process left out, a private aggregate device clocked
// by the default output (main sub-device, tap auto start off, drift compensation), the last buffer whose channel
// count matches the tap, the aggregate's nominal rate trusted over the tap's, rebuilds on rate and format changes,
// and the teardown. A fresh aggregate UID per build and rebuilds on default output changes follow audiotap
// `audiotap.swift` at c5a7d4a (MIT, Copyright (c) 2026 Daniel Kosten). Changed to a mono tap that also leaves out
// media players by bundle ID, a preallocated ring on the IO thread, and coalesced change notices.

import AudioToolbox
import CoreAudio
import Foundation
import os
import UtterCore

/// The Them source: one Core Audio process tap of everything the Mac plays except Yapnip and a few media players, read
/// through a private aggregate device (NOTETAKER.md 2.2, SPEC 14.6). Confined to the queue it is given; only the
/// IOProc runs elsewhere, on the HAL's real-time thread, where it copies into `ring` and returns.
///
/// The aggregate's main sub-device is the default output, which clocks it: buffers keep coming, as zeros, while
/// nothing plays, so the track never stalls. The tap is never muted: a muted tap makes coreaudiod duck the call.
/// Output device, system output, aggregate rate and tap format changes are coalesced into one `onChange` 300 ms
/// after the last; the owner drains the old ring and calls `build` again (never pin device IDs: an AirPods switch
/// left a pinned chain silent for 38 minutes in audiotap's notes). After `stop` nothing fires.
final class SystemAudioTap: @unchecked Sendable {
    /// Bundle IDs left out besides Yapnip: music and video in the background is not the call.
    static let excludedBundleIDs = ["com.apple.Music", "com.spotify.client", "com.apple.podcasts", "com.apple.TV"]

    /// What the tap delivers, as the ring is labelled.
    struct Format: Sendable, Equatable {
        /// The rate buffers arrive at: the aggregate's nominal rate when it differs from the tap's (a Bluetooth
        /// headset in hands-free mode runs at 16 kHz while the tap may still say 48).
        var sampleRate: Double
        var tapRate: Double
        var channels: Int
        var interleaved: Bool
        /// The default output's transport as four characters ("bltn", "blue"), for diagnostics.
        var outputTransport: String?
    }

    enum Change: String, Sendable {
        case defaultOutput = "default output changed"
        case systemOutput = "system output changed"
        case nominalRate = "device rate changed"
        case tapFormat = "tap format changed"
    }

    struct Failure: Error, Sendable, Equatable {
        enum Step: String, Sendable {
            case createTap = "create tap", tapFormat = "read tap format", unsupportedFormat = "unsupported tap format"
            case noOutput = "no output device", createAggregate = "create aggregate", createIOProc = "create IOProc"
            case start = "start device"
        }

        var step: Step
        var status: OSStatus
    }

    private(set) var ring: MonoRing?
    private(set) var format: Format?
    var isBuilt: Bool { procID != nil }

    private let queue: DispatchQueue
    private let onChange: @Sendable (Change) -> Void
    private let listenerQueue = DispatchQueue(label: "utter.meeting.tap.listeners")
    private let log = Logger(subsystem: AppIdentity.bundleID, category: "meeting.tap")
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var listening = false
    private var systemListeners: [Listener] = []
    private var buildListeners: [Listener] = []
    private var pendingChanges: Set<Change> = []
    private var pendingWork: DispatchWorkItem?

    private struct Listener {
        let object: AudioObjectID
        var address: AudioObjectPropertyAddress
        let block: AudioObjectPropertyListenerBlock
    }

    /// `onChange` runs on `queue`.
    init(queue: DispatchQueue, onChange: @escaping @Sendable (Change) -> Void) {
        self.queue = queue
        self.onChange = onChange
    }

    deinit {
        // `stop` is the owner's job on its queue; this only guards against a forgotten chain.
        if procID != nil || tapID != AudioObjectID(kAudioObjectUnknown) { teardown() }
        removeAll(&systemListeners)
    }

    // MARK: Lifecycle (queue)

    /// Watches the default output and system output for the whole recording.
    func startListening() {
        guard !listening else { return }
        listening = true
        systemListeners = [
            listen(HAL.system, kAudioHardwarePropertyDefaultOutputDevice, .defaultOutput),
            listen(HAL.system, kAudioHardwarePropertyDefaultSystemOutputDevice, .systemOutput),
        ].compactMap { $0 }
    }

    /// Creates the tap, its aggregate and the IOProc and starts the device. `excludingUtter` false is the "Test both
    /// sides" probe, which must hear Yapnip's own chime. Throws the step that failed and leaves nothing behind.
    @discardableResult
    func build(excludingUtter: Bool = true) throws -> Format {
        teardown()
        let description = Self.makeDescription(excludingUtter: excludingUtter)
        var newTap = AudioObjectID(kAudioObjectUnknown)
        try Self.check(AudioHardwareCreateProcessTap(description, &newTap), .createTap)
        var newAggregate = AudioObjectID(kAudioObjectUnknown)
        var newProc: AudioDeviceIOProcID?
        do {
            var asbd = AudioStreamBasicDescription()
            try Self.check(HAL.read(newTap, kAudioTapPropertyFormat, into: &asbd), .tapFormat)
            // A missing permission or an unsigned binary still gives a valid format, then zeros: the watchdog decides.
            guard asbd.mFormatID == kAudioFormatLinearPCM, asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0,
                  asbd.mBitsPerChannel == 32, asbd.mSampleRate > 0, asbd.mChannelsPerFrame > 0
            else { throw Failure(step: .unsupportedFormat, status: OSStatus(kAudioHardwareUnsupportedOperationError)) }
            guard let output = HAL.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice),
                  let outputUID = HAL.string(output, kAudioDevicePropertyDeviceUID)
            else { throw Failure(step: .noOutput, status: OSStatus(kAudioHardwareBadDeviceError)) }

            let composition: [String: Any] = [
                kAudioAggregateDeviceNameKey: "\(AppIdentity.name) Meeting",
                // Fresh per build: reusing the last UID races the destroyed aggregate out of the HAL (-66748).
                kAudioAggregateDeviceUIDKey: "\(AppIdentity.bundleID).meeting.\(UUID().uuidString)",
                kAudioAggregateDeviceMainSubDeviceKey: outputUID,
                kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceTapAutoStartKey: false,
                kAudioAggregateDeviceTapListKey: [[
                    kAudioSubTapUIDKey: description.uuid.uuidString,
                    kAudioSubTapDriftCompensationKey: true,
                ]],
            ]
            try Self.check(AudioHardwareCreateAggregateDevice(composition as CFDictionary, &newAggregate),
                           .createAggregate)

            let channels = Int(asbd.mChannelsPerFrame)
            let interleaved = channels == 1 || asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
            var rate = asbd.mSampleRate
            if let nominal = HAL.nominalRate(newAggregate), nominal != rate {
                log.notice("tap says \(Int(asbd.mSampleRate), privacy: .public) Hz, device runs at \(Int(nominal), privacy: .public) Hz")
                rate = nominal
            }
            let newRing = MonoRing(sampleRate: rate)
            let block = Self.makeIOBlock(newRing, channels: channels, interleaved: interleaved)
            // A nil queue runs the block directly on the HAL's real-time IO thread.
            try Self.check(AudioDeviceCreateIOProcIDWithBlock(&newProc, newAggregate, nil, block), .createIOProc)
            try Self.check(AudioDeviceStart(newAggregate, newProc), .start)

            tapID = newTap
            aggregateID = newAggregate
            procID = newProc
            ring = newRing
            let built = Format(sampleRate: rate, tapRate: asbd.mSampleRate, channels: channels,
                               interleaved: interleaved, outputTransport: HAL.transport(output))
            format = built
            if listening {
                buildListeners = [
                    listen(newAggregate, kAudioDevicePropertyNominalSampleRate, .nominalRate),
                    listen(newTap, kAudioTapPropertyFormat, .tapFormat),
                ].compactMap { $0 }
            }
            log.info("tap running: \(Int(rate), privacy: .public) Hz, \(channels, privacy: .public) ch")
            return built
        } catch {
            if let newProc {
                AudioDeviceStop(newAggregate, newProc)
                AudioDeviceDestroyIOProcID(newAggregate, newProc)
            }
            if newAggregate != AudioObjectID(kAudioObjectUnknown) { AudioHardwareDestroyAggregateDevice(newAggregate) }
            AudioHardwareDestroyProcessTap(newTap)
            throw error
        }
    }

    /// Stops and destroys the chain in the order the HAL expects: device, IOProc, aggregate, tap. The ring stays
    /// readable until the next build, so the owner can drain what the IOProc wrote last.
    func teardown() {
        removeAll(&buildListeners)
        if aggregateID != AudioObjectID(kAudioObjectUnknown) {
            if let procID {
                Self.report(AudioDeviceStop(aggregateID, procID), "stop device", log)
                Self.report(AudioDeviceDestroyIOProcID(aggregateID, procID), "destroy IOProc", log)
            }
            Self.report(AudioHardwareDestroyAggregateDevice(aggregateID), "destroy aggregate", log)
        }
        if tapID != AudioObjectID(kAudioObjectUnknown) {
            Self.report(AudioHardwareDestroyProcessTap(tapID), "destroy tap", log)
        }
        tapID = AudioObjectID(kAudioObjectUnknown)
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        procID = nil
        format = nil
    }

    /// Ends the recording's use of the tap: no more change notices, chain torn down.
    func stop() {
        listening = false
        pendingWork?.cancel()
        pendingWork = nil
        pendingChanges.removeAll()
        removeAll(&systemListeners)
        teardown()
    }

    // MARK: Changes (queue)

    private func changed(_ change: Change) {
        guard listening else { return }
        pendingChanges.insert(change)
        pendingWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.firePending() }
        pendingWork = work
        queue.asyncAfter(deadline: .now() + .milliseconds(300), execute: work)
    }

    /// Reports the most significant change of the burst, if anything really changed.
    private func firePending() {
        let changes = pendingChanges
        pendingChanges.removeAll()
        pendingWork = nil
        guard listening else { return }
        if changes.contains(.defaultOutput) { return onChange(.defaultOutput) }
        if changes.contains(.systemOutput) { return onChange(.systemOutput) }
        guard let format else { return }
        if changes.contains(.nominalRate), let rate = HAL.nominalRate(aggregateID), rate != format.sampleRate {
            return onChange(.nominalRate)
        }
        var asbd = AudioStreamBasicDescription()
        if changes.contains(.tapFormat), HAL.read(tapID, kAudioTapPropertyFormat, into: &asbd) == noErr,
           asbd.mSampleRate != format.tapRate || Int(asbd.mChannelsPerFrame) != format.channels {
            onChange(.tapFormat)
        }
    }

    /// Listener blocks run on `listenerQueue` and only hop to the owner's queue: no HAL calls inside a listener.
    private func listen(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ change: Change) -> Listener? {
        var address = HAL.address(selector)
        let queue = queue
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            queue.async { self.changed(change) }
        }
        let status = AudioObjectAddPropertyListenerBlock(object, &address, listenerQueue, block)
        guard status == noErr else {
            log.error("listener for \(change.rawValue, privacy: .public) failed: \(status, privacy: .public)")
            return nil
        }
        return Listener(object: object, address: address, block: block)
    }

    private func removeAll(_ listeners: inout [Listener]) {
        for var listener in listeners {
            AudioObjectRemovePropertyListenerBlock(listener.object, &listener.address, listenerQueue, listener.block)
        }
        listeners.removeAll()
    }

    // MARK: Building blocks

    /// A mono global tap that leaves out Yapnip (its process object and bundle ID) and the media players, private to
    /// this process and never muted. On macOS 26 a process left out by bundle ID stays out across its relaunches.
    static func makeDescription(excludingUtter: Bool) -> CATapDescription {
        let own = excludingUtter ? HAL.processObject(pid: getpid()).map { [$0] } ?? [] : []
        let description = CATapDescription(monoGlobalTapButExcludeProcesses: own)
        description.uuid = UUID()
        description.name = "\(AppIdentity.name) Meeting"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        var excluded = excludedBundleIDs
        if excludingUtter { excluded.append(Bundle.main.bundleIdentifier ?? AppIdentity.bundleID) }
        description.bundleIDs = excluded
        description.isProcessRestoreEnabled = true
        return description
    }

    /// Built in a nonisolated static context: a block formed inside an isolated method would inherit that isolation
    /// and trap when the IO thread calls it. Takes only the last buffer whose channels match the tap: the output
    /// device's own input streams come first, and reading every buffer duplicated audio in Meetily.
    private static func makeIOBlock(_ ring: MonoRing, channels: Int, interleaved: Bool) -> AudioDeviceIOBlock {
        { _, inputData, inputTime, _, _ in
            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
            let count = buffers.count
            guard count > 0, channels > 0 else { return }
            let time = inputTime.pointee
            let host = time.mFlags.contains(.hostTimeValid) ? time.mHostTime : mach_absolute_time()
            if interleaved {
                var index = count - 1
                while index >= 0, Int(buffers[index].mNumberChannels) != channels { index -= 1 }
                guard index >= 0 else { return }
                let frames = Int(buffers[index].mDataByteSize) / (channels * MemoryLayout<Float>.size)
                ring.write(buffers, range: index..<(index + 1), frames: frames, channelsPerBuffer: channels,
                           hostTime: host)
            } else {
                guard count >= channels else { return }
                let range = (count - channels)..<count
                var index = range.lowerBound
                while index < range.upperBound, buffers[index].mNumberChannels == 1 { index += 1 }
                guard index == range.upperBound else { return }
                let frames = Int(buffers[count - 1].mDataByteSize) / MemoryLayout<Float>.size
                ring.write(buffers, range: range, frames: frames, channelsPerBuffer: 1, hostTime: host)
            }
        }
    }

    /// Whether a process the tap hears reports output now: any process but Yapnip and the left-out media players.
    /// Reads the HAL process list (no permission needed); for the zero watchdog.
    static func othersPlaying() -> Bool {
        let own = getpid()
        for object in HAL.processObjects() {
            var running: UInt32 = 0
            guard HAL.read(object, kAudioProcessPropertyIsRunningOutput, into: &running) == noErr, running != 0
            else { continue }
            var pid: pid_t = 0
            if HAL.read(object, kAudioProcessPropertyPID, into: &pid) == noErr, pid == own { continue }
            if let bundleID = HAL.string(object, kAudioProcessPropertyBundleID), isExcluded(bundleID) { continue }
            return true
        }
        return false
    }

    /// A left-out player or one of its helpers ("com.spotify.client.helper").
    static func isExcluded(_ bundleID: String) -> Bool {
        excludedBundleIDs.contains { bundleID == $0 || bundleID.hasPrefix($0 + ".") }
    }

    private static func check(_ status: OSStatus, _ step: Failure.Step) throws {
        guard status == noErr else { throw Failure(step: step, status: status) }
    }

    private static func report(_ status: OSStatus, _ step: StaticString, _ log: Logger) {
        guard status != noErr else { return }
        log.error("\(String(describing: step), privacy: .public) failed: \(status, privacy: .public)")
    }
}

extension SystemAudioTap {
    /// Read-only HAL property helpers shared by the capture files.
    enum HAL {
        static let system = AudioObjectID(kAudioObjectSystemObject)

        static func address(_ selector: AudioObjectPropertySelector,
                            _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal)
            -> AudioObjectPropertyAddress {
            AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        }

        /// Reads a fixed-size property (UInt32, Float64, pid_t, AudioStreamBasicDescription) into `value`.
        static func read<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                            scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                            into value: inout T) -> OSStatus {
            var address = address(selector, scope)
            var size = UInt32(MemoryLayout<T>.size)
            return withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0) }
        }

        /// CFString properties come back retained (+1), so they are taken with `takeRetainedValue`.
        static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                           scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> String? {
            var address = address(selector, scope)
            var value: Unmanaged<CFString>?
            var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            let status = withUnsafeMutablePointer(to: &value) {
                AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0)
            }
            guard status == noErr, let value else { return nil }
            return value.takeRetainedValue() as String
        }

        static func defaultDevice(_ selector: AudioObjectPropertySelector) -> AudioObjectID? {
            var device = AudioObjectID(kAudioObjectUnknown)
            guard read(system, selector, into: &device) == noErr, device != AudioObjectID(kAudioObjectUnknown)
            else { return nil }
            return device
        }

        static func nominalRate(_ device: AudioObjectID) -> Double? {
            var rate: Float64 = 0
            guard read(device, kAudioDevicePropertyNominalSampleRate, into: &rate) == noErr, rate > 0 else { return nil }
            return rate
        }

        /// `kAudioDevicePropertyTransportType` as four characters ("bltn", "blue", "usb").
        static func transport(_ device: AudioObjectID) -> String? {
            var code: UInt32 = 0
            guard read(device, kAudioDevicePropertyTransportType, into: &code) == noErr else { return nil }
            return fourCC(code)
        }

        /// The HAL process object for a PID, or nil while that process has not opened any audio yet.
        static func processObject(pid: pid_t) -> AudioObjectID? {
            var address = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
            var qualifier = pid
            var object = AudioObjectID(kAudioObjectUnknown)
            var size = UInt32(MemoryLayout<AudioObjectID>.size)
            let status = AudioObjectGetPropertyData(system, &address, UInt32(MemoryLayout<pid_t>.size), &qualifier,
                                                    &size, &object)
            return status == noErr && object != AudioObjectID(kAudioObjectUnknown) ? object : nil
        }

        static func processObjects() -> [AudioObjectID] {
            var address = address(kAudioHardwarePropertyProcessObjectList)
            var size: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
            var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
            guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &objects) == noErr else { return [] }
            return Array(objects.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
        }

        /// Four printable characters, trailing spaces trimmed ("usb "), or nil for any other code.
        static func fourCC(_ code: UInt32) -> String? {
            let bytes = [24, 16, 8, 0].map { UInt8((code >> UInt32($0)) & 0xFF) }
            guard bytes.allSatisfy({ $0 >= 32 && $0 < 127 }) else { return nil }
            let text = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
            return text.isEmpty ? nil : text
        }
    }
}
