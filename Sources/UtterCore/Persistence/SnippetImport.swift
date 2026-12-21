import Foundation
import SQLite3

/// Snippets in and out (SPEC 9.12): Wispr Flow's snippets, CSV and JSON files, JSON export, and a plan that
/// sorts an import into new snippets, unchanged ones and conflicts before anything is saved.
public enum SnippetImport {
    /// What to do with an imported snippet whose trigger is already in use with a different expansion.
    public enum Duplicates: Sendable { case keepExisting, replaceExisting }

    public struct Conflict: Sendable, Equatable, Identifiable {
        public var existing: Snippet
        public var imported: Snippet
        public var id: UUID { existing.id }
    }

    public struct Plan: Sendable, Equatable {
        /// Triggers not in use yet.
        public var new: [Snippet] = []
        /// Same trigger, different expansion.
        public var conflicts: [Conflict] = []
        /// Same trigger and expansion: nothing to do.
        public var unchanged: [Snippet] = []
        /// Rows without a trigger or expansion, or with an expansion over 4,000 characters.
        public var skipped = 0

        public var isEmpty: Bool { new.isEmpty && conflicts.isEmpty }
    }

    /// Rows read from a source, before they are compared with the current snippets.
    public struct Batch: Sendable, Equatable {
        public var snippets: [Snippet]
        public var skipped: Int

        public init(snippets: [Snippet], skipped: Int = 0) {
            self.snippets = snippets
            self.skipped = skipped
        }
    }

    // MARK: - Sources

