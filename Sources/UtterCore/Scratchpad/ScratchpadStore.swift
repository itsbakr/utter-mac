import Foundation
import Synchronization

/// Scratchpad notes on disk (SPEC 9.13): one JSON file per note in `Scratchpad/` (mode 0700, files 0600,
/// atomic writes). A deleted note moves to `Scratchpad/Trash/` and can be restored for `undoWindow` seconds;
/// after that it is removed for good (checked on every load and delete, so a quit inside the window is safe).
/// Callers debounce typing; every change here writes the note's file.
public final class ScratchpadStore: Sendable {
    public static let defaultUndoWindow: TimeInterval = 10

    private struct State {
        var notes: [UUID: ScratchNote] = [:]
        /// Deleted notes still inside the undo window, with the time of deletion.
        var trash: [UUID: (note: ScratchNote, at: Date)] = [:]
    }

    public let directory: URL
    public let undoWindow: TimeInterval
    private let state = Mutex(State())

    public init(directory: URL = AppPaths.scratchpad, undoWindow: TimeInterval = ScratchpadStore.defaultUndoWindow) {
        self.directory = directory
        self.undoWindow = undoWindow
    }

    private var trashDirectory: URL { directory.appendingPathComponent("Trash", isDirectory: true) }

    /// Reads every note; files that do not decode are left alone. Trash past the undo window is removed.
    @discardableResult
    public func load(now: Date = Date()) -> [ScratchNote] {
        let decoder = Self.decoder
        var notes: [UUID: ScratchNote] = [:]
        for url in Self.jsonFiles(in: directory) {
            guard let data = try? Data(contentsOf: url), let note = try? decoder.decode(ScratchNote.self, from: data),
                  url.deletingPathExtension().lastPathComponent == note.id.uuidString else { continue }
            notes[note.id] = note
        }
        var trash: [UUID: (note: ScratchNote, at: Date)] = [:]
        for url in Self.jsonFiles(in: trashDirectory) {
            let deletedAt = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                ?? .distantPast
            guard now.timeIntervalSince(deletedAt) < undoWindow, let data = try? Data(contentsOf: url),
                  let note = try? decoder.decode(ScratchNote.self, from: data) else {
                try? FileManager.default.removeItem(at: url)
                continue
            }
            trash[note.id] = (note, deletedAt)
        }
        return state.withLock { s in
            s.notes = notes
            s.trash = trash
            return Self.ordered(Array(notes.values))
        }
    }

    // MARK: - Reading

    /// Pinned notes first, then the most recently changed.
    public var notes: [ScratchNote] { state.withLock { Self.ordered(Array($0.notes.values)) } }

    public func note(id: UUID) -> ScratchNote? { state.withLock { $0.notes[id] } }

    /// The newest notes, pinned ones first.
    public func recents(limit: Int = 50) -> [ScratchNote] { Array(notes.prefix(max(0, limit))) }

