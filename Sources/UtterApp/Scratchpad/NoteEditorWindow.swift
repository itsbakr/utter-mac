import AppKit
import Observation
import SwiftUI
import UtterCore
import UtterUI

/// One open note: its text and title as edited, autosave, and the Polish review. Typing saves 0.6 s after the
/// last change; closing the window and quitting save at once.
@MainActor
@Observable
final class NoteEditorSession {
    let id: UUID
    let created: Date
    private(set) var source: ScratchNote.Source
    var text: String {
        didSet { if text != oldValue { edited() } }
    }
    var title: String {
        didSet { if title != oldValue { edited() } }
    }
    private(set) var save: NoteSaveState = .saved
    private(set) var polish: NotePolishState = .idle
    private(set) var message: String?

    @ObservationIgnored private weak var controller: ScratchpadController?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var polishTask: Task<Void, Never>?
    @ObservationIgnored private var messageTask: Task<Void, Never>?

    static let saveDelay: Duration = .milliseconds(600)

    init(note: ScratchNote, controller: ScratchpadController) {
        id = note.id
        created = note.createdAt
        source = note.source
        text = note.body
        title = note.customTitle ?? ""
        self.controller = controller
    }

    var words: Int { ScratchpadText.words(text) }

    /// The title for the window menu: the title, else the first line, else "New note".
    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? ScratchNote.derivedTitle(from: text) ?? ScratchNote.untitled : trimmed
    }

    private func edited() {
        switch polish {
        case .unchanged, .failed: polish = .idle
        default: break
        }
        save = .saving
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: Self.saveDelay)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// Writes the note now if anything is waiting.
    func flush() {
        saveTask?.cancel()
        saveTask = nil
        guard save != .saved, let controller else { return }
        save = controller.save(id, body: text, title: title.trimmingCharacters(in: .whitespaces))
    }

    func close() {
        flush()
        polishTask?.cancel()
        messageTask?.cancel()
    }

    // MARK: Actions

    /// Dictation pasted into the empty note (SPEC 9.13).
    func filledByDictation() {
        guard source != .dictated else { return }
        source = .dictated
        controller?.markDictated(id)
    }

    func copy() {
        controller?.copyText(text)
        show("Copied the note")
    }

    func insert() {
        flush()
        controller?.insert(text, from: id)
    }

    /// One polish at a time. When the note changes while the call is out, the answer is set aside, so Keep never
    /// drops words written in the meantime.
    func runPolish() {
        guard polish != .running, !polish.isReviewing, let controller else { return }
        flush()
        let snapshot = text
        polish = .running
        polishTask = Task { [weak self] in
            let state = await controller.polish(snapshot)
            guard let self, !Task.isCancelled else { return }
            if case .review = state, self.text != snapshot {
                self.polish = .failed("The note changed while Polish ran, so the result was set aside. Polish again.")
            } else {
                self.polish = state
            }
        }
    }

    /// Replaces the note with the polished text as one edit, which Undo reverts.
    func keep() {
        guard case .review(let review) = polish else { return }
        polish = .idle
        text = review.polished
        flush()
        controller?.markPolished(id)
    }

    func discard() {
        guard polish.isReviewing else { return }
        polish = .idle
    }

    private func show(_ text: String) {
        message = text
        messageTask?.cancel()
        messageTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            self?.message = nil
        }
    }
}

/// A note's window (DESIGN 4, 8.18): 720 x 520 by default and 520 x 380 at least, the toolbar bridged into a
/// unified window toolbar, the note title in the Window menu. It keeps the Dock icon while open, like the Hub,
/// so the note behaves like any app window: dictation, Cmd-Tab and the Edit menu all work.
@MainActor
final class NoteEditorWindowController: NSObject, NSWindowDelegate {
    static let frameKey = "scratchpad.editorFrame"

    let session: NoteEditorSession
    private unowned let controller: ScratchpadController
    private var window: NSWindow?
    private var discardIfEmpty = true

    private var dockHolder: String { "note-\(session.id.uuidString)" }

    init(session: NoteEditorSession, controller: ScratchpadController) {
        self.session = session
        self.controller = controller
        super.init()
    }

