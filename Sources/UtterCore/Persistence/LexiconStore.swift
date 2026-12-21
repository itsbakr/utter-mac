import Foundation
import Synchronization

public enum LexiconStoreError: Error, Equatable, Sendable {
    case emptyTerm
    /// Terms are at most `LexiconFiles.maxTermLength` characters.
    case termTooLong
    case emptyTrigger
    /// Snippet expansions are at most `LexiconFiles.maxExpansionLength` characters.
    case expansionTooLong
    /// The file does not parse, so a write that adds to it would replace the hand edit with the last good list.
    case dictionaryUnreadable
    case snippetsUnreadable
}

/// dictionary.json and snippets.json: hand-editable, reloaded when they change on disk.
public final class LexiconStore: Sendable {
    private struct State {
        var lexicon = Lexicon.empty
        /// Use counts changed in memory since the last write.
        var usePending = false
        var lastUseWrite = Date.distantPast
        var flushScheduled = false
        /// Set while a file fails to parse. Automatic writes (use counts) skip that file and writes that add to it
        /// (`teach`, `merge`, `add(snippets:)`) throw until it is fixed or saved whole with `save`, so a hand edit in
        /// progress is never clobbered.
        var dictionaryProblem: String?
        var snippetsProblem: String?
        var onChange: (@Sendable (Lexicon) -> Void)?
    }

    /// Use counts reach disk at most this often.
    public static let useWriteInterval: TimeInterval = 30

    public let dictionaryURL: URL
    public let snippetsURL: URL
    private let state = Mutex(State())
    private let watcher: LexiconFileWatcher
    private let queue = DispatchQueue(label: "utter.lexicon", qos: .utility)

    public init(dictionaryURL: URL = AppPaths.dictionary, snippetsURL: URL = AppPaths.snippets) {
        self.dictionaryURL = dictionaryURL
        self.snippetsURL = snippetsURL
        watcher = LexiconFileWatcher(files: [dictionaryURL, snippetsURL])
    }

    public var snapshot: Lexicon { state.withLock { $0.lexicon } }

    /// A short description of the last file that failed to parse (shown in the Dictionary window), nil when both are fine.
    public var problem: String? {
        state.withLock { s in
            let problems = [s.dictionaryProblem, s.snippetsProblem].compactMap { $0 }
            return problems.isEmpty ? nil : problems.joined(separator: "\n")
        }
    }

    /// Loads both files; seeds the dictionary from Resources/Seeds/dictionary_seed.txt when it is missing.
    /// A file that exists but does not parse keeps the previous in-memory values and is never overwritten automatically.
    @discardableResult public func load() -> Lexicon {
        state.withLock { s in
            loadLocked(&s, seedIfMissing: true)
            return s.lexicon
        }
    }

    public func save(entries: [DictionaryEntry]) throws {
        try mutate { s in
            s.lexicon.entries = LexiconFiles.normalize(entries)
            try writeDictionary(&s)
        }
    }

    public func save(snippets: [Snippet]) throws {
        try mutate { s in
            let cleaned = LexiconFiles.normalize(snippets)
            if cleaned.contains(where: { $0.trigger.isEmpty }) { throw LexiconStoreError.emptyTrigger }
            if cleaned.contains(where: { $0.expansion.count > LexiconFiles.maxExpansionLength }) {
                throw LexiconStoreError.expansionTooLong
            }
            s.lexicon.snippets = cleaned
            try writeSnippets(&s)
        }
    }

