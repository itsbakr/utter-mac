import Foundation
import Synchronization
import Testing
@testable import UtterCore

// Synthetic event sequences for SPEC 4.1 and 11.1. Times are seconds; deadlines are compared with the same
// expressions the machine uses, so floating point rounding matches exactly.

private func takeID(_ n: Int) -> TakeID {
    UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", n))!
}

private let id1 = takeID(1)
private let id2 = takeID(2)
private let keyB: UInt16 = 11
private let keyV: UInt16 = 9
private let keyC: UInt16 = 8
private let keyZ: UInt16 = 6
private let keyM: UInt16 = 46
private let esc = GestureMachine.escapeKeyCode
private let ctrlOption: ModifierSet = [.control, .option]

private final class IDCounter: Sendable {
    private let value = Mutex(0)
    func next() -> TakeID { takeID(value.withLock { $0 += 1; return $0 }) }
}

private struct Driver {
    var machine: GestureMachine
    var config: GestureConfig { machine.config }
    var phase: GesturePhase { machine.phase }

    init(_ config: GestureConfig = GestureConfig()) {
        let counter = IDCounter()
        machine = GestureMachine(config: config, makeID: { counter.next() })
    }

    @discardableResult
    mutating func send(_ input: GestureInput, at t: TimeInterval) -> GestureOutput {
        machine.handle(input, at: t)
    }

    @discardableResult
    mutating func down(at t: TimeInterval, others: ModifierSet = []) -> GestureOutput {
        send(.triggerDown(others: others), at: t)
    }

    @discardableResult
    mutating func up(at t: TimeInterval, voiced: Bool = false) -> GestureOutput {
        send(.triggerUp(voiced: voiced), at: t)
    }

    @discardableResult
    mutating func key(_ code: UInt16, _ modifiers: ModifierSet = [], at t: TimeInterval,
                      isRepeat: Bool = false) -> GestureOutput {
        send(.keyDown(keyCode: code, modifiers: modifiers, isRepeat: isRepeat), at: t)
    }

    /// Tap at 0 to 0.1, second press at 0.3: locked take id2, trigger still held.
    mutating func lock(others: ModifierSet = []) {
        down(at: 0, others: others)
        up(at: 0.1)
        down(at: 0.3, others: others)
    }

    /// Press at 0 and confirm at 0.2: holding take id1.
    mutating func hold() {
        down(at: 0)
        send(.tick, at: 0.2)
    }
}

@Suite struct GestureMachineTests {
    // MARK: Push to talk

