import AppKit
import UtterCore
import UtterUI

/// AppKit routes Cmd+C, Cmd+V, Cmd+Z, Cmd+W and Cmd+Q through the main menu's key equivalents; text fields do
/// not handle them on their own. The menus show while the Hub, Onboarding or a note keeps the Dock icon
/// (SPEC 10.5); as an accessory app the shortcuts still work.
@MainActor
enum MainMenu {
    /// Start Notes or Stop Notes (SPEC 14.1), kept current by `refreshNotes`.
    private static var notesItem: NSMenuItem?
    private static var notes: (live: Bool, chord: KeyChord?) = (false, nil)

    static func make() -> NSMenu {
        let main = NSMenu()
        let notes = ActionMenuItem("Start Notes") {
            MeetingCoordinator.shared?.toggle(source: .menu)
        }
        notesItem = notes
        applyNotes()
        main.addItem(submenu(AppIdentity.name, [
            item("About \(AppIdentity.name)", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), ""),
            .separator(),
            ActionMenuItem("Settings…") { WindowRouter.shared?.open(.settings(nil)) }.withKey(","),
            .separator(),
            notes,
            .separator(),
            item("Hide \(AppIdentity.name)", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", modifiers: [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:)), ""),
            .separator(),
            item("Quit \(AppIdentity.name)", #selector(NSApplication.terminate(_:)), "q"),
        ]))
        main.addItem(submenu("Edit", [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "z", modifiers: [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
        ]))
        main.addItem(submenu("View", HubSection.allCases.filter { $0 != .settings }.map { section in
            ActionMenuItem(section.title) { WindowRouter.shared?.open(route(section)) }.withKey(String(section.shortcutKey))
        }))
        let window = submenu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:)), ""),
            .separator(),
            item("Close", #selector(NSWindow.performClose(_:)), "w"),
        ])
        main.addItem(window)
        // AppKit lists the open windows (the Hub, notes, onboarding) at the end of this menu
        NSApp.windowsMenu = window.submenu
        return main
    }

    /// The Notetaker's item follows the meeting and the chord in Settings.
    static func refreshNotes(live: Bool, chord: KeyChord?) {
        notes = (live, chord)
        applyNotes()
    }

    private static func applyNotes() {
        guard let item = notesItem else { return }
        item.title = notes.live ? "Stop Notes" : "Start Notes"
        item.image = NSImage(systemSymbolName: notes.live ? "stop.circle" : "person.2.wave.2",
                             accessibilityDescription: nil)
        if let chord = notes.chord, let key = chord.menuKeyEquivalent {
            item.keyEquivalent = key
            item.keyEquivalentModifierMask = chord.modifiers.eventFlags
        } else {
            item.keyEquivalent = ""
            item.keyEquivalentModifierMask = []
        }
    }

    /// The Hub page of each section, as Command-1 to Command-8 open it.
    private static func route(_ section: HubSection) -> HubRoute {
        switch section {
        case .home: .home
        case .insights: .insights
        case .history: .history(nil)
        case .notetaker: .notetaker(nil)
        case .dictionary: .dictionary
        case .snippets: .snippets
        case .styles: .styles
        case .scratchpad: .scratchpad
        case .settings: .settings(nil)
        }
    }

    private static func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let menu = NSMenu(title: title)
        for item in items { menu.addItem(item) }
        let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        holder.submenu = menu
        return holder
    }

    /// No target: the action goes to the first responder.
    private static func item(_ title: String, _ action: Selector, _ key: String,
                             modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        return item
    }
}

extension NSMenuItem {
    /// Command plus `key`, for menu items made with a closure.
    func withKey(_ key: String) -> NSMenuItem {
        keyEquivalent = key
        keyEquivalentModifierMask = .command
        return self
    }
}