    /// Adds the term, or adds `heardAs` to an existing entry with the same term.
    /// Terms match case-insensitively and take the taught spelling. A variant moves here from any other entry,
    /// and a taught term stops being a variant of another entry, so the newest fix wins.
    public func teach(term: String, heardAs: String?, source: DictionaryEntry.Source) throws {
        let term = LexiconFiles.clean(term)
        guard !term.isEmpty else { throw LexiconStoreError.emptyTerm }
        guard term.count <= LexiconFiles.maxTermLength else { throw LexiconStoreError.termTooLong }
        let variant = heardAs.map(LexiconFiles.clean).flatMap { $0.isEmpty || $0 == term ? nil : $0 }
        try mutate { s in
            guard s.dictionaryProblem == nil else { throw LexiconStoreError.dictionaryUnreadable }
            var entries = s.lexicon.entries
            let lowered = Set([term.lowercased()] + (variant.map { [$0.lowercased()] } ?? []))
            for i in entries.indices where entries[i].term.lowercased() != term.lowercased() {
                entries[i].heardAs.removeAll { lowered.contains($0.lowercased()) }
            }
            if let i = entries.firstIndex(where: { $0.term.lowercased() == term.lowercased() }) {
                entries[i].term = term
                if let variant { entries[i].heardAs.append(variant) }
            } else {
                entries.append(DictionaryEntry(term: term, heardAs: variant.map { [$0] } ?? [], source: source,
                                               createdAt: Date()))
            }
            s.lexicon.entries = LexiconFiles.normalize(entries)
            try writeDictionary(&s)
        }
    }

    /// Adds imported entries (from the review sheet): new terms are appended, existing ones gain the variants.
    public func merge(imported: [DictionaryEntry]) throws {
        try mutate { s in
            guard s.dictionaryProblem == nil else { throw LexiconStoreError.dictionaryUnreadable }
            s.lexicon.entries = LexiconImport.merge(imported, into: s.lexicon.entries)
            try writeDictionary(&s)
        }
    }

    /// Adds imported snippets after the current ones (see `newSnippets`) and returns how many were added.
    @discardableResult
    public func add(snippets imported: [Snippet]) throws -> Int {
        var added = 0
        try mutate { s in
            guard s.snippetsProblem == nil else { throw LexiconStoreError.snippetsUnreadable }
            let new = Self.newSnippets(imported, beside: s.lexicon.snippets)
            guard !new.isEmpty else { return }
            s.lexicon.snippets = LexiconFiles.normalize(s.lexicon.snippets + new)
            try writeSnippets(&s)
            added = new.count
        }
        return added
    }

    /// The imported snippets worth adding beside `existing`. A trigger in use already keeps the user's text and a
    /// repeat within the import is dropped (triggers compare as spoken, as in `SnippetImport.plan`); so is a row the
    /// store would refuse, such as an expansion over `LexiconFiles.maxExpansionLength` characters.
    public static func newSnippets(_ imported: [Snippet], beside existing: [Snippet]) -> [Snippet] {
        let valid = imported.filter { snippet in
            TextTools.hasAlphanumeric(LexiconFiles.clean(snippet.trigger))
                && !snippet.expansion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && snippet.expansion.count <= LexiconFiles.maxExpansionLength
        }
        return SnippetImport.plan(SnippetImport.Batch(snippets: valid), into: existing).new
    }

    /// Replaces a dictionary that still holds only the untouched seed (or nothing) with `imported`, keeping
    /// seed terms the import lacks at the end, so the imported ranking decides the Whisper prompt order.
    /// Returns false and changes nothing once the user has added, used or edited a term.
    @discardableResult
    public func importReplacingSeed(_ imported: [DictionaryEntry]) throws -> Bool {
        var replaced = false
        try mutate { s in
            let untouched = s.lexicon.entries.allSatisfy { $0.source == .seed && $0.useCount == 0 && !$0.starred }
            guard untouched, !imported.isEmpty, s.dictionaryProblem == nil else { return }
            s.lexicon.entries = LexiconImport.merge(s.lexicon.entries, into: imported)
            try writeDictionary(&s)
            replaced = true
        }
        return replaced
    }

    public func recordUse(entries: [UUID], snippets: [UUID], at now: Date = Date()) {
        guard !entries.isEmpty || !snippets.isEmpty else { return }
        let when = LexiconFiles.wholeSeconds(now)
        let delay: TimeInterval? = state.withLock { s in
            var changed = false
            for id in entries {
                guard let i = s.lexicon.entries.firstIndex(where: { $0.id == id }) else { continue }
                s.lexicon.entries[i].useCount += 1
                s.lexicon.entries[i].lastUsed = when
                changed = true
            }
            for id in snippets {
                guard let i = s.lexicon.snippets.firstIndex(where: { $0.id == id }) else { continue }
                s.lexicon.snippets[i].useCount += 1
                s.lexicon.snippets[i].lastUsed = when
                changed = true
            }
            guard changed else { return nil }
            s.usePending = true
            guard !s.flushScheduled else { return nil }
            s.flushScheduled = true
            return max(0, Self.useWriteInterval - now.timeIntervalSince(s.lastUseWrite))
        }
        if let delay {
            queue.asyncAfter(deadline: .now() + delay) { [weak self] in self?.flush() }
        }
    }

