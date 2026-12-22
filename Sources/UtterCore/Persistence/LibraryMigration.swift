import Foundation
import SQLite3

/// The old directory name is also used by other apps. Import only recognized files from our
/// preview, never move or modify the originals. The new directory doubles as the completion marker.
public enum LibraryMigration {
    public enum Choice: Sendable { case copy, startFresh, quit }

    /// May be selected even if the preview folder is unreadable. Never follow a destination link.
    public static func startFresh(at destination: URL = AppPaths.root) throws {
        guard try !hasLibrary(at: destination) else { return }
        try AppPaths.ensureDirectories(root: destination)
    }

    private static func hasLibrary(at destination: URL) throws -> Bool {
        guard let existing = try type(of: destination) else { return false }
        guard existing == .typeDirectory else { throw CocoaError(.fileWriteFileExists) }
        return true
    }

    /// Run before opening any stores. A false result means the user chose to quit and decide later.
    @concurrent
    public static func prepare(at destination: URL = AppPaths.root,
                               choose: @MainActor @Sendable () -> Choice) async throws -> Bool {
        if try hasLibrary(at: destination) { return true }
        let parent = destination.deletingLastPathComponent()
        let old = parent.appending(path: "Utter", directoryHint: .isDirectory)
        let history = old.appending(path: "history.sqlite")
        guard try type(of: old) == .typeDirectory, try type(of: history) == .typeRegular else {
            try startFresh(at: destination)
            return true
        }

        let fm = FileManager.default
        let stage = parent.appending(path: ".yapnip-import-\(UUID())", directoryHint: .isDirectory)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: stage) }
        let stagedHistory = stage.appending(path: "history.sqlite")
        guard try snapshot(history, to: stagedHistory, table: "takes",
                           columns: ["id", "audio_file", "record_json", "whisper_ms", "dictionary_uses", "snippet_uses"]) else {
            try startFresh(at: destination)
            return true
        }
        switch await choose() {
        case .quit: return false
        case .startFresh:
            try startFresh(at: destination)
        case .copy:
            try AppPaths.ensureDirectories(root: stage)
            try copyAudio(from: old, to: stage)
            try copyMeetings(from: old, to: stage)
            try copyDocuments(from: old, to: stage)
            // Same parent and filesystem. No partial library can win over a later retry.
            try fm.moveItem(at: stage, to: destination)
        }
        return true
    }

    /// Check each directory before descending into it. attributesOfItem reports the link itself.
    private static func type(of url: URL) throws -> FileAttributeType? {
        do {
            return try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    private static func copyFile(_ source: URL, to target: URL) throws {
        let fm = FileManager.default
        try fm.copyItem(at: source, to: target)
        guard try type(of: target) == .typeRegular else { throw CocoaError(.fileReadUnknown) }
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
    }

    /// Even a read-only SQLite connection can create a shared-memory sidecar. Open only the staged
    /// database, with the committed WAL frames and no stale SHM index, after the previous app quits.
    private static func snapshot(_ source: URL, to target: URL, table: String, columns: Set<String>) throws -> Bool {
        try copyFile(source, to: target)
        let wal = URL(fileURLWithPath: source.path + "-wal")
        if let kind = try type(of: wal) {
            guard kind == .typeRegular else { throw CocoaError(.fileReadCorruptFile) }
            try copyFile(wal, to: URL(fileURLWithPath: target.path + "-wal"))
        }
        // A foreign app may use the same filename, even for a non-SQLite file. Only treat
        // corruption as an import failure once the schema identifies the store as ours.
        let db: SQLiteDB
        do {
            db = try SQLiteDB(path: target.path)
            let rows = try db.prepare("SELECT name FROM pragma_table_info(?)")
            try rows.bind([.text(table)])
            var names: Set<String> = []
            while try rows.step() { if let name = rows.text(0) { names.insert(name) } }
            guard columns.isSubset(of: names) else { return false }
        } catch let error as SQLiteError where error.code == SQLITE_NOTADB || error.code == SQLITE_CORRUPT {
            return false
        }
        let check = try db.prepare("PRAGMA quick_check")
        guard try check.step(), check.text(0) == "ok" else { throw CocoaError(.fileReadCorruptFile) }
        return true
    }

    private static func copyAudio(from old: URL, to stage: URL) throws {
        let audio = old.appending(path: "Audio")
        guard try type(of: audio) == .typeDirectory else { return }
        let db = try SQLiteDB(path: stage.appending(path: "history.sqlite").path)
        let takes = try db.prepare("SELECT id, audio_file FROM takes")
        while try takes.step() {
            guard let id = takes.text(0).flatMap(UUID.init(uuidString:)) else { continue }
            // A take interrupted during recording may only have a PCM file.
            let name = takes.text(1) ?? id.uuidString + ".pcm"
            guard let source = AppPaths.audioFile(named: name, in: audio),
                  source.deletingPathExtension().lastPathComponent == id.uuidString,
                  try type(of: source) == .typeRegular else { continue }
            try copyFile(source, to: stage.appending(path: "Audio").appending(path: name))
        }
    }

    private static func copyMeetings(from old: URL, to stage: URL) throws {
        let source = MeetingFiles(base: old.appending(path: "Meetings"))
        guard try type(of: source.base) == .typeDirectory, try type(of: source.database) == .typeRegular else { return }
        let target = MeetingFiles(base: stage.appending(path: "Meetings"))
        try target.ensureBase()
        guard try snapshot(source.database, to: target.database, table: "meetings",
                           columns: ["id", "title_source", "recorded_ms", "system_audio", "pending_seconds", "audio_state"]) else {
            try FileManager.default.removeItem(at: target.base)
            return
        }
        let db = try SQLiteDB(path: target.database.path)
        let meetings = try db.prepare("SELECT id FROM meetings")
        while try meetings.step() {
            guard let id = meetings.text(0).flatMap(UUID.init(uuidString:)),
                  try type(of: source.folder(id)) == .typeDirectory else { continue }
            let folder = try target.ensureFolder(id)
            for name in ["me.pcm", "them.pcm", "me.m4a", "them.m4a", "diagnostics.json"] {
                let file = source.folder(id).appending(path: name)
                if try type(of: file) == .typeRegular { try copyFile(file, to: folder.appending(path: name)) }
            }
        }
    }

    private struct Decisions: Decodable {
        let version: Int
        let accepted: [LearnedStore.Decision]
        let dismissed: [LearnedStore.Decision]
    }

    private static func copyDocuments(from old: URL, to stage: URL) throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        for name in ["dictionary.json", "snippets.json", "quota.json", "learned.json"] {
            let file = old.appending(path: name)
            guard try type(of: file) == .typeRegular else { continue }
            let data = try Data(contentsOf: file)
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  object["version"] as? Int == 1 else { continue }
            switch name {
            case "dictionary.json": guard (try? LexiconFiles.decodeEntries(data)) != nil else { continue }
            case "snippets.json": guard (try? LexiconFiles.decodeSnippets(data)) != nil else { continue }
            case "quota.json": guard (try? decoder.decode(QuotaTracker.Ledger.self, from: data)) != nil else { continue }
            default: guard (try? decoder.decode(Decisions.self, from: data)) != nil else { continue }
            }
            try AppPaths.writeProtected(data, to: stage.appending(path: name))
        }
        for name in ["Scratchpad", "Skills"] {
            let source = old.appending(path: name)
            guard try type(of: source) == .typeDirectory else { continue }
            let target = stage.appending(path: name)
            let fm = FileManager.default
            try fm.createDirectory(at: target, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            for file in try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                guard try type(of: file) == .typeRegular else { continue }
                if name == "Scratchpad" {
                    guard file.pathExtension == "json", let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent)
                    else { continue }
                    let data = try Data(contentsOf: file)
                    guard let note = try? ScratchpadStore.decoder.decode(ScratchNote.self, from: data), note.id == id else { continue }
                    try AppPaths.writeProtected(data, to: target.appending(path: file.lastPathComponent))
                } else if file.pathExtension.lowercased() == "md" {
                    let data = try Data(contentsOf: file)
                    guard let text = String(data: data, encoding: .utf8), MeetingSkills.parse(text, builtIn: false) != nil
                    else { continue }
                    try AppPaths.writeProtected(data, to: target.appending(path: file.lastPathComponent))
                }
            }
        }
    }
}
