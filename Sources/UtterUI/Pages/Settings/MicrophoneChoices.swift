import Foundation
import UtterCore

/// One entry of the Microphone pop-up: the system default (`uid` nil) or a device.
public struct MicrophoneOption: Identifiable, Hashable, Sendable {
    public var uid: String?
    public var title: String
    public var symbol: String
    public var isMissing: Bool

    public var id: String { uid ?? "" }

    public init(uid: String?, title: String, symbol: String, isMissing: Bool = false) {
        self.uid = uid
        self.title = title
        self.symbol = symbol
        self.isMissing = isMissing
    }
}

/// What Settings shows for the microphone (SPEC 5.12): the pop-up entries, its closed label, the line under the
/// title that says which device takes record from and why, and whether the built-in preference applies.
public struct MicrophoneChoices: Equatable, Sendable {
    public var options: [MicrophoneOption]
    /// nil is the system default.
    public var selectedUID: String?
    /// The closed pop-up: the device takes record from, or the picked one while it is not connected.
    public var label: String
    /// `label` for the narrow pop-up: "MacBook Air" for "MacBook Air Microphone".
    public var compactLabel: String
    public var detail: String
    /// The picked microphone is not connected.
    public var isWarning: Bool
    /// "Prefer the built-in mic" applies only with the system default and a built-in input.
    public var showsBuiltInPreference: Bool

    /// `savedName` is the picked microphone's last known name, shown while it is unplugged.
    public init(status: InputDeviceStatus, selectedUID: String?, savedName: String? = nil) {
        let devices = status.devices.filter { $0.inputChannels > 0 }
        let defaultDevice = status.defaultDevice
        let inUse = status.inUse
        var options = [MicrophoneOption(uid: nil, title: defaultDevice.map { "System default (\($0.name))" } ?? "System default",
                                        symbol: "mic")]
        options += devices.map { MicrophoneOption(uid: $0.uid, title: Self.title(for: $0), symbol: Self.symbol(for: $0)) }
        let missing = selectedUID.map { uid in !devices.contains { $0.uid == uid } } ?? false
        let missingName = "\(savedName ?? "Your microphone") (not connected)"
        if missing, let selectedUID {
            options.append(MicrophoneOption(uid: selectedUID, title: missingName, symbol: "mic.slash", isMissing: true))
        }
        self.options = options
        self.selectedUID = selectedUID
        isWarning = missing
        showsBuiltInPreference = selectedUID == nil && devices.contains { $0.transport == .builtIn }

        let inUseName = inUse?.name ?? "No microphone"
        label = missing ? savedName ?? "Your microphone" : inUseName
        compactLabel = Self.shortName(label)
        switch status.choice.reason {
        case _ where inUse == nil:
            detail = "No microphone found"
        case .selectedMissing:
            detail = "Not connected. Using \(inUseName)"
        case .selected:
            detail = "Kept when the default changes"
        case .preferredBuiltIn:
            detail = "Bluetooth default skipped"
        case .systemDefault:
            detail = "System input, unless you pick one"
        }
    }

    /// A device name for narrow places (the compact pop-up, the sidebar talk card): "MacBook Air" for
    /// "MacBook Air Microphone".
    public static func shortName(_ name: String) -> String {
        let suffix = " Microphone"
        guard name.hasSuffix(suffix), name.count > suffix.count else { return name }
        return String(name.dropLast(suffix.count))
    }

    /// Virtual and aggregate devices say so: they are only used when picked.
    static func title(for device: AudioInputDevice) -> String {
        switch device.transport {
        case .virtual: "\(device.name) (virtual)"
        case .aggregate: "\(device.name) (aggregate)"
        default: device.name
        }
    }

    /// The transport icon of the pop-up entry.
    public static func symbol(for device: AudioInputDevice) -> String {
        switch device.transport {
        case .builtIn: return "laptopcomputer"
        case .bluetooth:
            let name = device.name.lowercased()
            if name.contains("airpods max") { return "airpodsmax" }
            if name.contains("airpods pro") { return "airpodspro" }
            return name.contains("airpods") ? "airpods" : "headphones"
        case .usb: return "cable.connector"
        case .virtual: return "waveform"
        case .aggregate: return "square.stack"
        case .other: return "mic"
        }
    }
}