    /// Writes pending use counts now (call at quit).
    public func flush() {
        state.withLock { s in
            s.flushScheduled = false
            guard s.usePending else { return }
            if s.dictionaryProblem == nil { try? writeDictionary(&s) }
            if s.snippetsProblem == nil { try? writeSnippets(&s) }
            s.usePending = false
            s.lastUseWrite = Date()
        }
    }

    /// Watches both files (and their directories, for atomic replaces). `onChange` gets the new `Lexicon` whenever
    /// the snapshot changes: right after a save or teach through this store, and about 150 ms after an outside
    /// edit settles. Use counts alone do not publish.
    public func startWatching(onChange: @escaping @Sendable (Lexicon) -> Void) {
        state.withLock { $0.onChange = onChange }
        watcher.start { [weak self] in self?.reloadFromDisk() }
    }

    public func stopWatching() {
        watcher.stop()
        state.withLock { $0.onChange = nil }
    }

    // MARK: - Internals

    /// Runs `body` under the lock; when it throws (a failed write), memory is rolled back so it never differs from disk.
    private func mutate(_ body: (inout State) throws -> Void) throws {
        let (lexicon, handler) = try state.withLock { s in
            let before = s
            do {
                try body(&s)
            } catch {
                s = before
                throw error
            }
            return (s.lexicon, s.lexicon == before.lexicon ? nil : s.onChange)
        }
        handler?(lexicon)
    }

    private func reloadFromDisk() {
        let (lexicon, handler) = state.withLock { s in
            let before = s.lexicon
            loadLocked(&s, seedIfMissing: false)
            return (s.lexicon, s.lexicon == before ? nil : s.onChange)
        }
        handler?(lexicon)
    }

    /// A missing file seeds (dictionary) or starts empty (snippets) at launch; while watching, a missing file is
    /// treated as a transient state of an editor's atomic save and ignored.
    private func loadLocked(_ s: inout State, seedIfMissing: Bool) {
        let fm = FileManager.default

        if fm.fileExists(atPath: dictionaryURL.path) {
            do {
                s.lexicon.entries = LexiconFiles.normalize(try LexiconFiles.decodeEntries(Data(contentsOf: dictionaryURL)))
                s.dictionaryProblem = nil
            } catch {
                s.dictionaryProblem = "\(dictionaryURL.lastPathComponent): \(LexiconFiles.describe(error))"
            }
        } else if seedIfMissing {
            s.lexicon.entries = seedEntries()
            try? writeDictionary(&s)
        }

        if fm.fileExists(atPath: snippetsURL.path) {
            do {
                s.lexicon.snippets = LexiconFiles.normalize(try LexiconFiles.decodeSnippets(Data(contentsOf: snippetsURL)))
                s.snippetsProblem = nil
            } catch {
                s.snippetsProblem = "\(snippetsURL.lastPathComponent): \(LexiconFiles.describe(error))"
            }
        } else if seedIfMissing {
            s.lexicon.snippets = []
            try? writeSnippets(&s)
        }
    }

    /// `Bundle.module` is touched only here, when a seed is needed.
    private func seedEntries() -> [DictionaryEntry] {
        guard let url = Bundle.module.url(forResource: "dictionary_seed", withExtension: "txt", subdirectory: "Seeds"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return LexiconImport.lines(text, source: .seed)
    }

    private func writeDictionary(_ s: inout State) throws {
        try ensureParent(of: dictionaryURL)
        try AppPaths.writeProtected(LexiconFiles.encode(entries: s.lexicon.entries), to: dictionaryURL)
        s.dictionaryProblem = nil
    }

    private func writeSnippets(_ s: inout State) throws {
        try ensureParent(of: snippetsURL)
        try AppPaths.writeProtected(LexiconFiles.encode(snippets: s.lexicon.snippets), to: snippetsURL)
        s.snippetsProblem = nil
    }

    private func ensureParent(of url: URL) throws {
        let dir = url.deletingLastPathComponent()
        guard !FileManager.default.fileExists(atPath: dir.path) else { return }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }
}

// MARK: - File format

/// The JSON format of dictionary.json and snippets.json (SPEC 9.6), shared with import and export.
/// Decoding is lenient so hand edits work: only `term` (or `trigger` and `expansion`) is required.
enum LexiconFiles {
    static let version = 1
    static let maxTermLength = 60
    static let maxExpansionLength = 4_000

