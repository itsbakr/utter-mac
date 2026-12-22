import AppKit
import Observation
import UtterCore
import UtterUI

/// The Scratchpad in the app (SPEC 9.13, DESIGN 10.10, 10.11): one store of notes, one editor window per open note,
/// Polish through the cleanup model, Insert into the last app, the anywhere shortcut for a new note and the
/// "Add to resting bar" switch. The Hub's Scratchpad screen, the resting bar and the menus reach it through
/// `shared`; the coordinator owns it.
@MainActor
@Observable
final class ScratchpadController {
    /// The app has one Scratchpad. Set by `init`, cleared when the owner releases it.
    private(set) static weak var shared: ScratchpadController?

    enum ShortcutStatus: Equatable {
        case off
        case active
        /// Waiting for new keys ("Change" on the Scratchpad page).
        case recording
        /// The keys could not be registered; the sentence says why.
        case failed(String)
    }

    @ObservationIgnored let store: ScratchpadStore
    @ObservationIgnored let settings: SettingsStore
    @ObservationIgnored let frontmost: FrontmostAppTracker
    @ObservationIgnored let model: AppModel
    @ObservationIgnored private let lexicon: LexiconStore
    @ObservationIgnored private let cleaner: any CleanupService
    @ObservationIgnored private let quota: QuotaTracker
    @ObservationIgnored private let inserter: PasteInserter
    @ObservationIgnored private let notify: (Notice) -> Void
    @ObservationIgnored private let defaults: ScratchpadDefaults

    /// Bumped after every change written to the store, so the Hub's page redraws from it.
    private(set) var revision = 0
    /// Notes in the store; the Hub's sidebar badge follows it.
    private(set) var noteCount = 0
    private(set) var preferences: ScratchpadPreferences
    private(set) var marks: [UUID: ScratchpadMark]
    private(set) var shortcutStatus: ShortcutStatus = .off
    /// Keys refused by the last "Change", in one sentence; cleared by the next one.
    private(set) var shortcutRejection: String?
    /// The note of the editor window in front.
    private(set) var frontNoteID: UUID?
    /// Turns the event tap's paste last, copy last and undo cleanup chords off (true) and back on; set by the
    /// coordinator.
    @ObservationIgnored var pauseTapChords: (Bool) -> Void = { _ in }

    @ObservationIgnored private var editors: [UUID: NoteEditorWindowController] = [:]
    @ObservationIgnored private let shortcut = GlobalShortcut()
    @ObservationIgnored private let recorder = ScratchpadChordRecorder()
    @ObservationIgnored private var prompt: String?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var chordsPaused = false

    init(store: ScratchpadStore, settings: SettingsStore, lexicon: LexiconStore, frontmost: FrontmostAppTracker,
         model: AppModel, cleaner: any CleanupService, quota: QuotaTracker, inserter: PasteInserter,
         notify: @escaping (Notice) -> Void, defaults: UserDefaults = .standard) {
        self.store = store
        self.settings = settings
        self.lexicon = lexicon
        self.frontmost = frontmost
        self.model = model
        self.cleaner = cleaner
        self.quota = quota
        self.inserter = inserter
        self.notify = notify
        self.defaults = ScratchpadDefaults(defaults: defaults)
        preferences = self.defaults.preferences()
        marks = self.defaults.marks()
        Self.shared = self
    }

