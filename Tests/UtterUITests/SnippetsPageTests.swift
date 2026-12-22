import Foundation
import Testing
import UtterCore
@testable import UtterUI

/// The Snippets page's value logic: filters, counts, sort and search, the copy, the add and edit checks, the live
/// preview and the import review. Snippets are invented. The views are checked by yapnip-render.
@Suite struct SnippetsPageTests {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles") ?? .gmt
        return calendar
    }()

    static let locale = Locale(identifier: "en_US")

    /// Mon 30 Nov 2026, 3:52 PM in California.
    static let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 15, minute: 52)) ?? Date()

    static func daysAgo(_ days: Int, hour: Int = 10) -> Date {
        let day = calendar.date(byAdding: .day, value: -days, to: calendar.startOfDay(for: now)) ?? now
        return calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day) ?? day
    }

    static func snippet(_ trigger: String, _ expansion: String, uses: Int = 0, lastUsed: Int? = nil) -> Snippet {
        Snippet(trigger: trigger, expansion: expansion, useCount: uses, lastUsed: lastUsed.map { daysAgo($0) })
    }

    /// In the order they were added.
    static let snippets: [Snippet] = [
        snippet("my email", "hello@example.com"),
        snippet("review checklist", "Check the diff for dead code.", uses: 14, lastUsed: 0),
        snippet("plan first", "Write the plan as numbered steps.", uses: 7, lastUsed: 1),
        snippet("paste the error", "Here is the error: {clipboard} Find the cause.", uses: 7, lastUsed: 6),
        snippet("standup notes", "{date}\nYesterday:\nToday:", uses: 1, lastUsed: 7),
        snippet("Ünïcode check", "Fix the accents in the release notes.", uses: 2, lastUsed: 30),
    ]

    // MARK: Counts, filters, sort, search

    @Test func countsMatchTheFiltersAndTheWeekIsTheLastSevenLocalDays() {
        let counts = SnippetsList.counts(Self.snippets, now: Self.now, calendar: Self.calendar)
        #expect(counts == SnippetsCounts(snippets: 6, usedThisWeek: 3, withVariables: 2, uses: 31))
        for filter in SnippetsFilter.allCases {
            let rows = SnippetsList.rows(Self.snippets, filter: filter, sort: .mostUsed, query: "", now: Self.now,
                                         calendar: Self.calendar)
            #expect(rows.count == counts.count(filter))
        }
        // Used 6 days ago is inside the week; 7 days ago is not
        #expect(SnippetsList.isUsedThisWeek(Self.snippets[3], now: Self.now, calendar: Self.calendar))
        #expect(!SnippetsList.isUsedThisWeek(Self.snippets[4], now: Self.now, calendar: Self.calendar))
        #expect(!SnippetsList.isUsedThisWeek(Self.snippets[0], now: Self.now, calendar: Self.calendar))
    }

    @Test func sortOrders() {
        func triggers(_ sort: SnippetsSort) -> [String] {
            SnippetsList.rows(Self.snippets, filter: .all, sort: sort, query: "", now: Self.now, calendar: Self.calendar)
                .map(\.trigger)
        }
        // Ties on uses go to the more recent one
        #expect(triggers(.mostUsed) == ["review checklist", "plan first", "paste the error", "Ünïcode check",
                                        "standup notes", "my email"])
        #expect(triggers(.recentlyUsed) == ["review checklist", "plan first", "paste the error", "standup notes",
                                            "Ünïcode check", "my email"])
        #expect(triggers(.alphabetical) == ["my email", "paste the error", "plan first", "review checklist",
                                            "standup notes", "Ünïcode check"])
        // The file keeps the order they were added, so the last one is the newest
        #expect(triggers(.newest).first == "Ünïcode check")
        #expect(triggers(.newest).last == "my email")
    }

    @Test func searchLooksAtTriggersAndTextIgnoringCaseAndAccents() {
        func found(_ query: String) -> [String] {
            SnippetsList.rows(Self.snippets, filter: .all, sort: .alphabetical, query: query, now: Self.now,
                              calendar: Self.calendar).map(\.trigger)
        }
        #expect(found("CHECKLIST") == ["review checklist"])
        #expect(found("unicode") == ["Ünïcode check"])
        #expect(found("dead code") == ["review checklist"])
        #expect(found("error cause") == ["paste the error"])
        #expect(found("example.com") == ["my email"])
        #expect(found("nothing like this").isEmpty)
        #expect(found("  ").count == Self.snippets.count)
    }

    @Test func shiftClickSelectsTheRangeInListOrder() {
        let rows = Self.snippets
        let range = SnippetsList.range(from: rows[1].id, to: rows[3].id, in: rows)
        #expect(range == Set(rows[1...3].map(\.id)))
        #expect(SnippetsList.range(from: nil, to: rows[2].id, in: rows) == [rows[2].id])
    }

    // MARK: Copy

    @Test func subtitleSaysTheCountAndTheMonthsUses() {
        #expect(SnippetsText.subtitle(snippets: 0, usesThisMonth: 3) == "No snippets yet")
        #expect(SnippetsText.subtitle(snippets: 9, usesThisMonth: nil) == "9 snippets")
        #expect(SnippetsText.subtitle(snippets: 1, usesThisMonth: 0) == "1 snippet · none used this month")
        #expect(SnippetsText.subtitle(snippets: 2, usesThisMonth: 1) == "2 snippets · used once this month")
        #expect(SnippetsText.subtitle(snippets: 9, usesThisMonth: 1_041) == "9 snippets · used 1,041 times this month")
        #expect(SnippetsText.uses(0) == "None")
        #expect(SnippetsText.uses(14) == "14")
    }

    @Test func lastUsedIsTodayYesterdayAWeekdayThenADate() {
        func label(_ date: Date?) -> String {
            SnippetsText.lastUsed(date, now: Self.now, calendar: Self.calendar, locale: Self.locale)
        }
        #expect(label(nil) == "Never")
        #expect(label(Self.daysAgo(0, hour: 0)) == "Today")
        #expect(label(Self.daysAgo(1, hour: 23)) == "Yesterday")
        #expect(label(Self.daysAgo(3)) == "Friday")
        #expect(label(Self.daysAgo(6)) == "Tuesday")
        #expect(label(Self.daysAgo(8)) == "Sun, Nov 22")
        #expect(label(Self.daysAgo(400)) == "Oct 26, 2025")
        #expect(SnippetsText.lastUsedPhrase(Self.daysAgo(1), now: Self.now, calendar: Self.calendar, locale: Self.locale)
                    == "last used yesterday")
        #expect(SnippetsText.lastUsedPhrase(Self.daysAgo(3), now: Self.now, calendar: Self.calendar, locale: Self.locale)
                    == "last used on Friday")
    }

    @Test func piecesShowLineBreaksAndVariables() {
        let text = "{date}\n\n  Yesterday: shipped\nBlockers: {clipboard} and {nope}"
        #expect(SnippetsText.pieces(text, oneLine: true) == [
            .variable(.date), .lineBreak, .text("Yesterday: shipped"), .lineBreak, .text("Blockers: "),
            .variable(.clipboard), .text(" and {nope}"),
        ])
        #expect(SnippetsText.pieces("a\n\nb") == [.text("a"), .lineBreak, .lineBreak, .text("b")])
        // A line too long for its column ends before a variable with words ahead of it, never inside one
        #expect(SnippetExpansionLine.cuts(SnippetsText.pieces(text, oneLine: true)) == [5])
        #expect(SnippetExpansionLine.cuts(SnippetsText.pieces("Run {date}, then {clipboard} and {time}")) == [1, 3, 5])
        #expect(SnippetExpansionLine.cuts(SnippetsText.pieces("{clipboard}")).isEmpty)
        #expect(SnippetsText.lineCount(text) == 4)
        #expect(SnippetsText.lineCount("one line\n") == 1)
        #expect(SnippetsText.lineCount("  ") == 0)
        #expect(SnippetsText.variables(in: "{time} then {date} and {time}") == [.time, .date])
        #expect(SnippetsText.variables(in: "no braces").isEmpty)
        #expect(SnippetsText.unknownPlaceholders(in: "Hi {name}, {date} {name} {} {two words} {x_1}") == ["{name}", "{x_1}"])
        #expect(SnippetsText.plain("Paste {clipboard}\nthen   run") == "Paste clipboard then run")
    }

    @Test func voiceOverReadsTheRow() {
        #expect(SnippetsText.spoken(Self.snippets[3], now: Self.now, calendar: Self.calendar)
                    .hasPrefix("paste the error, types: Here is the error: clipboard Find the cause., used 7 times, last used on "))
        #expect(SnippetsText.spoken(Self.snippets[0], now: Self.now, calendar: Self.calendar)
                    == "my email, types: hello@example.com, not used yet")
    }

    @Test func variablesFillAsThePipelineWritesThem() {
        #expect(SnippetVariable.date.value(now: Self.now, calendar: Self.calendar) == "2026-11-30")
        #expect(SnippetVariable.time.value(now: Self.now, calendar: Self.calendar) == "15:52")
        #expect(SnippetVariable.clipboard.value(now: Self.now, calendar: Self.calendar) == nil)
        #expect(SnippetVariable.date.token == "{date}")
    }

    @Test func dateFillInIsGregorianWhateverTheMacCalendar() {
        for identifier in [Calendar.Identifier.buddhist, .japanese] {
            var calendar = Calendar(identifier: identifier)
            calendar.timeZone = Self.calendar.timeZone
            #expect(SnippetVariable.date.value(now: Self.now, calendar: calendar) == "2026-11-30")
            #expect(SnippetVariable.date.detail(now: Self.now, calendar: calendar) == "Today's date, as 2026-11-30")
            let tried = SnippetTry.run(phrase: "Standup notes.", trigger: "standup notes", expansion: "{date}",
                                       now: Self.now, calendar: calendar)
            #expect(tried.pieces == [.variable(.date, value: "2026-11-30")])
        }
    }

    // MARK: Add and edit

    @Test func draftChecks() {
        let isCommon: (String) -> Bool = { ["the", "email"].contains($0) }
        func issues(_ trigger: String, _ expansion: String = "Some text", editing: Snippet.ID? = nil) -> [SnippetDraftIssue] {
            SnippetEditorDraft(snippetID: editing, trigger: trigger, expansion: expansion)
                .issues(in: Self.snippets, isCommonWord: isCommon)
        }
        #expect(issues("  ") == [.emptyTrigger])
        #expect(issues("...") == [.emptyTrigger])
        // Triggers compare as spoken
        #expect(issues("Review   Checklist.") == [.duplicateTrigger("review checklist")])
        #expect(issues("review checklist", editing: Self.snippets[1].id).isEmpty)
        #expect(issues("Email") == [.everydayWord("email")])
        #expect(issues("link") == [.everydayWord("link")])
        #expect(issues("my link").isEmpty)
        #expect(issues("deploy notes", " \n ") == [.emptyExpansion])
        #expect(issues("deploy notes", String(repeating: "a", count: 4_001)) == [.expansionTooLong(4_001)])
        #expect(issues("deploy notes", "Hi {name}") == [.unknownVariable("{name}")])
        #expect(!SnippetDraftIssue.everydayWord("email").blocksSave)
        #expect(!SnippetDraftIssue.unknownVariable("{name}").blocksSave)
        #expect(SnippetDraftIssue.duplicateTrigger("x").blocksSave)
        #expect(SnippetDraftIssue.emptyTrigger.message == nil)
        #expect(SnippetEditorDraft(trigger: "  deploy \t notes ").cleanTrigger == "deploy notes")
    }

    // MARK: Live preview

    @Test func saidOnItsOwnTheTextIsTypedAsWrittenWithFillIns() {
        let result = SnippetTry.run(phrase: "Standup notes.", trigger: "standup notes", expansion: "{date}\nYesterday: {time}",
                                    now: Self.now, calendar: Self.calendar)
        #expect(result.kind == .onItsOwn)
        #expect(result.pieces == [.variable(.date, value: "2026-11-30"), .lineBreak, .typed("Yesterday: "),
                                  .variable(.time, value: "15:52")])
        #expect(result.text == "2026-11-30\nYesterday: 15:52")
    }

    @Test func inASentenceTheSnippetIsKeptBetweenTheSaidWords() {
        let result = SnippetTry.run(phrase: "um okay paste the error and tell me what broke", trigger: "paste the error",
                                    expansion: "Here is the error: {clipboard} Find the cause.", now: Self.now,
                                    calendar: Self.calendar)
        #expect(result.kind == .inSentence)
        #expect(result.pieces.first == .said("okay "))
        #expect(result.pieces.contains(.variable(.clipboard, value: nil)))
        #expect(result.pieces.last == .said(" and tell me what broke"))
        #expect(result.text == "okay Here is the error: {clipboard} Find the cause. and tell me what broke")
    }

    @Test func noMatchAndNothingToTry() {
        let miss = SnippetTry.run(phrase: "paste it", trigger: "paste the error", expansion: "Text", now: Self.now)
        #expect(miss.kind == .noMatch)
        #expect(miss.text == "paste it")
        #expect(SnippetTry.run(phrase: "", trigger: "a b", expansion: "Text", now: Self.now).kind == .empty)
        #expect(SnippetTry.run(phrase: "a b", trigger: "", expansion: "Text", now: Self.now).kind == .empty)
        #expect(SnippetTry.run(phrase: "a b", trigger: "a b", expansion: " ", now: Self.now).kind == .empty)
        #expect(SnippetTryMode.phrase(.inSentence, trigger: "plan first", custom: "") == "Okay, plan first, thanks")
        #expect(SnippetTryMode.phrase(.inSentence, trigger: "", custom: "x") == "")
        #expect(SnippetTryMode.phrase(.custom, trigger: "plan first", custom: "say it") == "say it")
    }

    // MARK: Import review

    @Test func importReviewSummaryAndChoices() {
        let batch = SnippetImport.Batch(snippets: [
            Snippet(trigger: "explain this", expansion: "Explain it."),
            Snippet(trigger: "Plan first.", expansion: "Another plan."),
            Snippet(trigger: "my email", expansion: "hello@example.com"),
        ], skipped: 2)
        let review = SnippetImportReview(source: .file(name: "team.csv", kind: .csv), plan: SnippetImport.plan(batch, into: Self.snippets))
        #expect(review.sourceName == "team.csv")
        #expect(review.summary == "3 snippets: 1 new, 1 differs from yours, 1 already here")
        #expect(review.footnote == "1 snippet already matches yours. 2 rows were skipped: no trigger, no text, a repeat, or over 4,000 characters.")
        #expect(review.defaultNew == Set(review.plan.new.map(\.id)))
        #expect(review.plan.conflicts.first?.existing.trigger == "plan first")
        #expect(SnippetImportReview.applyTitle(new: 9, replacing: 0) == "Add 9 snippets")
        #expect(SnippetImportReview.applyTitle(new: 1, replacing: 0) == "Add 1 snippet")
        #expect(SnippetImportReview.applyTitle(new: 2, replacing: 1) == "Add 2 and replace 1")
        #expect(SnippetImportReview.applyTitle(new: 0, replacing: 3) == "Replace 3")
    }

    @Test func startersHaveThreeDistinctTriggers() {
        #expect(SnippetStarters.all.count == 3)
        #expect(Set(SnippetStarters.all.map { SnippetImport.triggerKey($0.trigger) }).count == 3)
        for starter in SnippetStarters.all {
            #expect(SnippetEditorDraft(trigger: starter.trigger, expansion: starter.expansion).issues(in: []).isEmpty)
        }
    }
}
