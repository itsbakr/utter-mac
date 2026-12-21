import Foundation
import SQLite3
import Testing
@testable import UtterCore

/// Snippet import and export (SPEC 9.12). The Wispr Flow database is a synthetic fixture built here.
@Suite(.timeLimit(.minutes(1))) struct SnippetImportTests {
    private let dir = FileManager.default.temporaryDirectory.appending(path: "utter-snippets-\(UUID().uuidString)")

    private func cleanup() { try? FileManager.default.removeItem(at: dir) }

    /// Wispr Flow's Dictionary schema with snippet, word, team and deleted rows, in WAL mode with no automatic
    /// checkpoint.
    private static let fixtureSQL = """
        PRAGMA journal_mode=WAL;
        PRAGMA wal_autocheckpoint=0;
        CREATE TABLE IF NOT EXISTS "Dictionary" (`id` VARCHAR(36) NOT NULL PRIMARY KEY, `phrase` VARCHAR(255) NOT NULL,
          `replacement` VARCHAR(255), `teamDictionaryId` VARCHAR(36) NOT NULL DEFAULT '00000000-0000-0000-0000-000000000000',
          `lastUsed` DATETIME, `frequencyUsed` INTEGER NOT NULL DEFAULT 0, `createdAt` DATETIME NOT NULL,
          `modifiedAt` DATETIME NOT NULL, `isDeleted` TINYINT(1) NOT NULL DEFAULT 0,
          `isSnippet` TINYINT(1) NOT NULL DEFAULT 0, `isStarred` TINYINT(1) NOT NULL DEFAULT 0);
        INSERT INTO Dictionary (id, phrase, replacement, isSnippet, frequencyUsed, createdAt, modifiedAt)
          VALUES ('1', 'run the tests', 'Run the full test suite and report any failures with the file and line.', 1, 12, 'x', 'x');
        INSERT INTO Dictionary (id, phrase, replacement, isSnippet, createdAt, modifiedAt)
          VALUES ('2', 'review checklist', '1. Tests pass
        2. Docs updated
        3. No debug logs', 1, 'x', 'x');
        INSERT INTO Dictionary (id, phrase, replacement, createdAt, modifiedAt) VALUES ('3', 'zentrix', 'Zentrix', 'x', 'x');
        INSERT INTO Dictionary (id, phrase, replacement, isSnippet, teamDictionaryId, createdAt, modifiedAt)
          VALUES ('4', 'team snippet', 'Shared text', 1, '11111111-1111-1111-1111-111111111111', 'x', 'x');
        INSERT INTO Dictionary (id, phrase, replacement, isSnippet, isDeleted, createdAt, modifiedAt)
          VALUES ('5', 'old snippet', 'Gone', 1, 1, 'x', 'x');
        INSERT INTO Dictionary (id, phrase, replacement, isSnippet, createdAt, modifiedAt)
          VALUES ('6', 'empty snippet', '', 1, 'x', 'x');
        """

    /// Written last: present only in the WAL while the writer keeps the database open.
    private static let walOnlySQL = """
        INSERT INTO Dictionary (id, phrase, replacement, isSnippet, createdAt, modifiedAt)
          VALUES ('7', 'commit and explain', 'Commit the change and explain why in the message.', 1, 'x', 'x');
        """

    /// The fixture written in this process. Returns the open connection, which keeps the WAL and its
    /// shared-memory file in place, with the last row still only in the WAL.
    private func makeWisprDatabase(at url: URL, checkpoint: Bool = false) throws -> OpaquePointer {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var db: OpaquePointer?
        guard sqlite3_open(url.path, &db) == SQLITE_OK, let db else { throw LexiconImportError.notFound }
        guard sqlite3_exec(db, Self.fixtureSQL, nil, nil, nil) == SQLITE_OK else {
            sqlite3_close(db)
            throw LexiconImportError.unreadable("fixture")
        }
        if checkpoint { sqlite3_exec(db, "PRAGMA wal_checkpoint(TRUNCATE);", nil, nil, nil) }
        sqlite3_exec(db, Self.walOnlySQL, nil, nil, nil)
        return db
    }

    /// Wispr Flow running: the sqlite3 shell in its own process writes and keeps the database open, so its WAL
    /// and shared-memory index are live and owned by another process, as they are on a real Mac. (Connections
    /// in one process share one index, so an in-process writer cannot show what the import writes to it.)
    private final class OtherProcessWriter {
        private let process = Process()
        private let input = Pipe()
        private let marks: URL

        init(database url: URL, marks: URL) throws {
            self.marks = marks
            try FileManager.default.createDirectory(at: marks, withIntermediateDirectories: true)
            process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
            process.arguments = ["-batch", url.path]
            process.standardInput = input
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
        }

        /// Runs `sql`, then `result`, and returns the result once the shell has written it.
        func run(_ sql: String, result: String = "'done'") throws -> String {
            let mark = marks.appending(path: UUID().uuidString)
            input.fileHandleForWriting.write(Data("\(sql)\n.once '\(mark.path)'\nSELECT \(result);\n".utf8))
            let deadline = Date().addingTimeInterval(10)
            while Date() < deadline {
                if let out = try? String(contentsOf: mark, encoding: .utf8), out.hasSuffix("\n") {
                    return out.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                Thread.sleep(forTimeInterval: 0.02)
            }
            throw LexiconImportError.unreadable("the sqlite3 shell did not answer")
        }

        func close() {
            try? input.fileHandleForWriting.close()
            process.waitUntilExit()
        }
    }

    private func bytes(_ url: URL) -> Data? { try? Data(contentsOf: url) }

    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/sqlite3"), "needs the sqlite3 shell"))
    func wisprFlowSnippetsAreReadInPlaceWithoutWriting() throws {
        defer { cleanup() }
        let url = dir.appending(path: "Wispr Flow/flow.sqlite")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let wispr = try OtherProcessWriter(database: url, marks: dir.appending(path: "marks"))
        defer { wispr.close() }
        #expect(try wispr.run(Self.fixtureSQL + Self.walOnlySQL) == "done")
        let wal = URL(fileURLWithPath: url.path + "-wal")
        let shm = URL(fileURLWithPath: url.path + "-shm")
        #expect(FileManager.default.fileExists(atPath: wal.path) && FileManager.default.fileExists(atPath: shm.path))
        let before = [bytes(url), bytes(wal), bytes(shm)]
        let modified = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date

        let batch = try SnippetImport.wisprFlow(databaseURL: url)
        // Row 7 is only in the WAL: the read sees the live database.
        #expect(Set(batch.snippets.map(\.trigger)) == ["run the tests", "review checklist", "commit and explain"])
        #expect(batch.snippets.allSatisfy { $0.useCount == 0 && $0.lastUsed == nil })
        #expect(batch.snippets.first { $0.trigger == "review checklist" }?.expansion.contains("\n2. Docs updated") == true)
        #expect(!batch.snippets.contains { $0.trigger == "empty snippet" || $0.trigger == "team snippet" })

        // Not even the shared-memory index: no read lock is recorded in Wispr Flow's -shm
        #expect([bytes(url), bytes(wal), bytes(shm)] == before)
        #expect((try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date == modified)
        // The owner keeps writing as usual.
        #expect(try wispr.run("UPDATE Dictionary SET frequencyUsed = 13 WHERE id = '1';", result: "changes()") == "1")
    }

    /// WAL and -shm files left behind with no process holding them (Wispr Flow crashed or was force quit): the
    /// import reads the rows only in the WAL and rewrites none of the three files.
    @Test func leftoverWALWithoutItsOwnerIsReadWithoutWriting() throws {
        defer { cleanup() }
        let live = dir.appending(path: "live/flow.sqlite")
        let db = try makeWisprDatabase(at: live)
        let url = dir.appending(path: "Wispr Flow/flow.sqlite")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        for suffix in ["", "-wal", "-shm"] {
            try FileManager.default.copyItem(atPath: live.path + suffix, toPath: url.path + suffix)
        }
        sqlite3_close(db)
        let files = ["", "-wal", "-shm"].map { URL(fileURLWithPath: url.path + $0) }
        let before = files.map(bytes)
        let batch = try SnippetImport.wisprFlow(databaseURL: url)
        #expect(batch.snippets.count == 3)
        #expect(batch.snippets.contains { $0.trigger == "commit and explain" })
        #expect(files.map(bytes) == before)
    }

    @Test func aDatabaseWithoutWALFilesOpensImmutable() throws {
        defer { cleanup() }
        let url = dir.appending(path: "flow.sqlite")
        let db = try makeWisprDatabase(at: url)
        sqlite3_close(db)
        for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
        let before = bytes(url)
        #expect(try SnippetImport.wisprFlow(databaseURL: url).snippets.count == 3)
        #expect(bytes(url) == before)
        #expect(!FileManager.default.fileExists(atPath: url.path + "-wal"))
        #expect(!FileManager.default.fileExists(atPath: url.path + "-shm"))
    }

    @Test func missingOrForeignDatabases() throws {
        defer { cleanup() }
        #expect(throws: LexiconImportError.notFound) {
            try SnippetImport.wisprFlow(databaseURL: dir.appending(path: "missing.sqlite"))
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let other = dir.appending(path: "other.sqlite")
        var db: OpaquePointer?
        sqlite3_open(other.path, &db)
        sqlite3_exec(db, "CREATE TABLE notes (id INTEGER);", nil, nil, nil)
        sqlite3_close(db)
        #expect(throws: LexiconImportError.self) { try SnippetImport.wisprFlow(databaseURL: other) }
    }

    @Test func csvRecordsQuotesAndLineBreaks() {
        let text = """
            trigger,expansion
            sign off,"Thanks, talk soon."
            "review checklist","1. Tests pass
            2. Docs updated"
            quote it,"She said ""ship it"" twice"
            commas,run the tests, then report, with line numbers

            no expansion
            ,missing trigger
            too long,\(String(repeating: "x", count: 4_001))
            """
        let batch = SnippetImport.csv(text)
        #expect(batch.snippets.map(\.trigger) == ["sign off", "review checklist", "quote it", "commas"])
        #expect(batch.snippets[0].expansion == "Thanks, talk soon.")
        #expect(batch.snippets[1].expansion == "1. Tests pass\n2. Docs updated")
        #expect(batch.snippets[2].expansion == #"She said "ship it" twice"#)
        #expect(batch.snippets[3].expansion == "run the tests, then report, with line numbers")
        #expect(batch.skipped == 3)
        #expect(SnippetImport.csv("run the tests,Run them all.\r\n").snippets.map(\.trigger) == ["run the tests"])
    }

    @Test func jsonFormatsAndExportRoundTrip() throws {
        let file = #"""
            {"version": 1, "snippets": [
              {"id": "6F9C3B2A-1111-4222-8333-944455556666", "trigger": "standup", "expansion": "Yesterday:\nToday:",
               "useCount": 4, "lastUsed": "2026-11-20T09:00:00Z"},
              {"trigger": "", "expansion": "no trigger"}]}
            """#
        let batch = try SnippetImport.json(Data(file.utf8))
        #expect(batch.snippets.count == 1 && batch.skipped == 1)
        let standup = try #require(batch.snippets.first)
        #expect(standup.id.uuidString == "6F9C3B2A-1111-4222-8333-944455556666" && standup.useCount == 4)
        #expect(standup.lastUsed == (try Date("2026-11-20T09:00:00Z", strategy: .iso8601)))

        let wisprStyle = #"[{"phrase": "my link", "replacement": "https://example.com/book"}, {"shortcut": "addr", "text": "1 Main St"}, 7]"#
        let loose = try SnippetImport.json(Data(wisprStyle.utf8))
        #expect(loose.snippets.map(\.trigger) == ["my link", "addr"] && loose.skipped == 1)
        #expect(throws: LexiconImportError.self) { try SnippetImport.json(Data("not json".utf8)) }
        #expect(throws: LexiconImportError.self) { try SnippetImport.json(Data(#"{"notes": []}"#.utf8)) }

        let exported = try SnippetImport.exportJSON(batch.snippets + loose.snippets)
        let again = try SnippetImport.json(exported)
        #expect(again.snippets == LexiconFiles.normalize(batch.snippets + loose.snippets))
        // The export is the snippets.json format the store reads.
        #expect(try LexiconFiles.decodeSnippets(exported).count == 3)
    }

    @Test func filesPickTheirFormatByExtension() throws {
        defer { cleanup() }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let csv = dir.appending(path: "snippets.csv")
        try Data("sign off,Thanks!\n".utf8).write(to: csv)
        #expect(try SnippetImport.file(at: csv).snippets.first?.expansion == "Thanks!")
        let json = dir.appending(path: "snippets.json")
        try SnippetImport.exportJSON([Snippet(trigger: "sign off", expansion: "Thanks!")]).write(to: json)
        #expect(try SnippetImport.file(at: json).snippets.first?.trigger == "sign off")
    }

    @Test func duplicatesArePlannedThenKeptOrReplaced() {
        let existing = [Snippet(trigger: "Sign off", expansion: "Thanks, talk soon.", useCount: 9),
                        Snippet(trigger: "review checklist", expansion: "1. Tests pass")]
        let imported = SnippetImport.Batch(snippets: [
            Snippet(trigger: "sign off.", expansion: "Thanks, talk soon."),          // same as spoken: unchanged
            Snippet(trigger: "Review checklist", expansion: "1. Tests pass\n2. Docs"),  // conflict
            Snippet(trigger: "run the tests", expansion: "Run them all."),            // new
            Snippet(trigger: "Run the tests!", expansion: "Again."),                  // duplicate within the import
        ], skipped: 1)
        let plan = SnippetImport.plan(imported, into: existing)
        #expect(plan.unchanged.map(\.trigger) == ["sign off."])
        #expect(plan.conflicts.map(\.existing.trigger) == ["review checklist"])
        #expect(plan.new.map(\.trigger) == ["run the tests"])
        #expect(plan.skipped == 2 && !plan.isEmpty)

        let kept = SnippetImport.apply(plan, to: existing, duplicates: .keepExisting)
        #expect(kept.map(\.expansion) == ["Thanks, talk soon.", "1. Tests pass", "Run them all."])
        let replaced = SnippetImport.apply(plan, to: existing, duplicates: .replaceExisting)
        #expect(replaced[1].expansion == "1. Tests pass\n2. Docs" && replaced[1].id == existing[1].id)
        #expect(replaced[1].trigger == "review checklist" && replaced[0].useCount == 9)

        // An imported ID that is already taken gets a new one.
        let clash = SnippetImport.Batch(snippets: [Snippet(id: existing[0].id, trigger: "standup", expansion: "Today:")])
        let merged = SnippetImport.apply(SnippetImport.plan(clash, into: existing), to: existing, duplicates: .keepExisting)
        #expect(Set(merged.map(\.id)).count == 3)
        #expect(SnippetImport.plan(SnippetImport.Batch(snippets: existing), into: existing).isEmpty)
    }
}
