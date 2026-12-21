import Foundation
import SQLite3

/// A read-only connection to `meetings.sqlite` for the Hub's search (SPEC 14.15). WAL lets it read while
/// `MeetingStore` writes. Each search reads one snapshot so its matches and snippets see the same rows.
actor MeetingStoreReader {
    private let db: SQLiteDB

    /// Opens the file `MeetingStore` has prepared; throws `SQLiteError` when it cannot.
    init(path: String) throws {
        db = try SQLiteDB(path: path, readOnly: true)
    }

    func search(_ query: String, limit: Int, perMeeting: Int) throws -> [MeetingSearchHit] {
        do {
            try db.exec("BEGIN")
            defer { try? db.exec("COMMIT") }
            return try MeetingSearch.run(db, query: query, limit: limit, perMeeting: perMeeting)
        } catch let error as SQLiteError {
            throw MeetingStoreError.sqlite(error.code)
        } catch let error as MeetingStoreError {
            throw error
        } catch {
            throw MeetingStoreError.sqlite(SQLITE_ERROR)
        }
    }
}
