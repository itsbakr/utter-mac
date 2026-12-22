import Foundation
import SQLite3
import Synchronization
import Testing
@testable import UtterCore

/// Every test works in its own temp directory and uses fixture values only, never the real key or files.
@Suite(.timeLimit(.minutes(1))) struct PersistenceTests {
    let dir: URL

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("utter-persistence-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    private func cleanup() { try? FileManager.default.removeItem(at: dir) }

    private func mode(_ url: URL) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions]) as? NSNumber)?.intValue ?? -1
    }

    private func store() -> LexiconStore {
        LexiconStore(dictionaryURL: dir.appendingPathComponent("dictionary.json"),
                     snippetsURL: dir.appendingPathComponent("snippets.json"))
    }

    private func write(_ text: String, _ name: String) throws {
        try Data(text.utf8).write(to: dir.appendingPathComponent(name), options: .atomic)
    }

    // MARK: EnvFile

    @Test func liveAudioNeedsExplicitConsentAndAReadableWAV() throws {
        defer { cleanup() }
        let clip = dir.appendingPathComponent("sample.wav")
        let selected = ["UTTER_TEST_AUDIO_FILE": clip.path]
        var live = ["UTTER_LIVE_TESTS": "1"]
        #expect(LiveKey.sampleWAV(environment: live) == nil)
        live["UTTER_TEST_AUDIO_FILE"] = clip.path
        #expect(LiveKey.sampleWAV(environment: live) == nil)
        try write("placeholder", "sample.wav")
        #expect(LiveKey.sampleWAV(environment: selected) == nil)
        #expect(LiveKey.sampleWAV(environment: live)?.path == clip.path)
        try write("placeholder", "sample.txt")
        live["UTTER_TEST_AUDIO_FILE"] = dir.appendingPathComponent("sample.txt").path
        #expect(LiveKey.sampleWAV(environment: live) == nil)
    }

    @Test func envParsing() {
        let text = """
            # comment
            PLAIN=abc123
            export EXPORTED = value with spaces
            DOUBLE="quoted # not a comment"
            SINGLE='single'
            INLINE=value # trailing comment
            EQUALS=a=b=c
            EMPTY=
            1BAD=x
            bad key=x
            no equals line
            DUP=first\r
            DUP=second
            """
        let env = EnvFile.parse(text)
        #expect(env["PLAIN"] == "abc123")
        #expect(env["EXPORTED"] == "value with spaces")
        #expect(env["DOUBLE"] == "quoted # not a comment")
        #expect(env["SINGLE"] == "single")
        #expect(env["INLINE"] == "value")
        #expect(env["EQUALS"] == "a=b=c")
        #expect(env["EMPTY"] == "")
        #expect(env["1BAD"] == nil)
        #expect(env["bad key"] == nil)
        #expect(env["DUP"] == "second")
        #expect(env.count == 8)
    }

    @Test func groqKeyLookup() throws {
        defer { cleanup() }
        let nested = dir.appendingPathComponent("a/b/c", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try write("Groq_API_KEY=fixture-root-value\nOTHER=1\n", ".env")
        try Data("OTHER=2\n".utf8).write(to: dir.appendingPathComponent("a/.env"))
        let file = nested.appendingPathComponent("Source.swift")
        try Data().write(to: file)

        #expect(EnvFile.groqKey(environment: [:], searchingUpFrom: nested) == "fixture-root-value")
        #expect(EnvFile.groqKey(environment: [:], searchingUpFrom: file) == "fixture-root-value")
        #expect(EnvFile.groqKey(environment: [:], searchingUpFrom: nil) == nil)
        // The upward search stops at the root.
        #expect(EnvFile.candidateFiles(from: URL(fileURLWithPath: "/")).count <= 1)
        #expect(EnvFile.groqKey(environment: ["Groq_API_KEY": "fixture-env"], searchingUpFrom: nested) == "fixture-env")
        #expect(EnvFile.groqKey(environment: ["GROQ_API_KEY": "upper", "Groq_API_KEY": "mixed"]) == "upper")
        #expect(EnvFile.groqKey(environment: ["GROQ_API_KEY": "  "], searchingUpFrom: nested) == "fixture-root-value")

        try write("GROQ_API_KEY=\"fixture-nearest\"\n", "a/b/.env")
        #expect(EnvFile.groqKey(environment: [:], searchingUpFrom: file) == "fixture-nearest")
    }

    // MARK: AppPaths

    @Test func directoriesAndFileModes() throws {
        defer { cleanup() }
        let root = dir.appendingPathComponent("Support", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o755])
        try AppPaths.ensureDirectories(root: root)
        try AppPaths.ensureDirectories(root: root)
        #expect(mode(root) == 0o700)
        #expect(mode(root.appendingPathComponent("Audio")) == 0o700)

        let file = root.appendingPathComponent("quota.json")
        try AppPaths.writeProtected(Data("{}".utf8), to: file)
        #expect(mode(file) == 0o600)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        AppPaths.protectFiles([file, root.appendingPathComponent("missing")])
        #expect(mode(file) == 0o600)
    }

    @Test func audioFileHelpers() throws {
        defer { cleanup() }
        let audio = dir.appendingPathComponent("Audio", isDirectory: true)
        try FileManager.default.createDirectory(at: audio, withIntermediateDirectories: true)
        let id = UUID()
        for name in ["\(id.uuidString).pcm", "a.flac", "b.m4a", "notes.txt", "not-a-uuid.pcm"] {
            try Data([1]).write(to: audio.appendingPathComponent(name))
        }
        let outside = dir.appendingPathComponent("outside.m4a")
        try Data([1]).write(to: outside)

        #expect(AppPaths.audioFile(named: "../outside.m4a", in: audio) == nil)
        #expect(AppPaths.audioFile(named: "x/../../outside.m4a", in: audio) == nil)
        #expect(AppPaths.audioFile(named: ".hidden.m4a", in: audio) == nil)
        #expect(AppPaths.audioFile(named: "notes.txt", in: audio) == nil)
        #expect(AppPaths.audioFile(named: "a.flac", in: audio) == audio.appendingPathComponent("a.flac"))

        let pcm = AppPaths.pcmFiles(in: audio)
        #expect(pcm.map(\.id) == [id])

        #expect(AppPaths.deleteAudioFiles(named: ["a.flac", "../outside.m4a", "gone.flac"], in: audio) == 1)
        #expect(FileManager.default.fileExists(atPath: outside.path))
        #expect(AppPaths.deleteAllAudio(in: audio) == 3)
        let left = try FileManager.default.contentsOfDirectory(atPath: audio.path)
        #expect(left == ["notes.txt"])
    }

    // MARK: LexiconStore

    @Test func seedsMissingDictionary() throws {
        defer { cleanup() }
        let lexicon = store().load()
        #expect(lexicon.entries.count == 22)
        #expect(lexicon.entries.map(\.term) == Lexicon.bundledSeed().entries.map(\.term))
        #expect(lexicon.entries.allSatisfy { $0.source == .seed && $0.heardAs.isEmpty })
        #expect(lexicon.snippets.isEmpty)
        let dictionary = dir.appendingPathComponent("dictionary.json")
        #expect(mode(dictionary) == 0o600)
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("snippets.json").path))

        // A second launch reads the file and does not reseed.
        #expect(store().load() == lexicon)
    }

    @Test func importReplacesOnlyAnUntouchedSeed() throws {
        defer { cleanup() }
        let s = store()
        s.load()
        try write("Acme AI\nGroq\n# comment\nPipedream\n", "terms.txt")
        try write("term,heard as\nPipedream,Vibe Dream;Pipe Dream\nprod branch,broad branch\n", "pairs.csv")
        let terms = try LexiconImport.file(at: dir.appendingPathComponent("terms.txt"))
        let pairs = try LexiconImport.file(at: dir.appendingPathComponent("pairs.csv"))
        #expect(terms.map(\.term) == ["Acme AI", "Groq", "Pipedream"])
        #expect(pairs.first?.heardAs == ["Vibe Dream", "Pipe Dream"])

        #expect(try s.importReplacingSeed(LexiconImport.merge(pairs, into: terms)))
        let entries = s.snapshot.entries
        // The import's order wins; seed terms it lacks follow; Groq is not duplicated.
        #expect(Array(entries.prefix(4).map(\.term)) == ["Acme AI", "Groq", "Pipedream", "prod branch"])
        #expect(entries.count == 4 + 21)
        #expect(entries.filter { $0.term.lowercased() == "groq" }.count == 1)
        #expect(store().load().entries == entries)

        // Once the dictionary holds the user's own terms, an import never replaces it.
        #expect(try !s.importReplacingSeed([DictionaryEntry(term: "Other")]))
        #expect(s.snapshot.entries == entries)
    }

    @Test func fileFormat() throws {
        defer { cleanup() }
        let s = store()
        s.load()
        let created = Date(timeIntervalSince1970: 1_795_000_000.75)
        let entry = DictionaryEntry(term: "Supabase", heardAs: ["super base"], starred: true, useCount: 12,
                                    lastUsed: created, source: .seed, createdAt: created)
        try s.save(entries: [entry])
        try s.save(snippets: [Snippet(trigger: "my calendly link", expansion: "https://calendly.com/x")])

        let text = try String(contentsOf: dir.appendingPathComponent("dictionary.json"), encoding: .utf8)
        #expect(text.contains("\"version\" : 1"))
        #expect(text.contains("\"lastUsed\" : \"2026-11-18T"))
        #expect(text.contains("\"heardAs\" : [\n"))
        let keys = ["createdAt", "heardAs", "id", "lastUsed", "source", "starred", "term", "useCount"]
        let positions = keys.compactMap { text.range(of: "\"\($0)\"")?.lowerBound }
        #expect(positions.count == keys.count && positions == positions.sorted())
        let snippets = try String(contentsOf: dir.appendingPathComponent("snippets.json"), encoding: .utf8)
        #expect(snippets.contains("https://calendly.com/x"))

        // Dates are stored to the second, so the reloaded snapshot equals the saved one.
        #expect(store().load() == s.snapshot)
        #expect(s.snapshot.entries[0].createdAt.timeIntervalSince1970 == 1_795_000_000)
    }

    @Test func handEditedFilesDecodeLeniently() throws {
        defer { cleanup() }
        try write("""
            {"entries": [
              {"term": "  Claude   Code ", "heardAs": "clawed code"},
              {"term": "Groq", "heardAs": ["grok", "Grok", ""], "lastUsed": "2026-11-19", "source": "bogus"},
              {"term": "groq", "useCount": 3},
              {"term": "Next.js", "createdAt": "2026-11-19T07:00:00.250Z"}
            ]}
            """, "dictionary.json")
        try write(#"[{"trigger": "sig", "expansion": "Best,\nAlex"}]"#, "snippets.json")
        let s = store()
        let lexicon = s.load()
        #expect(s.problem == nil)
        #expect(lexicon.entries.map(\.term) == ["Claude Code", "Groq", "Next.js"])
        #expect(lexicon.entries[0].heardAs == ["clawed code"])
        #expect(lexicon.entries[1].heardAs == ["grok"])
        #expect(lexicon.entries[1].useCount == 3)
        #expect(lexicon.entries[1].source == .manual)
        #expect(lexicon.entries[1].lastUsed != nil)
        #expect(lexicon.entries[2].createdAt == Date(timeIntervalSince1970: 1_795_071_600))
        #expect(lexicon.snippets.first?.expansion == "Best,\nAlex")
        // Entries without an id keep the same id on every load.
        #expect(store().load().entries.map(\.id) == lexicon.entries.map(\.id))
    }

    @Test func brokenFileIsKeptAndNotOverwritten() throws {
        defer { cleanup() }
        let s = store()
        let seeded = s.load()
        let broken = "{\"entries\": [ {\"term\": \"Half\" "
        try write(broken, "dictionary.json")
        #expect(s.load() == seeded)
        #expect(s.problem?.hasPrefix("dictionary.json:") == true)

        s.recordUse(entries: [seeded.entries[0].id], snippets: [])
        s.flush()
        let onDisk = try String(contentsOf: dir.appendingPathComponent("dictionary.json"), encoding: .utf8)
        #expect(onDisk == broken)

        // An explicit save from the UI still writes and clears the problem.
        try s.save(entries: seeded.entries)
        #expect(s.problem == nil)
        #expect(store().load().entries.count == 22)
    }

    @Test func brokenFileRefusesWritesThatAddToIt() throws {
        defer { cleanup() }
        let s = store()
        s.load()
        let brokenDictionary = "{\"entries\": [ {\"term\": \"Half\" "
        let brokenSnippets = "{\"snippets\": [ {\"trigger\": \"sig\", "
        try write(brokenDictionary, "dictionary.json")
        try write(brokenSnippets, "snippets.json")
        s.load()

        // Correct a word, Add selection, an import and Teach Yapnip would write the last good list over the hand edit
        #expect(throws: LexiconStoreError.dictionaryUnreadable) {
            try s.teach(term: "Zentrix", heardAs: "zen tricks", source: .historyFix)
        }
        #expect(throws: LexiconStoreError.dictionaryUnreadable) { try s.merge(imported: [DictionaryEntry(term: "Quorbel")]) }
        #expect(throws: LexiconStoreError.snippetsUnreadable) {
            try s.add(snippets: [Snippet(trigger: "addr", expansion: "1 Example Way")])
        }
        #expect(try String(contentsOf: dir.appendingPathComponent("dictionary.json"), encoding: .utf8) == brokenDictionary)
        #expect(try String(contentsOf: dir.appendingPathComponent("snippets.json"), encoding: .utf8) == brokenSnippets)
        #expect(s.problem?.contains("dictionary.json:") == true)
        #expect(s.problem?.contains("snippets.json:") == true)
    }

    @Test func importedSnippetsKeepTheUsersTriggersAndSkipWhatTheStoreRefuses() throws {
        defer { cleanup() }
        let s = store()
        s.load()
        try s.save(snippets: [Snippet(trigger: "my link", expansion: "https://example.com/mine")])
        let imported = [
            Snippet(trigger: "My link.", expansion: "https://example.com/theirs"),
            Snippet(trigger: "sig", expansion: "Best,\nAlex"),
            Snippet(trigger: "sig.", expansion: "Cheers"),
            Snippet(trigger: "essay", expansion: String(repeating: "x", count: 4_001)),
            Snippet(trigger: "...", expansion: "dots"),
        ]
        #expect(LexiconStore.newSnippets(imported, beside: s.snapshot.snippets).map(\.trigger) == ["sig"])
        #expect(try s.add(snippets: imported) == 1)
        #expect(store().load().snippets.map(\.expansion) == ["https://example.com/mine", "Best,\nAlex"])
        // Nothing new the second time
        #expect(try s.add(snippets: imported) == 0)
        #expect(s.snapshot.snippets.count == 2)
    }

    @Test func teach() throws {
        defer { cleanup() }
        let s = store()
        s.load()
        try s.save(entries: [DictionaryEntry(term: "Grok", heardAs: ["groq"]),
                             DictionaryEntry(term: "Github", heardAs: ["git hub"])])

        try s.teach(term: "GitHub", heardAs: "get hub", source: .historyFix)
        try s.teach(term: "Groq", heardAs: "grok", source: .historyFix)
        try s.teach(term: "Conductor", heardAs: nil, source: .selection)
        try s.teach(term: "Conductor", heardAs: "conductor", source: .selection)
        try s.teach(term: "Conductor", heardAs: "conductor", source: .selection)

        let entries = store().load().entries
        let github = try #require(entries.first { $0.term == "GitHub" })
        #expect(github.heardAs == ["git hub", "get hub"])
        #expect(github.source == .manual)
        let groq = try #require(entries.first { $0.term == "Groq" })
        #expect(groq.heardAs == ["grok"])
        #expect(groq.source == .historyFix)
        #expect(entries.first { $0.term == "Grok" }?.heardAs == [])
        let conductor = try #require(entries.first { $0.term == "Conductor" })
        #expect(conductor.heardAs == ["conductor"])
        #expect(conductor.source == .selection)
        #expect(entries.count == 4)

        #expect(throws: LexiconStoreError.emptyTerm) { try s.teach(term: "   ", heardAs: "x", source: .manual) }
        #expect(throws: LexiconStoreError.termTooLong) {
            try s.teach(term: String(repeating: "a", count: 61), heardAs: nil, source: .manual)
        }
        #expect(throws: LexiconStoreError.expansionTooLong) {
            try s.save(snippets: [Snippet(trigger: "long", expansion: String(repeating: "x", count: 4_001))])
        }
    }

    @Test func failedSaveLeavesMemoryUnchanged() throws {
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
            cleanup()
        }
        let s = store()
        let before = s.load()
        let seen = Mutex(0)
        s.startWatching { _ in seen.withLock { $0 += 1 } }
        defer { s.stopWatching() }
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir.path)
        #expect(throws: (any Error).self) { try s.save(entries: [DictionaryEntry(term: "Lost")]) }
        #expect(throws: (any Error).self) { try s.teach(term: "Lost", heardAs: nil, source: .manual) }
        #expect(s.snapshot == before)
        #expect(seen.withLock { $0 } == 0)
    }

    @Test func recordUseUpdatesMemoryAndFlushes() throws {
        defer { cleanup() }
        let s = store()
        let lexicon = s.load()
        try s.save(snippets: [Snippet(trigger: "sig", expansion: "Best")])
        let entryID = lexicon.entries[2].id
        let snippetID = s.snapshot.snippets[0].id
        let now = Date(timeIntervalSince1970: 1_795_600_000)

        s.recordUse(entries: [entryID, UUID()], snippets: [snippetID], at: now)
        s.recordUse(entries: [entryID], snippets: [], at: now)
        #expect(s.snapshot.entries[2].useCount == 2)
        #expect(s.snapshot.entries[2].lastUsed == now)
        #expect(s.snapshot.snippets[0].useCount == 1)

        s.flush()
        let reloaded = store().load()
        #expect(reloaded.entries[2].useCount == 2)
        #expect(reloaded.snippets[0].useCount == 1)
    }

    @Test func watcherPublishesOutsideEdits() async throws {
        defer { cleanup() }
        let s = store()
        s.load()
        let seen = Mutex<[Lexicon]>([])
        s.startWatching { lexicon in seen.withLock { $0.append(lexicon) } }
        defer { s.stopWatching() }
        try await Task.sleep(for: .milliseconds(300))

        // An editor's atomic save replaces the file (new inode).
        try write(#"{"version": 1, "entries": [{"term": "Atomic"}]}"#, "dictionary.json")
        #expect(await waitFor { seen.withLock { $0.last?.entries.map(\.term) == ["Atomic"] } })

        // An in-place write to the same inode.
        let handle = try FileHandle(forWritingTo: dir.appendingPathComponent("snippets.json"))
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data(#"{"snippets": [{"trigger": "sig", "expansion": "Best"}]}"#.utf8))
        try handle.close()
        #expect(await waitFor { seen.withLock { $0.last?.snippets.map(\.trigger) == ["sig"] } })
        #expect(s.snapshot.entries.map(\.term) == ["Atomic"])

        // A second atomic replace still fires, because the source was re-armed on the new file.
        try write(#"{"entries": [{"term": "Again"}]}"#, "dictionary.json")
        #expect(await waitFor { seen.withLock { $0.last?.entries.map(\.term) == ["Again"] } })

        // Saves through the store publish once; the file event that follows is not a change.
        let count = seen.withLock { $0.count }
        try s.save(entries: [DictionaryEntry(term: "Saved")])
        try await Task.sleep(for: .milliseconds(500))
        #expect(seen.withLock { $0.count } == count + 1)
    }

    private func waitFor(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<60 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return condition()
    }

    // MARK: LexiconImport

    @Test func csvAndLinesImport() {
        let csv = LexiconImport.csv("""
            term,heard as
            # comment
            Supabase,super base;soup a base
            "Claude Code","clawed code"
            "Acme, Inc.",acme inc
            Groq
            supabase,supa base
            """)
        #expect(csv.map(\.term) == ["Supabase", "Claude Code", "Acme, Inc.", "Groq"])
        #expect(csv[0].heardAs == ["super base", "soup a base", "supa base"])
        #expect(csv[1].heardAs == ["clawed code"])
        #expect(csv[2].heardAs == ["acme inc"])
        #expect(csv.allSatisfy { $0.source == .csvImport })
        #expect(LexiconImport.csvFields(#"a "b" c,"x ""y""",z"#) == [#"a "b" c"#, #"x "y""#, "z"])

        let lines = LexiconImport.lines("# header\nTypeScript\n\n  useEffect  \ntypescript\n# Groq\n")
        #expect(lines.map(\.term) == ["TypeScript", "useEffect"])
        #expect(lines.allSatisfy { $0.source == .manual })
    }

    @Test func exportAndMerge() throws {
        let existing = [DictionaryEntry(term: "Groq", heardAs: ["grok"], useCount: 5, source: .seed)]
        let imported = [DictionaryEntry(term: "groq", heardAs: ["grock"], starred: true, useCount: 9, source: .wisprImport),
                        DictionaryEntry(term: "Soniox", source: .wisprImport)]
        let merged = LexiconImport.merge(imported, into: existing)
        #expect(merged.map(\.term) == ["Groq", "Soniox"])
        #expect(merged[0].id == existing[0].id)
        #expect(merged[0].heardAs == ["grok", "grock"])
        #expect(merged[0].starred && merged[0].useCount == 9 && merged[0].source == .seed)

        let data = try LexiconImport.exportJSON(merged)
        #expect(try LexiconImport.json(data) == merged)
        #expect(throws: LexiconImportError.self) { try LexiconImport.json(Data("nope".utf8)) }
    }

    @Test func wisprFlowImportReadsACopyIncludingTheWAL() throws {
        defer { cleanup() }
        let source = dir.appendingPathComponent("Wispr Flow/flow.sqlite")
        try FileManager.default.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        let db = try makeWisprFixture(at: source)
        defer { sqlite3_close(db) }
        // The writer stays open, so the rows are still only in the -wal file.
        #expect(FileManager.default.fileExists(atPath: source.path + "-wal"))
        let before = try FileManager.default.contentsOfDirectory(atPath: source.deletingLastPathComponent().path).sorted()

        let lexicon = try LexiconImport.wisprFlowLexicon(databaseURL: source)
        #expect(lexicon.entries.map(\.term) == ["Supabase", "Claude Code", "Jordan"])
        let supabase = lexicon.entries[0]
        #expect(supabase.heardAs.isEmpty && supabase.useCount == 40 && supabase.starred)
        #expect(supabase.source == .wisprImport)
        #expect(supabase.createdAt == Date(timeIntervalSince1970: 1_775_565_349))
        #expect(supabase.lastUsed == Date(timeIntervalSince1970: 1_795_000_000))
        #expect(lexicon.entries[1].heardAs == ["clawed code"])
        #expect(lexicon.snippets.map(\.trigger) == ["my calendly link"])
        #expect(lexicon.snippets.first?.expansion == "https://calendly.com/fixture")
        #expect(try LexiconImport.wisprFlow(databaseURL: source).map(\.term) == lexicon.entries.map(\.term))

        let after = try FileManager.default.contentsOfDirectory(atPath: source.deletingLastPathComponent().path).sorted()
        #expect(after == before)
        #expect(throws: LexiconImportError.notFound) {
            try LexiconImport.wisprFlow(databaseURL: dir.appendingPathComponent("missing.sqlite"))
        }
    }

    /// Opt-in: imports the local Wispr Flow dictionary, when installed, from a temp copy. Asserts counts only, never terms.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["UTTER_LIVE_TESTS"] == "1"))
    func liveWisprFlowImport() throws {
        let source = LexiconImport.wisprFlowDatabase
        guard FileManager.default.fileExists(atPath: source.path) else { return }
        func modified() -> Date? { (try? FileManager.default.attributesOfItem(atPath: source.path))?[.modificationDate] as? Date }
        let before = modified()
        let lexicon = try LexiconImport.wisprFlowLexicon()
        #expect(lexicon.entries.count > 0)
        #expect(lexicon.entries.allSatisfy { $0.source == .wisprImport && $0.term.count <= 60 })
        #expect(modified() == before)
    }

    /// The real Dictionary schema of Wispr Flow (read from a copy on 19 Nov 2026), with fixture rows.
    private func makeWisprFixture(at url: URL) throws -> OpaquePointer {
        var db: OpaquePointer?
        guard sqlite3_open(url.path, &db) == SQLITE_OK, let db else { throw LexiconImportError.notFound }
        let sql = """
            PRAGMA journal_mode=WAL;
            CREATE TABLE IF NOT EXISTS "Dictionary" (`id` VARCHAR(36) NOT NULL PRIMARY KEY, `phrase` VARCHAR(255) NOT NULL,
              `replacement` VARCHAR(255), `teamDictionaryId` VARCHAR(36) NOT NULL DEFAULT '00000000-0000-0000-0000-000000000000',
              `lastUsed` DATETIME, `frequencyUsed` INTEGER NOT NULL DEFAULT 0, `remoteFrequencyUsed` INTEGER NOT NULL DEFAULT 0,
              `manualEntry` TINYINT(1) NOT NULL DEFAULT 0, `createdAt` DATETIME NOT NULL, `modifiedAt` DATETIME NOT NULL,
              `isDeleted` TINYINT(1) NOT NULL DEFAULT 0, `source` VARCHAR(255), `isSnippet` TINYINT(1) NOT NULL DEFAULT 0,
              `observedSource` VARCHAR(255), `isStarred` TINYINT(1) NOT NULL DEFAULT 0, `replacementHtml` TEXT,
              CONSTRAINT `uq_dictionary_phrase_team_dictionary_id` UNIQUE (`phrase`, `teamDictionaryId`));
            INSERT INTO Dictionary (id, phrase, replacement, lastUsed, frequencyUsed, createdAt, modifiedAt, isStarred)
              VALUES ('1', 'Supabase', NULL, '2026-11-18 11:06:40.000 +00:00', 40, '2026-04-07 12:35:49.000 +00:00', 'x', 1);
            INSERT INTO Dictionary (id, phrase, replacement, frequencyUsed, createdAt, modifiedAt)
              VALUES ('2', 'clawed code', 'Claude Code', 7, '2026-04-07 12:35:49.599 +00:00', 'x');
            INSERT INTO Dictionary (id, phrase, frequencyUsed, createdAt, modifiedAt) VALUES ('3', 'Jordan', 0, 'bad date', 'x');
            INSERT INTO Dictionary (id, phrase, teamDictionaryId, createdAt, modifiedAt)
              VALUES ('4', 'TeamTerm', '11111111-1111-1111-1111-111111111111', 'x', 'x');
            INSERT INTO Dictionary (id, phrase, isDeleted, createdAt, modifiedAt) VALUES ('5', 'Deleted', 1, 'x', 'x');
            INSERT INTO Dictionary (id, phrase, replacement, isSnippet, createdAt, modifiedAt)
              VALUES ('6', 'my calendly link', 'https://calendly.com/fixture', 1, 'x', 'x');
            """
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            sqlite3_close(db)
            throw LexiconImportError.unreadable("fixture")
        }
        return db
    }
}
