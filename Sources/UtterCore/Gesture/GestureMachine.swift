// `TriggerKeyTracker` adapts Talkify `Input/KeyBindings.swift` (`deviceMasks`) and
// `Input/GlobalKeyEventMonitor.swift` (`isModifierKeyDown`), MIT, Copyright (c) 2026 Tornike Gomareli.
// See THIRD_PARTY_NOTICES.md.
import Foundation

/// Pure gesture state machine. The event tap driver owns one instance behind a Mutex.
///
/// Implements the table of SPEC 4.1. Before an input is applied, every deadline it has passed is
/// processed first (minimum hold, cap warning, cap, double-tap window), so the outcome depends only on
/// the inputs and their times, never on how late the driver's timer fired.
public struct GestureMachine: Sendable {
    public static let escapeKeyCode: UInt16 = 53

    public private(set) var phase: GesturePhase = .idle
    public private(set) var config: GestureConfig
    /// True while an earlier take is transcribed, cleaned or inserted (from `.pipelineBusy`).
    public private(set) var busy = false
    /// Key codes whose key-down was swallowed. Their key-up (and any auto-repeat) is swallowed too.
    public private(set) var swallowedKeyCodes: Set<UInt16> = []
    private var capWarningSent = false
    private let makeID: @Sendable () -> TakeID

    public init(config: GestureConfig, makeID: @escaping @Sendable () -> TakeID = { UUID() }) {
        self.config = config
        self.makeID = makeID
    }

    public mutating func update(config: GestureConfig) { self.config = config }

    /// The `systemUptime` at which the current phase needs a `.tick`, or nil.
    public var deadline: TimeInterval? {
        switch phase {
        case .idle, .dead:
            nil
        case let .armed(_, _, downAt):
            downAt + config.minHold
        case let .holding(_, _, downAt):
            capDeadline(start: downAt)
        case let .tapPending(releasedAt):
            releasedAt + config.doubleTapWindow
        case let .locked(_, _, startedAt, _, _):
            capDeadline(start: startedAt)
        }
    }

    /// `time` is `ProcessInfo.processInfo.systemUptime` when the event arrived.
    public mutating func handle(_ input: GestureInput, at time: TimeInterval) -> GestureOutput {
        var actions = advance(to: time)
        let swallow = apply(input, at: time, actions: &actions)
        return GestureOutput(swallow: swallow, actions: actions, nextDeadline: deadline)
    }

    /// Ends whatever is in progress and returns to idle. Used when the tap stops or the trigger side changes.
    public mutating func reset() -> [GestureAction] {
        defer { phase = .idle }
        switch phase {
        case let .armed(id, _, _), let .holding(id, _, _), let .locked(id, _, _, _, _):
            return [.cancel(id, .external)]
        case .tapPending:
            return [.releaseMic]
        case .idle, .dead:
            return []
        }
    }

    // MARK: - Deadlines

    private func capDeadline(start: TimeInterval) -> TimeInterval {
        start + config.maxTake - (capWarningSent ? 0 : config.capWarningLead)
    }

    private func warningDue(start: TimeInterval, at t: TimeInterval) -> Bool {
        !capWarningSent && t >= start + config.maxTake - config.capWarningLead
    }

    private mutating func advance(to t: TimeInterval) -> [GestureAction] {
        var actions: [GestureAction] = []
        while true {
            switch phase {
            case let .armed(id, mode, downAt) where t >= downAt + config.minHold:
                phase = .holding(id, mode, downAt: downAt)
                actions.append(.confirm(id))
            case let .holding(id, _, downAt) where t >= downAt + config.maxTake:
                phase = .dead
                actions.append(.stop(id, .cap))
            case let .locked(id, _, startedAt, held, _) where t >= startedAt + config.maxTake:
                phase = held ? .dead : .idle
                actions.append(.stop(id, .cap))
            case let .holding(id, _, start) where warningDue(start: start, at: t),
                 let .locked(id, _, start, _, _) where warningDue(start: start, at: t):
                capWarningSent = true
                actions.append(.capWarning(id))
            case let .tapPending(releasedAt) where t > releasedAt + config.doubleTapWindow:
                phase = .idle
                actions.append(.releaseMic)
            default:
                return actions
            }
        }
    }