    @Test func tapUnderMinimumHoldShowsNothing() {
        var d = Driver()
        #expect(d.down(at: 0) == GestureOutput(actions: [.begin(id1, .dictation)], nextDeadline: 0 + d.config.minHold))
        #expect(d.phase == .armed(id1, .dictation, downAt: 0))
        #expect(d.up(at: 0.15) == GestureOutput(actions: [.discardTap(id1)],
                                                nextDeadline: 0.15 + d.config.doubleTapWindow))
        #expect(d.phase == .tapPending(releasedAt: 0.15))
        #expect(d.send(.tick, at: 0.15 + d.config.doubleTapWindow).actions.isEmpty)
        #expect(d.send(.tick, at: 0.51) == GestureOutput(actions: [.releaseMic]))
        #expect(d.phase == .idle)
    }

    @Test func voicedHoldStopsAndProcesses() {
        var d = Driver()
        d.down(at: 0)
        #expect(d.send(.tick, at: 0.2) == GestureOutput(
            actions: [.confirm(id1)], nextDeadline: 0 + d.config.maxTake - d.config.capWarningLead))
        #expect(d.phase == .holding(id1, .dictation, downAt: 0))
        #expect(d.up(at: 0.3, voiced: true) == GestureOutput(actions: [.stop(id1, .released)]))
        #expect(d.phase == .idle)
    }

    @Test func silentHoldUnderTapMaxIsATap() {
        var d = Driver()
        d.hold()
        #expect(d.up(at: 0.25, voiced: false).actions == [.discardTap(id1)])
        #expect(d.phase == .tapPending(releasedAt: 0.25))

        var longer = Driver()
        longer.hold()
        #expect(longer.up(at: 0.35, voiced: false).actions == [.stop(id1, .released)])
    }

    @Test func lateTimerStillConfirmsBeforeTheRelease() {
        var d = Driver()
        d.down(at: 0)
        #expect(d.up(at: 0.4, voiced: true).actions == [.confirm(id1), .stop(id1, .released)])
    }

    @Test func otherKeyCancelsSilentlyAndPassesThrough() {
        var d = Driver()
        d.down(at: 0)
        let b = d.key(keyB, [.option], at: 0.05)
        #expect(b == GestureOutput(swallow: false, actions: [.cancel(id1, .chord)], nextDeadline: nil))
        #expect(d.phase == .dead)
        #expect(!d.send(.keyUp(keyCode: keyB), at: 0.08).swallow)
        #expect(d.send(.tick, at: 0.2).actions.isEmpty)
        #expect(d.up(at: 0.3).actions.isEmpty)
        #expect(d.phase == .idle)

        var held = Driver()
        held.hold()
        let late = held.key(keyB, [.option], at: 1.0)
        #expect(late.actions == [.cancel(id1, .chord)])
        #expect(!late.swallow)
    }

    @Test func controlOrCommandCancelsButShiftAndOptionDoNot() {
        var armed = Driver()
        armed.down(at: 0)
        #expect(armed.send(.modifierDown(.control), at: 0.1).actions == [.cancel(id1, .chord)])

        var d = Driver()
        d.hold()
        #expect(d.send(.modifierDown(.shift), at: 0.3).actions.isEmpty)
        #expect(d.send(.modifierDown(.option), at: 0.4).actions.isEmpty)
        #expect(d.phase == .holding(id1, .dictation, downAt: 0))
        #expect(d.send(.modifierDown(.command), at: 0.5).actions == [.cancel(id1, .chord)])
        #expect(d.phase == .dead)
    }

    @Test func otherOptionKeyKeepsArmed() {
        var d = Driver()
        d.down(at: 0)
        #expect(d.send(.modifierDown(.option), at: 0.1) == GestureOutput(nextDeadline: 0 + d.config.minHold))
        #expect(d.phase == .armed(id1, .dictation, downAt: 0))
    }

    @Test func mouseDownCancels() {
        var armed = Driver()
        armed.down(at: 0)
        let click = armed.send(.mouseDown, at: 0.1)
        #expect(click.actions == [.cancel(id1, .mouse)])
        #expect(!click.swallow)

        var held = Driver()
        held.hold()
        #expect(held.send(.mouseDown, at: 1).actions == [.cancel(id1, .mouse)])
    }

    @Test func otherModifiersAtTriggerDownArmNothing() {
        for others: ModifierSet in [[.control], [.command], [.option], [.shift, .control]] {
            var d = Driver()
            #expect(d.down(at: 0, others: others) == GestureOutput())
            #expect(d.phase == .idle)
        }
    }

    // MARK: Command Mode

    @Test func shiftBeforeMinimumHoldSwitchesToCommand() {
        var d = Driver()
        d.down(at: 0)
        #expect(d.send(.modifierDown(.shift), at: 0.1).actions == [.modeChanged(id1, .command)])
        #expect(d.phase == .armed(id1, .command, downAt: 0))
        #expect(d.send(.tick, at: 0.2).actions == [.confirm(id1)])
        #expect(d.phase == .holding(id1, .command, downAt: 0))
    }

    @Test func shiftAfterMinimumHoldIsIgnored() {
        var d = Driver()
        d.hold()
        #expect(d.send(.modifierDown(.shift), at: 0.25).actions.isEmpty)
        #expect(d.phase == .holding(id1, .dictation, downAt: 0))

        var late = Driver()
        late.down(at: 0)
        #expect(late.send(.modifierDown(.shift), at: 0.21).actions == [.confirm(id1)])
    }

    @Test func shiftHeldAtTriggerDownStartsCommandMode() {
        var d = Driver()
        #expect(d.down(at: 0, others: [.shift]).actions == [.begin(id1, .command)])
        #expect(d.send(.modifierDown(.shift), at: 0.1).actions.isEmpty)
    }

    @Test func commandModeDisabledIgnoresShift() {
        var config = GestureConfig()
        config.commandModeEnabled = false
        var withShift = Driver(config)
        #expect(withShift.down(at: 0, others: [.shift]).actions.isEmpty)
        #expect(withShift.phase == .idle)

        var d = Driver(config)
        d.down(at: 0)
        #expect(d.send(.modifierDown(.shift), at: 0.1).actions.isEmpty)
        #expect(d.phase == .armed(id1, .dictation, downAt: 0))
    }

    // MARK: Hands-free lock

    @Test func doubleTapWithinWindowLocks() {
        var d = Driver()
        d.down(at: 0)
        d.up(at: 0.1)
        #expect(d.down(at: 0.3) == GestureOutput(
            actions: [.lock(id2, .dictation)], nextDeadline: 0.3 + d.config.maxTake - d.config.capWarningLead))
        #expect(d.phase == .locked(id2, .dictation, startedAt: 0.3, triggerHeld: true, cleanPress: false))
        #expect(d.up(at: 0.4).actions.isEmpty)
        #expect(d.phase == .locked(id2, .dictation, startedAt: 0.3, triggerHeld: false, cleanPress: false))
    }

    @Test func doubleTapWithShiftLocksCommandMode() {
        var d = Driver()
        d.lock(others: [.shift])
        #expect(d.phase == .locked(id2, .command, startedAt: 0.3, triggerHeld: true, cleanPress: false))
    }

    @Test func tapsFarApartDoNotLock() {
        var d = Driver()
        d.down(at: 0)
        d.up(at: 0.1)
        #expect(d.send(.tick, at: 0.1 + d.config.doubleTapWindow + 0.001).actions == [.releaseMic])
        #expect(d.down(at: 0.7).actions == [.begin(id2, .dictation)])

        var noTick = Driver()
        noTick.down(at: 0)
        noTick.up(at: 0.1)
        #expect(noTick.down(at: 0.7).actions == [.releaseMic, .begin(id2, .dictation)])
    }

    @Test func typingAndClickingWhileLockedDoNotStop() {
        var d = Driver()
        d.lock()
        d.up(at: 0.4)
        for input: GestureInput in [.keyDown(keyCode: keyB, modifiers: [], isRepeat: false), .mouseDown,
                                    .modifierDown(.command), .keyDown(keyCode: keyB, modifiers: [.option], isRepeat: false)] {
            let output = d.send(input, at: 1)
            #expect(output.actions.isEmpty)
            #expect(!output.swallow)
        }
        // A trigger press with a key in between is not clean, so it does not stop.
        d.down(at: 2)
        d.key(keyB, [.option], at: 2.1)
        #expect(d.up(at: 2.2).actions.isEmpty)
        #expect(d.phase == .locked(id2, .dictation, startedAt: 0.3, triggerHeld: false, cleanPress: false))
    }

    @Test func cleanPressStopsLocked() {
        var d = Driver()
        d.lock()
        d.up(at: 0.4)
        #expect(d.down(at: 2).actions.isEmpty)
        #expect(d.phase == .locked(id2, .dictation, startedAt: 0.3, triggerHeld: true, cleanPress: true))
        #expect(d.up(at: 2.1) == GestureOutput(actions: [.stop(id2, .lockedPress)]))
        #expect(d.phase == .idle)
    }

    @Test func pressWithShiftDoesNotStopLocked() {
        var d = Driver()
        d.lock()
        d.up(at: 0.4)
        d.down(at: 2, others: [.shift])
        #expect(d.up(at: 2.1).actions.isEmpty)
    }

    // MARK: Esc

    @Test func escPassesThroughWhenIdleOrArmed() {
        var d = Driver()
        #expect(d.key(esc, at: 0) == GestureOutput())
        #expect(!d.send(.keyUp(keyCode: esc), at: 0.05).swallow)

        d.down(at: 1)
        let armedEsc = d.key(esc, [.option], at: 1.1)
        #expect(armedEsc.actions == [.cancel(id1, .chord)])
        #expect(!armedEsc.swallow)
        #expect(!d.send(.keyUp(keyCode: esc), at: 1.15).swallow)
    }

    @Test func escSwallowedDownAndUpWhileHolding() {
        var d = Driver()
        d.hold()
        #expect(d.key(esc, [.option], at: 0.5) == GestureOutput(swallow: true, actions: [.cancel(id1, .escape)]))
        #expect(d.phase == .dead)
        #expect(d.key(esc, [.option], at: 0.6, isRepeat: true) == GestureOutput(swallow: true))
        #expect(d.send(.keyUp(keyCode: esc), at: 0.7).swallow)
        #expect(!d.send(.keyUp(keyCode: esc), at: 0.8).swallow)
        #expect(d.machine.swallowedKeyCodes.isEmpty)
    }

    @Test func escCancelsLocked() {
        var d = Driver()
        d.lock()
        d.up(at: 0.4)
        #expect(d.key(esc, at: 1) == GestureOutput(swallow: true, actions: [.cancel(id2, .escape)]))
        #expect(d.phase == .idle)
        #expect(d.send(.keyUp(keyCode: esc), at: 1.1).swallow)

        var held = Driver()
        held.lock()
        #expect(held.key(esc, [.option], at: 1).actions == [.cancel(id2, .escape)])
        #expect(held.phase == .dead)
        held.up(at: 1.2)
        #expect(held.phase == .idle)
    }

    @Test func escCancelsProcessingOnlyWhileBusy() {
        var d = Driver()
        #expect(d.send(.pipelineBusy(true), at: 0) == GestureOutput())
        #expect(d.key(esc, at: 1) == GestureOutput(swallow: true, actions: [.cancelProcessing]))
        #expect(d.send(.keyUp(keyCode: esc), at: 1.1).swallow)
        d.send(.pipelineBusy(false), at: 2)
        #expect(d.key(esc, at: 3) == GestureOutput())
    }

    // MARK: Paste last and copy last

    @Test func pasteLastAfterAChordCancel() {
        var d = Driver()
        d.down(at: 0)
        #expect(d.send(.modifierDown(.control), at: 0.05).actions == [.cancel(id1, .chord)])
        #expect(d.key(keyV, ctrlOption, at: 0.1) == GestureOutput(swallow: true, actions: [.pasteLast]))
        #expect(d.key(keyV, ctrlOption, at: 0.6, isRepeat: true) == GestureOutput(swallow: true))
        #expect(d.send(.keyUp(keyCode: keyV), at: 0.7).swallow)
        #expect(d.up(at: 0.8).actions.isEmpty)
        #expect(d.phase == .idle)
    }

    @Test func pasteAndCopyChordsWhenIdle() {
        var d = Driver()
        #expect(d.down(at: 0, others: [.control]).actions.isEmpty)
        #expect(d.key(keyV, ctrlOption, at: 0.1) == GestureOutput(swallow: true, actions: [.pasteLast]))
        #expect(d.key(keyC, ctrlOption, at: 0.2) == GestureOutput(swallow: true, actions: [.copyLast]))
        #expect(d.key(keyV, [.control, .option, .shift], at: 0.3) == GestureOutput())
        #expect(d.key(keyV, [.control], at: 0.4) == GestureOutput())
        // Auto-repeat of a key held since before the chord was complete never fires the chord.
        var held = Driver()
        #expect(held.key(keyV, ctrlOption, at: 0, isRepeat: true) == GestureOutput())
    }

    @Test func pasteLastEndsAPendingTap() {
        var d = Driver()
        d.down(at: 0)
        d.up(at: 0.1)
        #expect(d.key(keyV, ctrlOption, at: 0.2) == GestureOutput(swallow: true, actions: [.releaseMic, .pasteLast]))
        #expect(d.phase == .idle)
    }

    @Test func chordsAreNotMatchedDuringALockedTake() {
        var d = Driver()
        d.lock()
        d.up(at: 0.4)
        #expect(d.key(keyV, ctrlOption, at: 1) == GestureOutput(nextDeadline: d.machine.deadline))
    }

    @Test func disabledChordPassesThrough() {
        var config = GestureConfig()
        config.pasteLast = nil
        var d = Driver(config)
        #expect(d.key(keyV, ctrlOption, at: 0) == GestureOutput())
        #expect(d.key(keyC, ctrlOption, at: 0.1).actions == [.copyLast])
    }

    // MARK: Undo cleanup (SPEC 7.7)

    @Test func undoChordIsSwallowedWhenIdleAndDead() {
        var d = Driver()
        #expect(d.key(keyZ, ctrlOption, at: 0) == GestureOutput(swallow: true, actions: [.undoCleanup]))
        #expect(d.key(keyZ, ctrlOption, at: 0.4, isRepeat: true) == GestureOutput(swallow: true))
        #expect(d.send(.keyUp(keyCode: keyZ), at: 0.5).swallow)
        #expect(d.key(keyZ, [.control], at: 0.6) == GestureOutput())

        var dead = Driver()
        dead.down(at: 1)
        #expect(dead.send(.modifierDown(.control), at: 1.05).actions == [.cancel(id1, .chord)])
        #expect(dead.key(keyZ, ctrlOption, at: 1.1) == GestureOutput(swallow: true, actions: [.undoCleanup]))
        #expect(dead.phase == .dead)
    }

    @Test func undoChordEndsAPendingTap() {
        var d = Driver()
        d.down(at: 0)
        d.up(at: 0.1)
        #expect(d.key(keyZ, ctrlOption, at: 0.2) == GestureOutput(swallow: true, actions: [.releaseMic, .undoCleanup]))
        #expect(d.phase == .idle)
    }

    @Test func undoChordIsNotMatchedWhileHoldingOrLocked() {
        var holding = Driver()
        holding.hold()
        // The chord is any other key while holding: it cancels the take and reaches the app.
        #expect(holding.key(keyZ, ctrlOption, at: 0.5) == GestureOutput(actions: [.cancel(id1, .chord)]))

        var locked = Driver()
        locked.lock()
        locked.up(at: 0.4)
        #expect(locked.key(keyZ, ctrlOption, at: 1) == GestureOutput(nextDeadline: locked.machine.deadline))
    }

    @Test func disabledUndoChordPassesThrough() {
        var config = GestureConfig()
        config.undoCleanup = nil
        var d = Driver(config)
        #expect(d.key(keyZ, ctrlOption, at: 0) == GestureOutput())
        var paused = Driver(GestureConfig(enabled: false))
        #expect(paused.key(keyZ, ctrlOption, at: 0) == GestureOutput())
    }

    // MARK: Meeting chord (SPEC 14.1)

    @Test func meetingChordIsSwallowedWhenIdleAndDead() {
        var d = Driver()
        #expect(d.config.toggleMeeting == KeyChord(keyCode: keyM, modifiers: ctrlOption))
        #expect(d.key(keyM, ctrlOption, at: 0) == GestureOutput(swallow: true, actions: [.toggleMeeting]))
        #expect(d.key(keyM, ctrlOption, at: 0.4, isRepeat: true) == GestureOutput(swallow: true))
        #expect(d.send(.keyUp(keyCode: keyM), at: 0.5).swallow)
        #expect(d.key(keyM, [.control], at: 0.6) == GestureOutput())

        var dead = Driver()
        dead.down(at: 1)
        #expect(dead.send(.modifierDown(.control), at: 1.05).actions == [.cancel(id1, .chord)])
        #expect(dead.key(keyM, ctrlOption, at: 1.1) == GestureOutput(swallow: true, actions: [.toggleMeeting]))
    }

    @Test func meetingChordEndsAPendingTap() {
        var d = Driver()
        d.down(at: 0)
        d.up(at: 0.1)
        #expect(d.key(keyM, ctrlOption, at: 0.2) == GestureOutput(swallow: true, actions: [.releaseMic, .toggleMeeting]))
        #expect(d.phase == .idle)
    }

    @Test func meetingChordIsNotMatchedWhileHoldingOrLocked() {
        var holding = Driver()
        holding.hold()
        #expect(holding.key(keyM, ctrlOption, at: 0.5) == GestureOutput(actions: [.cancel(id1, .chord)]))

        var locked = Driver()
        locked.lock()
        locked.up(at: 0.4)
        #expect(locked.key(keyM, ctrlOption, at: 1) == GestureOutput(nextDeadline: locked.machine.deadline))
    }

    @Test func disabledMeetingChordPassesThrough() {
        var config = GestureConfig()
        config.toggleMeeting = nil
        var d = Driver(config)
        #expect(d.key(keyM, ctrlOption, at: 0) == GestureOutput())
        var paused = Driver(GestureConfig(enabled: false))
        #expect(paused.key(keyM, ctrlOption, at: 0) == GestureOutput())
        // The settings turn it off with the notetaker's switch
        var settings = Settings()
        settings.notetaker.shortcutEnabled = false
        #expect(settings.gestureConfig.toggleMeeting == nil)
        settings.notetaker.shortcutEnabled = true
        settings.notetaker.shortcut = KeyChord(keyCode: keyB, modifiers: [.control, .command])
        #expect(settings.gestureConfig.toggleMeeting == KeyChord(keyCode: keyB, modifiers: [.control, .command]))
    }

    // MARK: Cap

    @Test func capWarningThenCapStopWhileHolding() {
        var d = Driver()
        d.hold()
        let warnAt = 0 + d.config.maxTake - d.config.capWarningLead
        #expect(d.send(.tick, at: warnAt) == GestureOutput(actions: [.capWarning(id1)], nextDeadline: 0 + d.config.maxTake))
        #expect(d.send(.tick, at: 0 + d.config.maxTake) == GestureOutput(actions: [.stop(id1, .cap)]))
        #expect(d.phase == .dead)
        #expect(d.up(at: 601).actions.isEmpty)
        #expect(d.phase == .idle)
    }

    @Test func capWhileLocked() {
        var d = Driver()
        d.lock()
        d.up(at: 0.4)
        #expect(d.send(.tick, at: 0.3 + d.config.maxTake - d.config.capWarningLead).actions == [.capWarning(id2)])
        #expect(d.send(.tick, at: 0.3 + d.config.maxTake).actions == [.stop(id2, .cap)])
        #expect(d.phase == .idle)
    }

    @Test func lateTickPastTheCapStopsWithoutAWarning() {
        var d = Driver()
        d.hold()
        #expect(d.send(.tick, at: 700).actions == [.stop(id1, .cap)])
    }

    @Test func newTakeGetsItsOwnCapWarning() {
        var d = Driver()
        d.hold()
        d.send(.tick, at: 540)
        d.up(at: 550, voiced: true)
        d.down(at: 560)
        d.send(.tick, at: 560.2)
        #expect(d.machine.deadline == 560 + d.config.maxTake - d.config.capWarningLead)
    }

    // MARK: External stop and cancel

    @Test func externalStopAndCancel() {
        var armed = Driver()
        armed.down(at: 0)
        #expect(armed.send(.externalStop, at: 0.1).actions == [.cancel(id1, .external)])
        #expect(armed.phase == .dead)

        var holding = Driver()
        holding.hold()
        #expect(holding.send(.externalStop, at: 1).actions == [.stop(id1, .pillButton)])
        #expect(holding.phase == .dead)

        var cancelled = Driver()
        cancelled.hold()
        #expect(cancelled.send(.externalCancel, at: 1).actions == [.cancel(id1, .external)])

        var locked = Driver()
        locked.lock()
        locked.up(at: 0.4)
        #expect(locked.send(.externalStop, at: 1).actions == [.stop(id2, .pillButton)])
        #expect(locked.phase == .idle)

        var lockedHeld = Driver()
        lockedHeld.lock()
        #expect(lockedHeld.send(.externalCancel, at: 1).actions == [.cancel(id2, .external)])
        #expect(lockedHeld.phase == .dead)
    }

    @Test func externalInputsWithoutATakeDoNothing() {
        var d = Driver()
        #expect(d.send(.externalStop, at: 0) == GestureOutput())
        #expect(d.send(.externalCancel, at: 0) == GestureOutput())
    }

    // MARK: Click on the resting bar (external lock)

    @Test func externalLockFromIdleStartsAHandsFreeTake() {
        var d = Driver()
        #expect(d.send(.externalLock(.dictation), at: 1) == GestureOutput(
            actions: [.lock(id1, .dictation)], nextDeadline: 1 + d.config.maxTake - d.config.capWarningLead))
        #expect(d.phase == .locked(id1, .dictation, startedAt: 1, triggerHeld: false, cleanPress: false))
    }

    @Test func externalLockEndsAPendingTap() {
        var d = Driver()
        d.down(at: 0)
        d.up(at: 0.1)
        #expect(d.send(.externalLock(.dictation), at: 0.2).actions == [.lock(id2, .dictation)])
        #expect(d.phase == .locked(id2, .dictation, startedAt: 0.2, triggerHeld: false, cleanPress: false))
    }

    @Test func externalLockIsIgnoredDuringATakeWhileDeadAndWhenPaused() {
        var armed = Driver()
        armed.down(at: 0)
        #expect(armed.send(.externalLock(.dictation), at: 0.1).actions.isEmpty)
        #expect(armed.phase == .armed(id1, .dictation, downAt: 0))

        var holding = Driver()
        holding.hold()
        #expect(holding.send(.externalLock(.dictation), at: 1).actions.isEmpty)
        #expect(holding.phase == .holding(id1, .dictation, downAt: 0))

        var locked = Driver()
        locked.lock()
        #expect(locked.send(.externalLock(.dictation), at: 1).actions.isEmpty)
        #expect(locked.phase == .locked(id2, .dictation, startedAt: 0.3, triggerHeld: true, cleanPress: false))

        var dead = Driver()
        dead.down(at: 0)
        dead.send(.mouseDown, at: 0.05)
        #expect(dead.send(.externalLock(.dictation), at: 0.1) == GestureOutput())
        #expect(dead.phase == .dead)

        var config = GestureConfig()
        config.enabled = false
        var paused = Driver(config)
        #expect(paused.send(.externalLock(.dictation), at: 0) == GestureOutput())
        #expect(paused.phase == .idle)
        paused.down(at: 1)
        paused.up(at: 1.1)
        #expect(paused.send(.externalLock(.dictation), at: 1.2).actions.isEmpty)
    }

    @Test func externallyLockedTakeStopsOnACleanPressAndCancelsOnEsc() {
        var d = Driver()
        d.send(.externalLock(.dictation), at: 0)
        d.send(.mouseDown, at: 0.5)
        #expect(d.down(at: 2).actions.isEmpty)
        #expect(d.up(at: 2.1) == GestureOutput(actions: [.stop(id1, .lockedPress)]))
        #expect(d.phase == .idle)

        var esc = Driver()
        esc.send(.externalLock(.dictation), at: 0)
        #expect(esc.key(GestureMachine.escapeKeyCode, at: 1) == GestureOutput(swallow: true, actions: [.cancel(id1, .escape)]))
        #expect(esc.phase == .idle)
    }

    // MARK: Disabled, dead and pending

    @Test func disabledConfigArmsNothing() {
        var config = GestureConfig()
        config.enabled = false
        var d = Driver(config)
        #expect(d.down(at: 0) == GestureOutput())
        #expect(d.phase == .idle)
        #expect(d.key(keyV, ctrlOption, at: 0.1) == GestureOutput())
        d.send(.pipelineBusy(true), at: 0.2)
        #expect(d.key(esc, at: 0.3).actions == [.cancelProcessing])
    }

    @Test func deadUntilRelease() {
        var d = Driver()
        d.down(at: 0)
        d.key(keyB, [.option], at: 0.05)
        for input: GestureInput in [.modifierDown(.shift), .keyDown(keyCode: keyB, modifiers: [.option], isRepeat: true),
                                    .mouseDown, .tick, .externalStop, .externalCancel] {
            #expect(d.send(input, at: 0.5) == GestureOutput())
            #expect(d.phase == .dead)
        }
        d.up(at: 1)
        #expect(d.down(at: 2).actions == [.begin(id2, .dictation)])
    }

    @Test func missedReleaseWhileDeadIsHandledAsIdle() {
        var d = Driver()
        d.down(at: 0)
        d.send(.mouseDown, at: 0.1)
        #expect(d.down(at: 3).actions == [.begin(id2, .dictation)])
    }

    @Test func anyOtherInputEndsAPendingTap() {
        let inputs: [GestureInput] = [.keyDown(keyCode: keyB, modifiers: [], isRepeat: false), .mouseDown,
                                      .modifierDown(.shift), .triggerDown(others: [.control])]
        for input in inputs {
            var d = Driver()
            d.down(at: 0)
            d.up(at: 0.1)
            let output = d.send(input, at: 0.2)
            #expect(output == GestureOutput(actions: [.releaseMic]))
            #expect(d.phase == .idle)
        }
    }

    @Test func escWhileBusyEndsAPendingTapAndCancelsProcessing() {
        var d = Driver()
        d.send(.pipelineBusy(true), at: 0)
        d.down(at: 1)
        d.up(at: 1.1)
        #expect(d.key(esc, at: 1.2) == GestureOutput(swallow: true, actions: [.releaseMic, .cancelProcessing]))
    }

    @Test func pipelineBusyLeavesPhaseAndDeadline() {
        var d = Driver()
        d.hold()
        let deadline = d.machine.deadline
        #expect(d.send(.pipelineBusy(true), at: 1) == GestureOutput(nextDeadline: deadline))
        #expect(d.phase == .holding(id1, .dictation, downAt: 0))
        #expect(d.machine.busy)
    }

    @Test func resetEndsTheCurrentTake() {
        var d = Driver()
        d.hold()
        #expect(d.machine.reset() == [.cancel(id1, .external)])
        #expect(d.phase == .idle)

        var pending = Driver()
        pending.down(at: 0)
        pending.up(at: 0.1)
        #expect(pending.machine.reset() == [.releaseMic])
        #expect(pending.machine.reset().isEmpty)
    }
}