    func show() {
        let window = window ?? makeWindow()
        self.window = window
        DockPresence.shared.show(dockHolder)
        if window.isMiniaturized { window.deminiaturize(nil) }
        // From an accessory app, activating in the same turn as the policy change can leave the menu bar on the
        // previous app: activate on the next turn, then order the window front.
        DispatchQueue.main.async {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        }
    }

    /// Closes the window but keeps the note even when empty (it is being deleted with Undo).
    func closeWithoutDiscarding() {
        discardIfEmpty = false
        window?.close()
    }

    private func makeWindow() -> NSWindow {
        let hosting = NSHostingController(rootView: NoteEditorRoot(session: session, controller: controller))
        hosting.sizingOptions = []
        hosting.sceneBridgingOptions = [.title, .toolbars]
        let size = NoteEditorView<EmptyView>.defaultSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.contentViewController = hosting
        window.title = session.displayTitle
        window.titleVisibility = .hidden
        window.toolbarStyle = .unified
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.setContentSize(size)
        window.contentMinSize = NoteEditorView<EmptyView>.minimumSize
        place(window)
        return window
    }

    /// The first note opens where the last one closed; more notes cascade from the front one.
    private func place(_ window: NSWindow) {
        let front = NSApp.windows.first { $0 !== window && $0.isVisible && $0.delegate is NoteEditorWindowController }
        if let front {
            let origin = NSPoint(x: front.frame.minX, y: front.frame.maxY)
            window.setFrameTopLeftPoint(window.cascadeTopLeft(from: origin))
        } else if let saved = UserDefaults.standard.string(forKey: Self.frameKey) {
            window.setFrame(NSRectFromString(saved), display: false)
            if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(window.frame) }) { window.center() }
        } else {
            window.center()
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        controller.editorBecameKey(session.id)
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === window else { return }
        UserDefaults.standard.set(NSStringFromRect(closing.frame), forKey: Self.frameKey)
        session.close()
        window = nil
        controller.editorClosed(session.id, discardIfEmpty: discardIfEmpty)
        // Release the SwiftUI tree after AppKit has finished closing the window.
        Task { @MainActor in closing.contentViewController = nil }
        let frontmost = controller.frontmost
        DockPresence.shared.hide(dockHolder) { frontmost.activateLast() }
    }
}

/// Binds a session to the UtterUI note editor, with the AppKit text view as its body.
struct NoteEditorRoot: View {
    @Bindable var session: NoteEditorSession
    let controller: ScratchpadController
    @State private var now = Date()

    var body: some View {
        NoteEditorView(title: $session.title, data: data, actions: actions) {
            NoteTextView(text: $session.text, editable: !session.polish.isReviewing,
                         filledByDictation: { session.filledByDictation() })
        }
        .navigationTitle(session.displayTitle)
        .containerBackground(for: .window) { HubCanvas() }
        .hubTheme()
        .task {
            // "Today at 3:12 PM" turns into "Yesterday" while the window stays open
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                now = Date()
            }
        }
    }

    private var data: NoteEditorData {
        let settings = controller.settings.settings
        let side: String? = switch settings.triggerSide {
        case .right: "right"
        case .left: "left"
        case .either: nil
        }
        let style = StyleResolver.resolve(bundleID: AppIdentity.bundleID, domain: nil, windowTitle: nil,
                                          overrides: settings.styleOverrides)
        return NoteEditorData(titlePlaceholder: ScratchNote.derivedTitle(from: session.text) ?? ScratchNote.untitled,
                              created: session.created, now: now, words: session.words, save: session.save,
                              dictatedStyle: session.source == .dictated ? style.displayName : nil,
                              triggerKey: "⌥", triggerSide: side,
                              target: controller.frontmost.last.map { NoteInsertTarget(name: $0.name, bundleID: $0.bundleID) },
                              polish: session.polish, message: session.message)
    }

    private var actions: NoteEditorActions {
        let session = session
        return NoteEditorActions(copy: { session.copy() }, insert: { session.insert() }, polish: { session.runPolish() },
                                 keep: { session.keep() }, discard: { session.discard() })
    }
}
