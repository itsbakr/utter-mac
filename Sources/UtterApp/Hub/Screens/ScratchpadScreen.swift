import SwiftUI
import UtterCore
import UtterUI

/// Scratchpad: binds the app's `ScratchpadController` (notes, editor windows, the shortcut, the resting bar) to
/// the Scratchpad page. Recents come from the store in memory and the toolbar search; the page redraws after
/// every saved change, and the sidebar badge follows the note count.
struct ScratchpadScreen: View {
    let context: HubContext

    var body: some View {
        if let controller = ScratchpadController.shared {
            ScratchpadBoundScreen(context: context, controller: controller)
        } else {
            ScratchpadReadOnlyScreen(context: context)
        }
    }
}

private struct ScratchpadBoundScreen: View {
    let context: HubContext
    let controller: ScratchpadController
    @State private var toast: ScratchpadToast?
    @State private var now = Date()

    var body: some View {
        ScratchpadPage(data: data, actions: actions,
                       search: HubPageSearch(text: context.hub.searchText(for: .scratchpad), prompt: "Search notes"))
            .task {
                // Row times ("Today, 3:12 PM") move on while the page is open
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(60))
                    now = Date()
                }
            }
            .task(id: toast?.id) {
                guard let toast else { return }
                // Undo lasts as long as the store keeps the deleted note
                try? await Task.sleep(for: .seconds(toast.undoNoteID == nil ? 3 : ScratchpadStore.defaultUndoWindow))
                guard !Task.isCancelled, self.toast?.id == toast.id else { return }
                self.toast = nil
            }
            .onChange(of: controller.noteCount) { context.hub.refresh() }
            .onDisappear {
                if controller.shortcutStatus == .recording { controller.recordShortcut(false) }
            }
    }

    private var data: ScratchpadPageData {
        _ = controller.revision
        let query = context.hub.searchTexts[.scratchpad] ?? ""
        let store = controller.store
        let notes = query.isEmpty ? store.recents(limit: 500) : store.search(query, limit: 500)
        let rows = notes.map { note in
            let mark = controller.marks[note.id]
            return ScratchpadNoteRow(note: note, polished: mark?.polishedAt != nil, sentTo: mark?.sentTo)
        }
        let preferences = controller.preferences
        var problem = controller.shortcutRejection
        if case .failed(let reason) = controller.shortcutStatus { problem = reason }
        return ScratchpadPageData(now: now, notes: rows, totalNotes: store.notes.count, query: query,
                                  selectedID: controller.frontNoteID, lastNoteID: controller.lastNoteID,
                                  inRestingBar: preferences.inRestingBar,
                                  restingBarShown: context.settings.settings.pillRestingVisible,
                                  shortcutKeys: preferences.newNoteEnabled ? ScratchpadShortcuts.keys(preferences.newNoteChord) : nil,
                                  recordingShortcut: controller.shortcutStatus == .recording,
                                  shortcutProblem: problem, toast: toast)
    }

    private var actions: ScratchpadActions {
        let controller = controller
        let settings = context.settings
        return ScratchpadActions(
            newNote: { controller.newNote() },
            openLast: { controller.openLast() },
            open: { controller.open($0) },
            setPinned: { controller.setPinned($0, $1) },
            copy: { id in
                controller.copy(id)
                let title = controller.store.note(id: id)?.title ?? ScratchNote.untitled
                toast = ScratchpadToast(message: "Copied \u{201C}\(title)\u{201D}")
            },
            delete: { id in
                guard let note = controller.delete(id) else { return }
                toast = ScratchpadToast(message: "Deleted \u{201C}\(note.title)\u{201D}", undoNoteID: id)
            },
            undoDelete: { id in
                toast = nil
                if !controller.undoDelete(id) {
                    toast = ScratchpadToast(message: "Too late to undo: the note is gone")
                }
            },
            dismissToast: { toast = nil },
            setInRestingBar: { controller.setInRestingBar($0) },
            showRestingBar: { settings.settings.pillRestingVisible = true },
            setShortcutEnabled: { controller.setShortcutEnabled($0) },
            recordShortcut: { controller.recordShortcut($0) })
    }
}

/// Without the app's controller (never in a normal launch) the notes are listed but nothing opens.
private struct ScratchpadReadOnlyScreen: View {
    let context: HubContext
    @State private var notes: [ScratchNote] = []

    var body: some View {
        ScratchpadPage(data: ScratchpadPageData(now: Date(), notes: notes.map { ScratchpadNoteRow(note: $0) },
                                                shortcutKeys: nil))
            .task(id: context.hub.refreshToken) {
                let store = context.scratchpad
                notes = await Task.detached { store.load() }.value
            }
    }
}
