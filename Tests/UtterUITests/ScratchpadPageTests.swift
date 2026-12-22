import Foundation
import Testing
import UtterCore
@testable import UtterUI

/// The Scratchpad page and note editor logic: row times, previews, to-dos, the subtitle, and the Polish review
/// paragraphs and counts. The views are checked by yapnip-render. All note text here is made up.
@Suite struct ScratchpadTextTests {
    private let calendar = Calendar(identifier: .gregorian)
    /// Monday 30 November 2026, 3:52 PM in the test's calendar.
    private var now: Date { calendar.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 15, minute: 52))! }

    private func day(_ offset: Int, _ hour: Int = 9) -> Date {
        let start = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now))!
        return calendar.date(bySettingHour: hour, minute: 20, second: 0, of: start)!
    }

    @Test func rowTimesNameTheDayForAWeekThenTheDate() {
        let today = day(0), yesterday = day(-1), saturday = day(-2), lastWeek = day(-9), lastYear = day(-400)
        #expect(ScratchpadText.rowTime(today, now: now, calendar: calendar) == "Today, \(HubFormat.time(today))")
        #expect(ScratchpadText.rowTime(yesterday, now: now, calendar: calendar) == "Yesterday, \(HubFormat.time(yesterday))")
        let weekday = saturday.formatted(Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).weekday(.wide))
        #expect(ScratchpadText.rowTime(saturday, now: now, calendar: calendar) == "\(weekday), \(HubFormat.time(saturday))")
        #expect(ScratchpadText.rowTime(lastWeek, now: now, calendar: calendar) == HubFormat.shortDay(lastWeek))
        #expect(ScratchpadText.rowTime(lastYear, now: now, calendar: calendar).contains("2025"))
        #expect(ScratchpadText.editorTime(today, now: now, calendar: calendar) == "Today at \(HubFormat.time(today))")
    }

    @Test func previewDropsTheTitleLineAndListMarkers() {
        let body = "Things to try this week\n- Profile the list.\n- [ ] Ask about the quota.\n\n1. Rename the helper."
        #expect(ScratchpadText.preview(body: body, hasCustomTitle: false)
                == "Profile the list. Ask about the quota. Rename the helper.")
        #expect(ScratchpadText.preview(body: "Heads up, the build is fixed.", hasCustomTitle: true)
                == "Heads up, the build is fixed.")
        #expect(ScratchpadText.preview(body: "Only a title", hasCustomTitle: false).isEmpty)
    }

    @Test func openTodosCountListItemsThatAreNotTicked() {
        let body = "Week\n- one\n* two\n- [x] done\n[ ] three\n3) four\nplain line"
        #expect(ScratchpadText.openTodos(body) == 4)
        #expect(ScratchpadText.openTodos("No list here.\nStill none.") == 0)
    }

    @Test func subtitleAndWords() {
        #expect(ScratchpadText.subtitle(notes: 0) == "No notes yet · saved on this Mac")
        #expect(ScratchpadText.subtitle(notes: 1) == "1 note · saved on this Mac")
        #expect(ScratchpadText.subtitle(notes: 6) == "6 notes · saved on this Mac")
        #expect(ScratchpadText.words("Run the tests, then report.") == 5)
    }

    @Test func rowFromAStoredNote() {
        let note = ScratchNote(body: "Plan\n- fix the flaky test\n- move the cron job", createdAt: now)
        let row = ScratchpadNoteRow(note: note, polished: true, sentTo: "Slack")
        #expect(row.title == "Plan")
        #expect(row.preview == "fix the flaky test move the cron job")
        #expect(row.openTodos == 2 && row.words == 9 && row.polished && row.sentTo == "Slack")
        #expect(ScratchpadText.rowLabel(row, now: now).hasSuffix("polished, 2 to-dos, sent to Slack"))
    }
}

@Suite struct NotePolishReviewTests {
    static let original = "So what I'm going to do is move the counts into badges.\n- fix the um flaky test\n- update the docs"
    static let polished = "I'll move the counts into badges.\n- Fix the flaky test.\n- Update the docs."

