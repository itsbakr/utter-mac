import AppKit
import CoreGraphics
import UtterCore

/// Key codes, the tap's event mask and modifier conversions. Side detection from the device bits lives in
/// `TriggerKeyTracker` (UtterCore) so it is unit tested.
enum KeyCodes {
    /// flagsChanged, keyDown, keyUp and the three mouse-down types. Tap-disabled notifications always arrive.
    static let tapEventMask: CGEventMask = {
        let types: [CGEventType] = [.flagsChanged, .keyDown, .keyUp, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        return types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
    }()

    static func modifiers(_ flags: CGEventFlags) -> ModifierSet {
        TriggerKeyTracker.modifiers(fromFlags: flags.rawValue)
    }

    /// For the settings chord recorder.
    static func modifiers(_ flags: NSEvent.ModifierFlags) -> ModifierSet {
        var set: ModifierSet = []
        if flags.contains(.shift) { set.insert(.shift) }
        if flags.contains(.control) { set.insert(.control) }
        if flags.contains(.option) { set.insert(.option) }
        if flags.contains(.command) { set.insert(.command) }
        return set
    }

    /// "Ctrl+Option+V". Letters and digits use their US physical key names, matching how chords are matched.
    static func describe(_ chord: KeyChord) -> String {
        var parts: [String] = []
        if chord.modifiers.contains(.control) { parts.append("Ctrl") }
        if chord.modifiers.contains(.option) { parts.append("Option") }
        if chord.modifiers.contains(.shift) { parts.append("Shift") }
        if chord.modifiers.contains(.command) { parts.append("Cmd") }
        parts.append(keyName(chord.keyCode))
        return parts.joined(separator: "+")
    }

    static func keyName(_ keyCode: UInt16) -> String {
        if let index = ansiKeyCodes.firstIndex(of: keyCode) { return String(ansiKeyNames[index]) }
        return namedKeys[keyCode] ?? "Key \(keyCode)"
    }

    // kVK_ANSI_A through kVK_ANSI_Z, then kVK_ANSI_0 through kVK_ANSI_9.
    private static let ansiKeyNames = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
    private static let ansiKeyCodes: [UInt16] = [
        0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46, 45, 31, 35, 12, 15, 1, 17, 32, 9, 13, 7, 16, 6,
        29, 18, 19, 20, 21, 23, 22, 26, 28, 25,
    ]
    private static let namedKeys: [UInt16: String] = [
        36: "Return", 48: "Tab", 49: "Space", 51: "Delete", 53: "Esc", 117: "Forward Delete",
        123: "Left", 124: "Right", 125: "Down", 126: "Up",
        27: "-", 24: "=", 33: "[", 30: "]", 42: "\\", 41: ";", 39: "'", 43: ",", 47: ".", 44: "/", 50: "`",
    ]
}