    private struct DictionaryFile: Encodable {
        var version: Int
        var entries: [DictionaryEntry]
    }

    private struct SnippetsFile: Encodable {
        var version: Int
        var snippets: [Snippet]
    }

    private struct LooseDictionaryFile: Decodable {
        var entries: [LooseEntry]
    }

    private struct LooseSnippetsFile: Decodable {
        var snippets: [LooseSnippet]
    }

    private struct LooseEntry: Decodable {
        var entry: DictionaryEntry

        private enum Key: String, CodingKey { case id, term, heardAs, starred, useCount, lastUsed, source, createdAt }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Key.self)
            let term = try c.decode(String.self, forKey: .term)
            let heardAs = (try? c.decodeIfPresent([String].self, forKey: .heardAs))
                ?? (try? c.decodeIfPresent(String.self, forKey: .heardAs)).map { [$0] } ?? []
            entry = DictionaryEntry(
                id: (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? stableID(term),
                term: term,
                heardAs: heardAs,
                starred: (try? c.decodeIfPresent(Bool.self, forKey: .starred)) ?? false,
                useCount: (try? c.decodeIfPresent(Int.self, forKey: .useCount)) ?? 0,
                lastUsed: try? c.decodeIfPresent(Date.self, forKey: .lastUsed),
                source: (try? c.decodeIfPresent(DictionaryEntry.Source.self, forKey: .source)) ?? .manual,
                createdAt: (try? c.decodeIfPresent(Date.self, forKey: .createdAt)) ?? wholeSeconds(Date()))
        }
    }

    private struct LooseSnippet: Decodable {
        var snippet: Snippet

