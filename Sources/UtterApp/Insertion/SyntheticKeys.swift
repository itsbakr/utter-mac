// The four-event Command sequence from a private event source, the device-dependent Command bit and the
// modifier wait are adapted from Yap Sources/Services/TextInjector.swift (postSyntheticPaste,
// waitForModifiersToClear), MIT, Copyright (c) 2026 Frigade, Inc.
import AppKit
import Carbon
import CoreGraphics
import UtterCore

/// Posts Yapnip's own key events. Every event carries `AppIdentity.syntheticEventTag`, so Yapnip's event tap
/// ignores it and it never counts as user activity.
@MainActor
enum SyntheticKeys {
    static let returnKey = CGKeyCode(kVK_Return)
    static let commandKey = CGKeyCode(kVK_Command)

    /// NX_DEVICELCMDKEYMASK: Carbon, Qt and Java apps read the device bit and ignore a bare Command flag.
    private static let deviceLeftCommand: UInt64 = 0x08
    private static let step: TimeInterval = 0.005
    private static let watchedModifiers: NSEvent.ModifierFlags = [.command, .shift, .option, .control, .function]

    /// Cmd+V with the layout-correct V. Returns `systemUptime` at the V key-down, nil if nothing was posted.
    @discardableResult
    static func paste() async -> TimeInterval? {
        await commandChord(KeyboardLayout.codes.v)
    }

    @discardableResult
    static func copy() async -> TimeInterval? {
        await commandChord(KeyboardLayout.codes.c)
    }

    /// One Cmd+Z with the layout-correct Z, for Undo cleanup (SPEC 7.7). Never posted twice for one undo.
    @discardableResult
    static func undo() async -> TimeInterval? {
        await commandChord(KeyboardLayout.codes.z)
    }

    /// Return with no modifiers.
    static func pressReturn() async {
        guard let source = makeSource() else { return }
        post(returnKey, down: true, flags: [], source: source)
        await sleepIgnoringCancellation(step)
        post(returnKey, down: false, flags: [], source: source)
    }

    /// Polls the physical modifier state every 10 ms. True once none of Command, Shift, Option, Control or Fn
    /// is held; false when `timeout` passed first.
    @discardableResult
    static func waitForModifiersToClear(timeout: TimeInterval = 0.6) async -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while true {
            if NSEvent.modifierFlags.intersection(watchedModifiers).isEmpty { return true }
            if ProcessInfo.processInfo.systemUptime >= deadline { return false }
            await sleepIgnoringCancellation(0.01)
        }
    }

    /// Command down, key down, key up, Command up, 5 ms apart. Chromium rebuilds modifier state from the raw
    /// event stream, so a lone key with the Command flag is not enough there.
    private static func commandChord(_ key: CGKeyCode) async -> TimeInterval? {
        guard let source = makeSource() else { return nil }
        let flags = CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | deviceLeftCommand)
        post(commandKey, down: true, flags: flags, source: source)
        await sleepIgnoringCancellation(step)
        let keyDownAt = post(key, down: true, flags: flags, source: source) ? ProcessInfo.processInfo.systemUptime : nil
        await sleepIgnoringCancellation(step)
        post(key, down: false, flags: flags, source: source)
        await sleepIgnoringCancellation(step)
        post(commandKey, down: false, flags: [], source: source)
        return keyDownAt
    }

    /// A private source has its own modifier state, so keys the user is holding cannot leak into these events.
    private static func makeSource() -> CGEventSource? {
        let source = CGEventSource(stateID: .privateState)
        // Never mute the user's own typing after a synthetic event.
        source?.localEventsSuppressionInterval = 0
        return source
    }

    @discardableResult
    private static func post(_ key: CGKeyCode, down: Bool, flags: CGEventFlags, source: CGEventSource) -> Bool {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down) else { return false }
        event.flags = flags
        event.setIntegerValueField(.eventSourceUserData, value: AppIdentity.syntheticEventTag)
        event.post(tap: .cghidEventTap)
        return true
    }
}

/// Sleeps without observing task cancellation. A key sequence that has started must always finish (a missing
/// Command up leaves apps believing Command is held), so insertion delays never end early.
func sleepIgnoringCancellation(_ seconds: TimeInterval) async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + seconds) {
            continuation.resume()
        }
    }
}
