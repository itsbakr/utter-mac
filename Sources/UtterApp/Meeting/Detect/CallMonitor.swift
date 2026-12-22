// The per-process listeners, re-registered whenever the process list changes, follow audiotap
// (github.com/danielkosten/audiotap, audioprocs.swift at the repository root, commit c5a7d4a, MIT, Copyright (c) 2026
// Daniel Kosten).
// The outermost .app in a process's path as its enclosing app follows Yogurt (github.com/FrigadeHQ/yogurt,
// app/native/yogurt-mac/main.swift `enclosingAppId`, commit e48167c, MIT, Copyright (c) 2026 Frigade).
import CoreAudio
import Darwin
import Foundation
import os
import UtterCore

/// The processes using audio, for call detection (SPEC 14.2): the HAL's process list with each process's running
/// input and output. Listeners on the list and on every listed process's IsRunningInput and IsRunningOutput,
/// re-registered whenever the list changes (the list listener alone misses a process that opens the mic later),
/// and a 10 s poll as a safety net. Changes within 100 ms make one `AudioProcessSnapshot`. Yapnip's own process
/// never leaves this class, so dictation never looks like a call. Each process's enclosing or responsible app is
/// read once per PID. Only read-only HAL properties: no permission and no prompt. All work runs on the private
/// queue `utter.meeting.calls`. Only setup problems are logged here, as OSStatus codes; bundle IDs and counts are
/// logged by the coordinator. The poll sends a snapshot only when the list changed.
final class CallMonitor: @unchecked Sendable {
    /// One snapshot per change, newest kept when the reader falls behind (each is the whole list).
    let snapshots: AsyncStream<AudioProcessSnapshot>
    private let continuation: AsyncStream<AudioProcessSnapshot>.Continuation
    private let queue = DispatchQueue(label: "utter.meeting.calls", qos: .utility)

    private static let log = Logger(subsystem: AppIdentity.bundleID, category: "meeting.detect")
    private static let system = AudioObjectID(kAudioObjectSystemObject)
    private static let coalescing: DispatchTimeInterval = .milliseconds(100)
    private static let pollInterval: DispatchTimeInterval = .seconds(10)
    private static let ownPID = ProcessInfo.processInfo.processIdentifier
    private static let runningSelectors = [kAudioProcessPropertyIsRunningInput, kAudioProcessPropertyIsRunningOutput]

    // Everything below is confined to `queue`.
    private var running = false
    private var listListener: AudioObjectPropertyListenerBlock?
    private var processListeners: [AudioObjectID: AudioObjectPropertyListenerBlock] = [:]
    private var poll: DispatchSourceTimer?
    private var snapshotPending = false
    private var identities: [pid_t: Identity] = [:]
    /// The processes of the last snapshot sent, so the poll sends nothing when nothing changed.
    private var lastSent: [AudioProcessInfo]?
    /// Bundle IDs of the app bundles seen in process paths, read from their Info.plist once.
    private var appBundleIDs: [String: String] = [:]

    /// What a PID's path says about it.
    private struct Identity {
        var enclosingAppBundleID: String?
        var processName: String?
    }

    init() {
        (snapshots, continuation) = AsyncStream.makeStream(of: AudioProcessSnapshot.self, bufferingPolicy: .bufferingNewest(4))
    }

    deinit {
        // Nothing else holds the monitor now: the listeners capture it weakly.
        removeListeners()
        poll?.cancel()
        continuation.finish()
    }

