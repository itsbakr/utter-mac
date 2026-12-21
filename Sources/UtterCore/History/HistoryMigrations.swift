import Foundation

/// History schema v2 (SPEC 9.9): the columns Insights read without decoding `record_json`. Columns are added by
/// name, never by version number alone, because an older build that opens the file resets `user_version`.
enum HistoryMigrations {
    static let version = 2
    /// Bumped when the measured columns change meaning, so `backfillMetrics` measures old rows again.
    static let metricsVersion = 1

    static let addedColumns: [(name: String, type: String)] = [
        ("local_day", "TEXT"),
        ("domain", "TEXT"),
        ("raw_words", "INTEGER"),
        ("removed_words", "INTEGER"),
        ("changed_words", "INTEGER"),
        ("added_words", "INTEGER"),
        ("filler_words", "INTEGER"),
        ("finalize_ms", "REAL"),
        ("encode_ms", "REAL"),
        ("rules_ms", "REAL"),
        ("guard_ms", "REAL"),
        ("insert_ms", "REAL"),
        ("has_text", "INTEGER"),
        ("metrics_version", "INTEGER"),
    ]

    /// Adds the missing columns and the day index, then sets `user_version`. Safe to run on every open.
    /// When the columns exist but `user_version` is behind, an older build has opened the file and may have
    /// rewritten rows through the v1 columns only, so every row is measured again by the next backfill.
    static func migrate(_ db: SQLiteDB) throws {
        let previous = userVersion(db)
        let existing = Set(try names(db, "PRAGMA table_info(takes)"))
        let missing = addedColumns.filter { !existing.contains($0.name) }
        if !missing.isEmpty {
            try db.exec("BEGIN")
            do {
                for column in missing { try db.exec("ALTER TABLE takes ADD COLUMN \(column.name) \(column.type)") }
                try db.exec("COMMIT")
            } catch {
                try? db.exec("ROLLBACK")
                throw error
            }
        } else if previous < version {
            // A NULL has_text reads as "may hold text" for retention until the backfill measures the row.
            try db.exec("UPDATE takes SET metrics_version = NULL, has_text = NULL")
        }
        try db.exec("CREATE INDEX IF NOT EXISTS takes_day ON takes(local_day, status);"
                    + " PRAGMA user_version=\(version);")
    }

    static func userVersion(_ db: SQLiteDB) -> Int {
        guard let statement = try? db.prepare("PRAGMA user_version"), (try? statement.step()) == true else { return 0 }
        return statement.int(0)
    }

    private static func names(_ db: SQLiteDB, _ sql: String) throws -> [String] {
        let statement = try db.prepare(sql)
        var out: [String] = []
        while try statement.step() {
            if let name = statement.text(1) { out.append(name) }
        }
        return out
    }
}