// MARK: - Side detection

/// Raw `CGEventFlags` values: shared modifier flags plus `NX_DEVICE*KEYMASK` bits. 0x100 is the
/// non-coalesced bit macOS sets on every event.
private let base: UInt64 = 0x100
@Suite struct SecureInputGateTests {
    @Test func dropsPressesThatWouldStartATake() {
        var gate = SecureInputGate()
        let first = gate.filter(.triggerDown(others: []), phase: .idle, secureInput: true)
        #expect(first.input == nil && first.notify)
        #expect(gate.filter(.triggerUp(voiced: false), phase: .idle, secureInput: true).input == nil)
        // A second press of the same streak stays quiet.
        let second = gate.filter(.triggerDown(others: []), phase: .tapPending(releasedAt: 0), secureInput: true)
        #expect(second.input == nil && !second.notify)
        #expect(gate.filter(.triggerUp(voiced: false), phase: .idle, secureInput: true).input == nil)
        // Secure input off: presses go through, and the next streak notifies again.
        #expect(gate.filter(.triggerDown(others: []), phase: .idle, secureInput: false).input == .triggerDown(others: []))
        #expect(gate.filter(.triggerUp(voiced: false), phase: .armed(id1, .dictation, downAt: 0), secureInput: false)
            .input == .triggerUp(voiced: false))
        #expect(gate.filter(.triggerDown(others: []), phase: .idle, secureInput: true).notify)
    }

    @Test func aHandsFreeTakeCanStillBeStopped() {
        var gate = SecureInputGate()
        let locked = GesturePhase.locked(id1, .dictation, startedAt: 0, triggerHeld: false, cleanPress: false)
        #expect(gate.filter(.triggerDown(others: []), phase: locked, secureInput: true).input == .triggerDown(others: []))
        #expect(gate.filter(.triggerUp(voiced: false), phase: locked, secureInput: true).input == .triggerUp(voiced: false))
    }

    @Test func otherInputsPass() {
        var gate = SecureInputGate()
        #expect(gate.filter(.modifierDown(.shift), phase: .idle, secureInput: true).input == .modifierDown(.shift))
    }
}

