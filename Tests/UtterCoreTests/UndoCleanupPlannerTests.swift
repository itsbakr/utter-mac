import Foundation
import Testing
@testable import UtterCore

/// Undo cleanup (SPEC 7.7): which tier replaces the cleaned text, and when nothing may be touched.
@Suite struct UndoCleanupPlannerTests {
    private let inserted = "Move the cron job to the edge function."
    private let light = "So move the cron job to the edge function."

    /// A field whose caret sits right after `text`.
    private func caretAfter(_ text: String, before: String = "Notes: ") -> UndoFieldSnapshot {
        let field = before + text
        return UndoFieldSnapshot(selection: NSRange(location: field.utf16.count, length: 0), textBefore: field)
    }

    private func input(_ change: (inout UndoCleanupInput) -> Void = { _ in }) -> UndoCleanupInput {
        var input = UndoCleanupInput(insertedText: inserted, lightText: light)
        change(&input)
        return input
    }

    // MARK: Tier 1: verified replace

    @Test func textEndingAtTheCaretIsReplacedOverItsUTF16Range() {
        let plan = UndoCleanupPlanner.plan(input { $0.field = caretAfter(inserted) })
        #expect(plan == .axReplace(range: NSRange(location: 7, length: inserted.utf16.count)))
    }

    @Test func emojiAndAccentsCountInUTF16Units() {
        let text = "Café déploiement 🚀 ready, ship it 👍🏽."
        let before = "Résumé 😀 "
        let plan = UndoCleanupPlanner.plan(input {
            $0.insertedText = text
            $0.lightText = "So, café déploiement 🚀 ready, ship it 👍🏽."
            $0.field = caretAfter(text, before: before)
        })
        #expect(text.utf16.count != text.count)
        #expect(plan == .axReplace(range: NSRange(location: before.utf16.count, length: text.utf16.count)))
    }

    @Test func aSelectionEqualToTheInsertionIsReplaced() {
        let selection = NSRange(location: 12, length: inserted.utf16.count)
        let plan = UndoCleanupPlanner.plan(input {
            $0.field = UndoFieldSnapshot(selection: selection, selectedText: inserted)
        })
        #expect(plan == .axReplace(range: selection))
    }

    @Test func editedTextIsNeverReplaced() {
        // AX can read the field but it no longer ends with Yapnip's text: copy, and never Cmd+Z.
        let edited = UndoCleanupPlanner.plan(input { $0.field = caretAfter(inserted + " And more") })
        #expect(edited == .copyOnly(.unverified))
        let otherSelection = UndoCleanupPlanner.plan(input {
            $0.field = UndoFieldSnapshot(selection: NSRange(location: 0, length: 4), selectedText: "Move")
        })
        #expect(otherSelection == .copyOnly(.unverified))
        let caretAtStart = UndoCleanupPlanner.plan(input {
            $0.field = UndoFieldSnapshot(selection: NSRange(location: 0, length: 0), textBefore: "")
        })
        #expect(caretAtStart == .copyOnly(.unverified))
    }

    @Test func typingSinceStillAllowsAVerifiedReplace() {
        let plan = UndoCleanupPlanner.plan(input {
            $0.activityChanged = true
            $0.field = caretAfter(inserted)
        })
        #expect(plan == .axReplace(range: NSRange(location: 7, length: inserted.utf16.count)))
    }

    @Test func leadingSpaceFromSmartSpacingIsPartOfTheRange() {
        let spaced = " move the cron job to the edge function."
        let plan = UndoCleanupPlanner.plan(input {
            $0.insertedText = spaced
            $0.lightText = " so move the cron job to the edge function."
            $0.field = caretAfter(spaced, before: "Then")
        })
        #expect(plan == .axReplace(range: NSRange(location: 4, length: spaced.utf16.count)))
    }

    // MARK: Tier 2: Cmd+Z

    @Test func unreadableFieldWithCleanConditionsUsesCommandZ() {
        #expect(UndoCleanupPlanner.plan(input()) == .commandZ)
    }