    /// Reads the notes, forgets marks of notes that are gone, registers the shortcut, and saves open notes at quit.
    func start() {
        let notes = store.load()
        noteCount = notes.count
        let ids = Set(notes.map(\.id))
        if marks.keys.contains(where: { !ids.contains($0) }) {
            marks = marks.filter { ids.contains($0.key) }
            defaults.save(marks)
        }
        shortcut.action = { [weak self] in self?.newNote() }
        applyShortcut()
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveOpenNotes() }
        })
    }

    // MARK: Notes

    /// "Start new note": an empty note in its own window, ready to dictate into. It is discarded if it is closed
    /// empty.
    func newNote() {
        do {
            let note = try store.create()
            changed(countChanged: true)
            open(note.id)
        } catch {
            notify(Notice(kind: .commandFailed, message: "Could not create a note on disk"))
        }
    }

    /// Brings the note's window to the front, opening it if needed.
    func open(_ id: UUID) {
        if let editor = editors[id] {
            editor.show()
            return
        }
        guard let note = store.note(id: id) else { return }
        let editor = NoteEditorWindowController(session: NoteEditorSession(note: note, controller: self), controller: self)
        editors[id] = editor
        editor.show()
    }

    /// The most recently changed note, pinned or not.
    var lastNoteID: UUID? { store.notes.max { $0.updatedAt < $1.updatedAt }?.id }

    func openLast() {
        if let id = lastNoteID { open(id) } else { newNote() }
    }

    func setPinned(_ id: UUID, _ pinned: Bool) {
        if (try? store.setPinned(id, pinned)) != nil { changed() }
    }

    /// Closes the note's window (saving it), then moves the note to the trash; `undoDelete` brings it back for
    /// 10 seconds. Returns the deleted note.
    @discardableResult
    func delete(_ id: UUID) -> ScratchNote? {
        editors[id]?.closeWithoutDiscarding()
        guard let note = try? store.delete(id) else { return nil }
        changed(countChanged: true)
        return note
    }

    @discardableResult
    func undoDelete(_ id: UUID) -> Bool {
        guard (try? store.undoDelete(id)) != nil else { return false }
        changed(countChanged: true)
        return true
    }

    /// "Delete history and notes" (Settings > Privacy): closes every note window and removes every note, the
    /// trash and what Yapnip remembered about them, for good.
    func deleteAll() throws {
        for editor in editors.values { editor.closeWithoutDiscarding() }
        try store.deleteAll()
        marks = [:]
        defaults.save(marks)
        changed(countChanged: true)
    }

    /// The whole note on the clipboard, after any paste still restoring the user's clipboard.
    func copy(_ id: UUID) {
        let text = editors[id]?.session.text ?? store.note(id: id)?.body ?? ""
        copyText(text)
    }

    func copyText(_ text: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let inserter = inserter
        Task { await inserter.copy(text) }
    }

    // MARK: Editor services

    /// Writes the body and title; returns the save state for the editor's meta line.
    func save(_ id: UUID, body: String, title: String) -> NoteSaveState {
        do {
            let before = store.note(id: id)
            _ = try store.update(id, body: body)
            _ = try store.setTitle(id, title.isEmpty ? nil : title)
            if store.note(id: id) != before { changed() }
            return .saved
        } catch {
            return .failed("the note file could not be written")
        }
    }

    /// Dictation filled the empty note: it is a dictated note from now on (SPEC 9.13).
    func markDictated(_ id: UUID) {
        if (try? store.markDictated(id)) != nil { changed() }
    }

    func editorBecameKey(_ id: UUID) {
        frontNoteID = id
    }

    /// A closed window saves its note first; a note that was never written in goes away with it.
    func editorClosed(_ id: UUID, discardIfEmpty: Bool) {
        editors[id] = nil
        if frontNoteID == id { frontNoteID = nil }
        if discardIfEmpty, store.discardIfEmpty(id) { changed(countChanged: true) }
    }

    private func saveOpenNotes() {
        for editor in editors.values { editor.session.flush() }
    }

    /// One cleanup call with the polish prompt (SPEC 9.13). The answer comes back as a review; nothing is saved.
    func polish(_ text: String) async -> NotePolishState {
        if prompt == nil { prompt = try? ScratchpadPolish.loadPrompt() }
        let started = ContinuousClock.now
        let outcome = await ScratchpadPolish.run(text, cleaner: cleaner, quota: quota, prompt: prompt ?? "",
                                                 lexicon: lexicon.snapshot, model: settings.settings.cleanupModel)
        let elapsed = started.duration(to: .now)
        let quota = quota
        Task { [weak self] in
            let summary = await quota.summary()
            self?.model.quota = summary
        }
        switch outcome {
        case .success(let result):
            guard !result.isUnchanged, result.segments.contains(where: { $0.kind != .same }) else { return .unchanged }
            let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
            return .review(NotePolishReview(original: result.original, polished: result.polished,
                                            segments: result.segments, counts: result.counts, seconds: seconds,
                                            tokens: result.usage?.totalTokens))
        case .failure(let failure):
            return .failed(Self.message(failure))
        }
    }

    func markPolished(_ id: UUID) {
        var mark = marks[id] ?? ScratchpadMark()
        mark.polishedAt = Date()
        setMark(mark, for: id)
    }

    /// Hands focus back to the last app before Yapnip, then pastes the note at its cursor, as History's Insert does.
    func insert(_ text: String, from id: UUID) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let target = frontmost.last else { return }
        guard frontmost.activateLast() else {
            notify(Notice(kind: .commandFailed, message: "\(target.name) is not open any more"))
            return
        }
        let inserter = inserter
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            var outcome = await inserter.insert(InsertionRequest(text: text))
            if outcome == .failed {
                await inserter.copy(text)
                outcome = .copiedOnly
            }
            self?.inserted(outcome, into: target.name, noteID: id)
        }
    }

    private func inserted(_ outcome: InsertionOutcome, into app: String, noteID: UUID) {
        switch outcome {
        case .pasted, .insertedAX:
            var mark = marks[noteID] ?? ScratchpadMark()
            mark.sentTo = app
            mark.sentAt = Date()
            setMark(mark, for: noteID)
        case .copiedNoField:
            notify(Notice(kind: .noTextField, message: "No text field in \(app), note copied"))
        case .copiedSecureInput:
            notify(Notice(kind: .secureInputCopied, message: "Secure input is on, note copied. Press Cmd+V"))
        case .copiedNoPermission:
            notify(Notice(kind: .needsPermission, message: "\(AppIdentity.name) needs Accessibility, note copied"))
        case .copiedOnly:
            notify(Notice(kind: .copied, message: "Could not paste, note copied"))
        case .pressedReturnOnly, .failed:
            break
        }
    }

    private func setMark(_ mark: ScratchpadMark, for id: UUID) {
        marks[id] = mark
        defaults.save(marks)
        changed()
    }

    private func changed(countChanged: Bool = false) {
        revision &+= 1
        if countChanged { noteCount = store.notes.count }
    }

    /// What the editor says when Polish did not run or its answer was set aside.
    static func message(_ failure: ScratchpadPolish.Failure) -> String {
        switch failure {
        case .empty: return "There is nothing to polish yet."
        case .tooLong: return "Polish works on notes up to 8,000 characters. Split this one first."
        case .promptMissing: return "The polish prompt is missing from this copy of \(AppIdentity.name)."
        case .unavailable(let reason):
            switch reason {
            case .tokensPerMinute: return "This minute's Groq token budget is used. Try again in a minute."
            case .cooldown, .rateLimited: return "Groq asked to slow down. Try again in a minute."
            default: return "Groq's free plan has no room for a polish right now. Try again later."
            }
        case .request(let error):
            switch error {
            case .missingKey: return "Add your Groq key in Settings > Models to use Polish."
            case .unauthorized: return "Groq did not accept the key. Check it in Settings > Models."
            case .rateLimited: return "Groq is rate limiting. Try again in a minute."
            case .timeout: return "Groq took too long to answer. Try again."
            case .offline: return "You're offline. Polish needs Groq."
            case .server: return "Groq had a problem. Try again in a moment."
            default: return "Polish did not go through. Try again."
            }
        case .rejected(let reason):
            switch reason {
            case .truncated: return "The note is too long for one polish, so nothing was changed."
            case .guardProtectedToken: return "The polish dropped a link, number or dictionary word, so it was set aside."
            case .guardLength: return "The polish changed the length too much, so it was set aside."
            case .guardAnswer: return "The polish answered the note instead of rewriting it, so it was set aside."
            default: return "Groq sent back nothing usable. Try again."
            }
        }
    }

    // MARK: Resting bar

    /// The resting bar shows its New note button: "Add to resting bar" is on and the bar itself is shown.
    var showsOnRestingBar: Bool { preferences.inRestingBar && settings.settings.pillRestingVisible }

    func setInRestingBar(_ on: Bool) {
        update { $0.inRestingBar = on }
    }

    // MARK: Shortcut

    func setShortcutEnabled(_ on: Bool) {
        update { $0.newNoteEnabled = on }
        // The switch also ends a recording of new keys, so the chords it paused come back
        if recorder.isRecording { recordShortcut(false) } else { applyShortcut() }
    }

    /// Every Yapnip chord is off while a chord recorder listens: the new note one here and, through
    /// `pauseTapChords`, the event tap's. Pressing one then reaches the recorder, which refuses it, instead of
    /// running. The Settings recorder calls this; "Change" here does it itself.
    func pauseChords(_ paused: Bool) {
        if paused != chordsPaused {
            chordsPaused = paused
            pauseTapChords(paused)
        }
        // A registered chord would swallow its own keys before the recorder sees them
        if paused { shortcut.unregister() } else { applyShortcut() }
    }

    /// Starts listening for new keys, or stops and keeps the current ones.
    func recordShortcut(_ start: Bool) {
        guard start else {
            recorder.stop()
            pauseChords(false)
            return
        }
        shortcutRejection = nil
        pauseChords(true)
        shortcutStatus = .recording
        recorder.start { [weak self] chord in
            guard let self else { return }
            if let chord {
                if let problem = ScratchpadShortcuts.problem(chord, settings: self.settings.settings) {
                    self.shortcutRejection = problem
                } else {
                    self.update {
                        $0.newNoteChord = chord
                        $0.newNoteEnabled = true
                    }
                }
            }
            self.pauseChords(false)
        }
    }

    private func applyShortcut() {
        guard preferences.newNoteEnabled else {
            shortcut.unregister()
            shortcutStatus = .off
            return
        }
        // A recorder is listening; the keys are registered when it stops
        guard !chordsPaused else { return }
        let glyphs = ScratchpadShortcuts.glyphs(preferences.newNoteChord)
        switch shortcut.register(preferences.newNoteChord) {
        case .success: shortcutStatus = .active
        case .failure(.taken): shortcutStatus = .failed("Another app already uses \(glyphs). Pick other keys.")
        case .failure(.refused): shortcutStatus = .failed("macOS refused \(glyphs). Pick other keys.")
        }
    }

    private func update(_ change: (inout ScratchpadPreferences) -> Void) {
        var copy = preferences
        change(&copy)
        guard copy != preferences else { return }
        preferences = copy
        defaults.save(copy)
    }
}
