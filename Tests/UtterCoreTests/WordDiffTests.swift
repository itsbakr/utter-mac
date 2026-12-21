import Foundation
import Testing
@testable import UtterCore

/// Word diff and per-take counts (SPEC 9.9, 9.10). Synthetic developer-prompt text only.
@Suite struct WordDiffTests {
    private func joined(_ segments: [WordDiff.Segment]) -> (before: String, after: String) {
        (segments.map(\.before).joined(), segments.map(\.after).joined())
    }

    @Test func identicalTextsHaveNoChanges() {
        let text = "Move the cron job to the edge function."
        let counts = WordDiff.counts(from: text, to: text)
        #expect(counts == WordDiff.Counts(beforeWords: 8, afterWords: 8))
        #expect(WordDiff.segments(from: text, to: text) == [WordDiff.Segment(kind: .same, before: text, after: text)])
        #expect(WordDiff.counts(from: "", to: "") == WordDiff.Counts())
        #expect(WordDiff.segments(from: "", to: "").isEmpty)
    }

    @Test func caseAndPunctuationNeverCount() {
        let counts = WordDiff.counts(from: "so fix the login form bug", to: "So, fix the login-form bug!")
        // "login-form" is one token whose letters equal "loginform": a joined spelling, counted as one change.
        #expect(counts.removed == 1 && counts.changed == 1 && counts.added == 0)
        let polite = WordDiff.counts(from: "please review the queue worker", to: "Please review the queue worker.")
        #expect(polite.corrected == 0)
    }

    @Test func fillersRemovedAreCounted() {
        let raw = "um so like we should, you know, ship the cache fix and I mean basically today"
        let final = "We should ship the cache fix today."
        let counts = WordDiff.counts(from: raw, to: final)
        #expect(counts.beforeWords == 16 && counts.afterWords == 7)
        #expect(counts.removed == 9 && counts.changed == 0 && counts.added == 0)
        // um, like, you know, I mean, basically; "so" and "and" are not fillers.
        #expect(counts.fillers == 7)
    }

    @Test func insertionsAndReplacements() {
        let added = WordDiff.counts(from: "ship it", to: "Please ship it now.")
        #expect(added.added == 2 && added.removed == 0 && added.changed == 0)
        let replaced = WordDiff.counts(from: "deploy the super base migration tonight",
                                       to: "Deploy the Supabase migration tonight.")
        #expect(replaced.changed == 1 && replaced.removed == 1 && replaced.added == 0 && replaced.corrected == 2)
        // A filler the other side keeps is not a removed filler.
        let kept = WordDiff.counts(from: "it looks like a race", to: "it looks like a race condition")
        #expect(kept.fillers == 0 && kept.added == 1)
    }

    @Test func segmentsPartitionBothTextsExactly() {
        let before = "um the sync button\nneeds a spinner, you know, while it runs\n\nand then the retries"
        let after = "The sync button\nneeds a spinner while it runs.\n\nThen the retries keep going."
        let segments = WordDiff.segments(from: before, to: after)
        #expect(joined(segments).before == before)
        #expect(joined(segments).after == after)
        #expect(segments.contains { $0.kind == .removed && $0.before.contains("you know") })
        #expect(segments.contains { $0.kind == .added && $0.after.contains("keep going.") })
        #expect(segments.first?.kind == .removed)
        // Leading and trailing text with no words stays with its side.
        let edges = WordDiff.segments(from: "  ship it  ", to: "- ship it now -")
        #expect(joined(edges).before == "  ship it  " && joined(edges).after == "- ship it now -")
    }

    @Test func myersFindsAShortestScript() {
        let a = "a b c a b b a".split(separator: " ").map(String.init)
        let b = "c b a b a c".split(separator: " ").map(String.init)
        let (hunks, estimated) = WordDiff.diff(a, b)
        #expect(!estimated)
        let kept = hunks.filter { $0.kind == .same }.reduce(0) { $0 + $1.a.count }
        #expect(kept == 4)   // the longest common subsequence of the classic example
        #expect(hunks.first?.a.lowerBound == 0 && hunks.last?.a.upperBound == a.count)
        #expect(hunks.last?.b.upperBound == b.count)
    }

