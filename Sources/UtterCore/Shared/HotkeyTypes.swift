import Foundation

/// Side-independent modifier set used by the gesture machine and hotkey chords.
public struct ModifierSet: OptionSet, Codable, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let shift = ModifierSet(rawValue: 1 << 0)
    public static let control = ModifierSet(rawValue: 1 << 1)
    public static let option = ModifierSet(rawValue: 1 << 2)
    public static let command = ModifierSet(rawValue: 1 << 3)
}

public enum TriggerSide: String, Codable, Sendable, CaseIterable {
    case right, left, either
}

public struct KeyChord: Codable, Sendable, Hashable {
    /// Physical key code (kVK_ANSI_*), matched regardless of layout.
    public var keyCode: UInt16
    public var modifiers: ModifierSet

    public init(keyCode: UInt16, modifiers: ModifierSet) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    public static let pasteLastDefault = KeyChord(keyCode: 9, modifiers: [.control, .option])  // Ctrl+Option+V
    public static let copyLastDefault = KeyChord(keyCode: 8, modifiers: [.control, .option])   // Ctrl+Option+C
    public static let undoCleanupDefault = KeyChord(keyCode: 6, modifiers: [.control, .option]) // Ctrl+Option+Z
    public static let toggleMeetingDefault = KeyChord(keyCode: 46, modifiers: [.control, .option]) // Ctrl+Option+M

    /// Command alone or with Shift and no Control or Option: the app in front's keys (Copy, Paste, Quit), which an
    /// anywhere shortcut would take from every app.
    public var isAppCommand: Bool {
        modifiers.contains(.command) && !modifiers.contains(.control) && !modifiers.contains(.option)
    }

    /// Chords macOS keeps for itself (System Settings > Keyboard > Keyboard Shortcuts), which an anywhere shortcut
    /// would take away from the system.
    public static let systemReserved: Set<KeyChord> = {
        var out: Set<KeyChord> = [
            KeyChord(keyCode: 49, modifiers: [.control]),                   // Space: previous input source
            KeyChord(keyCode: 49, modifiers: [.control, .option]),          // next input source
            KeyChord(keyCode: 49, modifiers: [.control, .command]),         // Emoji & Symbols
            KeyChord(keyCode: 49, modifiers: [.command, .option]),          // Finder search window
            KeyChord(keyCode: 12, modifiers: [.control, .command]),         // Q: Lock Screen
            KeyChord(keyCode: 3, modifiers: [.control, .command]),          // F: full screen
            KeyChord(keyCode: 53, modifiers: [.command, .option]),          // Escape: Force Quit
            KeyChord(keyCode: 2, modifiers: [.command, .option]),           // D: Dock hiding
            KeyChord(keyCode: 4, modifiers: [.command, .option]),           // H: Hide Others
            KeyChord(keyCode: 46, modifiers: [.command, .option]),          // M: minimize all
            KeyChord(keyCode: 13, modifiers: [.command, .option]),          // W: close all
            KeyChord(keyCode: 20, modifiers: [.control, .shift, .command]), // 3: screenshot to the clipboard
            KeyChord(keyCode: 21, modifiers: [.control, .shift, .command]), // 4: area to the clipboard
        ]
        // Arrows: Mission Control, App Exposé and moving between Spaces
        for arrow: UInt16 in [123, 124, 125, 126] { out.insert(KeyChord(keyCode: arrow, modifiers: [.control])) }
        return out
    }()
}

public struct GestureConfig: Sendable, Equatable {
    public var trigger: TriggerSide
    public var minHold: TimeInterval          // 0.200 (setting range 0.150 to 0.300)
    public var tapMax: TimeInterval           // 0.300: a silent release under this is a tap
    public var doubleTapWindow: TimeInterval  // 0.350, from tap release to second press
    public var maxTake: TimeInterval          // 600
    public var capWarningLead: TimeInterval   // 60
    public var commandModeEnabled: Bool
    public var pasteLast: KeyChord?
    public var copyLast: KeyChord?
    /// "Use raw text for last take" (SPEC 7.7); nil when off.
    public var undoCleanup: KeyChord?
    /// Start or stop meeting notes (SPEC 14.1); nil when off.
    public var toggleMeeting: KeyChord?
    public var enabled: Bool                  // false while paused

    public init(trigger: TriggerSide = .right, minHold: TimeInterval = 0.2, tapMax: TimeInterval = 0.3,
                doubleTapWindow: TimeInterval = 0.35, maxTake: TimeInterval = 600, capWarningLead: TimeInterval = 60,
                commandModeEnabled: Bool = true, pasteLast: KeyChord? = .pasteLastDefault,
                copyLast: KeyChord? = .copyLastDefault, undoCleanup: KeyChord? = .undoCleanupDefault,
                toggleMeeting: KeyChord? = .toggleMeetingDefault, enabled: Bool = true) {
        self.trigger = trigger
        self.minHold = minHold
        self.tapMax = tapMax
        self.doubleTapWindow = doubleTapWindow
        self.maxTake = maxTake
        self.capWarningLead = capWarningLead
        self.commandModeEnabled = commandModeEnabled
        self.pasteLast = pasteLast
        self.copyLast = copyLast
        self.undoCleanup = undoCleanup
        self.toggleMeeting = toggleMeeting
        self.enabled = enabled
    }
}