    // MARK: - Inputs

    /// Applies one input to the current phase and returns whether the event is swallowed.
    private mutating func apply(_ input: GestureInput, at t: TimeInterval, actions: inout [GestureAction]) -> Bool {
        switch input {
        case .tick:
            return false
        case let .pipelineBusy(isBusy):
            busy = isBusy
            return false
        case let .keyUp(code):
            return swallowedKeyCodes.remove(code) != nil
        case let .keyDown(code, _, true) where swallowedKeyCodes.contains(code):
            return true
        default:
            break
        }

        switch phase {
        case .idle, .dead:
            return applyIdle(input, at: t, actions: &actions)
        case let .armed(id, mode, downAt):
            applyArmed(input, id: id, mode: mode, downAt: downAt, at: t, actions: &actions)
            return false
        case let .holding(id, _, downAt):
            return applyHolding(input, id: id, downAt: downAt, at: t, actions: &actions)
        case let .tapPending(releasedAt):
            return applyTapPending(input, releasedAt: releasedAt, at: t, actions: &actions)
        case let .locked(id, mode, startedAt, held, clean):
            return applyLocked(input, id: id, mode: mode, startedAt: startedAt, held: held, clean: clean,
                               actions: &actions)
        }
    }

    /// Idle, and dead (cancelled or capped while the trigger is still held). A trigger-down while dead means
    /// a release was missed, so it is handled as idle.
    private mutating func applyIdle(_ input: GestureInput, at t: TimeInterval, actions: inout [GestureAction]) -> Bool {
        switch input {
        case let .externalLock(mode):
            guard config.enabled, case .idle = phase else { return false }
            let id = startTake()
            phase = .locked(id, mode, startedAt: t, triggerHeld: false, cleanPress: false)
            actions.append(.lock(id, mode))
        case let .triggerDown(others):
            phase = .idle
            guard config.enabled, let mode = mode(for: others) else { return false }
            let id = startTake()
            phase = .armed(id, mode, downAt: t)
            actions.append(.begin(id, mode))
        case .triggerUp:
            phase = .idle
        case let .keyDown(code, modifiers, isRepeat):
            return matchOutsideTake(code: code, modifiers: modifiers, isRepeat: isRepeat, actions: &actions)
        default:
            break
        }
        return false
    }

    /// Before the minimum hold nothing is visible and no key is swallowed, Esc included.
    private mutating func applyArmed(_ input: GestureInput, id: TakeID, mode: DictationMode, downAt: TimeInterval,
                                     at t: TimeInterval, actions: inout [GestureAction]) {
        switch input {
        case .triggerUp:
            phase = .tapPending(releasedAt: t)
            actions.append(.discardTap(id))
        case let .modifierDown(modifier) where modifier.contains(.control) || modifier.contains(.command):
            kill(.cancel(id, .chord), actions: &actions)
        case let .modifierDown(modifier) where modifier.contains(.shift):
            guard mode == .dictation, config.commandModeEnabled else { return }
            phase = .armed(id, .command, downAt: downAt)
            actions.append(.modeChanged(id, .command))
        case .keyDown:
            kill(.cancel(id, .chord), actions: &actions)
        case .mouseDown:
            kill(.cancel(id, .mouse), actions: &actions)
        case .externalCancel, .externalStop:
            kill(.cancel(id, .external), actions: &actions)
        default:
            break
        }
    }

    private mutating func applyHolding(_ input: GestureInput, id: TakeID, downAt: TimeInterval, at t: TimeInterval,
                                       actions: inout [GestureAction]) -> Bool {
        switch input {
        case let .triggerUp(voiced):
            if t - downAt < config.tapMax && !voiced {
                phase = .tapPending(releasedAt: t)
                actions.append(.discardTap(id))
            } else {
                phase = .idle
                actions.append(.stop(id, .released))
            }
        case let .keyDown(code, _, _) where code == Self.escapeKeyCode:
            kill(.cancel(id, .escape), actions: &actions)
            return swallow(code)
        case .keyDown:
            kill(.cancel(id, .chord), actions: &actions)
        case let .modifierDown(modifier) where modifier.contains(.control) || modifier.contains(.command):
            kill(.cancel(id, .chord), actions: &actions)
        case .mouseDown:
            kill(.cancel(id, .mouse), actions: &actions)
        case .externalStop:
            kill(.stop(id, .pillButton), actions: &actions)
        case .externalCancel:
            kill(.cancel(id, .external), actions: &actions)
        default:
            break
        }
        return false
    }

