import AppKit
import UtterCore
import UtterUI

/// Menu bar icon and menu (SPEC 10.2). The menu is rebuilt each time it opens, so it always shows fresh state.
@MainActor
final class StatusMenuController: NSObject, NSMenuDelegate {
    private let model: AppModel
    private let actions: AppActions
    private let router: WindowRouter
    private var item: NSStatusItem?
    private let menu = NSMenu()
    private var titleTask: Task<Void, Never>?
    private var titleNoticeID: UUID?

    init(model: AppModel, actions: AppActions, router: WindowRouter) {
        self.model = model
        self.actions = actions
        self.router = router
        super.init()
    }

    func install() {
        guard item == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.imagePosition = .imageLeading
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        self.item = item
        refreshButton()
        observe()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuild(menu)
        // History can change outside a take (Hub deletes, retries): the next open shows the fresh count
        actions.refreshToday()
    }

    private var settings: Settings { router.settings.settings }

    private func observe() {
        withObservationTracking {
            _ = model.phase
            _ = model.hotkeyStatus
            _ = model.accessibilityTrusted
            _ = model.microphoneAuthorized
            _ = model.hasGroqKey
            _ = model.keychainDenied
            _ = model.promptsMissing
            _ = model.inputs
            _ = model.meeting.live
            _ = model.meeting.notice
            _ = router.settings.settings
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.refreshButton()
                self?.observe()
            }
        }
    }

    // MARK: Button

    private func refreshButton() {
        guard let button = item?.button else { return }
        let image: NSImage?
        switch model.phase {
        case .listening, .locked: image = MenuBarIcon.listening
        default:
            image = needsAttention
                ? NSImage(systemSymbolName: "waveform.badge.exclamationmark", accessibilityDescription: AppIdentity.name)
                : MenuBarIcon.idle
        }
        let shown = image ?? NSImage(systemSymbolName: "waveform", accessibilityDescription: AppIdentity.name)
        shown?.isTemplate = true
        if let live = model.meeting.live, let shown {
            button.image = MenuBarIcon.withMeetingDot(shown, paused: live.paused)
        } else {
            button.image = shown
        }
        button.appearsDisabled = settings.paused
        button.toolTip = "\(AppIdentity.name): \(statusLine())" + (model.inputDeviceName.map { "\nRecording from \($0)" } ?? "")
        showNoticeInTitleIfPillHidden()
    }

    private var needsAttention: Bool {
        model.hotkeyStatus != .running || !model.accessibilityTrusted || !model.microphoneAuthorized || !model.hasGroqKey
            || model.keychainDenied || model.promptsMissing
    }

    /// With the pill off or hidden, notices show briefly as the menu bar title instead.
    private func showNoticeInTitleIfPillHidden() {
        let notice: (id: UUID, message: String, duration: TimeInterval)
        if case .notice(let shown) = model.phase {
            notice = (shown.id, shown.message, shown.duration)
        } else if let shown = model.meeting.notice {
            notice = (shown.id, shown.message, shown.duration)
        } else {
            return
        }
        guard notice.id != titleNoticeID else { return }
        let pillHidden = !settings.pillEnabled || (settings.pillHiddenUntil.map { $0 > Date() } ?? false)
        guard pillHidden, let button = item?.button else { return }
        titleNoticeID = notice.id
        button.title = " " + MenuText.truncate(notice.message, to: 48)
        titleTask?.cancel()
        titleTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(notice.duration))
            guard !Task.isCancelled else { return }
            self?.item?.button?.title = ""
        }
    }

    // MARK: Menu

    private func rebuild(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(ActionMenuItem("Open \(AppIdentity.name)") { [weak self] in self?.router.open() })
        menu.addItem(.separator())
        menu.addItem(MenuText.info(statusLine()))
        let meeting = model.meeting
        if let live = meeting.live {
            menu.addItem(MenuText.info(MeetingAppMenu.statusLine(elapsed: meeting.meter.elapsed, paused: live.paused)))
        }
        menu.addItem(MenuText.info(quotaLine()))
        for problem in problems() { menu.addItem(problem) }

        if let last = model.lastResultText, !last.isEmpty {
            menu.addItem(.separator())
            let item = ActionMenuItem("Last: \u{201C}\(MenuText.truncate(MenuText.oneLine(last), to: 44))\u{201D}") { [weak self] in
                self?.actions.copyLast()
            }
            item.toolTip = "Click to copy"
            menu.addItem(item)
        }

        menu.addItem(.separator())
        let current = settings
        menu.addItem(chordItem("Paste last", chord: current.pasteLastEnabled ? current.pasteLastChord : nil) { [weak self] in
            self?.actions.pasteLast()
        })
        menu.addItem(chordItem("Copy last", chord: current.copyLastEnabled ? current.copyLastChord : nil) { [weak self] in
            self?.actions.copyLast()
        })
        // Rebuilt as the menu opens, so this count already holds the click that opened it.
        let activity = actions.activityCount()
        let undo = chordItem("Use raw text for last take",
                             chord: current.undoCleanupEnabled ? current.undoCleanupChord : nil) { [weak self] in
            self?.actions.undoCleanup(activityAtOpen: activity)
        }
        undo.isEnabled = model.undoCleanupTakeID != nil
        menu.addItem(undo)
        menu.addItem(ActionMenuItem("Add selection to dictionary") { [weak self] in self?.actions.addSelectionToDictionary() })

        menu.addItem(.separator())
        addNotesItems(to: menu, chord: current.notetaker.activeShortcut)

        menu.addItem(.separator())
        let pages: [(String, HubRoute)] = [("History…", .history(nil)), ("Dictionary…", .dictionary)]
        for (title, route) in pages {
            menu.addItem(ActionMenuItem(title) { [weak self] in self?.router.open(route) })
        }
        if let scratchpad = ScratchpadController.shared {
            let preferences = scratchpad.preferences
            menu.addItem(chordItem("New Scratchpad Note", chord: preferences.newNoteEnabled ? preferences.newNoteChord : nil) {
                scratchpad.newNote()
            })
        }
        let settingsItem = ActionMenuItem("Settings…") { [weak self] in self?.router.open(.settings(nil)) }
        settingsItem.keyEquivalent = ","
        menu.addItem(settingsItem)

        menu.addItem(.separator())
        let paused = current.paused
        let pause = ActionMenuItem("Pause \(AppIdentity.name)") { [weak self] in self?.actions.setPaused(!paused) }
        pause.state = paused ? .on : .off
        menu.addItem(pause)
        let quit = ActionMenuItem("Quit \(AppIdentity.name)") { NSApp.terminate(nil) }
        quit.keyEquivalent = "q"
        menu.addItem(quit)
    }

    /// "Start notes ⌃⌥M", or "Stop notes (12:31)" and "Open notes" while a meeting records (SPEC 14.16).
    private func addNotesItems(to menu: NSMenu, chord: KeyChord?) {
        let meeting = model.meeting
        if meeting.live != nil {
            let stop = chordItem(MeetingAppMenu.stopTitle(elapsed: meeting.meter.elapsed), chord: chord) { [weak self] in
                self?.actions.stopNotes()
            }
            stop.image = NSImage(systemSymbolName: "stop.circle", accessibilityDescription: nil)
            menu.addItem(stop)
            menu.addItem(ActionMenuItem(MeetingAppMenu.openTitle) { [weak self] in self?.actions.openNotes() })
        } else {
            let start = chordItem(MeetingAppMenu.startTitle, chord: chord) { [weak self] in self?.actions.startNotes() }
            start.image = NSImage(systemSymbolName: "person.2.wave.2", accessibilityDescription: nil)
            start.isEnabled = meeting.available != false
            menu.addItem(start)
        }
    }

    private func chordItem(_ title: String, chord: KeyChord?, handler: @escaping @MainActor () -> Void) -> NSMenuItem {
        let item = ActionMenuItem(title, handler: handler)
        if let chord, let key = chord.menuKeyEquivalent {
            item.keyEquivalent = key
            item.keyEquivalentModifierMask = chord.modifiers.eventFlags
        }
        return item
    }

    func statusLine() -> String {
        let key = settings.triggerSide.keyName
        if settings.paused { return "Paused" }
        switch model.hotkeyStatus {
        case .needsAccessibility: return "Hotkey off: needs Accessibility"
        case .needsInputMonitoring: return "Hotkey off: needs Input Monitoring"
        case .failed: return "Hotkey unavailable"
        case .running: break
        }
        switch model.phase {
        case .idle, .armed, .notice: return "Ready: hold \(key) to dictate"
        case .listening(let mode): return mode == .command ? "Listening for a command" : "Listening"
        case .locked: return "Hands-free: press \(key) to stop"
        case .transcribing: return "Transcribing"
        case .cleaning: return "Cleaning"
        case .inserting: return "Inserting"
        }
    }

    /// Takes and words on the local day (SPEC 9.10), then Groq's usage on its own UTC day.
    func quotaLine() -> String {
        let quota = model.quota
        let limits = settings.limits
        let today = model.today
        let takes = today.shownTakes == 1 ? "1 take" : "\(today.shownTakes.formatted()) takes"
        let words = today.words == 1 ? "1 word" : "\(today.words.formatted()) words"
        let turbo = quota.requestBudgets[WhisperModel.turbo.rawValue]?.remaining ?? limits.whisperRequestsPerDay
        let v3 = quota.requestBudgets[WhisperModel.v3.rawValue]?.remaining ?? limits.whisperRequestsPerDay
        let cleanup = quota.requestBudgets[GroqEndpoint.cleanupModel]?.remaining ?? limits.chatRequestsPerDay
        var line = "Today: \(takes), \(words). Groq requests left: Turbo \(turbo), v3 \(v3), cleanup \(cleanup)"
        if quota.leanMode { line += ". Lean mode" }
        return line
    }

    private func problems() -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        func add(_ title: String, fix: (@MainActor () -> Void)?) {
            if let fix {
                items.append(ActionMenuItem(title, symbol: "exclamationmark.triangle", handler: fix))
            } else {
                let item = MenuText.info(title)
                item.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
                items.append(item)
            }
        }
        let openPermissions: @MainActor () -> Void = { [weak self] in self?.router.open(.settings(.permissions)) }
        switch model.hotkeyStatus {
        case .running: break
        case .needsAccessibility: add("Grant Accessibility to turn the hotkey on", fix: openPermissions)
        case .needsInputMonitoring: add("Grant Input Monitoring to turn the hotkey on", fix: openPermissions)
        case .failed(let reason): add("Hotkey failed: \(MenuText.truncate(reason, to: 60))", fix: openPermissions)
        }
        if model.hotkeyStatus != .needsAccessibility, !Permissions.accessibilityTrusted(prompt: false) {
            add("Accessibility not granted: text is copied, not pasted", fix: openPermissions)
        }
        if Permissions.microphoneStatus != .authorized {
            add("Microphone access needed", fix: openPermissions)
        }
        if !model.hasGroqKey {
            add("Add your Groq key in Settings", fix: { [weak self] in self?.router.open(.settings(.models)) })
        } else if model.keychainDenied {
            add("Keychain access denied: save the Groq key again in Settings",
                fix: { [weak self] in self?.router.open(.settings(.models)) })
        }
        if model.promptsMissing { add("Cleanup prompts missing: reinstall the app", fix: nil) }
        if let holder = model.secureInputHolder {
            add("Secure input on in \(holder): the hotkey may not work", fix: nil)
        }
        let now = Date()
        for (modelID, until) in model.quota.cooldowns.sorted(by: { $0.key < $1.key }) where until > now {
            add("\(MenuText.shortModelName(modelID)) rate limited until \(until.formatted(date: .omitted, time: .shortened))",
                fix: nil)
        }
        return items
    }
}

