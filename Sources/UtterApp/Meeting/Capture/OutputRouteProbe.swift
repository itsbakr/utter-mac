import CoreAudio
import Foundation
import Synchronization
import UtterCore

/// Where the Mac's sound goes now, for the echo layers of NOTETAKER.md 2.6 (SPEC 14.6): headphones keep the call out
/// of the mic; with speakers the meeting window suggests headphones once. Reads only HAL properties of the default
/// output (no permission). Nonisolated; callable from any thread.
enum OutputRouteProbe {
    /// The default output as `CaptureRules.isHeadphones` sees it. `name` is for the UI only: never log it.
    struct Route: Sendable, Equatable {
        var headphones: Bool?
        var name: String?
        /// `kAudioDevicePropertyTransportType` as four characters ("bltn", "blue").
        var transport: String?
        /// The output data source as four characters ("hdpn", "ispk"), when the device has one.
        var dataSource: String?
    }

    static func current() -> (headphones: Bool?, name: String?) {
        let now = route()
        return (now.headphones, now.name)
    }

    static func route() -> Route {
        guard let device = SystemAudioTap.HAL.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice) else {
            return Route()
        }
        let name = SystemAudioTap.HAL.string(device, kAudioObjectPropertyName)
        let transport = SystemAudioTap.HAL.transport(device)
        var source: UInt32 = 0
        let dataSource = SystemAudioTap.HAL.read(device, kAudioDevicePropertyDataSource,
                                                 scope: kAudioDevicePropertyScopeOutput, into: &source) == noErr
            ? SystemAudioTap.HAL.fourCC(source) : nil
        return Route(headphones: CaptureRules.isHeadphones(dataSource: dataSource, transport: transport, name: name),
                     name: name, transport: transport, dataSource: dataSource)
    }

    /// Yields when the default output changes or its data source does (a plug in the headphone jack). Listening
    /// stops when the stream's consumer goes away.
    static func changes() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let queue = DispatchQueue(label: "utter.meeting.route")
        let observer = observe(on: queue) { continuation.yield() }
        continuation.onTermination = { _ in observer.cancel() }
        return stream
    }

    /// Calls `changed` on `queue` whenever the route may have changed. Keep the observer for as long as the calls
    /// are wanted; it stops when released or cancelled.
    static func observe(on queue: DispatchQueue, _ changed: @escaping @Sendable () -> Void) -> Observer {
        let observer = Observer(queue: queue, changed: changed)
        observer.start()
        return observer
    }

    /// Listens to the default output on the system object, and to the data source of whichever device is the
    /// default, moving that listener when the default changes.
    final class Observer: @unchecked Sendable {
        private let queue: DispatchQueue
        private let changed: @Sendable () -> Void
        private let listenerQueue = DispatchQueue(label: "utter.meeting.route.listeners")
        private let state = Mutex(State())
        /// Set once in `start`, before any listener can fire.
        private var blocks: Blocks?

        private struct State {
            var device = AudioObjectID(kAudioObjectUnknown)
            var cancelled = false
        }

        private struct Blocks {
            let defaultChanged: AudioObjectPropertyListenerBlock
            let sourceChanged: AudioObjectPropertyListenerBlock
        }

        fileprivate init(queue: DispatchQueue, changed: @escaping @Sendable () -> Void) {
            self.queue = queue
            self.changed = changed
        }

        deinit { cancel() }

        fileprivate func start() {
            let made = Blocks(defaultChanged: { [weak self] _, _ in self?.defaultOutputChanged() },
                              sourceChanged: { [weak self] _, _ in self?.notify() })
            blocks = made
            var address = Self.defaultOutputAddress
            AudioObjectAddPropertyListenerBlock(SystemAudioTap.HAL.system, &address, listenerQueue, made.defaultChanged)
            listenerQueue.async { [weak self] in self?.followDefault() }
        }

        /// Stops all listening; safe to call more than once and from any thread.
        func cancel() {
            let device = state.withLock { state -> AudioObjectID? in
                guard !state.cancelled else { return nil }
                state.cancelled = true
                defer { state.device = AudioObjectID(kAudioObjectUnknown) }
                return state.device
            }
            guard let device, let blocks else { return }
            var address = Self.defaultOutputAddress
            AudioObjectRemovePropertyListenerBlock(SystemAudioTap.HAL.system, &address, listenerQueue,
                                                   blocks.defaultChanged)
            if device != AudioObjectID(kAudioObjectUnknown) { removeSourceListener(from: device, blocks) }
        }

        /// Listener queue.
        private func defaultOutputChanged() {
            followDefault()
            notify()
        }

        /// Listener queue: moves the data source listener to the current default output.
        private func followDefault() {
            guard let blocks else { return }
            let next = SystemAudioTap.HAL.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice)
                ?? AudioObjectID(kAudioObjectUnknown)
            let previous = state.withLock { state -> AudioObjectID? in
                guard !state.cancelled, state.device != next else { return nil }
                defer { state.device = next }
                return state.device
            }
            guard let previous else { return }
            if previous != AudioObjectID(kAudioObjectUnknown) { removeSourceListener(from: previous, blocks) }
            guard next != AudioObjectID(kAudioObjectUnknown) else { return }
            var address = Self.dataSourceAddress
            AudioObjectAddPropertyListenerBlock(next, &address, listenerQueue, blocks.sourceChanged)
            // A cancel that ran while this was being added has missed it.
            if state.withLock({ $0.cancelled }) { removeSourceListener(from: next, blocks) }
        }

        private func removeSourceListener(from device: AudioObjectID, _ blocks: Blocks) {
            var address = Self.dataSourceAddress
            AudioObjectRemovePropertyListenerBlock(device, &address, listenerQueue, blocks.sourceChanged)
        }

        private func notify() {
            guard !state.withLock({ $0.cancelled }) else { return }
            queue.async(execute: changed)
        }

        private static let defaultOutputAddress = SystemAudioTap.HAL.address(kAudioHardwarePropertyDefaultOutputDevice)
        private static let dataSourceAddress = SystemAudioTap.HAL.address(kAudioDevicePropertyDataSource,
                                                                          kAudioDevicePropertyScopeOutput)
    }
}