    @Test func commandZNeedsEveryCondition() {
        let unsafe: [(String, (inout UndoCleanupInput) -> Void)] = [
            ("a key or click since", { $0.activityChanged = true }),
            ("the paste was not read", { $0.targetReadPaste = false }),
            ("a terminal", { $0.traits = .terminal }),
            ("older than two minutes", { $0.age = 121 }),
            ("an AX insertion", { $0.method = .accessibility }),
        ]
        for (name, change) in unsafe {
            #expect(UndoCleanupPlanner.plan(input(change)) == .copyOnly(.unverified), "\(name)")
        }
        #expect(UndoCleanupPlanner.plan(input { $0.age = 119 }) == .commandZ)
    }

    // MARK: Tier 3 and unavailable

    @Test func returnPressedOnlyCopies() {
        let plan = UndoCleanupPlanner.plan(input {
            $0.pressedReturn = true
            $0.field = caretAfter(inserted)
        })
        #expect(plan == .copyOnly(.sent))
    }

    @Test func anotherWindowOrSecureInputOnlyCopies() {
        #expect(UndoCleanupPlanner.plan(input {
            $0.sameTarget = false
            $0.field = caretAfter(inserted)
        }) == .copyOnly(.unverified))
        #expect(UndoCleanupPlanner.plan(input { $0.secureInput = true }) == .copyOnly(.unverified))
    }

    @Test func nothingToUndo() {
        #expect(UndoCleanupPlanner.plan(input { $0.lightText = nil }) == .unavailable(.nothingToUndo))
        #expect(UndoCleanupPlanner.plan(input { $0.isLatestInsertion = false }) == .unavailable(.nothingToUndo))
        #expect(UndoCleanupPlanner.plan(input { $0.insertedText = "" }) == .unavailable(.nothingToUndo))
        #expect(UndoCleanupPlanner.plan(input { $0.alreadyUndone = true }) == .unavailable(.alreadyUndone))
        #expect(UndoCleanupPlanner.plan(input { $0.age = 601 }) == .unavailable(.tooOld))
        let recent = UndoCleanupPlanner.plan(input {
            $0.age = 599
            $0.field = caretAfter(inserted)
        })
        #expect(recent == .axReplace(range: NSRange(location: 7, length: inserted.utf16.count)))
    }

    @Test func spacingOnlyDifferenceIsIdentical() {
        let plan = UndoCleanupPlanner.plan(input { $0.lightText = "Move  the cron job\nto the edge function. " })
        #expect(plan == .unavailable(.identical))
        #expect(UndoCleanupPlanner.isIdentical("a  b", "a b"))
        #expect(!UndoCleanupPlanner.isIdentical("A b", "a b"))
    }

    @Test func undoneRecordKeepsTheLightText() {
        let record = HistoryRecord(id: TakeID(), status: .inserted, mode: .dictation, style: .general,
                                   rawText: "um so move the cron job", llmOutput: inserted, finalText: inserted)
        let undone = UndoCleanupPlanner.undone(record, lightText: light)
        #expect(undone.finalText == light && undone.cleanupUndone == true)
        #expect(undone.llmOutput == inserted && undone.rawText == record.rawText)
        #expect(record.cleanupUndone == nil)
    }
}

/// `DictationResult.lightText` (SPEC 7.7): the fallback text, set only when the LLM output was used.
@Suite struct LightTextTests {
    private let longTake = "Um, so I think we should move the cron job to the edge function and, uh, keep the retries in the queue worker."
    /// What the rules pass alone inserts for `longTake`.
    private let rulesText = "So I think we should move the cron job to the edge function and keep the retries in the queue worker."

    private func pipeline(_ cleaner: StubCleaner) throws -> DictationPipeline {
        DictationPipeline(cleaner: cleaner, quota: QuotaTracker(), prompts: try Fixtures.prompts())
    }

    @Test func setWhenTheCleanupIsUsed() async throws {
        let cleaner = StubCleaner(text: "I think we should move the cron job to the edge function and keep the retries in the queue worker.")
        let result = try await pipeline(cleaner).finish(transcript: Fixtures.assembly(longTake), context: Fixtures.context(),
                                                        lexicon: .empty, config: PipelineConfig())
        #expect(result.fallbackReason == nil && result.finalText.hasPrefix("I think"))
        #expect(result.lightText == rulesText)
    }

