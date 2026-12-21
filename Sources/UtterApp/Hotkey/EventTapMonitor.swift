// Tap creation with the monitor passed as unretained `userInfo`, and re-enabling on the tap-disabled events,
// adapt Talkify `Input/GlobalKeyEventMonitor.swift` (`start`, `process`), MIT, Copyright (c) 2026 Tornike Gomareli.
// See THIRD_PARTY_NOTICES.md.
import ApplicationServices
import Carbon
import CoreGraphics
import Foundation
import os
import Synchronization
import UtterCore

/// What the menu and the coordinator can show about the tap.
struct HotkeyDiagnostics: Sendable, Equatable {
    var installed: Bool
    var enabled: Bool
    /// Times the tap was re-enabled after macOS disabled it.
    var reenableCount: Int
    /// Secure Event Input as last sampled by the 2 s watchdog.
    var secureInputOn: Bool
    /// A flagsChanged event reached the tap while Secure Event Input was on (SPEC 4.2).
    /// While secure input is on and this is still false, the hotkey may be unavailable.
    var flagsChangedSeenUnderSecureInput: Bool
}

/// CGEventTap on a dedicated thread feeding `GestureMachine`. Nonisolated by design.
///
/// Every gesture input is handled on the tap thread, under one Mutex, and actions are yielded inside it,
/// so the coordinator sees them in event order. `send(_:)` hops onto the tap thread with
/// `CFRunLoopPerformBlock`, so the deadline timer is only ever touched there.
final class EventTapMonitor: HotkeyEvents, @unchecked Sendable {
    let actions: AsyncStream<HotkeyAction>
    private let continuation: AsyncStream<HotkeyAction>.Continuation
    private let state: Mutex<State>
    private static let log = Logger(subsystem: AppIdentity.bundleID, category: "hotkey")
    private static let watchdogInterval: CFTimeInterval = 2
    /// The deadline timer repeats at this interval, so after firing it waits until rescheduled.
    private static let farFuture: CFTimeInterval = 1e9

    /// CF objects of the installed tap. CF types are not Sendable: they are used on the tap thread, and only
    /// thread-safe calls (`tapEnable`, `CFMachPortInvalidate`, `CFRunLoopStop`, `CFRunLoopPerformBlock`)
    /// happen elsewhere. Built outside the lock and stored whole, which region isolation accepts.
    private struct TapRefs: @unchecked Sendable {
        let port: CFMachPort
        let source: CFRunLoopSource
        var runLoop: CFRunLoop?
        var deadlineTimer: CFRunLoopTimer?
    }

    private struct State {
        var machine: GestureMachine
        var tracker: TriggerKeyTracker
        var probe: (@Sendable () -> Bool)?
        var activity = 0
        var tap: TapRefs?
        var requestedListenAccess = false
        var reenableCount = 0
        /// The watchdog found the tap disabled on its last run (logged once per streak).
        var watchdogReenabling = false
        /// The tap was disabled while the trigger was down, so its release may have been missed.
        var triggerMayBeStale = false
        var secureInputOn = false
        var flagsSeenUnderSecureInput = false
        var secureGate = SecureInputGate()

        /// Tap thread only.
        func schedule(_ deadline: TimeInterval?) {
            guard let deadlineTimer = tap?.deadlineTimer else { return }
            let now = CFAbsoluteTimeGetCurrent()
            // Deadlines are systemUptime; 1 ms of slack so the tick never lands just before the deadline.
            let fire = deadline.map { now + ($0 - ProcessInfo.processInfo.systemUptime) + 0.001 } ?? now + farFuture
            CFRunLoopTimerSetNextFireDate(deadlineTimer, fire)
        }

        mutating func noteReenabled() {
            reenableCount += 1
            if tracker.triggerKeyCode != nil { triggerMayBeStale = true }
        }
    }

    init() {
        (actions, continuation) = AsyncStream.makeStream(of: HotkeyAction.self)
        let config = GestureConfig()
        state = Mutex(State(machine: GestureMachine(config: config), tracker: TriggerKeyTracker(side: config.trigger)))
    }

    // MARK: - HotkeyEvents