    /// Registers the listeners, starts the poll and sends a first snapshot. Calling it again changes nothing.
    func start() {
        queue.async { [self] in
            guard !running else { return }
            running = true
            var address = Self.address(kAudioHardwarePropertyProcessObjectList)
            let block = Self.listener { [weak self] in self?.listChanged() }
            let status = AudioObjectAddPropertyListenerBlock(Self.system, &address, queue, block)
            if status == noErr {
                listListener = block
            } else {
                // Calls are then found by the 10 s poll alone, up to 10 s late.
                Self.log.error("process list listener not added: OSStatus \(status, privacy: .public)")
            }
            if Self.responsiblePIDFunction == nil {
                // WebKit audio outside any app then goes to Safari and its web apps, read by their pages.
                Self.log.notice("responsible process lookup unavailable")
            }
            registerProcessListeners()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + Self.pollInterval, repeating: Self.pollInterval, leeway: .seconds(1))
            timer.setEventHandler { [weak self] in self?.polled() }
            timer.resume()
            poll = timer
            send(read())
        }
    }

    /// Removes every listener and stops the poll; `start` can follow.
    func stop() {
        queue.async { [self] in
            guard running else { return }
            running = false
            removeListeners()
            poll?.cancel()
            poll = nil
            identities = [:]
            lastSent = nil
        }
    }

    /// The list now, read on the monitor's queue: it blocks the caller for a few HAL reads (plus a path for a PID
    /// not seen before), so it is called off the main actor. Works whether or not the monitor runs.
    func snapshotNow() -> AudioProcessSnapshot {
        queue.sync { read() }
    }

    // MARK: Listeners

    /// Built in a static context, so the HAL's block carries no isolation.
    private static func listener(_ changed: @escaping @Sendable () -> Void) -> AudioObjectPropertyListenerBlock {
        { _, _ in changed() }
    }

    private func listChanged() {
        guard running else { return }
        registerProcessListeners()
        snapshotSoon()
    }

    private func polled() {
        guard running else { return }
        // A missed list notification leaves a process without listeners until the list is read again.
        if Set(Self.processObjects()) != Set(processListeners.keys) { registerProcessListeners() }
        let snapshot = read()
        // The reader already has this list: waking it for nothing every 10 s costs battery all day.
        guard !MeetingAppDetection.sameProcesses(lastSent, snapshot.processes) else { return }
        send(snapshot)
    }

    private func send(_ snapshot: AudioProcessSnapshot) {
        lastSent = snapshot.processes
        continuation.yield(snapshot)
    }

    /// One listener per process for IsRunningInput and IsRunningOutput, all registered anew: object IDs of processes
    /// that left must not keep stale entries.
    private func registerProcessListeners() {
        removeProcessListeners()
        for object in Self.processObjects() {
            let block = Self.listener { [weak self] in self?.snapshotSoon() }
            var added = false
            for selector in Self.runningSelectors {
                var address = Self.address(selector)
                if AudioObjectAddPropertyListenerBlock(object, &address, queue, block) == noErr { added = true }
            }
            if added { processListeners[object] = block }
        }
    }

    private func removeProcessListeners() {
        for (object, block) in processListeners {
            for selector in Self.runningSelectors {
                var address = Self.address(selector)
                // A process that left answers with an error; its listeners went with it.
                AudioObjectRemovePropertyListenerBlock(object, &address, queue, block)
            }
        }
        processListeners = [:]
    }

    private func removeListeners() {
        removeProcessListeners()
        if let listListener {
            var address = Self.address(kAudioHardwarePropertyProcessObjectList)
            AudioObjectRemovePropertyListenerBlock(Self.system, &address, queue, listListener)
            self.listListener = nil
        }
    }

    /// Changes within 100 ms make one snapshot.
    private func snapshotSoon() {
        guard running, !snapshotPending else { return }
        snapshotPending = true
        queue.asyncAfter(deadline: .now() + Self.coalescing) { [weak self] in
            guard let self else { return }
            snapshotPending = false
            guard running else { return }
            send(read())
        }
    }

    // MARK: Reading

    /// Every process running input or output, Yapnip's own left out by PID, by bundle ID and by enclosing app.
    private func read() -> AudioProcessSnapshot {
        let at = Date()
        var processes: [AudioProcessInfo] = []
        var listed = Set<pid_t>()
        for object in Self.processObjects() {
            guard let pid = Self.int32(object, kAudioProcessPropertyPID), pid > 0 else { continue }
            listed.insert(pid)
            guard pid != Self.ownPID else { continue }
            let input = Self.bool(object, kAudioProcessPropertyIsRunningInput)
            let output = Self.bool(object, kAudioProcessPropertyIsRunningOutput)
            guard input || output else { continue }
            let bundleID = Self.string(object, kAudioProcessPropertyBundleID).flatMap { $0.isEmpty ? nil : $0 }
            guard bundleID != AppIdentity.bundleID else { continue }
            let identity = identity(of: pid, bundleID: bundleID)
            guard identity.enclosingAppBundleID != AppIdentity.bundleID else { continue }
            processes.append(AudioProcessInfo(pid: pid, bundleID: bundleID,
                                              enclosingAppBundleID: identity.enclosingAppBundleID,
                                              processName: identity.processName,
                                              isRunningInput: input, isRunningOutput: output))
        }
        // A PID that left the list may come back as another process.
        identities = identities.filter { listed.contains($0.key) }
        return AudioProcessSnapshot(at: at, processes: processes)
    }

    /// The outermost .app in the process's path, when it is another app than the process's own; for a process
    /// outside any app (WebKit's GPU and content services), the app of its responsible process. Read once per PID.
    private func identity(of pid: pid_t, bundleID: String?) -> Identity {
        if let known = identities[pid] { return known }
        let path = Self.path(of: pid)
        var enclosing = path.flatMap(appBundleID(enclosing:))
        if path.flatMap(MeetingAppCatalog.outermostApp(inPath:)) == nil, let responsible = Self.responsiblePID(pid),
           responsible != pid {
            enclosing = Self.path(of: responsible).flatMap(appBundleID(enclosing:))
        }
        if enclosing == bundleID { enclosing = nil }
        let identity = Identity(enclosingAppBundleID: enclosing,
                                processName: path.map { URL(fileURLWithPath: $0).lastPathComponent })
        identities[pid] = identity
        return identity
    }

    private func appBundleID(enclosing path: String) -> String? {
        guard let app = MeetingAppCatalog.outermostApp(inPath: path) else { return nil }
        if let known = appBundleIDs[app] { return known }
        guard let id = Bundle(path: app)?.bundleIdentifier, !id.isEmpty else { return nil }
        appBundleIDs[app] = id
        return id
    }

    private static func path(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private typealias ResponsiblePIDFunction = @convention(c) (pid_t) -> pid_t

    /// `responsibility_get_pid_responsible_for_pid` is private: looked up once, and skipped when it is missing.
    private static let responsiblePIDFunction: ResponsiblePIDFunction? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else {
            return nil
        }
        return unsafeBitCast(symbol, to: ResponsiblePIDFunction.self)
    }()

    private static func responsiblePID(_ pid: pid_t) -> pid_t? {
        guard let function = responsiblePIDFunction else { return nil }
        let responsible = function(pid)
        return responsible > 0 ? responsible : nil
    }

    // MARK: HAL properties

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private static func processObjects() -> [AudioObjectID] {
        var address = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &objects) == noErr else { return [] }
        return Array(objects.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    private static func int32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Int32? {
        var address = address(selector)
        var value: Int32 = 0
        var size = UInt32(MemoryLayout<Int32>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func bool(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Bool {
        var address = address(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return false }
        return value != 0
    }

    /// CFString properties come back retained (+1), so they are taken with `takeRetainedValue`.
    private static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0) }
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }
}
