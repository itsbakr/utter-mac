import AppKit
import SwiftUI
import UtterCore
import UtterUI

/// Starts a hands-free take from a click on the resting bar (`GestureInput.externalLock`, SPEC 4.1). The coordinator
/// adopts it; without it the bar points at the trigger key and offers no click.
@MainActor
protocol HandsFreeStarter: AnyObject {
    func startHandsFree()
}

/// The floating pill: a non-activating panel that never takes focus from the target app (SPEC 10.1).
@MainActor
final class PillController {
    private let model: AppModel
    private let actions: AppActions
    private let settings: SettingsStore
    private var panel: PillPanel?
    private var hosting: PillHostingView?
    private var content: PillContent?
    /// Chosen when the pill appears, so it never jumps between screens during a take.
    private var screen: NSScreen?
    private var noticeTimer: Task<Void, Never>?
    private var noticeTimerID: UUID?
    private var expiredNoticeID: UUID?
    private var wakeTimer: Task<Void, Never>?
    private var dragAnchor: (mouseX: CGFloat, centerX: CGFloat)?
    /// The pointer is over the resting bar; it collapses 250 ms after the pointer leaves.
    private var hovered = false
    private var collapseTask: Task<Void, Never>?
    /// The resting bar offers Undo cleanup for 30 s after a cleaned insertion.
    private var undoChipUntil: Date?
    private var undoChipTakeID: TakeID?
    private var undoChipTimer: Task<Void, Never>?
    private var meetingNoticeTimer: Task<Void, Never>?
    private var meetingNoticeTimerID: UUID?
    /// While the meeting pill shows: its timer gains a digit at 10:00 and 1:00:00, so the panel follows its size.
    private var meetingSizer: Task<Void, Never>?

    init(model: AppModel, actions: AppActions, settings: SettingsStore) {
        self.model = model
        self.actions = actions
        self.settings = settings
        observe()
    }

    /// Called by the coordinator whenever `model.phase` changes. The controller also observes the model and
    /// settings itself, and rendering twice for one change is harmless.
    func render() {
        if case .notice = model.phase {} else {
            noticeTimer?.cancel()
            noticeTimerID = nil
        }
        if let next = desiredContent() { show(next) } else { hide() }
    }

