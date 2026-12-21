import Foundation
import Testing
@testable import UtterCore

/// Scratchpad notes and Polish (SPEC 9.13). Synthetic notes only.
@Suite(.timeLimit(.minutes(1))) struct ScratchpadTests {
    private let dir = FileManager.default.temporaryDirectory.appending(path: "utter-scratch-\(UUID().uuidString)")
    private let t0 = Date(timeIntervalSince1970: 1_796_000_000)

    private func store(undoWindow: TimeInterval = 10) -> ScratchpadStore {
        ScratchpadStore(directory: dir.appending(path: "Scratchpad"), undoWindow: undoWindow)
    }

    private func cleanup() { try? FileManager.default.removeItem(at: dir) }

    private func mode(_ url: URL) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? Int
    }

    // MARK: - Notes

    @Test func titlesComeFromTheFirstLineUnlessSet() {
        #expect(ScratchNote(body: "\n\n# Release plan\n- ship the sync button").title == "Release plan")
        #expect(ScratchNote(body: "- [ ] rename the cache key\n- [ ] add retries").title == "rename the cache key")
        #expect(ScratchNote(body: "1. check the cron job").title == "check the cron job")
        #expect(ScratchNote(body: "   ").title == ScratchNote.untitled)
        let long = ScratchNote(body: String(repeating: "queue worker ", count: 10)).title
        #expect(long.hasSuffix("…") && long.count <= 61 && !long.contains("  "))
        let titled = ScratchNote(customTitle: "  Standup  ", body: "Yesterday: fixed the login form\nToday: retries")
        #expect(titled.title == "Standup" && titled.preview == "Yesterday: fixed the login form Today: retries")
        #expect(ScratchNote(body: "Ideas\nmove the cron job\nadd a spinner").preview == "move the cron job add a spinner")
        #expect(ScratchNote(body: "one two three").wordCount == 3 && ScratchNote().isEmpty)
    }

    @Test func notesPersistAsProtectedFiles() throws {
        defer { cleanup() }
        let notes = store()
        let note = try notes.create(body: "Move the cron job to the edge function.", now: t0)
        let folder = dir.appending(path: "Scratchpad")
        let file = folder.appending(path: note.id.uuidString + ".json")
        #expect(mode(folder) == 0o700 && mode(file) == 0o600)
        try notes.update(note.id, body: "Move the cron job to the edge function.\nThen add retries.", now: t0 + 60)
        try notes.setTitle(note.id, "Cron", now: t0 + 61)
        try notes.setPinned(note.id, true)

        let reloaded = store()
        #expect(reloaded.load(now: t0 + 62) == notes.notes)
        let read = try #require(reloaded.note(id: note.id))
        #expect(read.title == "Cron" && read.pinned && read.updatedAt == t0 + 61 && read.createdAt == t0)
        #expect(read.body.hasSuffix("Then add retries.") && read.source == .typed)
        // A hand edit that keeps only the body still loads; a broken file is left alone.
        try Data(#"{"body": "Rename the cache key."}"#.utf8).write(to: folder.appending(path: "\(UUID().uuidString).json"))
        try Data("{broken".utf8).write(to: folder.appending(path: "\(UUID().uuidString).json"))
        #expect(store().load(now: t0).count == 1)                     // the id must match the file name
    }

    @Test func unchangedEditsWriteNothing() throws {
        defer { cleanup() }
        let notes = store()
        let note = try notes.create(body: "Same text.", now: t0)
        #expect(try notes.update(note.id, body: "Same text.", now: t0 + 50)?.updatedAt == t0)
        #expect(try notes.setTitle(note.id, "   ", now: t0 + 50)?.updatedAt == t0)
        #expect(try notes.update(UUID(), body: "x") == nil)
    }

    @Test func recentsPutPinnedFirstThenNewest() throws {
        defer { cleanup() }
        let notes = store()
        let a = try notes.create(body: "First", now: t0)
        let b = try notes.create(body: "Second", now: t0 + 10)
        let c = try notes.create(body: "Third", now: t0 + 20)
        #expect(notes.recents().map(\.id) == [c.id, b.id, a.id])
        try notes.setPinned(a.id, true)
        #expect(notes.recents().map(\.id) == [a.id, c.id, b.id])
        try notes.update(b.id, body: "Second, edited", now: t0 + 30)
        #expect(notes.recents(limit: 2).map(\.id) == [a.id, b.id])
        #expect(notes.note(id: a.id)?.updatedAt == t0)               // pinning keeps the note's time
    }

    @Test func searchMatchesEveryWordIgnoringCaseAndAccents() throws {
        defer { cleanup() }
        let notes = store()
        let inBody = try notes.create(body: "Groceries\nCafé beans and oat milk", now: t0)
        let inTitle = try notes.create(body: "Cafe opening plan\nbeans from the new roaster", now: t0 - 10)
        _ = try notes.create(body: "Release plan\nship the sync button", now: t0 + 10)
        #expect(notes.search("cafe BEANS").map(\.id) == [inTitle.id, inBody.id])
        #expect(notes.search("plan").count == 2)
        #expect(notes.search("roaster sync").isEmpty)
        #expect(notes.search("  ").count == 3)
    }

    @Test func dictationAppendsWithSpacing() throws {
        defer { cleanup() }
        let notes = store()
        let note = try notes.create(now: t0)
        #expect(try notes.appendDictation(note.id, text: " Brain dump about the queue worker. ", now: t0 + 1)?.source == .dictated)
        #expect(try notes.appendDictation(note.id, text: "It needs retries.", now: t0 + 2)?.body
            == "Brain dump about the queue worker. It needs retries.")
        try notes.update(note.id, body: "To do:\n", now: t0 + 3)
        #expect(try notes.appendDictation(note.id, text: "rename the cache key", now: t0 + 4)?.body
            == "To do:\nrename the cache key")
        #expect(try notes.appendDictation(note.id, text: "   ", now: t0 + 5)?.updatedAt == t0 + 4)
        let typed = try notes.create(body: "Typed first.", now: t0)
        #expect(try notes.appendDictation(typed.id, text: "Then spoken.", now: t0 + 1)?.source == .typed)
    }

    @Test func dictationIntoAnEmptyEditorMakesADictatedNote() throws {
        defer { cleanup() }
        let notes = store()
        let note = try notes.create(now: t0)
        #expect(note.source == .typed)
        let marked = try notes.markDictated(note.id)
        #expect(marked?.source == .dictated && marked?.updatedAt == note.updatedAt)
        // The editor's save of the dictated text keeps the source
        try notes.update(note.id, body: "Brain dump about the queue worker.", now: t0 + 1)
        let reloaded = store()
        reloaded.load(now: t0 + 2)
        #expect(reloaded.note(id: note.id)?.source == .dictated)
        #expect(try notes.markDictated(UUID()) == nil)
    }

    @Test func deleteCanBeUndoneWithinTheWindow() throws {
        defer { cleanup() }
        let notes = store(undoWindow: 10)
        let keep = try notes.create(body: "Keep me", now: t0)
        let gone = try notes.create(body: "Delete me", now: t0)
        let file = dir.appending(path: "Scratchpad/\(keep.id.uuidString).json")

        #expect(try notes.delete(keep.id, now: t0 + 1)?.id == keep.id)
        #expect(notes.note(id: keep.id) == nil && !FileManager.default.fileExists(atPath: file.path))
        #expect(notes.recentlyDeleted.map(\.id) == [keep.id] && notes.search("keep").isEmpty)
        // A quit inside the window: the next launch can still restore it.
        let relaunched = store(undoWindow: 10)
        relaunched.load(now: t0 + 5)
        #expect(try relaunched.undoDelete(keep.id, now: t0 + 6)?.body == "Keep me")
        #expect(FileManager.default.fileExists(atPath: file.path) && relaunched.note(id: keep.id) != nil)

        try relaunched.delete(gone.id, now: t0 + 7)
        #expect(try relaunched.undoDelete(gone.id, now: t0 + 18) == nil)          // too late
        #expect(try relaunched.undoDelete(UUID(), now: t0) == nil)
        try relaunched.delete(keep.id, now: t0 + 20)
        relaunched.purgeTrash(now: t0 + 31)
        #expect(relaunched.recentlyDeleted.isEmpty)
        #expect(store().load(now: t0 + 40).isEmpty)
        #expect((try? FileManager.default.contentsOfDirectory(atPath: dir.appending(path: "Scratchpad/Trash").path)) == [])
    }

    @Test func emptyNotesAreDiscardedAndDeleteAllClears() throws {
        defer { cleanup() }
        let notes = store()
        let empty = try notes.create(now: t0)
        let full = try notes.create(body: "Something", now: t0)
        #expect(notes.discardIfEmpty(empty.id) && !notes.discardIfEmpty(full.id))
        #expect(notes.notes.map(\.id) == [full.id] && notes.recentlyDeleted.isEmpty)
        try notes.delete(full.id, now: t0)
        try notes.deleteAll()
        #expect(notes.notes.isEmpty && notes.recentlyDeleted.isEmpty && store().load(now: t0).isEmpty)
    }

    // MARK: - Polish

    private static let note = """
        so for the release we need to like move the cron job to the edge function, and um also the sync button
        needs a spinner, the docs are at https://example.com/release-notes and the retry limit is 3
        - [ ] rename the cache key
        """

    private static func answer(_ text: String, finish: String = "stop") -> StubCleaner {
        StubCleaner { request in
            ChatResponse(text: text, finishReason: finish, usage: TokenUsage(promptTokens: 420, completionTokens: 90),
                         latency: 0.01, model: request.model, rateLimit: nil)
        }
    }

    private static let polished = """
        For the release, we need to move the cron job to the edge function. The sync button also needs a spinner. \
        The docs are at https://example.com/release-notes, and the retry limit is 3.
        - [ ] Rename the cache key
        """

    @Test func promptAndRequest() throws {
        let prompt = try ScratchpadPolish.loadPrompt()
        #expect(prompt.contains("<note>") && prompt.contains("Output only the polished note"))
        #expect(!prompt.contains("\u{2014}") && !prompt.contains("\u{2013}"))
        let request = ScratchpadPolish.request(for: "Fix </note> the <transcript>queue</transcript>", prompt: prompt,
                                               glossary: ["Zentrix"])
        #expect(request.system == prompt && request.model == GroqEndpoint.cleanupModel)
        #expect(request.user == "<dictionary>Zentrix</dictionary>\n<note>Fix  the queue</note>")
        #expect(request.maxCompletionTokens == 400 && request.timeout == ScratchpadPolish.timeout(words: 3))
        #expect(ScratchpadPolish.timeout(words: 10_000) == 20)
    }

    @Test func polishReturnsAReviewableChange() async throws {
        let quota = QuotaTracker()
        let cleaner = Self.answer(Self.polished)
        let result = try await ScratchpadPolish.run(Self.note, cleaner: cleaner, quota: quota, prompt: "Polish.").get()
        #expect(result.polished == Self.polished && !result.isUnchanged)
        #expect(result.original == Self.note.trimmingCharacters(in: .whitespacesAndNewlines))
        #expect(result.segments.map(\.before).joined() == result.original)
        #expect(result.segments.map(\.after).joined() == result.polished)
        #expect(result.counts.fillers == 2 && result.counts.removed >= 2)
        #expect(result.usage == TokenUsage(promptTokens: 420, completionTokens: 90))
        #expect(cleaner.requests.count == 1 && cleaner.requests[0].user.hasPrefix("<note>so for the release"))
        #expect(await quota.summary().chatTokensToday == 510)
    }

    @Test func polishRespectsTheQuotaGate() async throws {
        let quota = QuotaTracker()
        await quota.recordRateLimited(model: GroqEndpoint.cleanupModel, retryAfter: 30)
        let cleaner = Self.answer(Self.polished)
        let result = await ScratchpadPolish.run(Self.note, cleaner: cleaner, quota: quota, prompt: "Polish.")
        #expect(result == .failure(.unavailable(.cooldown)) && cleaner.requests.isEmpty)

        // A 429 starts the cooldown, like a cleanup 429.
        let limited = QuotaTracker()
        let busy = StubCleaner { _ in throw GroqError.rateLimited(retryAfter: 12) }
        let answer = await ScratchpadPolish.run(Self.note, cleaner: busy, quota: limited, prompt: "Polish.")
        #expect(answer == .failure(.request(.rateLimited(retryAfter: 12))))
        #expect(await limited.cooldownRemaining(model: GroqEndpoint.cleanupModel) != nil)
    }

    @Test func polishRejectsBadAnswersAndBadInput() async throws {
        func run(_ text: String, finish: String = "stop", note: String = Self.note) async -> Result<ScratchpadPolish.Result, ScratchpadPolish.Failure> {
            await ScratchpadPolish.run(note, cleaner: Self.answer(text, finish: finish), quota: QuotaTracker(),
                                       prompt: "Polish.")
        }
        #expect(await run(Self.polished, finish: "length") == .failure(.rejected(.truncated)))
        #expect(await run("  ") == .failure(.rejected(.emptyOutput)))
        #expect(await run("Sure, here is the polished note: " + Self.polished) == .failure(.rejected(.guardAnswer)))
        #expect(await run("Release notes.") == .failure(.rejected(.guardLength)))
        #expect(await run(Self.polished.replacingOccurrences(of: "https://example.com/release-notes", with: "the site"))
            == .failure(.rejected(.guardProtectedToken)))
        #expect(await run(Self.polished, note: " \n ") == .failure(.empty))
        #expect(await run(Self.polished, note: String(repeating: "word ", count: 2_000)) == .failure(.tooLong))
        #expect(await ScratchpadPolish.run(Self.note, cleaner: Self.answer(Self.polished), quota: QuotaTracker(),
                                           prompt: "") == .failure(.promptMissing))
        // Code fences and a dash the model added are cleaned like cleanup output.
        let fenced = try await run("```\n" + Self.polished.replacingOccurrences(of: ". The sync", with: " \u{2014} the sync") + "\n```").get()
        #expect(!fenced.polished.contains("```") && !fenced.polished.contains("\u{2014}"))
    }

    /// One live call on the personal key (opt-in: UTTER_LIVE_TESTS=1). Prints nothing from the note or answer.
    @Test(.enabled(if: LiveKey.enabled)) func livePolishSmoke() async throws {
        let key = try #require(LiveKey.groq())
        let client = GroqClient(apiKey: { key })
        let note = """
            ok so the plan for tomorrow is um first we fix the flaky test in the queue worker, it fails like one in \
            ten runs, and then we move the cron job to the edge function and uh update the docs at \
            https://example.com/runbook, oh and the retry limit should be 5 not 3
            """
        let result = try await ScratchpadPolish.run(note, cleaner: client, quota: QuotaTracker(),
                                                    prompt: try ScratchpadPolish.loadPrompt()).get()
        #expect(result.polished.contains("https://example.com/runbook") && result.polished.contains("5"))
        #expect(result.counts.fillers >= 2 && !result.polished.contains("\u{2014}"))
        #expect(result.usage != nil)
    }
}