    /// Personal snippets of Wispr Flow (`Dictionary` rows with `isSnippet` set), read from `flow.sqlite` in place.
    /// It is opened with `mode=ro&readonly_shm=1` when its WAL and shared-memory files exist (the -shm is mapped
    /// read-only, or SQLite builds a private index from the WAL when no other process holds it), else, or when
    /// that fails, with `immutable=1`. No Wispr Flow file is written. Use counts are not carried over.
    public static func wisprFlow(databaseURL: URL? = nil) throws -> Batch {
        let url = databaseURL ?? LexiconImport.wisprFlowDatabase
        guard FileManager.default.fileExists(atPath: url.path) else { throw LexiconImportError.notFound }
        let fm = FileManager.default
        let hasWAL = fm.fileExists(atPath: url.path + "-wal") && fm.fileExists(atPath: url.path + "-shm")
        var lastError: Error = LexiconImportError.unreadable("could not open flow.sqlite")
        for parameters in (hasWAL ? ["mode=ro&readonly_shm=1"] : []) + ["mode=ro&immutable=1"] {
            do {
                let lexicon = try withReadOnly(url, parameters: parameters) { try LexiconImport.readWisprDictionary(db: $0) }
                return validated(lexicon.snippets.map { Snippet(trigger: $0.trigger, expansion: $0.expansion) })
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    /// "trigger,expansion" per record (RFC 4180: quoted fields may hold commas, quotes as "" and line breaks).
    /// A first record whose first field is "trigger", "phrase" or "shortcut" is a header.
    public static func csv(_ text: String) -> Batch {
        var records = csvRecords(text)
        if let header = records.first?.first?.trimmingCharacters(in: .whitespaces).lowercased(),
           ["trigger", "phrase", "shortcut", "snippet"].contains(header) {
            records.removeFirst()
        }
        var skipped = 0
        var snippets: [Snippet] = []
        for record in records where !record.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            guard record.count >= 2 else {
                skipped += 1
                continue
            }
            let expansion = record[1...].joined(separator: ",").trimmingCharacters(in: .whitespaces)
            snippets.append(Snippet(trigger: record[0], expansion: expansion))
        }
        var batch = validated(snippets)
        batch.skipped += skipped
        return batch
    }

    /// `snippets.json` or an export, a bare array, or objects using Wispr-style keys (`phrase` and
    /// `replacement`, also `shortcut` and `text`). IDs, use counts and dates are kept when present.
    public static func json(_ data: Data) throws -> Batch {
        guard let object = try? JSONSerialization.jsonObject(with: data) else {
            throw LexiconImportError.unreadable("not JSON")
        }
        let list: [Any]
        if let array = object as? [Any] {
            list = array
        } else if let file = object as? [String: Any], let array = (file["snippets"] ?? file["entries"]) as? [Any] {
            list = array
        } else {
            throw LexiconImportError.unreadable("no snippets list")
        }
        var skipped = 0
        var snippets: [Snippet] = []
        for item in list {
            guard let fields = item as? [String: Any],
                  let trigger = ["trigger", "phrase", "shortcut"].lazy.compactMap({ fields[$0] as? String }).first,
                  let expansion = ["expansion", "replacement", "text"].lazy.compactMap({ fields[$0] as? String }).first
            else {
                skipped += 1
                continue
            }
            snippets.append(Snippet(id: (fields["id"] as? String).flatMap(UUID.init(uuidString:)) ?? UUID(),
                                    trigger: trigger, expansion: expansion,
                                    useCount: (fields["useCount"] as? Int) ?? 0,
                                    lastUsed: (fields["lastUsed"] as? String).flatMap { try? Date.ISO8601FormatStyle().parse($0) }))
        }
        var batch = validated(snippets)
        batch.skipped += skipped
        return batch
    }

    /// A file picked by extension: `.json`, else CSV.
    public static func file(at url: URL) throws -> Batch {
        let data = try Data(contentsOf: url)
        return url.pathExtension.lowercased() == "json" ? try json(data) : csv(String(decoding: data, as: UTF8.self))
    }

    /// The `snippets.json` format, so an export can be imported again or replace the file.
    public static func exportJSON(_ snippets: [Snippet]) throws -> Data {
        try LexiconFiles.encode(snippets: LexiconFiles.normalize(snippets))
    }

    // MARK: - Duplicates

    /// Triggers compare as spoken: lowercase words of letters and digits ("My link." equals "my link").
    public static func triggerKey(_ trigger: String) -> String { TextTools.phraseKey(trigger) }

    public static func plan(_ batch: Batch, into existing: [Snippet]) -> Plan {
        var plan = Plan(skipped: batch.skipped)
        var current: [String: Snippet] = [:]
        for snippet in existing where current[triggerKey(snippet.trigger)] == nil {
            current[triggerKey(snippet.trigger)] = snippet
        }
        var seen = Set<String>()
        for snippet in batch.snippets {
            let key = triggerKey(snippet.trigger)
            guard seen.insert(key).inserted else {
                plan.skipped += 1
                continue
            }
            if let match = current[key] {
                if match.expansion == snippet.expansion {
                    plan.unchanged.append(snippet)
                } else {
                    plan.conflicts.append(Conflict(existing: match, imported: snippet))
                }
            } else {
                plan.new.append(snippet)
            }
        }
        return plan
    }

    /// The snippets to save: `existing` in order (conflicts updated in place when replacing, keeping their ID,
    /// trigger spelling and use count), then the new ones.
    public static func apply(_ plan: Plan, to existing: [Snippet], duplicates: Duplicates) -> [Snippet] {
        var out = existing
        if duplicates == .replaceExisting {
            for conflict in plan.conflicts {
                guard let i = out.firstIndex(where: { $0.id == conflict.existing.id }) else { continue }
                out[i].expansion = conflict.imported.expansion
            }
        }
        var ids = Set(out.map(\.id))
        for var snippet in plan.new {
            if !ids.insert(snippet.id).inserted {
                snippet.id = UUID()
                ids.insert(snippet.id)
            }
            out.append(snippet)
        }
        return LexiconFiles.normalize(out)
    }

    // MARK: - Helpers

    /// Cleans triggers and drops rows the store would refuse.
    private static func validated(_ snippets: [Snippet]) -> Batch {
        var batch = Batch(snippets: [])
        for var snippet in snippets {
            snippet.trigger = LexiconFiles.clean(snippet.trigger)
            guard !snippet.trigger.isEmpty, TextTools.hasAlphanumeric(snippet.trigger),
                  !snippet.expansion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  snippet.expansion.count <= LexiconFiles.maxExpansionLength else {
                batch.skipped += 1
                continue
            }
            batch.snippets.append(snippet)
        }
        return batch
    }

    /// Opens `url` through a `file:` URI with `parameters`, runs `body`, closes. Open and read errors both throw,
    /// because SQLite reports a locked or unreadable WAL only at the first read.
    private static func withReadOnly<T>(_ url: URL, parameters: String,
                                        _ body: (OpaquePointer) throws -> T) throws -> T {
        var db: OpaquePointer?
        let uri = url.standardizedFileURL.absoluteString + "?" + parameters
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK, let db else {
            sqlite3_close(db)
            throw LexiconImportError.unreadable("could not open flow.sqlite")
        }
        defer { sqlite3_close(db) }
        return try body(db)
    }

    /// RFC 4180 records: fields split at commas outside quotes, records at line breaks outside quotes. Fields
    /// keep their spaces, so an unquoted expansion with commas can be joined back as written.
    static func csvRecords(_ text: String) -> [[String]] {
        var records: [[String]] = []
        var record: [String] = []
        var field = ""
        var quoted = false
        var atFieldStart = true
        var chars = Array(text.replacingOccurrences(of: "\r\n", with: "\n"))[...]
        while let c = chars.popFirst() {
            if quoted {
                if c == "\"" {
                    if chars.first == "\"" {
                        field.append("\"")
                        chars.removeFirst()
                    } else {
                        quoted = false
                    }
                } else {
                    field.append(c)
                }
                continue
            }
            switch c {
            case "\"" where atFieldStart || field.trimmingCharacters(in: .whitespaces).isEmpty:
                field = ""
                quoted = true
                atFieldStart = false
            case ",":
                record.append(field)
                field = ""
                atFieldStart = true
            case "\n", "\r":
                record.append(field)
                records.append(record)
                record = []
                field = ""
                atFieldStart = true
            default:
                field.append(c)
                atFieldStart = false
            }
        }
        if !field.isEmpty || !record.isEmpty {
            record.append(field)
            records.append(record)
        }
        return records
    }
}
