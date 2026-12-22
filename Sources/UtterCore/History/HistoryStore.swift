import Foundation
import SQLite3

/// SQLite history through the system libsqlite3. WAL mode, file mode 0600. Schema v2 (SPEC 9.4, 9.9).
public actor HistoryStore {
    let db: SQLiteDB
    /// The calendar of local days (SPEC 9.10): a row's `local_day` is set from it when the row is first written.
    let calendar: Calendar

    /// Written on every upsert; `record_json` is the source of truth and the rest are copies for queries.
    static let columnList = [
        "id", "created_at", "status", "mode", "app_bundle_id", "app_name", "style", "audio_file", "audio_seconds",
        "voiced_seconds", "words", "final_text", "raw_text", "skip_reason", "fallback_reason", "total_ms",
        "whisper_ms", "cleanup_ms", "prompt_tokens", "completion_tokens", "dictionary_uses", "snippet_uses",
        "retry_after", "record_json",
        "local_day", "domain", "raw_words", "removed_words", "changed_words", "added_words", "filler_words",
        "finalize_ms", "encode_ms", "rules_ms", "guard_ms", "insert_ms", "has_text", "metrics_version",
    ]
    static let columns = columnList.joined(separator: ", ")

    /// The day a take was made never moves; measured counts survive a later write that no longer has the text.
    private static let upsertSQL: String = {
        let keepFirst: Set<String> = ["local_day"]
        let keepUnlessMeasured: Set<String> = ["raw_words", "removed_words", "changed_words", "added_words",
                                               "filler_words"]
        let updates = columnList.dropFirst().map { column in
            if keepFirst.contains(column) { return "\(column) = COALESCE(\(column), excluded.\(column))" }
            if keepUnlessMeasured.contains(column) { return "\(column) = COALESCE(excluded.\(column), \(column))" }
            return "\(column) = excluded.\(column)"
        }
        return "INSERT INTO takes (\(columns)) VALUES (\(marks(columnList.count)))"
            + " ON CONFLICT(id) DO UPDATE SET " + updates.joined(separator: ", ")
    }()

    /// Schema v1; `HistoryMigrations` adds the v2 columns.
    private static let schema = """
        CREATE TABLE IF NOT EXISTS takes (
          id TEXT PRIMARY KEY,
          created_at REAL NOT NULL,
          status TEXT NOT NULL,
          mode TEXT NOT NULL,
          app_bundle_id TEXT,
          app_name TEXT,
          style TEXT NOT NULL,
          audio_file TEXT,
          audio_seconds REAL NOT NULL DEFAULT 0,
          voiced_seconds REAL NOT NULL DEFAULT 0,
          words INTEGER NOT NULL DEFAULT 0,
          final_text TEXT,
          raw_text TEXT,
          skip_reason TEXT,
          fallback_reason TEXT,
          total_ms REAL,
          whisper_ms REAL,
          cleanup_ms REAL,
          prompt_tokens INTEGER,
          completion_tokens INTEGER,
          dictionary_uses INTEGER NOT NULL DEFAULT 0,
          snippet_uses INTEGER NOT NULL DEFAULT 0,
          retry_after REAL,
          record_json BLOB NOT NULL
        );
        CREATE INDEX IF NOT EXISTS takes_created ON takes(created_at DESC);
        CREATE INDEX IF NOT EXISTS takes_status ON takes(status, created_at DESC);
        """

    private static let settled = Array(HistoryRecord.settledStatuses)
    private static let retryable: [TakeStatus] = [.failed, .cancelled]
    /// Rows that never reached a final status; text retention deletes them whole.
    private static let unfinished: [TakeStatus] = [.failed, .cancelled, .recording, .processing]
    static let day: TimeInterval = 86_400

    /// `calendar` decides each new row's local day (tests pass a fixed time zone). The default follows the Mac's
    /// time zone as it changes, so a take made after a flight lands on the day it was made there.
    public init(url: URL, calendar: Calendar = .autoupdatingCurrent) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        db = try SQLiteDB(path: url.path)
        self.calendar = calendar
        // secure_delete zeroes deleted rows and scrubbed text instead of leaving them in free pages.
        try db.exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA secure_delete=ON;")
        try db.exec(Self.schema)
        try HistoryMigrations.migrate(db)
        AppPaths.protectFiles([url, URL(fileURLWithPath: url.path + "-wal"), URL(fileURLWithPath: url.path + "-shm")])
    }

    public func upsert(_ record: HistoryRecord) throws {
        try write(record, counts: TakeCounts.measure(record))
    }

    /// Writes `record` as `retention` allows (with `.none` a settled take keeps no text), after measuring its
    /// word counts from the full text, so Insights keep them (SPEC 9.9). The app writes every take through here.
    public func upsert(_ record: HistoryRecord, textRetention retention: TextRetention) throws {
        try write(record.applyingTextRetention(retention), counts: TakeCounts.measure(record))
    }

    /// nil `counts` keeps the counts the row already has.
    private func write(_ record: HistoryRecord, counts: TakeCounts?) throws {
        try db.run(Self.upsertSQL, try values(record, counts: counts))
    }

    /// Many rows in one transaction (imports, tests).
    public func upsert(_ records: [HistoryRecord]) throws {
        try db.exec("BEGIN")
        do {
            for record in records { try upsert(record) }
            try db.exec("COMMIT")
        } catch {
            try? db.exec("ROLLBACK")
            throw error
        }
    }

    public func record(id: TakeID) -> HistoryRecord? {
        records("SELECT record_json FROM takes WHERE id = ?", [.text(id.uuidString)]).first
    }

    public func latest(statuses: Set<TakeStatus>) -> HistoryRecord? {
        guard !statuses.isEmpty else { return nil }
        let list = statuses.map(\.rawValue)
        return records("SELECT record_json FROM takes WHERE status IN (\(Self.marks(list.count)))"
                       + " ORDER BY created_at DESC LIMIT 1", list.map(SQLValue.text)).first
    }

    public func query(_ query: HistoryQuery) -> [HistoryRecord] {
        var clauses: [String] = []
        var values: [SQLValue] = []
        if let search = query.search?.trimmingCharacters(in: .whitespacesAndNewlines), !search.isEmpty {
            let pattern = "%" + Self.escapeLike(search) + "%"
            clauses.append(#"(final_text LIKE ? ESCAPE '\' OR raw_text LIKE ? ESCAPE '\')"#)
            values += [.text(pattern), .text(pattern)]
        }
        if let statuses = query.statuses, !statuses.isEmpty {
            clauses.append("status IN (\(Self.marks(statuses.count)))")
            values += statuses.map { .text($0.rawValue) }
        }
        if let bundle = query.appBundleID {
            clauses.append("app_bundle_id = ?")
            values.append(.text(bundle))
        }
        if let since = query.since {
            clauses.append("created_at >= ?")
            values.append(.double(since.timeIntervalSince1970))
        }
        let filter = clauses.isEmpty ? "" : " WHERE " + clauses.joined(separator: " AND ")
        values += [.int(max(0, query.limit)), .int(max(0, query.offset))]
        return records("SELECT record_json FROM takes\(filter) ORDER BY created_at DESC LIMIT ? OFFSET ?", values)
    }

    /// Failed takes whose retryAfter has passed, newest first, created in the last 24 hours.
    public func pendingRetries(now: Date = Date()) -> [HistoryRecord] {
        let t = now.timeIntervalSince1970
        return records("SELECT record_json FROM takes WHERE status = 'failed' AND created_at >= ?"
                       + " AND (retry_after IS NULL OR retry_after <= ?) ORDER BY created_at DESC",
                       [.double(t - Self.day), .double(t)])
            .filter { $0.retryCount < 3 }
    }

    /// Launch: rows left in recording or processing become failed(interrupted).
    public func markInterrupted() -> [HistoryRecord] {
        let stuck = records("SELECT record_json FROM takes WHERE status IN ('recording', 'processing')")
        return stuck.compactMap { record in
            var r = record
            r.status = .failed
            r.failureReason = .interrupted
            return (try? upsert(r)) == nil ? nil : r
        }
    }

    /// Applies retention; returns audio file names (relative to the Audio directory) to delete.
    /// Past the text retention, rows that never finished are deleted and finished rows lose their text and audio
    /// but keep their time, app, timings and counts for Insights (SPEC 9.5).
    public func purge(audio: AudioRetention, text: TextRetention, now: Date = Date()) -> [String] {
        let t = now.timeIntervalSince1970
        var files: [String] = []

        if let days = text.days, days > 0 {
            let cutoff = t - Double(days) * Self.day
            let unfinished = Self.unfinished.map(\.rawValue)
            let filter = "created_at < ? AND status IN (\(Self.marks(unfinished.count)))"
            let values = [SQLValue.double(cutoff)] + unfinished.map(SQLValue.text)
            files += column("SELECT audio_file FROM takes WHERE \(filter) AND audio_file IS NOT NULL", values)
            try? db.run("DELETE FROM takes WHERE \(filter)", values)
            let old = records("SELECT record_json FROM takes WHERE created_at < ?"
                              + " AND (COALESCE(has_text, 1) = 1 OR audio_file IS NOT NULL)", [.double(cutoff)])
            for var record in old {
                let counts = TakeCounts.measure(record)
                if let file = record.audioFile { files.append(file) }
                record.audioFile = nil
                record.dropText()
                try? write(record, counts: counts)
            }
            // Rows still matching did not decode (a newer build's record, or damage) or could not be written;
            // they go whole, so their text and audio do not outlive the retention.
            let stuck = "created_at < ? AND (COALESCE(has_text, 1) = 1 OR audio_file IS NOT NULL)"
            files += column("SELECT audio_file FROM takes WHERE \(stuck) AND audio_file IS NOT NULL", [.double(cutoff)])
            try? db.run("DELETE FROM takes WHERE \(stuck)", [.double(cutoff)])
        }

        if let days = audio.days {
            let cutoff = t - Double(days) * Self.day
            let settled = Self.settled.map(\.rawValue)
            let waiting = Self.retryable.map(\.rawValue)
            let sql = "SELECT record_json FROM takes WHERE audio_file IS NOT NULL AND ("
                + "(status IN (\(Self.marks(settled.count))) AND created_at < ?)"
                + " OR (status IN (\(Self.marks(waiting.count))) AND created_at < ?))"
            let rows = records(sql, settled.map(SQLValue.text) + [.double(cutoff)]
                               + waiting.map(SQLValue.text) + [.double(min(cutoff, t - Self.day))])
            for var record in rows {
                if let file = record.audioFile { files.append(file) }
                record.audioFile = nil
                try? upsert(record)
            }
        }

        if text == .none {
            let settled = Self.settled.map(\.rawValue)
            let waiting = Self.retryable.map(\.rawValue)
            let sql = "SELECT record_json FROM takes WHERE COALESCE(has_text, 1) = 1 AND ("
                + "status IN (\(Self.marks(settled.count))) OR (status IN (\(Self.marks(waiting.count))) AND created_at < ?))"
            let rows = records(sql, settled.map(SQLValue.text) + waiting.map(SQLValue.text) + [.double(t - Self.day)])
            for var record in rows {
                let counts = TakeCounts.measure(record)
                record.dropText()
                try? write(record, counts: counts)
            }
        }
        truncateWAL()
        return files
    }

    public func delete(id: TakeID) throws {
        try db.run("DELETE FROM takes WHERE id = ?", [.text(id.uuidString)])
        truncateWAL()
    }

    /// The WAL still holds old page images until a checkpoint; truncating it drops removed text from disk.
    private func truncateWAL() {
        try? db.exec("PRAGMA wal_checkpoint(TRUNCATE);")
    }

    public func deleteAll() throws {
        try db.run("DELETE FROM takes")
        try db.exec("PRAGMA wal_checkpoint(TRUNCATE); VACUUM;")
    }

    public func stats(since: Date, until: Date = Date(), typingWPM: Int = 40) -> UsageStats {
        UsageStatsAggregator.stats(db: db, since: since, until: until, typingWPM: typingWPM)
    }

    /// Rows newer than the take, which is its index in the newest-first list; nil when the row is gone.
    public func position(of id: TakeID) -> Int? {
        guard let statement = try? db.prepare("""
            SELECT (SELECT COUNT(*) FROM takes WHERE created_at > t.created_at) FROM takes t WHERE t.id = ?
            """), (try? statement.bind([.text(id.uuidString)])) != nil, (try? statement.step()) == true
        else { return nil }
        return statement.int(0)
    }

    /// IDs of rows whose final or Whisper text contains `search`, newest first, from columns only (History search).
    public func matchingIDs(search: String, limit: Int = 2_000) -> [TakeID] {
        let text = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        let pattern = "%" + Self.escapeLike(text) + "%"
        let sql = #"SELECT id FROM takes WHERE (final_text LIKE ? ESCAPE '\' OR raw_text LIKE ? ESCAPE '\') "#
            + "ORDER BY created_at DESC LIMIT ?"
        guard let statement = try? db.prepare(sql),
              (try? statement.bind([.text(pattern), .text(pattern), .int(max(0, limit))])) != nil
        else { return [] }
        var out: [TakeID] = []
        while (try? statement.step()) == true {
            if let id = statement.text(0).flatMap(UUID.init(uuidString:)) { out.append(id) }
        }
        return out
    }

    /// Rows with one of `statuses`, every row for nil.
    public func count(statuses: Set<TakeStatus>? = nil) -> Int {
        let list = statuses.map { $0.map(\.rawValue) }
        if let list, list.isEmpty { return 0 }
        let filter = list.map { " WHERE status IN (\(Self.marks($0.count)))" } ?? ""
        guard let statement = try? db.prepare("SELECT COUNT(*) FROM takes" + filter),
              (try? statement.bind((list ?? []).map(SQLValue.text))) != nil, (try? statement.step()) == true
        else { return 0 }
        return statement.int(0)
    }

    // MARK: - Measured columns (SPEC 9.9)

    /// Fills the v2 columns of up to `limit` rows written before them (or by an older build) from their
    /// `record_json`; word counts only where the row still has its text. Returns the rows done, 0 when none
    /// are left. A row whose JSON no longer decodes gets its local day from `created_at` and is not retried.
    @discardableResult
    public func backfillMetrics(limit: Int = 500) -> Int {
        guard let statement = try? db.prepare("""
            SELECT id, created_at, record_json FROM takes
            WHERE metrics_version IS NULL OR metrics_version < ? LIMIT ?
            """), (try? statement.bind([.int(HistoryMigrations.metricsVersion), .int(max(1, limit))])) != nil
        else { return 0 }
        var rows: [(id: String, createdAt: Double, json: Data?)] = []
        while (try? statement.step()) == true {
            guard let id = statement.text(0) else { continue }
            rows.append((id, statement.double(1), statement.blob(2)))
        }
        guard !rows.isEmpty, (try? db.exec("BEGIN")) != nil else { return 0 }
        let decoder = JSONDecoder()
        do {
            for row in rows {
                let day = LocalDay(Date(timeIntervalSince1970: row.createdAt), calendar: calendar).description
                guard let data = row.json, let record = try? decoder.decode(HistoryRecord.self, from: data) else {
                    try db.run("UPDATE takes SET local_day = COALESCE(local_day, ?), metrics_version = ? WHERE id = ?",
                               [.text(day), .int(HistoryMigrations.metricsVersion), .text(row.id)])
                    continue
                }
                let counts = TakeCounts.measure(record)
                let t = record.timings
                try db.run("""
                    UPDATE takes SET local_day = COALESCE(local_day, ?), domain = ?,
                      raw_words = COALESCE(?, raw_words), removed_words = COALESCE(?, removed_words),
                      changed_words = COALESCE(?, changed_words), added_words = COALESCE(?, added_words),
                      filler_words = COALESCE(?, filler_words), finalize_ms = ?, encode_ms = ?, rules_ms = ?,
                      guard_ms = ?, insert_ms = ?, has_text = ?, metrics_version = ?
                    WHERE id = ?
                    """, [.text(day), .optional(record.domain), .optional(counts?.rawWords),
                          .optional(counts?.removedWords), .optional(counts?.changedWords),
                          .optional(counts?.addedWords), .optional(counts?.fillerWords), .optional(t.finalizeMs),
                          .optional(t.encodeMs), .optional(t.rulesMs), .optional(t.guardMs), .optional(t.insertMs),
                          .int(record.holdsText ? 1 : 0), .int(HistoryMigrations.metricsVersion), .text(row.id)])
            }
            try db.exec("COMMIT")
        } catch {
            try? db.exec("ROLLBACK")
            return 0
        }
        return rows.count
    }

    /// Runs `backfillMetrics` until no row is left. Insights and Home call it first, so a database from an older
    /// build is measured the first time it is read.
    public func backfillPending(batch: Int = 500) {
        var passes = 0
        while passes < 10_000, backfillMetrics(limit: batch) > 0 { passes += 1 }
    }

    /// Delivered dictation takes that still have both texts, newest first, for Teach Yapnip (SPEC 9.11).
    /// Columns only; whole-take snippets are left out.
    public func learningSamples(since: Date? = nil, limit: Int = 1_000) -> [LearnSample] {
        var sql = """
            SELECT id, created_at, raw_text, final_text FROM takes
            WHERE mode = 'dictation' AND status IN ('inserted', 'copied')
              AND raw_text IS NOT NULL AND raw_text != '' AND final_text IS NOT NULL AND final_text != ''
              AND (skip_reason IS NULL OR skip_reason != 'wholeTakeSnippet')
            """
        var values: [SQLValue] = []
        if let since {
            sql += " AND created_at >= ?"
            values.append(.double(since.timeIntervalSince1970))
        }
        sql += " ORDER BY created_at DESC LIMIT ?"
        values.append(.int(max(0, limit)))
        guard let statement = try? db.prepare(sql), (try? statement.bind(values)) != nil else { return [] }
        var out: [LearnSample] = []
        while (try? statement.step()) == true {
            guard let id = statement.text(0).flatMap(UUID.init(uuidString:)), let raw = statement.text(2),
                  let final = statement.text(3) else { continue }
            out.append(LearnSample(id: id, createdAt: Date(timeIntervalSince1970: statement.double(1)), raw: raw,
                                   final: final))
        }
        return out
    }

    // MARK: - Rows

    private func records(_ sql: String, _ values: [SQLValue] = []) -> [HistoryRecord] {
        guard let statement = try? db.prepare(sql), (try? statement.bind(values)) != nil else { return [] }
        let decoder = JSONDecoder()
        var out: [HistoryRecord] = []
        while (try? statement.step()) == true {
            if let data = statement.blob(0), let record = try? decoder.decode(HistoryRecord.self, from: data) {
                out.append(record)
            }
        }
        return out
    }

    private func column(_ sql: String, _ values: [SQLValue]) -> [String] {
        guard let statement = try? db.prepare(sql), (try? statement.bind(values)) != nil else { return [] }
        var out: [String] = []
        while (try? statement.step()) == true {
            if let value = statement.text(0) { out.append(value) }
        }
        return out
    }

    private func values(_ r: HistoryRecord, counts: TakeCounts?) throws -> [SQLValue] {
        let words = r.finalText.map(TextTools.wordCount) ?? r.droppedTextWords ?? 0
        let t = r.timings
        return [
            .text(r.id.uuidString), .double(r.createdAt.timeIntervalSince1970), .text(r.status.rawValue),
            .text(r.mode.rawValue), .optional(r.appBundleID), .optional(r.appName), .text(r.style.rawValue),
            .optional(r.audioFile), .double(r.audioSeconds), .double(r.voicedSeconds), .int(words),
            .optional(r.finalText), .optional(r.rawText), .optional(r.skipReason?.rawValue),
            .optional(r.fallbackReason?.rawValue), .optional(t.totalMs), .optional(t.whisperMs),
            .optional(t.cleanupMs), .optional(r.usage?.promptTokens), .optional(r.usage?.completionTokens),
            .int(r.dictionaryUses), .int(r.snippetUses), .optional(r.retryAfter?.timeIntervalSince1970),
            .blob(try JSONEncoder().encode(r)),
            .text(LocalDay(r.createdAt, calendar: calendar).description), .optional(r.domain),
            .optional(counts?.rawWords), .optional(counts?.removedWords), .optional(counts?.changedWords),
            .optional(counts?.addedWords), .optional(counts?.fillerWords),
            .optional(t.finalizeMs), .optional(t.encodeMs), .optional(t.rulesMs), .optional(t.guardMs),
            .optional(t.insertMs), .int(r.holdsText ? 1 : 0), .int(HistoryMigrations.metricsVersion),
        ]
    }

    private static func marks(_ count: Int) -> String { Array(repeating: "?", count: count).joined(separator: ",") }

    private static func escapeLike(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }
}
