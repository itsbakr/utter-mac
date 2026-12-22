import SwiftUI
import UtterCore

/// One note in Recents, as plain values.
public struct ScratchpadNoteRow: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    /// The text after the title on one line (`ScratchpadText.preview`).
    public var preview: String
    public var updatedAt: Date
    public var words: Int
    public var pinned: Bool
    /// A polish was kept: the "Polished" tag.
    public var polished: Bool
    /// List items not ticked: the "4 to-dos" tag from two items.
    public var openTodos: Int
    /// The app the note was last inserted into: the "Sent to Slack" tag.
    public var sentTo: String?

    public init(id: UUID, title: String, preview: String, updatedAt: Date, words: Int, pinned: Bool = false,
                polished: Bool = false, openTodos: Int = 0, sentTo: String? = nil) {
        self.id = id
        self.title = title
        self.preview = preview
        self.updatedAt = updatedAt
        self.words = words
        self.pinned = pinned
        self.polished = polished
        self.openTodos = openTodos
        self.sentTo = sentTo
    }

    /// The row of a stored note. `polished` and `sentTo` come from what the app remembers about the note.
    public init(note: ScratchNote, polished: Bool = false, sentTo: String? = nil) {
        self.init(id: note.id, title: note.title,
                  preview: ScratchpadText.preview(body: note.body, hasCustomTitle: note.customTitle != nil),
                  updatedAt: note.updatedAt, words: note.wordCount, pinned: note.pinned, polished: polished,
                  openTodos: ScratchpadText.openTodos(note.body), sentTo: sentTo)
    }
}

/// A short message at the bottom of the page: a deleted note with Undo, a copied note.
public struct ScratchpadToast: Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var message: String
    /// The deleted note that Undo brings back.
    public var undoNoteID: UUID?

    public init(message: String, undoNoteID: UUID? = nil) {
        self.message = message
        self.undoNoteID = undoNoteID
    }
}

/// Everything the Scratchpad page shows, as values.
public struct ScratchpadPageData: Equatable, Sendable {
    public var now: Date
    /// Recents in order (pinned first, then the most recently changed), already filtered by `query`.
    public var notes: [ScratchpadNoteRow]
    /// All notes, whatever the search.
    public var totalNotes: Int
    public var query: String
    /// The note open in the front editor window.
    public var selectedID: UUID?
    public var lastNoteID: UUID?
    /// "Add to resting bar": the resting bar shows a New note button.
    public var inRestingBar: Bool
    /// "Show the Yapnip bar when idle" (Settings > General): the bar itself is on.
    public var restingBarShown: Bool
    /// The anywhere shortcut for a new note as keycaps (["⌃", "⌥", "N"]); nil when it is off.
    public var shortcutKeys: [String]?
    /// Waiting for the new keys after "Change".
    public var recordingShortcut: Bool
    /// Why the shortcut does not work: taken by another app, or the keys were refused.
    public var shortcutProblem: String?
    public var toast: ScratchpadToast?

    public init(now: Date, notes: [ScratchpadNoteRow], totalNotes: Int? = nil, query: String = "", selectedID: UUID? = nil,
                lastNoteID: UUID? = nil, inRestingBar: Bool = false, restingBarShown: Bool = true,
                shortcutKeys: [String]? = ["⌃", "⌥", "N"], recordingShortcut: Bool = false, shortcutProblem: String? = nil,
                toast: ScratchpadToast? = nil) {
        self.now = now
        self.notes = notes
        self.totalNotes = totalNotes ?? notes.count
        self.query = query
        self.selectedID = selectedID
        self.lastNoteID = lastNoteID
        self.inRestingBar = inRestingBar
        self.restingBarShown = restingBarShown
        self.shortcutKeys = shortcutKeys
        self.recordingShortcut = recordingShortcut
        self.shortcutProblem = shortcutProblem
        self.toast = toast
    }
}

/// What the Scratchpad page can ask for. Defaults do nothing, for renders.
public struct ScratchpadActions {
    public var newNote: () -> Void
    public var openLast: () -> Void
    public var open: (UUID) -> Void
    public var setPinned: (UUID, Bool) -> Void
    public var copy: (UUID) -> Void
    public var delete: (UUID) -> Void
    public var undoDelete: (UUID) -> Void
    public var dismissToast: () -> Void
    public var setInRestingBar: (Bool) -> Void
    /// Turns on "Show the Yapnip bar when idle".
    public var showRestingBar: () -> Void
    public var setShortcutEnabled: (Bool) -> Void
    /// Starts or stops listening for new keys.
    public var recordShortcut: (Bool) -> Void

