import Foundation
import Testing
@testable import UtterCore

/// History schema v2 and the lazy backfill (SPEC 9.9), on databases written the way the v1 build wrote them.
@Suite struct HistoryMigrationTests {
    private let now = Date(timeIntervalSince1970: 1_796_000_000)   // late Nov 2026

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return calendar
    }

    private static let v1Schema = """
        CREATE TABLE takes (
          id TEXT PRIMARY KEY, created_at REAL NOT NULL, status TEXT NOT NULL, mode TEXT NOT NULL, app_bundle_id TEXT,
          app_name TEXT, style TEXT NOT NULL, audio_file TEXT, audio_seconds REAL NOT NULL DEFAULT 0,
          voiced_seconds REAL NOT NULL DEFAULT 0, words INTEGER NOT NULL DEFAULT 0, final_text TEXT, raw_text TEXT,
          skip_reason TEXT, fallback_reason TEXT, total_ms REAL, whisper_ms REAL, cleanup_ms REAL, prompt_tokens INTEGER,
          completion_tokens INTEGER, dictionary_uses INTEGER NOT NULL DEFAULT 0, snippet_uses INTEGER NOT NULL DEFAULT 0,
          retry_after REAL, record_json BLOB NOT NULL);
        CREATE INDEX takes_created ON takes(created_at DESC);
        CREATE INDEX takes_status ON takes(status, created_at DESC);
        PRAGMA user_version=1;
        """

    private func makeDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "utter-migration-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func take(ago: TimeInterval, raw: String?, final: String?, status: TakeStatus = .inserted) -> HistoryRecord {
        var timings = StageTimings()
        timings.totalMs = 820
        timings.whisperMs = 350
        timings.cleanupMs = 430
        timings.finalizeMs = 48
        timings.insertMs = 34
        var record = HistoryRecord(id: TakeID(), createdAt: now.addingTimeInterval(-ago), status: status,
                                   mode: .dictation, appBundleID: "com.google.Chrome", appName: "Google Chrome",
                                   domain: "claude.ai", style: .aiChat, audioSeconds: 27, voicedSeconds: 21,
                                   rawText: raw, finalText: final, timings: timings)
        if final == nil, raw == nil { record.droppedTextWords = 45 }
        return record
    }

    /// The row exactly as the v1 build wrote it: 24 columns, no v2 ones.
    private func insertV1(_ record: HistoryRecord, into db: SQLiteDB, json: Data? = nil) throws {
        let words = record.finalText.map(TextTools.wordCount) ?? record.droppedTextWords ?? 0
        try db.run("""
            INSERT INTO takes (id, created_at, status, mode, app_bundle_id, app_name, style, audio_seconds,
              voiced_seconds, words, final_text, raw_text, total_ms, whisper_ms, cleanup_ms, record_json)
            VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            """, [.text(record.id.uuidString), .double(record.createdAt.timeIntervalSince1970),
                  .text(record.status.rawValue), .text(record.mode.rawValue), .optional(record.appBundleID),
                  .optional(record.appName), .text(record.style.rawValue), .double(record.audioSeconds),
                  .double(record.voicedSeconds), .int(words), .optional(record.finalText), .optional(record.rawText),
                  .optional(record.timings.totalMs), .optional(record.timings.whisperMs),
                  .optional(record.timings.cleanupMs), .blob(try json ?? JSONEncoder().encode(record))])
    }

    private func columns(_ db: SQLiteDB) throws -> Set<String> {
        let statement = try db.prepare("PRAGMA table_info(takes)")
        var out = Set<String>()
        while try statement.step() { if let name = statement.text(1) { out.insert(name) } }
        return out
    }

    private func value(_ db: SQLiteDB, _ sql: String) throws -> String? {
        let statement = try db.prepare(sql)
        guard try statement.step() else { return nil }
        return statement.text(0)
    }

    @Test func v1DatabaseMigratesAndBackfillsLazily() async throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "history.sqlite")
        let withText = take(ago: 3_600, raw: "um so open the queue worker logs", final: "Open the queue worker logs.")
        let textDropped = take(ago: 2 * 86_400, raw: nil, final: nil)
        let afternoon = take(ago: 0, raw: "ship it", final: "Ship it.")   // 16:53 on 29 Nov in California
        do {
            let db = try SQLiteDB(path: url.path)
            try db.exec(Self.v1Schema)
            for record in [withText, textDropped, afternoon] { try insertV1(record, into: db) }
        }

        let store = try HistoryStore(url: url, calendar: calendar)
        let probe = try SQLiteDB(path: url.path)
        #expect(try columns(probe).isSuperset(of: HistoryMigrations.addedColumns.map(\.name)))
        #expect(HistoryMigrations.userVersion(probe) == 2)
        #expect(try value(probe, "SELECT name FROM sqlite_master WHERE name = 'takes_day'") == "takes_day")
        #expect(try value(probe, "SELECT COUNT(*) FROM takes WHERE metrics_version IS NULL") == "3")

        #expect(await store.backfillMetrics(limit: 2) == 2)
        #expect(await store.backfillMetrics(limit: 2) == 1)
        #expect(await store.backfillMetrics() == 0)

        let id = withText.id.uuidString
        #expect(try value(probe, "SELECT local_day FROM takes WHERE id = '\(id)'") == "2026-11-29")
        #expect(try value(probe, "SELECT raw_words || ',' || removed_words || ',' || filler_words FROM takes WHERE id = '\(id)'")
            == "7,2,1")
        #expect(try value(probe, "SELECT domain || ',' || finalize_ms || ',' || insert_ms FROM takes WHERE id = '\(id)'")
            == "claude.ai,48.0,34.0")
        let dropped = textDropped.id.uuidString
        #expect(try value(probe, "SELECT raw_words IS NULL FROM takes WHERE id = '\(dropped)'") == "1")
        #expect(try value(probe, "SELECT local_day || ',' || has_text FROM takes WHERE id = '\(dropped)'") == "2026-11-27,0")
        #expect(await store.dayTotals(LocalDay(year: 2026, month: 11, day: 27)).words == 45)
    }

    @Test func rowsFromAnOlderBuildAreMeasuredAtTheNextOpen() async throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "history.sqlite")
        let first = take(ago: 600, raw: "check the cron job", final: "Check the cron job.")
        do {
            let store = try HistoryStore(url: url, calendar: calendar)
            try await store.upsert(first)
            #expect(await store.backfillMetrics() == 0)                 // written measured
        }
        // An older build opens the file: it resets user_version and writes rows with v1 columns only.
        let oldBuild = take(ago: 300, raw: "uh rename the cache key", final: "Rename the cache key.")
        do {
            let db = try SQLiteDB(path: url.path)
            try db.exec("PRAGMA user_version=1;")
            try insertV1(oldBuild, into: db)
        }
        let store = try HistoryStore(url: url, calendar: calendar)
        let probe = try SQLiteDB(path: url.path)
        #expect(HistoryMigrations.userVersion(probe) == 2)
        let report = await store.insights(range: .week, now: now)       // backfills first
        #expect(report.corrections.all.takes == 2 && report.corrections.all.removed == 1)
        #expect(await store.backfillMetrics() == 0)
        // Reopening a current database changes nothing.
        _ = try HistoryStore(url: url, calendar: calendar)
        #expect(try value(probe, "SELECT COUNT(*) FROM takes WHERE metrics_version = 1") == "2")
    }

    /// What an older build's upsert changes on a row that is already there: the v1 columns only.
    private func rewriteV1(_ record: HistoryRecord, in db: SQLiteDB) throws {
        try db.run("UPDATE takes SET status = ?, words = ?, final_text = ?, raw_text = ?, record_json = ? WHERE id = ?",
                   [.text(record.status.rawValue), .int(record.finalText.map(TextTools.wordCount) ?? 0),
                    .optional(record.finalText), .optional(record.rawText), .blob(try JSONEncoder().encode(record)),
                    .text(record.id.uuidString)])
    }

    @Test func rowsAnOlderBuildRewroteAreMeasuredAgainAtTheNextOpen() async throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "history.sqlite")
        // Two takes whose Whisper stage failed with nothing heard yet: written without text, measured as such.
        var old = take(ago: 40 * 86_400, raw: nil, final: nil, status: .failed)
        var recent = take(ago: 600, raw: nil, final: nil, status: .failed)
        old.droppedTextWords = nil
        recent.droppedTextWords = nil
        do {
            let store = try HistoryStore(url: url, calendar: calendar)
            try await store.upsert([old, recent])
        }
        // An older build opens the file and its retry delivers both, through the v1 columns.
        do {
            let db = try SQLiteDB(path: url.path)
            try db.exec("PRAGMA user_version=1;")
            for var record in [old, recent] {
                record.status = .copied
                record.rawText = "um so open the queue worker logs"
                record.finalText = "Open the queue worker logs."
                try rewriteV1(record, in: db)
            }
        }
        let store = try HistoryStore(url: url, calendar: calendar)
        let probe = try SQLiteDB(path: url.path)

        // Text retention sees the text the older build wrote, before any backfill.
        _ = await store.purge(audio: .days7, text: .days30, now: now)
        let cleared = try #require(await store.record(id: old.id))
        #expect(cleared.finalText == nil && cleared.rawText == nil)
        #expect(try value(probe, "SELECT raw_words || ',' || has_text FROM takes WHERE id = '\(old.id.uuidString)'")
            == "7,0")

        // Insights measure the take that keeps its text.
        #expect(await store.backfillMetrics() == 1)
        #expect(await store.backfillMetrics() == 0)
        let id = recent.id.uuidString
        #expect(try value(probe, "SELECT raw_words || ',' || removed_words || ',' || has_text FROM takes WHERE id = '\(id)'")
            == "7,2,1")
        _ = try HistoryStore(url: url, calendar: calendar)
        #expect(await store.backfillMetrics() == 0)
    }

    @Test func undecodableRowsGetADayAndAreNotRetried() async throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "history.sqlite")
        let broken = take(ago: 600, raw: "x", final: "x")
        do {
            let db = try SQLiteDB(path: url.path)
            try db.exec(Self.v1Schema)
            try insertV1(broken, into: db, json: Data("{not json".utf8))
        }
        let store = try HistoryStore(url: url, calendar: calendar)
        #expect(await store.backfillMetrics() == 1)
        #expect(await store.backfillMetrics() == 0)
        let probe = try SQLiteDB(path: url.path)
        #expect(try value(probe, "SELECT local_day FROM takes") == "2026-11-29")
    }

    @Test func countsSurviveTextRetention() async throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try HistoryStore(url: dir.appending(path: "history.sqlite"), calendar: calendar)
        let record = take(ago: 60, raw: "so like add a spinner to the sync button",
                          final: "Add a spinner to the sync button.")
        try await store.upsert(record, textRetention: .none)
        let stored = try #require(await store.record(id: record.id))
        #expect(stored.rawText == nil && stored.finalText == nil)

        // A later write without the text (audio archived) keeps the counts measured at the first write.
        try await store.upsert(stored)
        var summary = try #require(await store.summaries().first)
        #expect(summary.counts == TakeCounts(rawWords: 9, finalWords: 7, removedWords: 2, fillerWords: 1))
        #expect(summary.preview == nil && summary.words == 7)

        // Day-based retention keeps the row and its counts once the text is gone.
        let old = take(ago: 40 * 86_400, raw: "um deploy the edge function", final: "Deploy the edge function.")
        try await store.upsert(old)
        _ = await store.purge(audio: .days7, text: .days30, now: now)
        summary = try #require(await store.summaries().last)
        #expect(summary.id == old.id && summary.preview == nil)
        #expect(summary.counts?.removedWords == 1 && summary.counts?.fillerWords == 1)
    }
}