    private mutating func applyTapPending(_ input: GestureInput, releasedAt: TimeInterval, at t: TimeInterval,
                                          actions: inout [GestureAction]) -> Bool {
        switch input {
        case let .externalLock(mode) where config.enabled:
            let id = startTake()
            phase = .locked(id, mode, startedAt: t, triggerHeld: false, cleanPress: false)
            actions.append(.lock(id, mode))
        case let .triggerDown(others):
            if config.enabled, let mode = mode(for: others), t <= releasedAt + config.doubleTapWindow {
                let id = startTake()
                phase = .locked(id, mode, startedAt: t, triggerHeld: true, cleanPress: false)
                actions.append(.lock(id, mode))
            } else {
                phase = .idle
                actions.append(.releaseMic)
            }
        case let .keyDown(code, modifiers, isRepeat):
            phase = .idle
            actions.append(.releaseMic)
            return matchOutsideTake(code: code, modifiers: modifiers, isRepeat: isRepeat, actions: &actions)
        case .mouseDown, .modifierDown:
            phase = .idle
            actions.append(.releaseMic)
        default:
            break
        }
        return false
    }

    /// Typing, clicking and Option chords never end a locked take; only a clean trigger press, Esc,
    /// the pill or the cap do.
    private mutating func applyLocked(_ input: GestureInput, id: TakeID, mode: DictationMode, startedAt: TimeInterval,
                                      held: Bool, clean: Bool, actions: inout [GestureAction]) -> Bool {
        switch input {
        case let .triggerDown(others):
            phase = .locked(id, mode, startedAt: startedAt, triggerHeld: true, cleanPress: others.isEmpty)
        case .triggerUp:
            if clean {
                phase = .idle
                actions.append(.stop(id, .lockedPress))
            } else {
                phase = .locked(id, mode, startedAt: startedAt, triggerHeld: false, cleanPress: false)
            }
        case let .keyDown(code, _, _) where code == Self.escapeKeyCode:
            phase = held ? .dead : .idle
            actions.append(.cancel(id, .escape))
            return swallow(code)
        case .keyDown, .mouseDown, .modifierDown:
            phase = .locked(id, mode, startedAt: startedAt, triggerHeld: held, cleanPress: false)
        case .externalStop:
            phase = held ? .dead : .idle
            actions.append(.stop(id, .pillButton))
        case .externalCancel:
            phase = held ? .dead : .idle
            actions.append(.cancel(id, .external))
        default:
            break
        }
        return false
    }

    // MARK: - Helpers

    /// Paste-last, copy-last, undo-cleanup and meeting chords, and Esc while the pipeline is busy. Only outside a take.
    private mutating func matchOutsideTake(code: UInt16, modifiers: ModifierSet, isRepeat: Bool,
                                           actions: inout [GestureAction]) -> Bool {
        if config.enabled && !isRepeat {
            let chords: [(KeyChord?, GestureAction)] = [
                (config.pasteLast, .pasteLast), (config.copyLast, .copyLast), (config.undoCleanup, .undoCleanup),
                (config.toggleMeeting, .toggleMeeting),
            ]
            for case let (chord?, action) in chords where chord.keyCode == code && chord.modifiers == modifiers {
                actions.append(action)
                return swallow(code)
            }
        }
        if code == Self.escapeKeyCode && busy {
            actions.append(.cancelProcessing)
            return swallow(code)
        }
        return false
    }

    /// The trigger press is clean when no other modifier is down, or only Shift with Command Mode enabled.
    private func mode(for others: ModifierSet) -> DictationMode? {
        if others.isEmpty { return .dictation }
        if others == .shift && config.commandModeEnabled { return .command }
        return nil
    }

    private mutating func startTake() -> TakeID {
        capWarningSent = false
        return makeID()
    }

