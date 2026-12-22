import Foundation
import Testing
@testable import UtterCore

/// Only synthetic libraries under a unique temporary directory, never Application Support.
@Suite struct LibraryMigrationTests {
    private let fm = FileManager.default
    private let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private var old: URL { base.appending(path: "Utter") }
    private var destination: URL { base.appending(path: AppIdentity.bundleID) }
    private var history: URL { old.appending(path: "history.sqlite") }

    @Test func newInstallOrUnrelatedDatabaseDoesNotAsk() async throws {
        defer { try? fm.removeItem(at: base) }
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        let clean = try await LibraryMigration.prepare(at: destination) { .quit }
        #expect(clean && fm.fileExists(atPath: destination.appending(path: "Audio").path))
        try fm.removeItem(at: destination)
        try AppPaths.ensureDirectories(root: old)
        let db = try SQLiteDB(path: history.path)
        try db.exec("CREATE TABLE takes (id TEXT, audio_file TEXT)")
        let unrelated = try await LibraryMigration.prepare(at: destination) { .quit }
        #expect(unrelated)
        #expect(!fm.fileExists(atPath: destination.appending(path: "history.sqlite").path))
    }

    @Test func unrelatedFileWithTheSameNameRemainsUntouched() async throws {
        defer { try? fm.removeItem(at: base) }
        try AppPaths.ensureDirectories(root: old)
        let original = Data("This file belongs to another app.".utf8)
        try original.write(to: history)
        let ready = try await LibraryMigration.prepare(at: destination) { .quit }
        #expect(ready)
        #expect(try Data(contentsOf: history) == original)
        #expect(!fm.fileExists(atPath: destination.appending(path: "history.sqlite").path))
    }

    @Test func copiesLinkedFilesAndCommittedWALOnlyOnce() async throws {
        defer { try? fm.removeItem(at: base) }
        try AppPaths.ensureDirectories(root: old)
        let store = try HistoryStore(url: history)
        let id = TakeID()
        let filename = id.uuidString + ".m4a"
        try await store.upsert(HistoryRecord(id: id, status: .inserted, mode: .dictation, style: .general,
                                             audioFile: filename, finalText: "Synthetic note"))
        let audio = old.appending(path: "Audio")
        try Data([1, 2]).write(to: audio.appending(path: filename))
        try Data([3]).write(to: audio.appending(path: UUID().uuidString + ".pcm"))
        let files = MeetingFiles(base: old.appending(path: "Meetings"))
        let meetings = try MeetingStore(files: files)
        let meeting = MeetingSamples.meeting()
        try await meetings.insertMeeting(meeting)
        let folder = try files.ensureFolder(meeting.id)
        try Data([4]).write(to: folder.appending(path: "me.pcm"))
        try Data([5]).write(to: folder.appending(path: "other.pcm"))
        let dictionary = Data(#"{"version":1,"entries":[{"term":"Sample"}]}"#.utf8)
        try dictionary.write(to: old.appending(path: "dictionary.json"))
        try Data(#"{"other":"sample"}"#.utf8).write(to: old.appending(path: "snippets.json"))
        let scratch = ScratchpadStore(directory: old.appending(path: "Scratchpad"))
        let note = try scratch.create(body: "Photo club", now: Date(timeIntervalSince1970: 1_796_000_000.125))
        let walURL = old.appending(path: "history.sqlite-wal")
        let wal = try Data(contentsOf: walURL)
        #expect(!wal.isEmpty)

        let ready = try await LibraryMigration.prepare(at: destination) { .copy }
        #expect(ready)
        #expect(try Data(contentsOf: walURL) == wal)
        #expect(await store.record(id: id)?.finalText == "Synthetic note")
        #expect(try await meetings.meetingCount() == 1)
        let copied = try HistoryStore(url: destination.appending(path: "history.sqlite"))
        #expect(await copied.record(id: id)?.finalText == "Synthetic note")
        #expect(try fm.contentsOfDirectory(atPath: destination.appending(path: "Audio").path) == [filename])
        let copyFiles = MeetingFiles(base: destination.appending(path: "Meetings"))
        #expect(try fm.contentsOfDirectory(atPath: copyFiles.folder(meeting.id).path) == ["me.pcm"])
        let copiedMeetings = try MeetingStore(files: copyFiles)
        #expect(try await copiedMeetings.meeting(meeting.id)?.title == meeting.title)
        let copiedDictionary = destination.appending(path: "dictionary.json")
        #expect(try Data(contentsOf: copiedDictionary) == dictionary)
        #expect(!fm.fileExists(atPath: destination.appending(path: "snippets.json").path))
        #expect(ScratchpadStore(directory: destination.appending(path: "Scratchpad")).load().first == note)
        try fm.removeItem(at: copiedDictionary)
        let again = try await LibraryMigration.prepare(at: destination) { .quit }
        #expect(again && !fm.fileExists(atPath: copiedDictionary.path))
    }

    @Test func quitDefersChoiceAndFreshLeavesOriginalAlone() async throws {
        defer { try? fm.removeItem(at: base) }
        _ = try HistoryStore(url: history)
        let bytes = try Data(contentsOf: history)
        let ready = try await LibraryMigration.prepare(at: destination) { .quit }
        #expect(!ready)
        #expect(try fm.contentsOfDirectory(atPath: base.path) == ["Utter"])
        let fresh = try await LibraryMigration.prepare(at: destination) { .startFresh }
        #expect(fresh)
        #expect(!fm.fileExists(atPath: destination.appending(path: "history.sqlite").path))
        #expect(try Data(contentsOf: history) == bytes)
    }

    @Test func linksAreSkippedAndFailedCopyIsRetryable() async throws {
        defer { try? fm.removeItem(at: base) }
        _ = try HistoryStore(url: history)
        let linked = base.appending(path: "other-library")
        try fm.createDirectory(at: linked, withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: old.appending(path: "Skills"), withDestinationURL: linked)
        let file = linked.appending(path: "dictionary.json")
        try Data(#"{"version":1,"entries":[]}"#.utf8).write(to: file)
        try fm.createSymbolicLink(at: old.appending(path: "dictionary.json"), withDestinationURL: file)
        // Force an error after staging the real history, without disturbing its SQLite sidecars.
        let meetings = MeetingFiles(base: old.appending(path: "Meetings"))
        try meetings.ensureBase()
        try Data().write(to: meetings.database)
        let badWAL = URL(fileURLWithPath: meetings.database.path + "-wal")
        try fm.createSymbolicLink(at: badWAL, withDestinationURL: file)
        await #expect(throws: CocoaError.self) {
            try await LibraryMigration.prepare(at: destination) { .copy }
        }
        #expect(!fm.fileExists(atPath: destination.path))
        try LibraryMigration.startFresh(at: destination)
        #expect(!fm.fileExists(atPath: destination.appending(path: "history.sqlite").path))
        try fm.removeItem(at: destination)
        try fm.removeItem(at: meetings.base)
        let ready = try await LibraryMigration.prepare(at: destination) { .copy }
        #expect(ready)
        #expect(fm.fileExists(atPath: destination.appending(path: "history.sqlite").path))
        #expect(!fm.fileExists(atPath: destination.appending(path: "dictionary.json").path))
        #expect(!fm.fileExists(atPath: destination.appending(path: "Skills").path))
        #expect(fm.fileExists(atPath: file.path))
    }
}