        private enum Key: String, CodingKey { case id, trigger, expansion, useCount, lastUsed }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Key.self)
            let trigger = try c.decode(String.self, forKey: .trigger)
            snippet = Snippet(
                id: (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? stableID("snippet:" + trigger),
                trigger: trigger,
                expansion: try c.decode(String.self, forKey: .expansion),
                useCount: (try? c.decodeIfPresent(Int.self, forKey: .useCount)) ?? 0,
                lastUsed: try? c.decodeIfPresent(Date.self, forKey: .lastUsed))
        }
    }

    static func encode(entries: [DictionaryEntry]) throws -> Data {
        try encoder.encode(DictionaryFile(version: version, entries: entries)) + Data("\n".utf8)
    }

    static func encode(snippets: [Snippet]) throws -> Data {
        try encoder.encode(SnippetsFile(version: version, snippets: snippets)) + Data("\n".utf8)
    }

    /// Accepts `{"version": 1, "entries": [...]}` or a bare array of entries.
    static func decodeEntries(_ data: Data) throws -> [DictionaryEntry] {
        let decoder = makeDecoder()
        return try either { try decoder.decode(LooseDictionaryFile.self, from: data).entries.map(\.entry) }
            or: { try decoder.decode([LooseEntry].self, from: data).map(\.entry) }
    }

    static func decodeSnippets(_ data: Data) throws -> [Snippet] {
        let decoder = makeDecoder()
        return try either { try decoder.decode(LooseSnippetsFile.self, from: data).snippets.map(\.snippet) }
            or: { try decoder.decode([LooseSnippet].self, from: data).map(\.snippet) }
    }

    /// The wrapped form, else the bare array. When both fail, the error is the one for the shape the file has:
    /// the bare array failing at the top level means the file is wrapped, so its own error names the entry.
    private static func either<T>(_ wrapped: () throws -> T, or bare: () throws -> T) throws -> T {
        do {
            return try wrapped()
        } catch let wrappedError {
            do {
                return try bare()
            } catch DecodingError.typeMismatch(_, let context) where context.codingPath.isEmpty {
                throw wrappedError
            }
        }
    }

    /// Trims, collapses inner whitespace, drops empty terms and duplicate variants, merges entries whose terms
    /// differ only in case, gives duplicate IDs a new one, and rounds dates to whole seconds (the file precision).
    static func normalize(_ entries: [DictionaryEntry]) -> [DictionaryEntry] {
        var out: [DictionaryEntry] = []
        var indexByTerm: [String: Int] = [:]
        var ids = Set<UUID>()
        for var entry in entries {
            entry.term = clean(entry.term)
            guard !entry.term.isEmpty else { continue }
            if let i = indexByTerm[entry.term.lowercased()] {
                out[i].heardAs += entry.heardAs
                out[i].starred = out[i].starred || entry.starred
                out[i].useCount += max(0, entry.useCount)
                out[i].lastUsed = [out[i].lastUsed, entry.lastUsed].compactMap { $0 }.max()
                out[i].createdAt = min(out[i].createdAt, entry.createdAt)
                continue
            }
            if ids.contains(entry.id) { entry.id = stableID(entry.term) }
            if ids.contains(entry.id) { entry.id = UUID() }
            ids.insert(entry.id)
            entry.useCount = max(0, entry.useCount)
            indexByTerm[entry.term.lowercased()] = out.count
            out.append(entry)
        }
        for i in out.indices {
            var seen = Set<String>()
            out[i].heardAs = out[i].heardAs.map(clean).filter { variant in
                !variant.isEmpty && variant != out[i].term && seen.insert(variant.lowercased()).inserted
            }
            out[i].lastUsed = out[i].lastUsed.map(wholeSeconds)
            out[i].createdAt = wholeSeconds(out[i].createdAt)
        }
        return out
    }

    /// Trims the trigger, drops duplicate triggers (first wins) and rounds dates; the expansion is kept as written.
    static func normalize(_ snippets: [Snippet]) -> [Snippet] {
        var seen = Set<String>()
        var ids = Set<UUID>()
        var out: [Snippet] = []
        for var snippet in snippets {
            snippet.trigger = clean(snippet.trigger)
            guard snippet.trigger.isEmpty || seen.insert(snippet.trigger.lowercased()).inserted else { continue }
            if !ids.insert(snippet.id).inserted {
                snippet.id = UUID()
                ids.insert(snippet.id)
            }
            snippet.useCount = max(0, snippet.useCount)
            snippet.lastUsed = snippet.lastUsed.map(wholeSeconds)
            out.append(snippet)
        }
        return out
    }

    /// Trims and collapses runs of whitespace to one space.
    static func clean(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    static func wholeSeconds(_ date: Date) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }

    /// A UUID derived from the text (two FNV-1a hashes), so entries added by hand without an `id` keep the same
    /// ID across reloads and use counts still match.
    static func stableID(_ text: String) -> UUID {
        func fnv(_ seed: UInt64) -> UInt64 {
            text.lowercased().utf8.reduce(seed) { ($0 ^ UInt64($1)) &* 0x0000_0100_0000_01B3 }
        }
        var bytes = withUnsafeBytes(of: fnv(0xCBF2_9CE4_8422_2325).bigEndian) { Array($0) }
            + withUnsafeBytes(of: fnv(0x84222325_CBF29CE4).bigEndian) { Array($0) }
        bytes[6] = (bytes[6] & 0x0F) | 0x80   // version 8 (custom)
        bytes[8] = (bytes[8] & 0x3F) | 0x80   // RFC 4122 variant
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case DecodingError.dataCorrupted(let context):
            let underlying = (context.underlyingError as NSError?)?.userInfo[NSDebugDescriptionErrorKey] as? String
            return underlying ?? context.debugDescription
        case DecodingError.keyNotFound(let key, let context):
            return "missing \"\(key.stringValue)\"\(at(context.codingPath))"
        case DecodingError.typeMismatch(_, let context), DecodingError.valueNotFound(_, let context):
            return "wrong value\(at(context.codingPath))"
        default:
            return "could not be read"
        }
    }

    /// " at entries[12].term", as the place is written in the file; empty at the top level.
    private static func at(_ keys: [CodingKey]) -> String {
        let path = keys.reduce(into: "") { out, key in
            if let index = key.intValue {
                out += "[\(index)]"
            } else {
                out += out.isEmpty ? key.stringValue : ".\(key.stringValue)"
            }
        }
        return path.isEmpty ? "" : " at \(path)"
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    /// ISO 8601 with or without fractional seconds, a plain date, or seconds since 1970.
    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let c = try decoder.singleValueContainer()
            if let seconds = try? c.decode(Double.self) { return Date(timeIntervalSince1970: seconds) }
            let text = try c.decode(String.self)
            let styles = [Date.ISO8601FormatStyle(), Date.ISO8601FormatStyle(includingFractionalSeconds: true),
                          Date.ISO8601FormatStyle().year().month().day()]
            for style in styles {
                if let date = try? style.parse(text) { return date }
            }
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "not an ISO 8601 date")
        }
        return decoder
    }
}