    @Test func equalsWhatAFallbackWouldHaveInserted() async throws {
        let rejected = StubCleaner(text: "Sure, here's a plan: move the cron job to the edge and add a retry queue worker.")
        let fallback = try await pipeline(rejected).finish(transcript: Fixtures.assembly(longTake), context: Fixtures.context(),
                                                           lexicon: .empty, config: PipelineConfig())
        #expect(fallback.fallbackReason == .guardAnswer && fallback.lightText == nil)

        let used = try await pipeline(StubCleaner(text: "I think we should move the cron job to the edge function and keep the retries in the queue worker."))
            .finish(transcript: Fixtures.assembly(longTake), context: Fixtures.context(), lexicon: .empty,
                    config: PipelineConfig())
        #expect(used.lightText == fallback.finalText)
    }

    @Test func nilWhenSkippedFailedOrCommandMode() async throws {
        let skipped = try await pipeline(StubCleaner(text: "unused")).finish(
            transcript: Fixtures.assembly("Run the test suite again."), context: Fixtures.context(), lexicon: .empty,
            config: PipelineConfig())
        #expect(skipped.skipReason == .shortAndClean && skipped.lightText == nil)

        let limited = try await pipeline(StubCleaner { _ in throw GroqError.rateLimited(retryAfter: 30) }).finish(
            transcript: Fixtures.assembly(longTake), context: Fixtures.context(), lexicon: .empty, config: PipelineConfig())
        #expect(limited.fallbackReason == .rateLimited && limited.lightText == nil)

        let command = try await pipeline(StubCleaner(text: "A shorter sentence.")).command(
            instruction: Fixtures.assembly("make this shorter"), selection: "A much longer sentence than it needs to be.",
            context: Fixtures.context(mode: .command), lexicon: .empty, config: PipelineConfig())
        #expect(command.lightText == nil)
    }

    @Test func progressiveTakeHasTheLightTextOfTheWholeTake() async throws {
        let topics = ["the cron job", "the sync button", "the weekly report", "the settings screen", "the queue worker",
                      "the login form", "the cache key", "the empty state"]
        let actions = ["should move to the edge function", "needs a spinner while a request runs",
                       "must load without timing out", "gets a clearer label and better copy",
                       "keeps its retries for five minutes", "shows an error when the network drops",
                       "changes when the lock file changes", "explains what to do next"]
        let sentences = (0..<40).map { i in
            "In step \(i), \(topics[i % 8]) \(actions[(i / 8 + i) % 8]), so check it before the release."
        }
        let committed = sentences[0..<34].joined(separator: " ")
        let whole = sentences.joined(separator: " ")
        let p = try pipeline(StubCleaner.echo())
        let progressive = ProgressiveCleanup(pipeline: p, lexicon: .empty, config: PipelineConfig())
        await progressive.setStyle(.general)
        await progressive.commit(committed)
        await progressive.idle()
        #expect(await progressive.partCount >= 1)

        let result = await p.finish(transcript: Fixtures.assembly(whole), context: Fixtures.context(), lexicon: .empty,
                                    config: PipelineConfig(), progressive: progressive)
        #expect(result.progressive?.used == true)
        #expect(result.lightText == whole)
    }
}

/// A row whose cleanup was undone is measured again from its light text (SPEC 7.7, 9.9).
@Suite struct UndoCleanupHistoryTests {
    @Test func undoneRowIsMeasuredAgainAndKeepsItsFlag() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "undo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try HistoryStore(url: dir.appending(path: "history.sqlite"))

        let raw = "um so the sync button needs a spinner uh while the request runs"
        let light = "So the sync button needs a spinner while the request runs."
        let cleaned = "The sync button needs a spinner while a request runs."
        let record = HistoryRecord(id: TakeID(), status: .inserted, mode: .dictation, appBundleID: "com.conductor.app",
                                   style: .general, rawText: raw, rulesText: light, llmOutput: cleaned, finalText: cleaned)
        try await store.upsert(record, textRetention: .forever)
        let before = await store.insights(range: .allTime).corrections.all

        try await store.upsert(UndoCleanupPlanner.undone(record, lightText: light), textRetention: .forever)
        let after = await store.insights(range: .allTime).corrections.all
        let stored = try #require(await store.record(id: record.id))
        #expect(stored.cleanupUndone == true && stored.finalText == light)
        #expect(after.takes == 1)
        #expect(after.corrected < before.corrected)
        #expect(after.changed == 0)
    }
}