/// Yapnip's cat raises its ears and shows a waveform while listening.
/// scripts/make-icons.sh renders both template images from Assets/Brand.
/// Each loads its @1x (pixel-fitted) and @2x representations together.
@MainActor
private enum MenuBarIcon {
    static let idle = load("MenuBarIcon")
    static let listening = load("MenuBarIconListening")

    private static func load(_ name: String) -> NSImage? {
        guard let image = Bundle.module.image(forResource: name) else { return nil }
        image.isTemplate = true
        image.accessibilityDescription = AppIdentity.name
        return image
    }

    /// The glyph with a dot at its top right while notes are taken (SPEC 14.16): red while recording, grey while
    /// paused. Drawn at display time in the menu bar's own text colour, since a template image cannot hold the red.
    static func withMeetingDot(_ glyph: NSImage, paused: Bool) -> NSImage {
        let size = glyph.size
        let image = NSImage(size: size, flipped: false) { rect in
            glyph.draw(in: rect)
            NSColor.labelColor.set()
            rect.fill(using: .sourceAtop)
            let diameter = (min(rect.width, rect.height) * 0.38).rounded()
            let dot = NSRect(x: rect.maxX - diameter, y: rect.maxY - diameter, width: diameter, height: diameter)
            NSGraphicsContext.current?.compositingOperation = .clear
            NSBezierPath(ovalIn: dot.insetBy(dx: -1.5, dy: -1.5)).fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            (paused ? NSColor.secondaryLabelColor : NSColor.systemRed).setFill()
            NSBezierPath(ovalIn: dot).fill()
            return true
        }
        image.cacheMode = .never
        image.isTemplate = false
        image.accessibilityDescription = paused ? "\(AppIdentity.name), notes paused" : "\(AppIdentity.name), taking notes"
        return image
    }
}