private let optionFlag = TriggerKeyTracker.SharedFlag.option
private let leftOptionBit: UInt64 = 0x20
private let rightOptionBit: UInt64 = 0x40
private let rightOption = TriggerKeyTracker.KeyCode.rightOption
private let leftOption = TriggerKeyTracker.KeyCode.leftOption

@Suite struct TriggerKeyTrackerTests {
    @Test func rightTriggerUsesTheRightDeviceBit() {
        var t = TriggerKeyTracker(side: .right)
        #expect(t.flagsChanged(keyCode: rightOption, flags: base | optionFlag | rightOptionBit) == .triggerDown(others: []))
        #expect(t.triggerKeyCode == rightOption)
        #expect(t.flagsChanged(keyCode: rightOption, flags: base) == .triggerUp(voiced: false))
        #expect(t.triggerKeyCode == nil)
    }

    @Test func leftOptionIsAnOrdinaryModifierWithTheRightTrigger() {
        var t = TriggerKeyTracker(side: .right)
        #expect(t.flagsChanged(keyCode: leftOption, flags: base | optionFlag | leftOptionBit) == .modifierDown(.option))
        let both = base | optionFlag | leftOptionBit | rightOptionBit
        #expect(t.flagsChanged(keyCode: rightOption, flags: both) == .triggerDown(others: [.option]))
        // Releasing Right while Left is held keeps the shared flag set; the device bit decides.
        #expect(t.flagsChanged(keyCode: rightOption, flags: base | optionFlag | leftOptionBit) == .triggerUp(voiced: false))
        #expect(t.flagsChanged(keyCode: leftOption, flags: base) == nil)
    }