// MARK: - File watching

/// DispatchSource watchers on each file and on each parent directory. A directory event (an atomic replace,
/// a delete or a new file) reopens the file sources, because a replaced file has a new inode.
final class LexiconFileWatcher: Sendable {
    private struct State {
        var sources: [String: any DispatchSourceFileSystemObject] = [:]
        var handler: (@Sendable () -> Void)?
        var generation = 0
    }

    static let debounce: DispatchTimeInterval = .milliseconds(150)

    private let files: [URL]
    private let queue = DispatchQueue(label: "utter.lexicon.watch", qos: .utility)
    private let state = Mutex(State())

    init(files: [URL]) {
        self.files = files
    }

    deinit {
        stop()
    }

    func start(onChange: @escaping @Sendable () -> Void) {
        stop()
        state.withLock { $0.handler = onChange }
        queue.async { [weak self] in self?.arm() }
    }

    func stop() {
        let sources = state.withLock { s in
            defer {
                s.sources = [:]
                s.handler = nil
                s.generation += 1
            }
            return Array(s.sources.values)
        }
        sources.forEach { $0.cancel() }
    }

    /// Runs on `queue`. Opens a source for every watched path that exists and is not watched yet.
    private func arm() {
        let dirs = Set(files.map { $0.deletingLastPathComponent().standardizedFileURL.path })
        for path in dirs.sorted() + files.map(\.path) {
            guard state.withLock({ $0.handler != nil && $0.sources[path] == nil }) else { continue }
            let fd = open(path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let isDir = dirs.contains(path)
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd, eventMask: isDir ? [.write] : [.write, .extend, .delete, .rename, .attrib],
                queue: queue)
            source.setEventHandler { [weak self] in
                guard let self else { return }
                if isDir { return self.changed(closing: self.files.map(\.path)) }
                let events = self.state.withLock { $0.sources[path]?.data } ?? []
                self.changed(closing: events.isDisjoint(with: [.delete, .rename]) ? [] : [path])
            }
            source.setCancelHandler { close(fd) }
            // Check and insert under one lock: a `stop()` that ran since the check above must not leave
            // a live source (and its open descriptor) behind.
            let kept = state.withLock { s -> Bool in
                guard s.handler != nil, s.sources[path] == nil else { return false }
                s.sources[path] = source
                return true
            }
            source.resume()
            if !kept { source.cancel() }
        }
    }

    /// Runs on `queue`. Closes the sources of files that were deleted, renamed or (after a directory event) maybe
    /// replaced; the debounced `arm` reopens them on whatever file the path names by then.
    private func changed(closing paths: [String]) {
        let generation = state.withLock { s -> Int in
            for path in paths { s.sources.removeValue(forKey: path)?.cancel() }
            s.generation += 1
            return s.generation
        }
        queue.asyncAfter(deadline: .now() + Self.debounce) { [weak self] in
            guard let self, let handler = self.state.withLock({ $0.generation == generation ? $0.handler : nil })
            else { return }
            self.arm()
            handler()
        }
    }
}