/// An NSMenuItem that runs a closure, so menus need no Objective-C target objects.
final class ActionMenuItem: NSMenuItem {
    private let handler: @MainActor () -> Void

    init(_ title: String, symbol: String? = nil, handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
        if let symbol { image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
    }

    required init(coder: NSCoder) {
        handler = {}
        super.init(coder: coder)
    }

    @MainActor @objc private func fire() { handler() }
}

enum MenuText {
    static func info(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    static func truncate(_ text: String, to limit: Int) -> String {
        text.count <= limit ? text : String(text.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).joined(separator: " ")
    }

    /// 61,234 becomes "61K"; values under 1,000 stay exact.
    static func thousands(_ value: Int) -> String {
        value < 1_000 ? "\(value)" : "\(Int((Double(value) / 1_000).rounded()).formatted())K"
    }

    static func shortModelName(_ id: String) -> String {
        switch id {
        case WhisperModel.turbo.rawValue: "Whisper turbo"
        case WhisperModel.v3.rawValue: "Whisper v3"
        default: id.split(separator: "/").last.map(String.init) ?? id
        }
    }
}

extension TriggerSide {
    var keyName: String {
        switch self {
        case .right: "Right Option"
        case .left: "Left Option"
        case .either: "Option"
        }
    }
}

extension ModifierSet {
    var eventFlags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if contains(.shift) { flags.insert(.shift) }
        if contains(.control) { flags.insert(.control) }
        if contains(.option) { flags.insert(.option) }
        if contains(.command) { flags.insert(.command) }
        return flags
    }

    /// In the order macOS menus use: Control, Option, Shift, Command.
    var symbols: String {
        (contains(.control) ? "⌃" : "") + (contains(.option) ? "⌥" : "") + (contains(.shift) ? "⇧" : "")
            + (contains(.command) ? "⌘" : "")
    }
}

extension KeyChord {
    /// For example "⌃⌥V". Key names follow the US layout, since chords match physical keys.
    var displayString: String { modifiers.symbols + (Self.keyNames[keyCode] ?? "Key \(keyCode)") }

    var menuKeyEquivalent: String? {
        guard let name = Self.keyNames[keyCode], name.count == 1 else { return nil }
        return name.lowercased()
    }

    static let keyNames: [UInt16: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V", 11: "B", 12: "Q", 13: "W",
        14: "E", 15: "R", 16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9",
        26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 36: "Return",
        37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".",
        48: "Tab", 49: "Space", 50: "`", 51: "Delete", 53: "Esc", 96: "F5", 97: "F6", 98: "F7", 99: "F3",
        100: "F8", 101: "F9", 103: "F11", 109: "F10", 111: "F12", 118: "F4", 120: "F2", 122: "F1",
        123: "←", 124: "→", 125: "↓", 126: "↑",
    ]
}