/// Normalized events the tap driver feeds to `GestureMachine`. Times are `ProcessInfo.systemUptime` seconds.
public enum GestureInput: Sendable, Equatable {
    /// The trigger Option key went down. `others` holds every other modifier already down (Caps Lock and Fn excluded).
    case triggerDown(others: ModifierSet)
    /// The trigger Option key went up. `voiced` is the recorder's voiced-audio probe at that moment.
    case triggerUp(voiced: Bool)
    /// A modifier other than the trigger went down.
    case modifierDown(ModifierSet)
    /// A non-modifier key went down. `modifiers` holds every modifier down at that moment, trigger included.
    case keyDown(keyCode: UInt16, modifiers: ModifierSet, isRepeat: Bool)
    case keyUp(keyCode: UInt16)
    case mouseDown
    /// A deadline returned in `GestureOutput.nextDeadline` was reached.
    case tick
    /// From the coordinator: a take is being transcribed, cleaned or inserted (Esc is swallowed then).
    case pipelineBusy(Bool)
    /// From the coordinator: pill stop button.
    case externalStop
    /// From the coordinator: pill cancel button, password field, denylisted app, mic failure.
    case externalCancel
    /// From the coordinator: a click on the resting bar starts a hands-free take, as a double-tap would.
    case externalLock(DictationMode)
}

public enum StopReason: String, Sendable, Codable {
    case released      // push-to-talk release after the hold
    case lockedPress   // clean press and release while locked
    case cap           // 10 minute cap reached
    case pillButton
}

public enum CancelReason: String, Sendable, Codable {
    case chord         // another key, Cmd or Ctrl while armed or holding
    case mouse
    case escape
    case external      // pill cancel, blocked target, mic failure
}

public enum GestureAction: Sendable, Equatable {
    /// Key-down of a new take: start the mic (audio kept from here), capture context, warm HTTPS.
    case begin(TakeID, DictationMode)
    /// Minimum hold passed: show the pill (Listening), play the start sound once audio is flowing.
    case confirm(TakeID)
    /// Shift pressed before the minimum hold elapsed.
    case modeChanged(TakeID, DictationMode)
    /// Quick tap: drop the audio silently, keep the engine running for the double-tap window.
    case discardTap(TakeID)
    /// Double-tap: a new hands-free take starts now.
    case lock(TakeID, DictationMode)
    case stop(TakeID, StopReason)
    case cancel(TakeID, CancelReason)
    case capWarning(TakeID)
    /// The double-tap window expired with no second press: stop the engine.
    case releaseMic
    /// Esc while the pipeline is busy and nothing is recording.
    case cancelProcessing
    case pasteLast
    case copyLast
    /// The undo cleanup chord: put the light text in place of the last cleaned insertion (SPEC 7.7).
    case undoCleanup
    /// The meeting chord: start notes, or stop the meeting being recorded (SPEC 14.1).
    case toggleMeeting
    /// A trigger press was dropped because Secure Event Input is on (once per streak of such presses).
    case secureInputPaused
}

public enum GesturePhase: Sendable, Equatable {
    case idle
    /// Trigger down, minimum hold not reached yet. Nothing visible.
    case armed(TakeID, DictationMode, downAt: TimeInterval)
    /// Push-to-talk recording.
    case holding(TakeID, DictationMode, downAt: TimeInterval)
    /// A tap was released; a second press before `releasedAt + doubleTapWindow` locks.
    case tapPending(releasedAt: TimeInterval)
    /// Hands-free. `triggerHeld` is true while any trigger press is down; `cleanPress` is true when the
    /// current press started in this state and no other key or click happened since.
    case locked(TakeID, DictationMode, startedAt: TimeInterval, triggerHeld: Bool, cleanPress: Bool)
    /// Cancelled or capped while the trigger is still held; ignore everything until the trigger goes up.
    case dead
}

public struct GestureOutput: Sendable, Equatable {
    /// True only for Esc in listening, locked or busy states, and for matched paste last, copy last, undo cleanup
    /// and meeting chords.
    public var swallow: Bool
    public var actions: [GestureAction]
    /// Absolute `systemUptime` at which the driver must send `.tick`, or nil for no timer.
    public var nextDeadline: TimeInterval?

    public init(swallow: Bool = false, actions: [GestureAction] = [], nextDeadline: TimeInterval? = nil) {
        self.swallow = swallow
        self.actions = actions
        self.nextDeadline = nextDeadline
    }
}
