import Foundation
import IOKit
import IOKit.pwr_mgt

/// Holds the system's sleep acknowledgement briefly so the recorder can flush before hardware powers down.
/// IOKit delivers every callback on the main run loop, including in modal and tracking modes.
@MainActor
final class MeetingSleepMonitor {
    // IOMessage.h uses function-like macros that Swift cannot import. These are iokit_common_msg's
    // sys_iokit (0x38 << 26), sub_iokit_common (0), and the documented message codes.
    private enum PowerMessage {
        static let canSleep: UInt32 = 0xe000_0270
        static let willSleep: UInt32 = 0xe000_0280
        static let hasPoweredOn: UInt32 = 0xe000_0300
    }

    private struct PendingSleep {
        let generation: UUID
        let timeout: Task<Void, Never>
    }

    private var connection: io_connect_t = IO_OBJECT_NULL
    private var notifier: io_object_t = IO_OBJECT_NULL
    private var port: IONotificationPortRef?
    private var source: CFRunLoopSource?
    private var onSleep: (@MainActor () async -> Void)?
    private var onWake: (@MainActor () -> Void)?
    private var pending: [Int: PendingSleep] = [:]
    private let allowPowerChange: (io_connect_t, Int) -> Void

    init(allowPowerChange: @escaping (io_connect_t, Int) -> Void = { connection, id in
        IOAllowPowerChange(connection, id)
    }) {
        self.allowPowerChange = allowPowerChange
    }

    isolated deinit { stop() }

    func start(onSleep: @escaping @MainActor () async -> Void, onWake: @escaping @MainActor () -> Void) -> Bool {
        guard connection == IO_OBJECT_NULL else { return true }
        let context = Unmanaged.passUnretained(self).toOpaque()
        connection = IORegisterForSystemPower(context, &port, { context, _, message, argument in
            guard let context else { return }
            let monitor = Unmanaged<MeetingSleepMonitor>.fromOpaque(context).takeUnretainedValue()
            let notification = Int(bitPattern: argument)
            MainActor.assumeIsolated { monitor.receive(message, notification: notification) }
        }, &notifier)
        guard connection != IO_OBJECT_NULL, let port,
              let source = IONotificationPortGetRunLoopSource(port)?.takeUnretainedValue() else {
            stop()
            return false
        }
        self.onSleep = onSleep
        self.onWake = onWake
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        return true
    }

    func stop() {
        for id in Array(pending.keys) { acknowledge(id) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        source = nil
        if notifier != IO_OBJECT_NULL {
            IODeregisterForSystemPower(&notifier)
            notifier = IO_OBJECT_NULL
        }
        if let port { IONotificationPortDestroy(port) }
        port = nil
        if connection != IO_OBJECT_NULL { IOServiceClose(connection) }
        connection = IO_OBJECT_NULL
        onSleep = nil
        onWake = nil
    }

    private func receive(_ message: UInt32, notification id: Int) {
        switch message {
        case PowerMessage.canSleep:
            allowPowerChange(connection, id)
        case PowerMessage.willSleep:
            guard let onSleep else {
                allowPowerChange(connection, id)
                return
            }
            beginSleep(id, work: onSleep)
        case PowerMessage.hasPoweredOn:
            onWake?()
        default:
            break
        }
    }

    private func beginSleep(_ id: Int, work: @escaping @MainActor () async -> Void) {
        guard pending[id] == nil else { return }
        let generation = UUID()
        let timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            self?.finishSleep(id, generation: generation)
        }
        pending[id] = PendingSleep(generation: generation, timeout: timeout)
        Task { [weak self] in
            await work()
            self?.finishSleep(id, generation: generation)
        }
    }

    private func finishSleep(_ id: Int, generation: UUID) {
        guard pending[id]?.generation == generation else { return }
        acknowledge(id)
    }

    private func acknowledge(_ id: Int) {
        guard let sleep = pending.removeValue(forKey: id) else { return }
        sleep.timeout.cancel()
        allowPowerChange(connection, id)
    }
}
