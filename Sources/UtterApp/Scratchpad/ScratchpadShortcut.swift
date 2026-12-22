import AppKit
import Carbon.HIToolbox
import UtterCore

/// A system-wide shortcut through the Carbon hot key API. It needs no permission, works while the event tap is
/// off, and swallows the key, so the app in front never types the letter. macOS refuses chords whose only
/// modifiers are Option or Option-Shift, so new chords need Control or Command, and Command needs Control or
/// Option beside it so Copy, Paste and the system's chords keep working (`ScratchpadShortcuts.problem`).
@MainActor
final class GlobalShortcut {
    enum Failure: Error, Equatable {
        /// Another app registered the same keys.
        case taken
        case refused(OSStatus)
    }

    /// "UTTR".
    private static let signature: OSType = 0x5554_5452
    private static var handler: EventHandlerRef?
    private static var actions: [UInt32: () -> Void] = [:]
    private static var nextID: UInt32 = 1

    private let id: UInt32
    private var ref: EventHotKeyRef?
    var action: () -> Void = {}

    init() {
        id = Self.nextID
        Self.nextID += 1
    }

    /// Registers `chord` in place of the previous one.
    func register(_ chord: KeyChord) -> Result<Void, Failure> {
        unregister()
        Self.installHandler()
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: id)
        var newRef: EventHotKeyRef?
        // Exclusive, so keys another app already registered are reported as taken instead of firing in both
        // apps or never reaching Yapnip
        let status = RegisterEventHotKey(UInt32(chord.keyCode), Self.carbonModifiers(chord.modifiers), hotKeyID,
                                         GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &newRef)
        guard status == noErr, let newRef else {
            return .failure(status == OSStatus(eventHotKeyExistsErr) ? .taken : .refused(status))
        }
        ref = newRef
        let action = action
        Self.actions[id] = action
        return .success(())
    }

    func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
        Self.actions[id] = nil
    }

    var isRegistered: Bool { ref != nil }

    static func carbonModifiers(_ modifiers: ModifierSet) -> UInt32 {
        var out: UInt32 = 0
        if modifiers.contains(.command) { out |= UInt32(cmdKey) }
        if modifiers.contains(.option) { out |= UInt32(optionKey) }
        if modifiers.contains(.control) { out |= UInt32(controlKey) }
        if modifiers.contains(.shift) { out |= UInt32(shiftKey) }
        return out
    }

    /// One handler for every shortcut; Carbon calls it on the main thread, and the action runs on the next turn.
    private static func installHandler() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            guard status == noErr, hotKeyID.signature == GlobalShortcut.signature else {
                return OSStatus(eventNotHandledErr)
            }
            let id = hotKeyID.id
            DispatchQueue.main.async {
                MainActor.assumeIsolated { GlobalShortcut.actions[id]?() }
            }
            return noErr
        }, 1, &spec, nil, &handler)
    }
}

/// Listens for the next key press with modifiers while the Hub is in front ("Change" on the Scratchpad page).
/// Escape alone cancels, and so does another window or app coming to the front. The press is swallowed, so it
/// never reaches the page.
@MainActor
final class ScratchpadChordRecorder {
    private var monitor: Any?
    private var resignObserver: NSObjectProtocol?

    var isRecording: Bool { monitor != nil }

    /// `done` gets the chord, or nil when cancelled.
    func start(_ done: @escaping @MainActor (KeyChord?) -> Void) {
        stop()
        let window = NSApp.keyWindow
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak window] event in
            guard ScratchpadShortcuts.recorderTakes(event, in: window) else { return event }
            let modifiers = KeyCodes.modifiers(event.modifierFlags)
            if event.keyCode == UInt16(kVK_Escape), modifiers.isEmpty {
                self?.stop()
                done(nil)
                return nil
            }
            guard !event.isARepeat else { return nil }
            self?.stop()
            done(KeyChord(keyCode: event.keyCode, modifiers: modifiers))
            return nil
        }
        // Keys typed in a note or another app go there, and Yapnip's chords come back
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification,
                                                                object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isRecording else { return }
                self.stop()
                done(nil)
            }
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
    }
}

/// Keycaps and checks for the new note chord.
enum ScratchpadShortcuts {
    /// ["⌃", "⌥", "N"]: one cap per key, modifiers in the macOS order.
    static func keys(_ chord: KeyChord) -> [String] {
        var keys: [String] = []
        if chord.modifiers.contains(.control) { keys.append("⌃") }
        if chord.modifiers.contains(.option) { keys.append("⌥") }
        if chord.modifiers.contains(.shift) { keys.append("⇧") }
        if chord.modifiers.contains(.command) { keys.append("⌘") }
        keys.append(keyGlyph(chord.keyCode))
        return keys
    }

    static func glyphs(_ chord: KeyChord) -> String { keys(chord).joined() }

    private static func keyGlyph(_ keyCode: UInt16) -> String {
        switch KeyCodes.keyName(keyCode) {
        case "Return": "↩"
        case "Tab": "⇥"
        case "Delete": "⌫"
        case "Forward Delete": "⌦"
        case "Esc": "⎋"
        case "Left": "←"
        case "Right": "→"
        case "Down": "↓"
        case "Up": "↑"
        case let name: name
        }
    }

    /// Why `chord` cannot be the new note shortcut, or nil when it can.
    static func problem(_ chord: KeyChord, settings: Settings) -> String? {
        guard chord.modifiers.contains(.control) || chord.modifiers.contains(.command) else {
            return "Use Control or Command with the key, so typing never opens a note."
        }
        if let taken = systemProblem(chord) { return taken }
        if settings.pasteLastEnabled, chord == settings.pasteLastChord {
            return "\(glyphs(chord)) already pastes the last take."
        }
        if settings.copyLastEnabled, chord == settings.copyLastChord {
            return "\(glyphs(chord)) already copies the last take."
        }
        if settings.undoCleanupEnabled, chord == settings.undoCleanupChord {
            return "\(glyphs(chord)) already puts back the raw text of the last take."
        }
        if settings.notetaker.shortcutEnabled, chord == settings.notetaker.shortcut {
            return "\(glyphs(chord)) already starts and stops notes."
        }
        return nil
    }

    /// A key press a chord recorder takes: typed in the window the recording started in, and not one of Yapnip's
    /// own synthetic keys (a dictation's Cmd+V). Every other press goes on to its window.
    static func recorderTakes(_ event: NSEvent, in window: NSWindow?) -> Bool {
        if let window, event.window !== window { return false }
        return event.cgEvent?.getIntegerValueField(.eventSourceUserData) != AppIdentity.syntheticEventTag
    }

    /// Why an anywhere chord would take keys away from the app in front or from macOS, or nil. A chord
    /// registered with Carbon or matched by the event tap is swallowed in every app.
    static func systemProblem(_ chord: KeyChord) -> String? {
        if chord.isAppCommand {
            return "Command alone or with Shift belongs to the app in front (Copy, Paste, Quit). Add Control or Option."
        }
        if KeyChord.systemReserved.contains(chord) { return "macOS already uses \(glyphs(chord)). Pick other keys." }
        return nil
    }
}
