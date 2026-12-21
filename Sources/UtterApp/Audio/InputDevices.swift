import CoreAudio
import Foundation
import IOKit
import UtterCore

/// CoreAudio input devices (SPEC 5.12): the list with names, transports and channel counts, the system default
/// input, UID to device ID, the lid state, and listeners for hot-plug. Nonisolated; callable from any thread.
/// Listing devices needs no microphone permission.
enum InputDevices {
    private static let system = AudioObjectID(kAudioObjectSystemObject)

    /// Every visible device with an input channel, and the default input.
    static func snapshot() -> InputDeviceSnapshot {
        let defaultID = defaultInputID()
        var devices: [AudioInputDevice] = []
        var defaultUID: String?
        for id in deviceIDs() where !isHidden(id) {
            let channels = inputChannels(id)
            guard channels > 0, let uid = string(id, kAudioDevicePropertyDeviceUID) else { continue }
            let isDefault = id == defaultID
            if isDefault { defaultUID = uid }
            devices.append(AudioInputDevice(uid: uid, name: string(id, kAudioObjectPropertyName) ?? uid,
                                            transport: transport(id), inputChannels: channels, isDefault: isDefault))
        }
        return InputDeviceSnapshot(devices: devices, defaultUID: defaultUID, clamshellClosed: Clamshell.isClosed)
    }

    /// The CoreAudio ID of a connected device, nil when it is gone.
    static func deviceID(forUID uid: String) -> AudioDeviceID? {
        deviceIDs().first { string($0, kAudioDevicePropertyDeviceUID) == uid }
    }

    // MARK: Listeners

    /// Calls `changed` on `queue` when a device comes or goes or the default input changes. Keep the returned
    /// observer for as long as the calls are wanted.
    static func observe(on queue: DispatchQueue, _ changed: @escaping @Sendable () -> Void) -> Observer {
        let block: AudioObjectPropertyListenerBlock = { _, _ in changed() }
        let selectors = [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice]
        var added: [AudioObjectPropertySelector] = []
        for selector in selectors {
            var address = globalAddress(selector)
            if AudioObjectAddPropertyListenerBlock(system, &address, queue, block) == noErr { added.append(selector) }
        }
        return Observer(selectors: added, queue: queue, block: block)
    }

    /// Removes its listeners when released.
    final class Observer: @unchecked Sendable {
        private let selectors: [AudioObjectPropertySelector]
        private let queue: DispatchQueue
        private let block: AudioObjectPropertyListenerBlock

        fileprivate init(selectors: [AudioObjectPropertySelector], queue: DispatchQueue,
                         block: @escaping AudioObjectPropertyListenerBlock) {
            self.selectors = selectors
            self.queue = queue
            self.block = block
        }

        deinit {
            for selector in selectors {
                var address = InputDevices.globalAddress(selector)
                AudioObjectRemovePropertyListenerBlock(InputDevices.system, &address, queue, block)
            }
        }
    }

    // MARK: Properties

    private static func globalAddress(_ selector: AudioObjectPropertySelector,
                                      scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal)
        -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func deviceIDs() -> [AudioDeviceID] {
        var address = globalAddress(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioDeviceID>.size))
    }

    private static func defaultInputID() -> AudioDeviceID? {
        var address = globalAddress(kAudioHardwarePropertyDefaultInputDevice)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &id) == noErr, id != 0 else { return nil }
        return id
    }

    private static func uint32(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var address = globalAddress(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    /// CFString properties come back retained (+1), so they are taken with `takeRetainedValue`.
    private static func string(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = globalAddress(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(id, &address, 0, nil, &size, $0) }
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    private static func isHidden(_ id: AudioDeviceID) -> Bool {
        (uint32(id, kAudioDevicePropertyIsHidden) ?? 0) != 0
    }

    private static func inputChannels(_ id: AudioDeviceID) -> Int {
        var address = globalAddress(kAudioDevicePropertyStreamConfiguration, scope: kAudioDevicePropertyScopeInput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func transport(_ id: AudioDeviceID) -> AudioTransport {
        switch uint32(id, kAudioDevicePropertyTransportType) {
        case kAudioDeviceTransportTypeBuiltIn: .builtIn
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: .bluetooth
        case kAudioDeviceTransportTypeUSB: .usb
        case kAudioDeviceTransportTypeVirtual: .virtual
        case kAudioDeviceTransportTypeAggregate, kAudioDeviceTransportTypeAutoAggregate: .aggregate
        default: .other
        }
    }
}

/// Whether a MacBook's lid is closed, from `IOPMrootDomain`'s `AppleClamshellState`; false on desktops.
enum Clamshell {
    /// Looked up once; the root power domain lives as long as the system.
    private static let rootDomain: io_service_t = IOServiceGetMatchingService(kIOMainPortDefault,
                                                                              IOServiceMatching("IOPMrootDomain"))

    static var isClosed: Bool {
        guard rootDomain != 0,
              let value = IORegistryEntryCreateCFProperty(rootDomain, "AppleClamshellState" as CFString,
                                                          kCFAllocatorDefault, 0)?.takeRetainedValue()
        else { return false }
        return (value as? Bool) ?? false
    }
}