    func start(config: GestureConfig) -> HotkeyStatus {
        update(config: config)
        guard AXIsProcessTrusted() else {
            // Revoked while running: the tap no longer receives events, so drop it and wait for the grant.
            stop()
            return .needsAccessibility
        }
        if state.withLock({ $0.tap != nil }) { return .running }

        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let monitor = Unmanaged<EventTapMonitor>.fromOpaque(userInfo).takeUnretainedValue()
            return monitor.process(type, event) ? nil : Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: KeyCodes.tapEventMask, callback: callback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque())
        else {
            let firstTime = state.withLock { s in
                defer { s.requestedListenAccess = true }
                return !s.requestedListenAccess
            }
            if firstTime { _ = Permissions.requestInputMonitoring() }
            Self.log.error("event tap creation failed while trusted")
            return .needsInputMonitoring
        }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            Self.log.error("event tap run loop source creation failed")
            return .failed("Could not create the event tap run loop source")
        }

        let refs = TapRefs(port: tap, source: source)
        let installed = state.withLock { s in
            guard s.tap == nil else { return false }
            s.tap = refs
            return true
        }
        guard installed else {  // a concurrent start() won
            CFMachPortInvalidate(tap)
            return .running
        }
        let thread = Thread { [self] in runTapThread(refs) }
        thread.name = "utter.eventtap"
        thread.qualityOfService = .userInteractive
        thread.start()
        Self.log.info("event tap started")
        return .running
    }

    func update(config: GestureConfig) {
        state.withLock { s in
            s.machine.update(config: config)
            guard s.tracker.side != config.trigger else { return }
            s.tracker.setSide(config.trigger)
            s.triggerMayBeStale = false
            for action in s.machine.reset() { continuation.yield(HotkeyAction(action)) }
        }
    }

    func stop() {
        state.withLock { s in
            if let refs = s.tap {
                CGEvent.tapEnable(tap: refs.port, enable: false)
                CFMachPortInvalidate(refs.port)
                if let runLoop = refs.runLoop { CFRunLoopStop(runLoop) }
            }
            s.tap = nil
            s.triggerMayBeStale = false
            _ = s.tracker.forceRelease()
            for action in s.machine.reset() { continuation.yield(HotkeyAction(action)) }
        }
    }

    func send(_ input: GestureInput) {
        state.withLock { s in
            if let runLoop = s.tap?.runLoop {
                CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) { [self] in deliver(input) }
                CFRunLoopWakeUp(runLoop)
            } else {
                // No tap thread yet: handle here. The thread schedules the machine's deadline when it starts.
                let output = s.machine.handle(input, at: ProcessInfo.processInfo.systemUptime)
                for action in output.actions { continuation.yield(HotkeyAction(action)) }
            }
        }
    }

    func setVoicedProbe(_ probe: @escaping @Sendable () -> Bool) {
        state.withLock { $0.probe = probe }
    }

    func activityCount() -> Int {
        state.withLock { $0.activity }
    }

    // MARK: - Status

    var isRunning: Bool { state.withLock { $0.tap != nil } }

    func diagnostics() -> HotkeyDiagnostics {
        state.withLock { s in
            HotkeyDiagnostics(installed: s.tap != nil,
                              enabled: s.tap.map { CGEvent.tapIsEnabled(tap: $0.port) } ?? false,
                              reenableCount: s.reenableCount,
                              secureInputOn: s.secureInputOn,
                              flagsChangedSeenUnderSecureInput: s.flagsSeenUnderSecureInput)
        }
    }

    // MARK: - Tap thread

    private func runTapThread(_ refs: TapRefs) {
        guard let runLoop = CFRunLoopGetCurrent() else { return }
        let deadlineTimer = CFRunLoopTimerCreateWithHandler(
            kCFAllocatorDefault, CFAbsoluteTimeGetCurrent() + Self.farFuture, Self.farFuture, 0, 0
        ) { [weak self] _ in
            self?.deliver(.tick)
        }
        let watchdog = CFRunLoopTimerCreateWithHandler(
            kCFAllocatorDefault, CFAbsoluteTimeGetCurrent() + Self.watchdogInterval, Self.watchdogInterval, 0, 0
        ) { [weak self] _ in
            self?.watchdogFired()
        }
        CFRunLoopTimerSetTolerance(watchdog, 0.5)
        CFRunLoopAddSource(runLoop, refs.source, .commonModes)
        CFRunLoopAddTimer(runLoop, deadlineTimer, .commonModes)
        CFRunLoopAddTimer(runLoop, watchdog, .commonModes)

        var running = refs
        running.runLoop = runLoop
        running.deadlineTimer = deadlineTimer
        let current = state.withLock { s in
            guard s.tap?.port === refs.port else { return false }  // stopped before this thread got here
            s.tap = running
            s.schedule(s.machine.deadline)
            return true
        }
        if current {
            CGEvent.tapEnable(tap: refs.port, enable: true)
            CFRunLoopRun()
        }
        CFRunLoopTimerInvalidate(deadlineTimer)
        CFRunLoopTimerInvalidate(watchdog)
        CFRunLoopRemoveSource(runLoop, refs.source, .commonModes)
    }

    /// The tap callback body. Returns true to swallow the event.
    private func process(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            reenable(afterTimeout: type == .tapDisabledByTimeout)
            return false
        }
        if event.getIntegerValueField(.eventSourceUserData) == AppIdentity.syntheticEventTag { return false }

        let keyCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        switch type {
        case .flagsChanged:
            flagsChanged(keyCode: keyCode, flags: event.flags.rawValue, eventNanos: event.timestamp)
            return false
        case .keyDown:
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            let input = GestureInput.keyDown(keyCode: keyCode, modifiers: KeyCodes.modifiers(event.flags),
                                             isRepeat: isRepeat)
            return deliver(input, countsActivity: !isRepeat, eventNanos: event.timestamp)
        case .keyUp:
            return deliver(.keyUp(keyCode: keyCode))
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            deliver(.mouseDown, countsActivity: true)
            return false
        default:
            return false
        }
    }

    /// flagsChanged events are never swallowed or modified. Under Secure Event Input a press that would start
    /// a take is dropped (see `SecureInputGate`), since the keys of an Option chord and Esc never arrive.
    private func flagsChanged(keyCode: UInt16, flags: UInt64, eventNanos: UInt64) {
        let (translated, probe, firstUnderSecureInput) = state.withLock { s in
            let raw = s.tracker.flagsChanged(keyCode: keyCode, flags: flags)
            if s.tracker.triggerKeyCode == nil { s.triggerMayBeStale = false }
            let first = s.secureInputOn && !s.flagsSeenUnderSecureInput
            if first { s.flagsSeenUnderSecureInput = true }
            guard let raw else { return (nil as GestureInput?, s.probe, first) }
            let (input, notify) = s.secureGate.filter(raw, phase: s.machine.phase, secureInput: IsSecureEventInputEnabled())
            if notify { continuation.yield(HotkeyAction(.secureInputPaused)) }
            return (input, s.probe, first)
        }
        if firstUnderSecureInput { Self.log.notice("flagsChanged reaches the tap under Secure Event Input") }
        guard var input = translated else { return }
        if case .triggerUp = input { input = .triggerUp(voiced: probe?() ?? false) }
        deliver(input, eventNanos: eventNanos)
    }

    @discardableResult
    private func deliver(_ input: GestureInput, countsActivity: Bool = false, eventNanos: UInt64? = nil) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        return state.withLock { s in
            if countsActivity { s.activity += 1 }
            let output = s.machine.handle(input, at: now)
            s.schedule(output.nextDeadline)
            for action in output.actions { continuation.yield(HotkeyAction(action, eventNanos: eventNanos)) }
            return output.swallow
        }
    }

    private func reenable(afterTimeout: Bool) {
        let reenabled = state.withLock { s in
            guard let port = s.tap?.port else { return false }
            CGEvent.tapEnable(tap: port, enable: true)
            s.noteReenabled()
            return true
        }
        guard reenabled else { return }
        Self.log.notice("event tap re-enabled after \(afterTimeout ? "timeout" : "user input", privacy: .public)")
        reconcileTrigger()
    }

    private func watchdogFired() {
        let secure = IsSecureEventInputEnabled()
        let (gone, reenabled) = state.withLock { s in
            guard let port = s.tap?.port else { return (true, false) }
            s.secureInputOn = secure
            if !secure { s.secureGate.secureInputEnded() }
            guard !CGEvent.tapIsEnabled(tap: port) else {
                s.watchdogReenabling = false
                return (false, false)
            }
            CGEvent.tapEnable(tap: port, enable: true)
            s.noteReenabled()
            defer { s.watchdogReenabling = true }
            return (false, !s.watchdogReenabling)
        }
        if gone {
            CFRunLoopStop(CFRunLoopGetCurrent())
            return
        }
        if reenabled { Self.log.notice("event tap found disabled, re-enabled by the watchdog") }
        reconcileTrigger()
    }

    /// When the tap was disabled while the trigger was down, its release may never arrive and the take would
    /// run to the cap. Ask the HID state and send the missed release. Skipped under Secure Event Input,
    /// where key state is not trusted.
    private func reconcileTrigger() {
        guard state.withLock({ $0.triggerMayBeStale }), !IsSecureEventInputEnabled() else { return }
        let (missed, probe) = state.withLock { s -> (GestureInput?, (@Sendable () -> Bool)?) in
            guard s.triggerMayBeStale, let code = s.tracker.triggerKeyCode,
                  !CGEventSource.keyState(.hidSystemState, key: CGKeyCode(code))
            else { return (nil, nil) }
            s.triggerMayBeStale = false
            return (s.tracker.forceRelease(), s.probe)
        }
        guard missed != nil else { return }
        Self.log.notice("missed trigger release recovered")
        deliver(.triggerUp(voiced: probe?() ?? false))
    }
}