    @Test func overTheCapTheMiddleIsOneEstimatedBlock() {
        let a = (0..<41).map { "w\($0)" }
        let b = (0..<41).map { $0 % 2 == 0 ? "w\($0)" : "x\($0)" }
        let (hunks, estimated) = WordDiff.diff(a, b, maxEdits: 5)
        #expect(estimated)
        #expect(hunks.count == 3 && hunks[1].kind == .replace)   // common prefix, the block, common suffix
        #expect(hunks[0].kind == .same && hunks[0].a == 0..<1 && hunks[2].a == 40..<41)
        #expect(!WordDiff.diff(a, b).estimated)
    }

    @Test func longTakesDiffQuickly() {
        let words = ["deploy", "the", "queue", "worker", "and", "check", "the", "cache", "key", "before", "release"]
        let raw = (0..<1_200).map { i in i % 25 == 0 ? "um" : words[i % words.count] }.joined(separator: " ")
        let final = raw.replacingOccurrences(of: "um ", with: "").replacingOccurrences(of: "cache", with: "Redis cache")
        let start = ContinuousClock.now
        let counts = WordDiff.counts(from: raw, to: final)
        #expect(ContinuousClock.now - start < .milliseconds(250))
        // 48 fillers out, 105 words in; a filler right before "cache" pairs with "Redis" as one change.
        #expect(!counts.estimated && counts.fillers == 48)
        #expect(counts.removed + counts.changed == 48 && counts.added + counts.changed == 105)
    }

    // MARK: - Take counts

    private func record(mode: DictationMode = .dictation, raw: String?, final: String?,
                        skip: SkipReason? = nil) -> HistoryRecord {
        HistoryRecord(id: TakeID(), status: .inserted, mode: mode, style: .general, rawText: raw, finalText: final,
                      skipReason: skip)
    }

    @Test func takeCountsFromARecord() throws {
        let counts = try #require(TakeCounts.measure(record(raw: "uh open a pull request for the login form",
                                                           final: "Open a pull request for the login form.")))
        #expect(counts == TakeCounts(rawWords: 9, finalWords: 8, removedWords: 1, fillerWords: 1))
        #expect(counts.correctedWords == 1)
        // "gonna" kept as said changes nothing.
        #expect(TakeCounts.measure(record(raw: "we're gonna ship it", final: "We're gonna ship it."))?.correctedWords == 0)
        // A whole-take snippet counts its words, never corrections.
        let snippet = TakeCounts.measure(record(raw: "my review checklist", final: "1. Tests pass\n2. Docs updated",
                                                skip: .wholeTakeSnippet))
        #expect(snippet == TakeCounts(rawWords: 3, finalWords: 6))
        #expect(TakeCounts.measure(record(mode: .command, raw: "make it shorter", final: "Short.")) == nil)
        #expect(TakeCounts.measure(record(raw: nil, final: "Ship it.")) == nil)
        #expect(TakeCounts.measure(record(raw: " . ", final: "Ship it.")) == nil)
    }

    @Test func midSentenceSnippetsAreNotCorrections() throws {
        let checklist = (1...30).map { "step \($0)" }.joined(separator: " ")
        let snippet = Snippet(trigger: "review checklist", expansion: checklist)
        let raw = "um add my review checklist here"
        let rules = RulesPass.run(raw, lexicon: Lexicon(snippets: [snippet]), pressEnterEnabled: false)
        #expect(rules.snippetWords == 60)
        var take = record(raw: raw, final: "Add my \(checklist) here.")
        take.snippetWords = rules.snippetWords
        let counts = try #require(TakeCounts.measure(take))
        // Only the "um" was an edit; the 60 words that stand for "review checklist" are not.
        #expect(counts == TakeCounts(rawWords: 6, finalWords: 63, removedWords: 1, fillerWords: 1))
        // Taking words out never goes below zero, and fillers stay within the removed and changed words.
        var few = TakeCounts(rawWords: 4, finalWords: 6, removedWords: 1, changedWords: 1, addedWords: 2,
                             fillerWords: 2)
        few.leaveOut(5)
        #expect(few == TakeCounts(rawWords: 4, finalWords: 6))
    }

    @Test func finalWordCountMatchesTheWordsColumnAfterTheTextIsGone() {
        var take = record(raw: "done ship it", final: "Done - ship it.")
        #expect(take.finalWordCount == 3)
        take.dropText()
        #expect(take.finalText == nil && take.finalWordCount == 3)
        #expect(record(raw: "press enter", final: nil).finalWordCount == nil)
    }

    @Test func paceNeedsTenSecondsOfAudio() {
        #expect(TakeCounts.pace(words: 40, voicedSeconds: 20, audioSeconds: 24) == 120)
        #expect(TakeCounts.pace(words: 12, voicedSeconds: 5, audioSeconds: 9.9) == nil)
        #expect(TakeCounts.pace(words: 12, voicedSeconds: 0, audioSeconds: 30) == nil)
    }
}