    @Test func otherModifiersHeldAtTriggerDown() {
        let shift = TriggerKeyTracker.SharedFlag.shift | 0x02
        let control = TriggerKeyTracker.SharedFlag.control | 0x01
        let command = TriggerKeyTracker.SharedFlag.command | 0x10
        let cases: [(UInt64, ModifierSet)] = [(shift, [.shift]), (control, [.control]), (command, [.command]),
                                              (shift | command, [.shift, .command])]
        for (flags, expected) in cases {
            var t = TriggerKeyTracker(side: .right)
            #expect(t.flagsChanged(keyCode: rightOption, flags: base | flags | optionFlag | rightOptionBit)
                    == .triggerDown(others: expected))
        }
    }

    @Test func leftSideTrigger() {
        var t = TriggerKeyTracker(side: .left)
        #expect(t.flagsChanged(keyCode: rightOption, flags: base | optionFlag | rightOptionBit) == .modifierDown(.option))
        #expect(t.flagsChanged(keyCode: rightOption, flags: base) == nil)
        #expect(t.flagsChanged(keyCode: leftOption, flags: base | optionFlag | leftOptionBit) == .triggerDown(others: []))
    }

    @Test func eitherSideTakesWhicheverOptionGoesDownFirst() {
        var t = TriggerKeyTracker(side: .either)
        #expect(t.flagsChanged(keyCode: leftOption, flags: base | optionFlag | leftOptionBit) == .triggerDown(others: []))
        let both = base | optionFlag | leftOptionBit | rightOptionBit
        #expect(t.flagsChanged(keyCode: rightOption, flags: both) == .modifierDown(.option))
        #expect(t.flagsChanged(keyCode: leftOption, flags: base | optionFlag | rightOptionBit) == .triggerUp(voiced: false))
        #expect(t.flagsChanged(keyCode: rightOption, flags: base) == nil)
        #expect(t.flagsChanged(keyCode: rightOption, flags: base | optionFlag | rightOptionBit) == .triggerDown(others: []))
        #expect(t.triggerKeyCode == rightOption)
    }

    @Test func keyboardWithoutDeviceBitsFallsBackToTheSharedFlag() {
        var t = TriggerKeyTracker(side: .right)
        #expect(t.flagsChanged(keyCode: rightOption, flags: base | optionFlag) == .triggerDown(others: []))
        #expect(t.flagsChanged(keyCode: rightOption, flags: base) == .triggerUp(voiced: false))
    }

    @Test func fnCapsLockAndReleasesAreDropped() {
        var t = TriggerKeyTracker(side: .right)
        #expect(t.flagsChanged(keyCode: 63, flags: base | 0x0080_0000) == nil)
        #expect(t.flagsChanged(keyCode: 57, flags: base | 0x0001_0000) == nil)
        #expect(t.flagsChanged(keyCode: 59, flags: base | TriggerKeyTracker.SharedFlag.control | 0x01) == .modifierDown(.control))
        #expect(t.flagsChanged(keyCode: 59, flags: base) == nil)
        #expect(t.flagsChanged(keyCode: rightOption, flags: base) == nil)
    }

    @Test func repeatedTriggerDownIsIgnored() {
        var t = TriggerKeyTracker(side: .right)
        let down = base | optionFlag | rightOptionBit
        #expect(t.flagsChanged(keyCode: rightOption, flags: down) == .triggerDown(others: []))
        #expect(t.flagsChanged(keyCode: rightOption, flags: down) == nil)
    }

    @Test func forceReleaseAndSideChange() {
        var t = TriggerKeyTracker(side: .right)
        #expect(t.forceRelease() == nil)
        _ = t.flagsChanged(keyCode: rightOption, flags: base | optionFlag | rightOptionBit)
        #expect(t.forceRelease() == .triggerUp(voiced: false))
        _ = t.flagsChanged(keyCode: rightOption, flags: base | optionFlag | rightOptionBit)
        t.setSide(.left)
        #expect(t.side == .left)
        #expect(t.triggerKeyCode == nil)
    }

    @Test func sharedFlagsBecomeAModifierSet() {
        let all = TriggerKeyTracker.SharedFlag.shift | TriggerKeyTracker.SharedFlag.control
            | TriggerKeyTracker.SharedFlag.option | TriggerKeyTracker.SharedFlag.command
        #expect(TriggerKeyTracker.modifiers(fromFlags: base) == [])
        #expect(TriggerKeyTracker.modifiers(fromFlags: base | all | 0x0080_0000 | 0x0001_0000)
                == [.shift, .control, .option, .command])
    }

    /// Left Option chords are untouched with the Right trigger, and Right Option + B
    /// passes B through while cancelling silently.
    @Test func trackerAndMachineTogether() {
        var t = TriggerKeyTracker(side: .right)
        var d = Driver()
        let leftDown = t.flagsChanged(keyCode: leftOption, flags: base | optionFlag | leftOptionBit)!
        #expect(d.send(leftDown, at: 0) == GestureOutput())
        #expect(d.key(124, [.option, .shift], at: 0.1) == GestureOutput())
        #expect(t.flagsChanged(keyCode: leftOption, flags: base) == nil)

        let rightDown = t.flagsChanged(keyCode: rightOption, flags: base | optionFlag | rightOptionBit)!
        #expect(d.send(rightDown, at: 1).actions == [.begin(id1, .dictation)])
        let b = d.key(keyB, TriggerKeyTracker.modifiers(fromFlags: base | optionFlag | rightOptionBit), at: 1.05)
        #expect(b.actions == [.cancel(id1, .chord)])
        #expect(!b.swallow)
        let rightUp = t.flagsChanged(keyCode: rightOption, flags: base)!
        #expect(d.send(rightUp, at: 1.1).actions.isEmpty)
        #expect(d.phase == .idle)
    }
}
