#if DEBUG
import Foundation
import os
import UtterCore

/// DEBUG builds can import a starter list once from a directory set in `UTTER_DEV_DICTIONARY_DIR`.
/// It holds `default_dictionary.txt` (one term per line) and optionally `heard_as.csv` (term,heard as).
enum DevDictionary {
    private static let doneKey = "debug.devDictionaryImported"

    static func importIfNeeded(into store: LexiconStore, log: Logger) {
        guard let path = ProcessInfo.processInfo.environment["UTTER_DEV_DICTIONARY_DIR"],
              !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !UserDefaults.standard.bool(forKey: doneKey) else { return }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        let terms = (try? LexiconImport.file(at: folder.appendingPathComponent("default_dictionary.txt"))) ?? []
        guard !terms.isEmpty else { return }
        let pairs = (try? LexiconImport.file(at: folder.appendingPathComponent("heard_as.csv"))) ?? []
        do {
            let replaced = try store.importReplacingSeed(LexiconImport.merge(pairs, into: terms))
            UserDefaults.standard.set(true, forKey: doneKey)
            log.notice("dev dictionary \(replaced ? "imported" : "skipped (already edited)", privacy: .public): \(terms.count, privacy: .public) terms, \(pairs.count, privacy: .public) heard-as rows")
        } catch {
            log.error("dev dictionary import failed")
        }
    }
}
#endif