    /// Ends the take while the trigger is still held: everything is ignored until it goes up.
    private mutating func kill(_ action: GestureAction, actions: inout [GestureAction]) {
        phase = .dead
        actions.append(action)
    }

    private mutating func swallow(_ code: UInt16) -> Bool {
        swallowedKeyCodes.insert(code)
        return true
    }
}

/// Under Secure Event Input the tap still sees the trigger's flagsChanged events but no keyDown, so an Option
/// chord looks like a bare press and Esc is invisible. While it is on, a trigger press that would start a take
/// is dropped together with its release. A press that can stop a hands-free take still goes through.
public struct SecureInputGate: Sendable, Equatable {
    private var droppedPress = false
    private var noticeSent = false

    public init() {}

    /// The input to deliver (nil drops it) and whether to show the "dictation paused" notice, which comes
    /// once per streak of dropped presses. `secureInput` is only evaluated for a trigger press.
    public mutating func filter(_ input: GestureInput, phase: GesturePhase,
                                secureInput: @autoclosure () -> Bool) -> (input: GestureInput?, notify: Bool) {
        switch input {
        case .triggerDown:
            // A new press means the previous one is over, even if its release was missed.
            droppedPress = false
            switch phase {
            case .idle, .dead, .tapPending: break
            case .armed, .holding, .locked: return (input, false)
            }
            guard secureInput() else {
                noticeSent = false
                return (input, false)
            }
            droppedPress = true
            defer { noticeSent = true }
            return (nil, !noticeSent)
        case .triggerUp where droppedPress:
            droppedPress = false
            return (nil, false)
        default:
            return (input, false)
        }
    }

    /// Secure Event Input went off: the next dropped press notifies again.
    public mutating func secureInputEnded() {
        noticeSent = false
    }
}

/// Turns raw `flagsChanged` events (key code and `CGEventFlags.rawValue`) into gesture inputs and tracks
/// which Option key is the trigger. Pure so the side detection is unit tested.
///
/// Whether a modifier is down comes from its own device bit, because the shared flag cannot tell the sides
/// apart: with Left Option held, releasing Right Option leaves the shared Option flag set. When a keyboard
/// reports no device bits for a pair, the shared flag decides (adapted from Talkify, see the file header).
public struct TriggerKeyTracker: Sendable, Equatable {
    public enum KeyCode {
        public static let rightOption: UInt16 = 61
        public static let leftOption: UInt16 = 58
        public static let leftShift: UInt16 = 56
        public static let rightShift: UInt16 = 60
        public static let leftControl: UInt16 = 59
        public static let rightControl: UInt16 = 62
        public static let leftCommand: UInt16 = 55
        public static let rightCommand: UInt16 = 54
    }

    /// `CGEventFlags` raw values of the shared, side-independent modifier flags.
    public enum SharedFlag {
        public static let shift: UInt64 = 0x0002_0000
        public static let control: UInt64 = 0x0004_0000
        public static let option: UInt64 = 0x0008_0000
        public static let command: UInt64 = 0x0010_0000
    }

    public private(set) var side: TriggerSide
    /// The Option key currently held as the trigger, if any.
    public private(set) var triggerKeyCode: UInt16?

    public init(side: TriggerSide = .right) {
        self.side = side
    }

    /// Changing the side forgets a held trigger; the caller resets the gesture machine too.
    public mutating func setSide(_ newSide: TriggerSide) {
        guard newSide != side else { return }
        side = newSide
        triggerKeyCode = nil
    }

    /// Returns nil for events the gesture machine does not need: modifier releases other than the trigger,
    /// Fn, Caps Lock, and repeated trigger reports. `.triggerUp` carries `voiced: false`; the driver fills it in.
    public mutating func flagsChanged(keyCode: UInt16, flags: UInt64) -> GestureInput? {
        guard let modifier = Self.modifier(forKeyCode: keyCode) else { return nil }
        let down = Self.isKeyDown(keyCode, flags: flags)
        if modifier == .option && isTriggerCandidate(keyCode) {
            if down && triggerKeyCode == nil {
                triggerKeyCode = keyCode
                return .triggerDown(others: Self.others(flags: flags, trigger: keyCode))
            }
            if !down && triggerKeyCode == keyCode {
                triggerKeyCode = nil
                return .triggerUp(voiced: false)
            }
            return nil
        }
        return down ? .modifierDown(modifier) : nil
    }