    private func observe() {
        withObservationTracking {
            _ = model.phase
            _ = model.selectionLength
            _ = model.quota
            _ = model.undoCleanupTakeID
            _ = settings.settings
            _ = ScratchpadRestingBar.showsNewNote
            _ = model.meeting.pillState
            _ = model.meeting.notice
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.render()
                self?.observe()
            }
        }
    }

    private func desiredContent() -> PillContent? {
        let current = settings.settings
        guard current.pillEnabled else { return nil }
        if let until = current.pillHiddenUntil, until > Date() {
            wake(at: until)
            return nil
        }
        noteUndoCleanup()
        let resting: PillContent? = current.pillRestingVisible ? .resting(restingState(current)) : nil
        let quota = model.quota
        let quotaWarning = quota.leanMode || quota.cooldowns.values.contains { $0 > Date() }
        switch model.phase {
        case .idle, .armed:
            return meetingContent() ?? resting
        case .listening(let mode):
            let command = mode == .command
            return .listening(command: command, selectionLength: command ? model.selectionLength : nil,
                              quotaWarning: quotaWarning)
        case .locked(let mode):
            return .locked(command: mode == .command, quotaWarning: quotaWarning)
        case .transcribing(let mode):
            return .processing(.transcribing, command: mode == .command)
        case .cleaning(let mode):
            return .processing(.cleaning, command: mode == .command)
        case .inserting:
            // Inserting lasts about 30 ms: keep the previous label instead of flashing a new one.
            if case .processing = content { return content }
            return .processing(.inserting, command: false)
        case .notice(let notice):
            if notice.id == expiredNoticeID { return meetingContent() ?? resting }
            scheduleExpiry(notice)
            return .notice(notice)
        }
    }

    /// Between takes while notes are taken: a Notetaker notice, then the meeting pill (SPEC 14.16).
    private func meetingContent() -> PillContent? {
        let meeting = model.meeting
        if let notice = meeting.notice {
            scheduleMeetingExpiry(notice)
            return .meetingNotice(notice)
        }
        return meeting.pillState.map { .meeting($0) }
    }

    /// The resting bar as it should look now: hovered or not, with the actions that apply.
    private func restingState(_ current: UtterCore.Settings) -> RestingBarState {
        RestingBarState(hovered: hovered, clickToDictate: actions is HandsFreeStarter, paused: current.paused,
                        newNote: ScratchpadRestingBar.showsNewNote,
                        undoCleanup: model.undoCleanupTakeID != nil && (undoChipUntil.map { $0 > Date() } ?? false),
                        triggerKey: "⌥", triggerSide: Self.side(current.triggerSide))
    }

    private static func side(_ trigger: TriggerSide) -> String? {
        switch trigger {
        case .right: "right"
        case .left: "left"
        case .either: nil
        }
    }

    /// A new cleaned insertion opens the 30 s window for the bar's Undo cleanup.
    private func noteUndoCleanup() {
        let id = model.undoCleanupTakeID
        guard id != undoChipTakeID else { return }
        undoChipTakeID = id
        undoChipUntil = id == nil ? nil : Date().addingTimeInterval(30)
    }

    private func show(_ next: PillContent) {
        let panel = self.panel ?? makePanel()
        let appearing = !panel.isVisible
        // A resting pill follows the focus to another screen when a take starts.
        if appearing || (content?.isResting == true && !next.isResting) { screen = Self.targetScreen() }
        if next != content {
            content = next
            hosting?.rootView = PillView(content: next, model: model, handlers: handlers)
        }
        place(panel)
        if appearing { panel.orderFrontRegardless() }
        followMeetingPillSize(next)
    }

    private func followMeetingPillSize(_ next: PillContent) {
        guard case .meeting = next else {
            meetingSizer?.cancel()
            meetingSizer = nil
            return
        }
        guard meetingSizer == nil else { return }
        meetingSizer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, let panel = self.panel, let hosting = self.hosting, panel.isVisible,
                      self.dragAnchor == nil else { continue }
                if hosting.fittingSize != panel.frame.size { self.place(panel) }
            }
        }
    }

    private func hide() {
        guard let panel, panel.isVisible || content != nil else { return }
        panel.orderOut(nil)
        content = nil
        meetingSizer?.cancel()
        meetingSizer = nil
        setHovered(false)
        // Drop the live views so nothing keeps observing the level meter while hidden.
        hosting?.rootView = PillView(content: .resting(RestingBarState()), model: model, handlers: handlers)
    }

    // MARK: Hover

    /// The pointer entered or left the bar. Entering expands at once; leaving collapses after 250 ms, so the
    /// growing frame never flickers.
    private func pointer(inside: Bool) {
        collapseTask?.cancel()
        if inside {
            setHovered(true)
        } else {
            collapseTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                self?.setHovered(false)
            }
        }
    }

    private func setHovered(_ on: Bool) {
        guard hovered != on else { return }
        hovered = on
        undoChipTimer?.cancel()
        // While hovered, the Undo cleanup offer ends on time; at rest no timer runs.
        if on, let until = undoChipUntil, until > Date() {
            undoChipTimer = Task { [weak self] in
                try? await Task.sleep(for: .seconds(until.timeIntervalSinceNow + 0.05))
                guard !Task.isCancelled else { return }
                self?.render()
            }
        }
        if content?.isResting == true { render() }
    }

    private func place(_ panel: NSPanel, centerX: CGFloat? = nil) {
        guard let hosting, let screen = screen ?? NSScreen.main else { return }
        let size = hosting.fittingSize
        let visible = screen.visibleFrame
        let center = centerX ?? visible.midX + CGFloat(settings.settings.pillOffsetX ?? 0)
        let x = min(max(center - size.width / 2, visible.minX), visible.maxX - size.width)
        let y = visible.minY + 12 - PillView.margin
        panel.setFrame(NSRect(x: x.rounded(), y: y, width: size.width, height: size.height), display: true)
    }

    private func scheduleExpiry(_ notice: Notice) {
        guard noticeTimerID != notice.id else { return }
        noticeTimerID = notice.id
        noticeTimer?.cancel()
        noticeTimer = Task { [weak self] in
            var delay = notice.duration
            while true {
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled, let self else { return }
                // Stay up while the pointer rests on the pill, so Undo remains reachable.
                if let panel = self.panel, panel.isVisible, panel.frame.contains(NSEvent.mouseLocation) {
                    delay = 1
                    continue
                }
                self.expiredNoticeID = notice.id
                self.render()
                return
            }
        }
    }

    /// A Notetaker notice stays its time on screen, longer while the pointer rests on it, then gives the pill back.
    private func scheduleMeetingExpiry(_ notice: MeetingPillNotice) {
        guard meetingNoticeTimerID != notice.id else { return }
        meetingNoticeTimerID = notice.id
        meetingNoticeTimer?.cancel()
        meetingNoticeTimer = Task { [weak self] in
            var delay = notice.duration
            while true {
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled, let self else { return }
                if let panel = self.panel, panel.isVisible, panel.frame.contains(NSEvent.mouseLocation) {
                    delay = 1
                    continue
                }
                if self.model.meeting.notice?.id == notice.id { self.model.meeting.notice = nil }
                return
            }
        }
    }

    private func wake(at date: Date) {
        wakeTimer?.cancel()
        wakeTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow) + 0.5))
            guard !Task.isCancelled else { return }
            self?.render()
        }
    }

    private lazy var handlers = PillHandlers(
        stop: { [weak self] in self?.actions.stopFromPill() },
        cancel: { [weak self] in self?.actions.cancelFromPill() },
        undo: { [weak self] id in self?.actions.undoCancel(id) },
        openNotice: { [weak self] notice in self?.open(for: notice) },
        dragChanged: { [weak self] in self?.dragChanged() },
        dragEnded: { [weak self] in self?.dragEnded() },
        startHandsFree: { [weak self] in
            self?.setHovered(false)
            (self?.actions as? HandsFreeStarter)?.startHandsFree()
        },
        newNote: { [weak self] in
            self?.setHovered(false)
            ScratchpadRestingBar.newNote()
        },
        undoCleanup: { [weak self] in
            self?.undoChipUntil = nil
            self?.actions.undoCleanup(activityAtOpen: nil)
            self?.render()
        },
        resume: { [weak self] in self?.actions.setPaused(false) },
        meeting: MeetingPillActions(
            open: { [weak self] in self?.actions.openNotes() },
            pause: { [weak self] in self?.actions.setNotesPaused($0) },
            muteMicrophone: { [weak self] in self?.actions.setNotesMicMuted($0) },
            stop: { [weak self] in self?.actions.stopNotes() }),
        // Keep going on the cap warning, or the notes; the notice then goes.
        openMeetingNotice: { MeetingCoordinator.shared?.noticeTapped($0) }
    )

    /// A click on a notice that opens something: Settings > Models or Permissions, or History at the take.
    private func open(for notice: Notice) {
        guard notice.kind.opensWindow, let router = WindowRouter.shared else { return }
        switch notice.kind {
        case .missingKey: router.open(.settings(.models))
        case .needsPermission: router.open(.settings(.permissions))
        default: router.open(.history(notice.takeID))
        }
    }

    private func dragChanged() {
        guard let panel else { return }
        let mouseX = NSEvent.mouseLocation.x
        let anchor = dragAnchor ?? (mouseX, panel.frame.midX)
        dragAnchor = anchor
        place(panel, centerX: anchor.centerX + mouseX - anchor.mouseX)
    }

    private func dragEnded() {
        defer { dragAnchor = nil }
        guard let panel, let screen = screen ?? panel.screen else { return }
        settings.settings.pillOffsetX = Double(panel.frame.midX - screen.visibleFrame.midX)
    }

    private func makePanel() -> PillPanel {
        let panel = PillPanel(contentRect: NSRect(x: 0, y: 0, width: 120, height: 50),
                              styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: true)
        // isFloatingPanel resets the level to .floating, so it goes first.
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.hidesOnDeactivate = false
        panel.sharingType = .none
        panel.becomesKeyOnlyIfNeeded = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none

        let hosting = PillHostingView(rootView: PillView(content: .resting(RestingBarState()), model: model, handlers: handlers))
        hosting.sizingOptions = [.intrinsicContentSize]
        hosting.menuProvider = { [weak self] in self?.contextMenu() }
        hosting.onPointer = { [weak self] inside in self?.pointer(inside: inside) }
        panel.contentView = hosting
        self.panel = panel
        self.hosting = hosting
        return panel
    }

    private func contextMenu() -> NSMenu {
        let menu = NSMenu()
        let current = settings.settings
        addMeetingItems(to: menu)
        if let name = model.inputDeviceName { menu.addItem(MenuText.info("Recording from \(name)")) }
        // An expired notice shows the resting bar while the phase stays `.notice`, as `desiredContent()` does.
        let restingIdle: Bool = switch model.phase {
        case .idle: true
        case .notice(let notice): notice.id == expiredNoticeID
        default: false
        }
        if let starter = actions as? HandsFreeStarter, restingIdle {
            menu.addItem(ActionMenuItem("Start dictating hands-free") { starter.startHandsFree() })
        }
        if menu.numberOfItems > 0 { menu.addItem(.separator()) }
        menu.addItem(chordItem("Paste last", current.pasteLastEnabled ? current.pasteLastChord : nil) { [weak self] in
            self?.actions.pasteLast()
        })
        menu.addItem(chordItem("Copy last", current.copyLastEnabled ? current.copyLastChord : nil) { [weak self] in
            self?.actions.copyLast()
        })
        // Built on the right click, so this count already holds it.
        let activity = actions.activityCount()
        let undo = chordItem("Use raw text for last take", current.undoCleanupEnabled ? current.undoCleanupChord : nil) {
            [weak self] in self?.actions.undoCleanup(activityAtOpen: activity)
        }
        undo.isEnabled = model.undoCleanupTakeID != nil
        menu.addItem(undo)
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem("Open History") { WindowRouter.shared?.open(.history(nil)) })
        menu.addItem(ActionMenuItem("Hide for 1 hour") { [weak self] in self?.actions.hidePill(for: 3_600) })
        if current.pillRestingVisible {
            menu.addItem(ActionMenuItem("Hide the bar") { [weak self] in self?.settings.settings.pillRestingVisible = false })
        }
        let pause = ActionMenuItem("Pause \(AppIdentity.name)") { [weak self] in
            guard let self else { return }
            self.actions.setPaused(!self.settings.settings.paused)
        }
        pause.state = current.paused ? .on : .off
        menu.addItem(pause)
        return menu
    }

    /// The meeting pill's Pause, Mute my mic and Stop notes, with Open notes; the panel's right click bypasses the
    /// SwiftUI context menu, so the meeting pill's items come from here.
    private func addMeetingItems(to menu: NSMenu) {
        guard let live = model.meeting.live else { return }
        menu.addItem(MenuText.info(MeetingAppMenu.statusLine(elapsed: model.meeting.meter.elapsed, paused: live.paused)))
        menu.addItem(ActionMenuItem(MeetingAppMenu.openTitle) { [weak self] in self?.actions.openNotes() })
        menu.addItem(ActionMenuItem(live.paused ? "Resume" : "Pause") { [weak self] in
            self?.actions.setNotesPaused(!live.paused)
        })
        menu.addItem(ActionMenuItem(live.micMuted ? "Unmute my mic" : "Mute my mic") { [weak self] in
            self?.actions.setNotesMicMuted(!live.micMuted)
        })
        menu.addItem(chordItem("Stop notes", settings.settings.notetaker.activeShortcut) { [weak self] in
            self?.actions.stopNotes()
        })
        menu.addItem(.separator())
    }

    /// A menu item that shows its chord, as the status menu does.
    private func chordItem(_ title: String, _ chord: KeyChord?, handler: @escaping @MainActor () -> Void) -> NSMenuItem {
        let item = ActionMenuItem(title, handler: handler)
        if let chord, let key = chord.menuKeyEquivalent {
            item.keyEquivalent = key
            item.keyEquivalentModifierMask = chord.modifiers.eventFlags
        }
        return item
    }

    /// The screen holding the frontmost app's front window, else the screen under the mouse.
    private static func targetScreen() -> NSScreen? {
        let screens = NSScreen.screens
        if let frame = frontmostWindowFrame(),
           let best = screens.max(by: { overlap($0.frame, frame) < overlap($1.frame, frame) }),
           overlap(best.frame, frame) > 0 {
            return best
        }
        let mouse = NSEvent.mouseLocation
        return screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
    }

    private static func overlap(_ a: NSRect, _ b: NSRect) -> CGFloat {
        let rect = a.intersection(b)
        return rect.isNull ? 0 : rect.width * rect.height
    }

    /// Window bounds need no Screen Recording permission; only titles do, and they are not read.
    private static func frontmostWindowFrame() -> NSRect? {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]]
        else { return nil }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        for info in list {
            guard info[kCGWindowOwnerPID as String] as? pid_t == pid,
                  info[kCGWindowLayer as String] as? Int == 0,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds)
            else { continue }
            // Window server coordinates start at the top left of the primary display.
            return NSRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
        }
        return nil
    }
}

