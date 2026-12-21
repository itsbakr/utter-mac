import Foundation
import SQLite3

public enum LexiconImportError: Error, Equatable, Sendable {
    case notFound
    case unreadable(String)
}

public enum LexiconImport {
    public static var wisprFlowDatabase: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Wispr Flow/flow.sqlite", isDirectory: false)
    }

    /// Copies flow.sqlite and its -wal to a temp directory and reads Dictionary there (see `wisprFlowLexicon`).
    public static func wisprFlow(databaseURL: URL? = nil) throws -> [DictionaryEntry] {
        try wisprFlowLexicon(databaseURL: databaseURL).entries
    }

    /// Personal, non-deleted rows of Wispr's `Dictionary` table: words as entries and `isSnippet` rows as snippets.
    /// Team rows (a `teamDictionaryId` other than the zero UUID) are skipped. The original database is never opened.
    public static func wisprFlowLexicon(databaseURL: URL? = nil) throws -> Lexicon {
        let source = databaseURL ?? wisprFlowDatabase
        guard FileManager.default.fileExists(atPath: source.path) else { throw LexiconImportError.notFound }
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("utter-wispr-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: temp) }
        let copy = temp.appendingPathComponent("flow.sqlite")
        try FileManager.default.copyItem(at: source, to: copy)
        // The -shm index is not copied on purpose: a copy taken a moment after the -wal can describe frames the
        // copied -wal does not have. Without it SQLite rebuilds the index from the copied -wal.
        let wal = URL(fileURLWithPath: source.path + "-wal")
        if FileManager.default.fileExists(atPath: wal.path) {
            try FileManager.default.copyItem(at: wal, to: URL(fileURLWithPath: copy.path + "-wal"))
        }
        return try readWisprDictionary(at: copy)
    }

    /// "term,heard as 1;heard as 2" per line.
    /// Fields may be double-quoted; a first line whose first field is "term" is a header; # lines are comments.
    public static func csv(_ text: String) -> [DictionaryEntry] {
        var entries: [DictionaryEntry] = []
        var first = true
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
            let fields = csvFields(trimmed)
            defer { first = false }
            let term = LexiconFiles.clean(fields.first ?? "")
            if first && term.lowercased() == "term" { continue }
            guard !term.isEmpty, term.count <= LexiconFiles.maxTermLength else { continue }
            let heardAs = fields.count > 1 ? fields[1].split(separator: ";").map(String.init) : []
            entries.append(DictionaryEntry(term: term, heardAs: heardAs, source: .csvImport, createdAt: now()))
        }
        return LexiconFiles.normalize(entries)
    }

    /// One term per line; lines starting with # are ignored.
    public static func lines(_ text: String) -> [DictionaryEntry] {
        lines(text, source: .manual)
    }

    public static func lines(_ text: String, source: DictionaryEntry.Source) -> [DictionaryEntry] {
        let entries = text.split(whereSeparator: \.isNewline).compactMap { line -> DictionaryEntry? in
            let term = LexiconFiles.clean(String(line))
            guard !term.isEmpty, !term.hasPrefix("#"), term.count <= LexiconFiles.maxTermLength else { return nil }
            return DictionaryEntry(term: term, source: source, createdAt: now())
        }
        return LexiconFiles.normalize(entries)
    }

    /// The dictionary.json format, so an export can be imported again or replace the file.
    public static func exportJSON(_ entries: [DictionaryEntry]) throws -> Data {
        try LexiconFiles.encode(entries: LexiconFiles.normalize(entries))
    }

    /// Reads an exported file or a hand-written dictionary.json (a bare array of entries also works).
    public static func json(_ data: Data) throws -> [DictionaryEntry] {
        do {
            return LexiconFiles.normalize(try LexiconFiles.decodeEntries(data))
        } catch {
            throw LexiconImportError.unreadable(LexiconFiles.describe(error))
        }
    }

    /// A dictionary file picked by extension: `.json` (dictionary.json or an export), `.csv` ("term,heard as"),
    /// anything else one term per line.
    public static func file(at url: URL) throws -> [DictionaryEntry] {
        let data = try Data(contentsOf: url)
        switch url.pathExtension.lowercased() {
        case "json": return try json(data)
        case "csv": return csv(String(decoding: data, as: UTF8.self))
        default: return lines(String(decoding: data, as: UTF8.self))
        }
    }

    /// Adds `imported` to `existing`: a new term is appended; an existing term (any case) keeps its ID, spelling
    /// and source, gains the new variants and the star, and takes the higher use count.
    public static func merge(_ imported: [DictionaryEntry], into existing: [DictionaryEntry]) -> [DictionaryEntry] {
        var out = LexiconFiles.normalize(existing)
        for entry in LexiconFiles.normalize(imported) {
            if let i = out.firstIndex(where: { $0.term.lowercased() == entry.term.lowercased() }) {
                out[i].heardAs += entry.heardAs
                out[i].starred = out[i].starred || entry.starred
                out[i].useCount = max(out[i].useCount, entry.useCount)
                out[i].lastUsed = [out[i].lastUsed, entry.lastUsed].compactMap { $0 }.max()
            } else {
                var entry = entry
                if out.contains(where: { $0.id == entry.id }) { entry.id = UUID() }
                out.append(entry)
            }
        }
        return LexiconFiles.normalize(out)
    }

    // MARK: - Wispr Flow database

    private static let personalTeamID = "00000000-0000-0000-0000-000000000000"

    private static func readWisprDictionary(at url: URL) throws -> Lexicon {
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            sqlite3_close(db)
            throw LexiconImportError.unreadable("could not open the copy of flow.sqlite")
        }
        defer { sqlite3_close(db) }
        return try readWisprDictionary(db: db)
    }

    /// Words and snippets from an open Wispr Flow database (a temp copy, or the original opened read-only by
    /// `SnippetImport`).
    static func readWisprDictionary(db: OpaquePointer) throws -> Lexicon {
        let columns = Set(try rows(db, "PRAGMA table_info(\"Dictionary\")") { stmt in text(stmt, 1) ?? "" })
        guard columns.contains("phrase") else { throw LexiconImportError.unreadable("no Dictionary table") }
        func col(_ name: String, _ fallback: String) -> String { columns.contains(name) ? "\"\(name)\"" : fallback }
        let team = col("teamDictionaryId", "NULL")
        let sql = """
            SELECT phrase, \(col("replacement", "NULL")), \(col("frequencyUsed", "0")), \(col("lastUsed", "NULL")),
                   \(col("createdAt", "NULL")), \(col("isStarred", "0")), \(col("isSnippet", "0"))
            FROM "Dictionary"
            WHERE \(col("isDeleted", "0")) = 0 AND (\(team) IS NULL OR \(team) IN ('', '\(personalTeamID)'))
            ORDER BY \(col("frequencyUsed", "0")) DESC, phrase
            """

        var entries: [DictionaryEntry] = []
        var snippets: [Snippet] = []
        _ = try rows(db, sql) { stmt -> Void in
            let phrase = LexiconFiles.clean(text(stmt, 0) ?? "")
            guard !phrase.isEmpty else { return }
            let replacement = text(stmt, 1)
            let useCount = Int(sqlite3_column_int64(stmt, 2))
            let lastUsed = text(stmt, 3).flatMap(wisprDate)
            if sqlite3_column_int(stmt, 6) != 0 {
                guard let expansion = replacement, !expansion.isEmpty else { return }
                snippets.append(Snippet(trigger: phrase, expansion: expansion, useCount: useCount, lastUsed: lastUsed))
                return
            }
            let cleanedReplacement = LexiconFiles.clean(replacement ?? "")
            let term = cleanedReplacement.isEmpty ? phrase : cleanedReplacement
            guard term.count <= LexiconFiles.maxTermLength else { return }
            entries.append(DictionaryEntry(term: term, heardAs: term == phrase ? [] : [phrase],
                                           starred: sqlite3_column_int(stmt, 5) != 0, useCount: useCount,
                                           lastUsed: lastUsed, source: .wisprImport,
                                           createdAt: text(stmt, 4).flatMap(wisprDate) ?? now()))
        }
        return Lexicon(entries: LexiconFiles.normalize(entries), snippets: LexiconFiles.normalize(snippets))
    }

    private static func rows<T>(_ db: OpaquePointer, _ sql: String, _ map: (OpaquePointer) -> T) throws -> [T] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw LexiconImportError.unreadable(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        var out: [T] = []
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW: out.append(map(stmt))
            case SQLITE_DONE: return out
            default: throw LexiconImportError.unreadable(String(cString: sqlite3_errmsg(db)))
            }
        }
    }

    private static func text(_ stmt: OpaquePointer, _ index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL, let raw = sqlite3_column_text(stmt, index) else {
            return nil
        }
        return String(cString: raw)
    }

    /// Wispr stores dates as "2026-04-07 12:35:49.599 +00:00".
    static func wisprDate(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in ["yyyy-MM-dd HH:mm:ss.SSS ZZZZZ", "yyyy-MM-dd HH:mm:ss ZZZZZ", "yyyy-MM-dd'T'HH:mm:ss.SSSZZZZZ"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }

    // MARK: - CSV

    /// Splits one CSV line; double quotes group a field and "" is a literal quote.
    static func csvFields(_ line: String) -> [String] {
        var fields: [String] = []
        var field = ""
        var quoted = false
        var chars = line.makeIterator()
        while let c = chars.next() {
            switch (c, quoted) {
            case ("\"", true):
                if let next = chars.next() {
                    if next == "\"" { field.append("\"") } else {
                        quoted = false
                        if next == "," { fields.append(field); field = "" } else { field.append(next) }
                    }
                } else {
                    quoted = false
                }
            case ("\"", false) where field.trimmingCharacters(in: .whitespaces).isEmpty:
                field = ""
                quoted = true
            case (",", false):
                fields.append(field)
                field = ""
            default:
                field.append(c)
            }
        }
        fields.append(field)
        return fields.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func now() -> Date { LexiconFiles.wholeSeconds(Date()) }
}