    /// Forgets a trigger whose release was missed (for example while the tap was disabled).
    public mutating func forceRelease() -> GestureInput? {
        guard triggerKeyCode != nil else { return nil }
        triggerKeyCode = nil
        return .triggerUp(voiced: false)
    }

    /// Every modifier down according to the shared flags, as sent with `keyDown`.
    public static func modifiers(fromFlags flags: UInt64) -> ModifierSet {
        var set: ModifierSet = []
        if flags & SharedFlag.shift != 0 { set.insert(.shift) }
        if flags & SharedFlag.control != 0 { set.insert(.control) }
        if flags & SharedFlag.option != 0 { set.insert(.option) }
        if flags & SharedFlag.command != 0 { set.insert(.command) }
        return set
    }

    /// Whether the given left or right modifier key is down.
    public static func isKeyDown(_ keyCode: UInt16, flags: UInt64) -> Bool {
        guard let masks = deviceMasks(forKeyCode: keyCode), let shared = sharedFlag(forKeyCode: keyCode) else {
            return false
        }
        if flags & shared != 0 && flags & masks.pair == 0 { return true }
        return flags & masks.own != 0
    }

    /// The key's own device bit and the bits of both keys of its pair (`NX_DEVICE*KEYMASK`).
    public static func deviceMasks(forKeyCode keyCode: UInt16) -> (own: UInt64, pair: UInt64)? {
        switch keyCode {
        case KeyCode.leftCommand: (own: 0x0000_0008, pair: 0x0000_0018)
        case KeyCode.rightCommand: (own: 0x0000_0010, pair: 0x0000_0018)
        case KeyCode.leftOption: (own: 0x0000_0020, pair: 0x0000_0060)
        case KeyCode.rightOption: (own: 0x0000_0040, pair: 0x0000_0060)
        case KeyCode.leftControl: (own: 0x0000_0001, pair: 0x0000_2001)
        case KeyCode.rightControl: (own: 0x0000_2000, pair: 0x0000_2001)
        case KeyCode.leftShift: (own: 0x0000_0002, pair: 0x0000_0006)
        case KeyCode.rightShift: (own: 0x0000_0004, pair: 0x0000_0006)
        default: nil
        }
    }

    private static func sharedFlag(forKeyCode keyCode: UInt16) -> UInt64? {
        switch keyCode {
        case KeyCode.leftShift, KeyCode.rightShift: SharedFlag.shift
        case KeyCode.leftControl, KeyCode.rightControl: SharedFlag.control
        case KeyCode.leftOption, KeyCode.rightOption: SharedFlag.option
        case KeyCode.leftCommand, KeyCode.rightCommand: SharedFlag.command
        default: nil
        }
    }

    /// Fn (63) and Caps Lock (57) map to nil and are never part of a gesture.
    private static func modifier(forKeyCode keyCode: UInt16) -> ModifierSet? {
        switch keyCode {
        case KeyCode.leftShift, KeyCode.rightShift: .shift
        case KeyCode.leftControl, KeyCode.rightControl: .control
        case KeyCode.leftOption, KeyCode.rightOption: .option
        case KeyCode.leftCommand, KeyCode.rightCommand: .command
        default: nil
        }
    }

    private func isTriggerCandidate(_ keyCode: UInt16) -> Bool {
        switch side {
        case .right: keyCode == KeyCode.rightOption
        case .left: keyCode == KeyCode.leftOption
        case .either: triggerKeyCode == nil || triggerKeyCode == keyCode
        }
    }

    /// Modifiers held besides the trigger. The other Option key counts only when its device bit says so.
    private static func others(flags: UInt64, trigger: UInt16) -> ModifierSet {
        var set = modifiers(fromFlags: flags)
        set.remove(.option)
        let otherOption = trigger == KeyCode.rightOption ? KeyCode.leftOption : KeyCode.rightOption
        if let masks = deviceMasks(forKeyCode: otherOption), flags & masks.own != 0 {
            set.insert(.option)
        }
        return set
    }
}
