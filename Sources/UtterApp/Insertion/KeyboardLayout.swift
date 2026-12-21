// The UCKeyTranslate search over key codes is adapted from Megaphone Sources/AppState.swift
// (keyCodeForCharacter), MIT, Copyright (c) 2026 Kuber Mehta.
import AppKit
import Carbon
import CoreGraphics

/// Layout-correct key codes for the V, C and Z of Cmd+V, Cmd+C and Cmd+Z. Main actor because TIS calls must run on the
/// main thread. Cached per input source and recomputed when the selected input source changes.
@MainActor
enum KeyboardLayout {
    struct Codes: Equatable {
        var v: CGKeyCode
        var c: CGKeyCode
        var z: CGKeyCode
    }

    static let ansi = Codes(v: CGKeyCode(kVK_ANSI_V), c: CGKeyCode(kVK_ANSI_C), z: CGKeyCode(kVK_ANSI_Z))

    private static var current: Codes?
    private static var bySourceID: [String: Codes] = [:]
    private static var observer: NSObjectProtocol?

    static var codes: Codes {
        observeChanges()
        if let current { return current }
        let resolved = resolveCurrent()
        current = resolved
        return resolved
    }

    private static func resolveCurrent() -> Codes {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue() else { return ansi }
        let sourceID = stringProperty(source, kTISPropertyInputSourceID)
        if let sourceID, let cached = bySourceID[sourceID] { return cached }
        let resolved = codes(for: source)
        if let sourceID { bySourceID[sourceID] = resolved }
        return resolved
    }

    /// The V, C and Z key codes of one keyboard layout input source; ANSI codes when it has no layout data.
    static func codes(for source: TISInputSource) -> Codes {
        guard let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return ansi }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else { return ansi }
        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        return Codes(v: keyCode(typing: "v", in: layout, preferred: ansi.v) ?? ansi.v,
                     c: keyCode(typing: "c", in: layout, preferred: ansi.c) ?? ansi.c,
                     z: keyCode(typing: "z", in: layout, preferred: ansi.z) ?? ansi.z)
    }

    /// The key that types `character` with Command held (the table apps match shortcuts against, which is how
    /// "Dvorak - QWERTY Cmd" and non-Latin layouts map Cmd+V), then without modifiers. Nil when none does.
    private static func keyCode(typing character: String, in layout: UnsafePointer<UCKeyboardLayout>,
                                preferred: CGKeyCode) -> CGKeyCode? {
        let keyboardType = UInt32(LMGetKbdType())
        let commandState = UInt32((cmdKey >> 8) & 0xFF)
        for modifiers in [commandState, 0] {
            if translate(preferred, modifiers, layout, keyboardType) == character { return preferred }
            for code in CGKeyCode(0)..<128 where translate(code, modifiers, layout, keyboardType) == character {
                return code
            }
        }
        return nil
    }

    private static func translate(_ code: CGKeyCode, _ modifiers: UInt32, _ layout: UnsafePointer<UCKeyboardLayout>,
                                  _ keyboardType: UInt32) -> String? {
        var deadKeyState: UInt32 = 0
        var length = 0
        var chars = [UniChar](repeating: 0, count: 4)
        let status = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), modifiers, keyboardType,
                                    OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeyState,
                                    chars.count, &length, &chars)
        guard status == noErr, length == 1 else { return nil }
        return String(utf16CodeUnits: chars, count: 1).lowercased()
    }

    private static func stringProperty(_ source: TISInputSource, _ key: CFString) -> String? {
        guard let pointer = TISGetInputSourceProperty(source, key) else { return nil }
        return Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
    }

    private static func observeChanges() {
        guard observer == nil else { return }
        let name = Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String)
        observer = DistributedNotificationCenter.default().addObserver(forName: name, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { current = nil }
        }
    }
}