    public init(newNote: @escaping () -> Void = {}, openLast: @escaping () -> Void = {}, open: @escaping (UUID) -> Void = { _ in },
                setPinned: @escaping (UUID, Bool) -> Void = { _, _ in }, copy: @escaping (UUID) -> Void = { _ in },
                delete: @escaping (UUID) -> Void = { _ in }, undoDelete: @escaping (UUID) -> Void = { _ in },
                dismissToast: @escaping () -> Void = {}, setInRestingBar: @escaping (Bool) -> Void = { _ in },
                showRestingBar: @escaping () -> Void = {}, setShortcutEnabled: @escaping (Bool) -> Void = { _ in },
                recordShortcut: @escaping (Bool) -> Void = { _ in }) {
        self.newNote = newNote
        self.openLast = openLast
        self.open = open
        self.setPinned = setPinned
        self.copy = copy
        self.delete = delete
        self.undoDelete = undoDelete
        self.dismissToast = dismissToast
        self.setInRestingBar = setInRestingBar
        self.showRestingBar = showRestingBar
        self.setShortcutEnabled = setShortcutEnabled
        self.recordShortcut = recordShortcut
    }
}

/// Scratchpad (DESIGN 10.10), after Wispr Flow's "For quick thoughts you want to come back to": the Library hero
/// with Start new note and Open last note, Recents with search and pinning, and a side column with the resting
/// bar switch and what Polish does. The page fills the window and Recents scrolls inside its card.
public struct ScratchpadPage: View {
    let data: ScratchpadPageData
    let actions: ScratchpadActions
    let search: HubPageSearch?

    public init(data: ScratchpadPageData, actions: ScratchpadActions = ScratchpadActions(), search: HubPageSearch? = nil) {
        self.data = data
        self.actions = actions
        self.search = search
    }

    public var body: some View {
        ScratchpadLayout(data: data, actions: actions)
            .overlay(alignment: .bottom) {
                if let toast = data.toast {
                    ScratchpadToastView(toast: toast, actions: actions)
                        .padding(.bottom, 14)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .id(toast.id)
                }
            }
            .animation(.easeOut(duration: 0.25), value: data.toast?.id)
            .hubPage("Scratchpad", subtitle: ScratchpadText.subtitle(notes: data.totalNotes), search: search,
                     scrolls: false)
    }
}

/// Hero 196 high, then Recents beside a 292 side column: On the resting bar (200 high), then Polish (DESIGN 4).
private struct ScratchpadLayout: View {
    @Environment(\.hubViewport) private var viewport
    let data: ScratchpadPageData
    let actions: ScratchpadActions

    static let heroHeight: CGFloat = 196
    static let sideWidth: CGFloat = 292
    static let restingHeight: CGFloat = 200

    var body: some View {
        VStack(spacing: HubSpace.cardGap) {
            // The hint shows only keys that work
            ScratchpadHero(shortcutKeys: data.shortcutProblem == nil ? data.shortcutKeys : nil,
                           canOpenLast: data.lastNoteID != nil,
                           narrow: viewport.isNarrow, actions: actions)
                .frame(height: Self.heroHeight)
            HStack(alignment: .top, spacing: HubSpace.cardGap) {
                ScratchpadRecentsCard(data: data, actions: actions)
                VStack(spacing: HubSpace.cardGap) {
                    ScratchpadRestingBarCard(data: data, actions: actions)
                        .frame(height: Self.restingHeight)
                    ScratchpadPolishCard()
                }
                .frame(width: Self.sideWidth)
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: max(viewport.height, 540), alignment: .top)
    }
}

/// The toast at the bottom of the page: "Deleted “Release notes draft”" with Undo, or "Copied the note".
private struct ScratchpadToastView: View {
    @Environment(\.hubPalette) private var p
    let toast: ScratchpadToast
    let actions: ScratchpadActions

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: toast.undoNoteID == nil ? "checkmark.circle.fill" : "trash")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(toast.undoNoteID == nil ? HubPillInk.good : HubPillInk.text2)
                .accessibilityHidden(true)
            Text(toast.message)
                .font(HubFont.calloutMedium)
                .foregroundStyle(HubPillInk.text)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 360, alignment: .leading)
                .fixedSize(horizontal: true, vertical: false)
            if let id = toast.undoNoteID {
                Button("Undo") { actions.undoDelete(id) }
                    .buttonStyle(.plain)
                    .font(HubFont.calloutSemibold)
                    .foregroundStyle(HubPillInk.text)
                    .padding(.horizontal, 10)
                    .frame(height: 22)
                    .background(Capsule().fill(Color.white.opacity(0.14)))
                    .keyboardShortcut("z", modifiers: .command)
            }
            Button { actions.dismissToast() } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(HubPillInk.text2)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
        }
        .padding(.leading, 14)
        .padding(.trailing, 12)
        .frame(height: 36)
        .hubPill()
        .accessibilityElement(children: .contain)
    }
}