/// Local calendar days and the Groq day (SPEC 9.10).
@Suite struct LocalDayTests {
    private func calendar(_ zone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    private func date(_ text: String) -> Date { try! Date(text, strategy: .iso8601) }

    @Test func lateEveningIsStillTodayLocallyButTomorrowOnGroqsDay() {
        // 30 Nov 2026, 23:30 in California is 1 Dec 07:30 UTC.
        let take = date("2026-12-01T07:30:00Z")
        #expect(LocalDay(take, calendar: calendar("America/Los_Angeles")).description == "2026-11-30")
        #expect(QuotaTracker.dayKey(take) == "2026-12-01")
        #expect(LocalDay(take, calendar: calendar("Asia/Tokyo")).description == "2026-12-01")
    }

    @Test func daylightSavingNeverSkipsOrRepeatsADay() {
        let springForward = LocalDay(year: 2026, month: 3, day: 7)
        #expect(springForward.adding(days: 1) == LocalDay(year: 2026, month: 3, day: 8))
        #expect(springForward.adding(days: 2) == LocalDay(year: 2026, month: 3, day: 9))
        let fallBack = LocalDay(year: 2026, month: 10, day: 31)
        #expect(fallBack.adding(days: 1).description == "2026-11-01")
        #expect(fallBack.days(to: LocalDay(year: 2026, month: 11, day: 30)) == 30)
        // Midnight of a day in California across the change is 23 or 25 hours from the next one.
        let la = calendar("America/Los_Angeles")
        let start = LocalDay(year: 2026, month: 11, day: 1).start(in: la)
        let next = LocalDay(year: 2026, month: 11, day: 2).start(in: la)
        #expect(next.timeIntervalSince(start) == 25 * 3_600)
        #expect(LocalDay(start, calendar: la).description == "2026-11-01")
    }

    @Test func stringsRoundTripAndBadDaysAreRejected() throws {
        let day = try #require(LocalDay("2026-02-28"))
        #expect(day.description == "2026-02-28" && day.adding(days: 1).description == "2026-03-01")
        for bad in ["2026-02-30", "2026-2-5", "26-02-05", "2026/02/05", "", "2026-13-01"] {
            #expect(LocalDay(bad) == nil, "\(bad)")
        }
        let data = try JSONEncoder().encode([day])
        #expect(String(decoding: data, as: UTF8.self) == #"["2026-02-28"]"#)
        #expect(try JSONDecoder().decode([LocalDay].self, from: data) == [day])
    }

    @Test func orderingSpansAndWeeks() {
        let a = LocalDay(year: 2026, month: 11, day: 30)
        let b = LocalDay(year: 2026, month: 12, day: 1)
        #expect(a < b && b > a && [b, a].sorted() == [a, b])
        #expect(LocalDay.span(a, b) == [a, b] && LocalDay.span(b, a).isEmpty)
        #expect(a.weekday == 2)                                                 // a Monday
        #expect(a.weekStart(firstWeekday: 2) == a)
        #expect(a.weekStart(firstWeekday: 1) == LocalDay(year: 2026, month: 11, day: 29))
        #expect(b.weekStart(firstWeekday: 2) == a)
        #expect(LocalDay.today(calendar: calendar("UTC"), now: date("2026-11-30T12:00:00Z")) == a)
    }
}