final class PillPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Accepts the first click so Stop, Cancel and Undo work without activating Yapnip, and reports the pointer
/// entering and leaving the capsule through a tracking area (SwiftUI hover is unreliable in a panel that never
/// becomes key). The area is the capsule, not the shadow margin, so the bar only opens when the pointer is on it.
final class PillHostingView: NSHostingView<PillView> {
    var menuProvider: (() -> NSMenu?)?
    var onPointer: ((Bool) -> Void)?
    private var area: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let inset = PillView.margin - 4
        let rect = bounds.insetBy(dx: min(inset, bounds.width / 2), dy: min(inset, bounds.height / 2))
        // A new area knows nothing of a pointer already inside it: say so, or leaving it would never be reported.
        // Removing the old area sends no exit either, so a pointer outside the resized capsule is reported as gone.
        let pointer = window.map { convert($0.mouseLocationOutsideOfEventStream, from: nil) }
        var options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeAlways]
        if let pointer, rect.contains(pointer) { options.insert(.assumeInside) } else { onPointer?(false) }
        let area = NSTrackingArea(rect: rect, options: options, owner: self, userInfo: nil)
        addTrackingArea(area)
        self.area = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onPointer?(true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onPointer?(false)
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let menu = menuProvider?() else { return super.rightMouseDown(with: event) }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }
}