    /// Notes holding every word of `query` (case and accents ignored) in the title or body; notes with more of
    /// the words in their title come first, then the order of `notes`. An empty query gives `recents`.
    public func search(_ query: String, limit: Int = 50) -> [ScratchNote] {
        let terms = Self.fold(query).split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return recents(limit: limit) }
        let matches = notes.enumerated().compactMap { offset, note -> (note: ScratchNote, inTitle: Int, offset: Int)? in
            let title = Self.fold(note.title)
            let text = title + "\n" + Self.fold(note.body)
            guard terms.allSatisfy(text.contains) else { return nil }
            return (note, terms.filter(title.contains).count, offset)
        }
        let ranked = matches.sorted { ($0.inTitle, -$0.offset) > ($1.inTitle, -$1.offset) }
        return ranked.prefix(max(0, limit)).map(\.note)
    }

    /// Notes deleted inside the undo window, newest deletion first.
    public var recentlyDeleted: [ScratchNote] {
        state.withLock { $0.trash.values.sorted { $0.at > $1.at }.map(\.note) }
    }

    // MARK: - Changes

    /// "Start new note": an empty note unless `body` is given.
    @discardableResult
    public func create(body: String = "", title: String? = nil, source: ScratchNote.Source = .typed,
                       now: Date = Date()) throws -> ScratchNote {
        let note = ScratchNote(customTitle: title.flatMap { LexiconFiles.clean($0).isEmpty ? nil : $0 }, body: body,
                               createdAt: Self.rounded(now), source: source)
        try save(note)
        return note
    }

    /// Replaces the body; nothing is written when it did not change.
    @discardableResult
    public func update(_ id: UUID, body: String, now: Date = Date()) throws -> ScratchNote? {
        try change(id, now: now) { note in
            guard note.body != body else { return false }
            note.body = body
            return true
        }
    }

    /// Dictated text goes at the end: after a space, or on its own line when the body ends with a line break.
    /// A note that was empty becomes a dictated note.
    @discardableResult
    public func appendDictation(_ id: UUID, text: String, now: Date = Date()) throws -> ScratchNote? {
        let addition = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return try change(id, now: now) { note in
            guard !addition.isEmpty else { return false }
            if note.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                note.body = addition
                note.source = .dictated
            } else if note.body.last?.isNewline == true || note.body.last == " " {
                note.body += addition
            } else {
                note.body += " " + addition
            }
            return true
        }
    }

    /// Dictation filled the empty note in its editor: it is a dictated note from now on. The note keeps its place
    /// in time; the editor saves the dictated text as usual.
    @discardableResult
    public func markDictated(_ id: UUID) throws -> ScratchNote? {
        try change(id, now: nil) { note in
            guard note.source != .dictated else { return false }
            note.source = .dictated
            return true
        }
    }

    /// nil or blank goes back to the first line of the body.
    @discardableResult
    public func setTitle(_ id: UUID, _ title: String?, now: Date = Date()) throws -> ScratchNote? {
        let cleaned = title.map(LexiconFiles.clean).flatMap { $0.isEmpty ? nil : $0 }
        return try change(id, now: now) { note in
            guard note.customTitle != cleaned else { return false }
            note.customTitle = cleaned
            return true
        }
    }

    /// Pinning keeps the note's place in time: `updatedAt` does not change.
    @discardableResult
    public func setPinned(_ id: UUID, _ pinned: Bool) throws -> ScratchNote? {
        try change(id, now: nil) { note in
            guard note.pinned != pinned else { return false }
            note.pinned = pinned
            return true
        }
    }

    /// Moves the note to the trash; `undoDelete` brings it back within the undo window.
    @discardableResult
    public func delete(_ id: UUID, now: Date = Date()) throws -> ScratchNote? {
        purgeTrash(now: now)
        return try state.withLock { s -> ScratchNote? in
            guard let note = s.notes[id] else { return nil }
            try ensureDirectory(trashDirectory)
            let target = trashDirectory.appendingPathComponent(file(id).lastPathComponent)
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.moveItem(at: file(id), to: target)
            try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: target.path)
            s.notes[id] = nil
            s.trash[id] = (note, now)
            return note
        }
    }

    /// Restores a note deleted less than `undoWindow` ago; nil once the window has passed.
    @discardableResult
    public func undoDelete(_ id: UUID, now: Date = Date()) throws -> ScratchNote? {
        try state.withLock { s -> ScratchNote? in
            guard let entry = s.trash[id] else { return nil }
            let source = trashDirectory.appendingPathComponent(file(id).lastPathComponent)
            guard now.timeIntervalSince(entry.at) < undoWindow else {
                try? FileManager.default.removeItem(at: source)
                s.trash[id] = nil
                return nil
            }
            try FileManager.default.moveItem(at: source, to: file(id))
            s.trash[id] = nil
            s.notes[id] = entry.note
            return entry.note
        }
    }

    /// Removes a note that was never written in ("Start new note", then closed): no trash, no undo.
    @discardableResult
    public func discardIfEmpty(_ id: UUID) -> Bool {
        state.withLock { s in
            guard let note = s.notes[id], note.isEmpty else { return false }
            try? FileManager.default.removeItem(at: file(id))
            s.notes[id] = nil
            return true
        }
    }

    /// Deletes trash past the undo window.
    public func purgeTrash(now: Date = Date()) {
        state.withLock { s in
            for (id, entry) in s.trash where now.timeIntervalSince(entry.at) >= undoWindow {
                try? FileManager.default.removeItem(at: trashDirectory.appendingPathComponent(file(id).lastPathComponent))
                s.trash[id] = nil
            }
        }
    }

    /// Every note and the trash, for good.
    public func deleteAll() throws {
        try state.withLock { s in
            for url in Self.jsonFiles(in: directory) + Self.jsonFiles(in: trashDirectory) {
                try FileManager.default.removeItem(at: url)
            }
            s = State()
        }
    }

    // MARK: - Files

    private func file(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + ".json") }

    private func save(_ note: ScratchNote) throws {
        try state.withLock { s in
            try write(note)
            s.notes[note.id] = note
        }
    }

    /// Applies `body` (which returns whether anything changed) and writes the note; `now` nil keeps `updatedAt`.
    private func change(_ id: UUID, now: Date?, _ body: (inout ScratchNote) -> Bool) throws -> ScratchNote? {
        try state.withLock { s -> ScratchNote? in
            guard var note = s.notes[id] else { return nil }
            guard body(&note) else { return note }
            if let now { note.updatedAt = max(note.createdAt, Self.rounded(now)) }
            try write(note)
            s.notes[id] = note
            return note
        }
    }

    private func write(_ note: ScratchNote) throws {
        try ensureDirectory(directory)
        try AppPaths.writeProtected(try Self.encoder.encode(note) + Data("\n".utf8), to: file(note.id))
    }

    private func ensureDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    private static func jsonFiles(in directory: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { ($0 as NSString).pathExtension == "json" && !$0.hasPrefix(".") }.sorted()
            .map { directory.appendingPathComponent($0) }
    }

    private static func ordered(_ notes: [ScratchNote]) -> [ScratchNote] {
        notes.sorted { a, b in
            if a.pinned != b.pinned { return a.pinned }
            if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt }
            return a.id.uuidString < b.id.uuidString
        }
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    /// Whole milliseconds, the precision of the file dates.
    private static func rounded(_ date: Date) -> Date {
        Date(timeIntervalSince1970: (date.timeIntervalSince1970 * 1_000).rounded(.down) / 1_000)
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var c = encoder.singleValueContainer()
            try c.encode(Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(date))
        }
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let c = try decoder.singleValueContainer()
            if let seconds = try? c.decode(Double.self) { return Date(timeIntervalSince1970: seconds) }
            let text = try c.decode(String.self)
            for style in [Date.ISO8601FormatStyle(includingFractionalSeconds: true), Date.ISO8601FormatStyle()] {
                if let date = try? style.parse(text) { return date }
            }
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "not an ISO 8601 date")
        }
        return decoder
    }
}