    private func text(_ paragraph: [NoteDiffRun], keeping kinds: Set<NoteDiffRun.Kind>) -> String {
        paragraph.filter { kinds.contains($0.kind) }.map(\.text).joined()
    }

    @Test func changesKeepOneParagraphPerLineAndRebuildBothSides() {
        let review = NotePolishReview(original: Self.original, polished: Self.polished)
        let changes = NoteDiffLayout.paragraphs(review, view: .changes)
        #expect(changes.count == 3)
        let polishedLines = Self.polished.split(separator: "\n").map(String.init)
        for (paragraph, line) in zip(changes, polishedLines) {
            let rebuilt = text(paragraph, keeping: [.same, .added]).trimmingCharacters(in: .whitespaces)
            #expect(rebuilt.replacingOccurrences(of: "  ", with: " ") == line)
        }
        #expect(changes[0].contains { $0.kind == .removed } && changes[0].contains { $0.kind == .added })
        #expect(NoteDiffLayout.paragraphs(review, view: .polished).map { text($0, keeping: [.same]) } == polishedLines)
        #expect(NoteDiffLayout.paragraphs(review, view: .original).count == 3)
    }

    @Test func countsAndCostLine() {
        let review = NotePolishReview(original: "we could maybe look at it", polished: "can we look at it",
                                      seconds: 0.94, tokens: 612)
        #expect(review.removedWords == review.counts.removed + review.counts.changed)
        #expect(review.addedWords == review.counts.added + review.counts.changed)
        #expect(review.removedWords > 0 && review.addedWords > 0)
        #expect(review.costLine == "One cleanup call, \(ScratchpadText.seconds(0.94)) and 612 tokens. "
                + "Your original stays until you keep the polish.")
        #expect(NotePolishReview(original: "a b", polished: "a").costLine.hasPrefix("One cleanup call. "))
    }

    @Test func aReplacementReadsAsStruckThenNewWords() {
        let review = NotePolishReview(original: "so what I'm going to do is move", polished: "so I'll move")
        let runs = NoteDiffLayout.paragraphs(review, view: .changes)[0]
        let spoken = NoteDiffLayout.spoken(runs)
        #expect(spoken.contains("removed: what I'm going to do is,"))
        #expect(spoken.contains("added: I'll,"))
    }

    @Test func polishStatesTellReviewApart() {
        let review = NotePolishReview(original: "a b c", polished: "a c")
        #expect(NotePolishState.review(review).isReviewing)
        #expect(!NotePolishState.running.isReviewing && !NotePolishState.failed("x").isReviewing)
    }

    /// One live Polish on the personal key (opt-in: UTTER_LIVE_TESTS=1), fed into the review the editor shows.
    /// Prints nothing from the note or the answer.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["UTTER_LIVE_TESTS"] == "1"))
    func livePolishBecomesAReview() async throws {
        let key = try #require(EnvFile.groqKey(searchingUpFrom: URL(fileURLWithPath: #filePath)))
        let note = """
            Things for tomorrow
            - um so first we fix the flaky test in the queue worker, it fails like one in ten runs
            - move the cron job to the edge function and uh update the runbook at https://example.com/runbook
            - the retry limit should be 5 not 3
            """
        let result = try await ScratchpadPolish.run(note, cleaner: GroqClient(apiKey: { key }), quota: QuotaTracker(),
                                                    prompt: try ScratchpadPolish.loadPrompt()).get()
        let review = NotePolishReview(original: result.original, polished: result.polished, segments: result.segments,
                                      counts: result.counts, seconds: 1, tokens: result.usage?.totalTokens)
        #expect(result.polished.contains("https://example.com/runbook"))
        #expect(review.removedWords > 0)
        #expect(review.tokens ?? 0 > 0)
        let polishedLines = result.polished.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let shown = NoteDiffLayout.paragraphs(review, view: .polished)
            .map { $0.map(\.text).joined().trimmingCharacters(in: .whitespaces) }
        #expect(shown == polishedLines)
        // Every polished line shows in the change; a line the polish dropped shows struck on its own
        let changes = NoteDiffLayout.paragraphs(review, view: .changes)
        #expect(changes.count >= polishedLines.count)
    }
}
