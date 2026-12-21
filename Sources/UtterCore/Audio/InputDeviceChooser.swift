import Foundation

/// The input devices CoreAudio reports at one moment, and whether the lid is closed (SPEC 5.12).
public struct InputDeviceSnapshot: Sendable, Equatable {
    /// Devices with at least one input channel, in CoreAudio's order.
    public var devices: [AudioInputDevice]
    public var defaultUID: String?
    /// The built-in mic of a MacBook is off while the lid is closed.
    public var clamshellClosed: Bool

    public init(devices: [AudioInputDevice] = [], defaultUID: String? = nil, clamshellClosed: Bool = false) {
        self.devices = devices
        self.defaultUID = defaultUID
        self.clamshellClosed = clamshellClosed
    }

    public var defaultDevice: AudioInputDevice? {
        devices.first { $0.uid == defaultUID } ?? devices.first { $0.isDefault }
    }
}

/// Which microphone a take records from (SPEC 5.12). Pure, so every rule is unit tested.
public enum InputDeviceChooser {
    public struct Choice: Equatable, Sendable {
        /// The device to open; nil leaves the engine on the system default input.
        public var device: AudioInputDevice?
        public var reason: Reason

        public init(device: AudioInputDevice?, reason: Reason) {
            self.device = device
            self.reason = reason
        }
    }

    public enum Reason: String, Sendable, Equatable {
        /// Following the system default input.
        case systemDefault
        /// The microphone picked in Settings.
        case selected
        /// The picked microphone is not connected: the fallback below is used.
        case selectedMissing
        /// The default is a Bluetooth headset, so the built-in mic keeps the headset in high-quality playback.
        case preferredBuiltIn
    }

    /// 1. A selected device that is connected and has an input channel wins.
    /// 2. A selected device that is missing falls through to 3 and 4, reported as `selectedMissing`.
    /// 3. A Bluetooth default with `preferBuiltIn` on, a built-in input and the lid open: the built-in input.
    /// 4. Otherwise the system default. Virtual and aggregate devices are only ever used when picked.
    public static func choose(devices: [AudioInputDevice], defaultUID: String?, selectedUID: String?,
                              preferBuiltIn: Bool, clamshellClosed: Bool) -> Choice {
        let inputs = devices.filter { $0.inputChannels > 0 }
        var missing = false
        if let selectedUID {
            if let selected = inputs.first(where: { $0.uid == selectedUID }) {
                return Choice(device: selected, reason: .selected)
            }
            missing = true
        }
        let defaultDevice = inputs.first { $0.uid == defaultUID } ?? inputs.first { $0.isDefault }
        if preferBuiltIn, !clamshellClosed, defaultDevice?.transport == .bluetooth,
           let builtIn = inputs.first(where: { $0.transport == .builtIn }) {
            return Choice(device: builtIn, reason: missing ? .selectedMissing : .preferredBuiltIn)
        }
        return Choice(device: nil, reason: missing ? .selectedMissing : .systemDefault)
    }

    public static func choose(_ snapshot: InputDeviceSnapshot, selectedUID: String?, preferBuiltIn: Bool) -> Choice {
        choose(devices: snapshot.devices, defaultUID: snapshot.defaultUID, selectedUID: selectedUID,
               preferBuiltIn: preferBuiltIn, clamshellClosed: snapshot.clamshellClosed)
    }
}

/// What Settings, the pill and the menus show about the microphone: every input, the default, and the
/// device a take records from with the reason (SPEC 5.12).
public struct InputDeviceStatus: Sendable, Equatable {
    public var snapshot: InputDeviceSnapshot
    public var choice: InputDeviceChooser.Choice

    public init(snapshot: InputDeviceSnapshot = InputDeviceSnapshot(),
                choice: InputDeviceChooser.Choice = .init(device: nil, reason: .systemDefault)) {
        self.snapshot = snapshot
        self.choice = choice
    }

    public var devices: [AudioInputDevice] { snapshot.devices }
    public var defaultDevice: AudioInputDevice? { snapshot.defaultDevice }
    /// The device takes record from now: the chosen one, else the system default.
    public var inUse: AudioInputDevice? { choice.device ?? snapshot.defaultDevice }
    /// Whether that device is a Bluetooth headset, whose input switches it to its call profile.
    public var inUseIsBluetooth: Bool { inUse?.transport == .bluetooth }
}
