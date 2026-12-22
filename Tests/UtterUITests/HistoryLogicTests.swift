import Foundation
import Testing
import UtterCore
@testable import UtterUI

/// History's value logic: day sections and their counts, scopes, the status filter, search, the inline diff,
/// the detail facts and stages, Teach Yapnip's prefill and checks, and the waterfall note placement. Take text
/// is synthetic developer prompts.
@Suite struct HistoryLogicTests {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles") ?? .gmt
        return calendar
    }()
    static let today = LocalDay(year: 2026, month: 11, day: 30)

    static func take(_ n: Int, daysAgo: Int = 0, hour: Int = 12, status: TakeStatus = .inserted,
                     app: String = "com.conductor.app", name: String? = "Conductor", style: AppStyle = .general,
                     mode: DictationMode = .dictation, words: Int = 10, preview: String? = "Run the tests again.",
                     domain: String? = nil) -> TakeSummary {
        let day = today.adding(days: -daysAgo)
        let date = calendar.date(bySettingHour: hour, minute: n % 60, second: 0, of: day.start(in: calendar)) ?? Date()
        return TakeSummary(id: UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", n)) ?? UUID(),
                           createdAt: date, day: day, status: status, mode: mode, appBundleID: app, appName: name,
                           domain: domain, style: style, preview: preview, audioSeconds: 12, voicedSeconds: 10,
                           words: words, totalMs: 640)
    }

    // MARK: Sections and totals

    @Test func sectionsGroupByDayWithTodayAndYesterday() {
        let rows = [Self.take(1, hour: 15), Self.take(2, hour: 9), Self.take(3, daysAgo: 1), Self.take(4, daysAgo: 6)]
        let sections = HistoryList.sections(rows, today: Self.today, calendar: Self.calendar)
        #expect(sections.map(\.title).prefix(2) == ["Today", "Yesterday"])
        #expect(sections.map { $0.rows.count } == [2, 1, 1])
        let weekday = Self.today.adding(days: -6).start(in: Self.calendar).formatted(.dateTime.weekday(.wide))
        #expect(sections[2].title == weekday)
        #expect(sections[0].summary == "2 takes · 20 words")
    }

    @Test func aDayThatComesBackAfterATimeZoneChangeGetsOneSection() {
        // Newest first by time: a take today after flying west, one stored as tomorrow before the flight, then an
        // earlier one today.
        let rows = [Self.take(1, hour: 20), Self.take(2, daysAgo: -1, hour: 0), Self.take(3, hour: 9)]
        let sections = HistoryList.sections(rows, today: Self.today, calendar: Self.calendar)
        #expect(sections.map(\.day) == [Self.today.adding(days: 1), Self.today])
        #expect(Set(sections.map(\.id)).count == sections.count)
        #expect(sections[1].rows.map(\.id) == [rows[0].id, rows[2].id])
        #expect(sections[1].title == "Today" && sections[1].summary == "2 takes · 20 words")
    }

    @Test func dayCountsDeliveredAndNoSpeechTakesButOnlyDeliveredDictationWords() {
        let rows = [
            Self.take(1, words: 30), Self.take(2, status: .copied, words: 5), Self.take(3, status: .noSpeech, words: 0),
            Self.take(4, status: .failed, words: 0), Self.take(5, status: .cancelled, words: 7),
            Self.take(6, mode: .command, words: 12),
        ]
        let totals = HistoryTotals(rows)
        #expect(totals.takes == 4)
        #expect(totals.words == 35)
        let failedOnly = HistoryList.sections([Self.take(7, status: .failed)], today: Self.today, calendar: Self.calendar)
        #expect(failedOnly.first?.summary == "1 attempt")
        #expect(HistoryTotals(takes: 1, words: 1).line == "1 take · 1 word")
    }

    // MARK: Scopes and filter

    @Test func scopesShowAllTheBusiestAppsAndAIChat() {
        var rows = (0..<5).map { Self.take($0) }
        rows += (5..<8).map { Self.take($0, app: "com.google.Chrome", name: "Google Chrome", style: .aiChat) }
        rows += [Self.take(9, app: "com.apple.mail", name: "Mail", style: .email)]
        let scopes = HistoryList.scopes(rows)
        #expect(scopes.map(\.title) == ["All", "Conductor", "Chrome", "AI chat"])
        #expect(scopes.first?.count == 9)
        let withMail = HistoryList.scopes(rows, selected: .app("com.apple.mail"))
        #expect(withMail.map(\.title) == ["All", "Mail", "Conductor", "Chrome", "AI chat"])
        #expect(HistoryList.appOptions(rows).map(\.count) == [5, 3, 1])
        #expect(HistoryList.styleOptions(rows).map(\.title) == ["Dev and AI", "AI chat", "Email"])
    }

    @Test func filterMatchesScopeAndStatus() {
        let chrome = Self.take(1, status: .failed, app: "com.google.Chrome", style: .aiChat)
        #expect(HistoryFilter(scope: .app("com.google.Chrome")).matches(chrome))
        #expect(HistoryFilter(scope: .style(.aiChat), status: .failed).matches(chrome))
        #expect(!HistoryFilter(status: .delivered).matches(chrome))
        #expect(!HistoryFilter(scope: .app("com.conductor.app")).matches(chrome))
        #expect(HistoryFilter().isActive == false)
        #expect(HistoryFilter(status: .noSpeech).isActive)
    }

    // MARK: Search

    @Test func searchMatchesWordStartsAppsAndDays() {
        let rows = [
            Self.take(1, preview: "Stream the export to disk in batches."),
            Self.take(2, daysAgo: 1, app: "com.google.Chrome", name: "Google Chrome", preview: "Compare the lockfiles.",
                      domain: "github.com"),
            Self.take(3, daysAgo: 3, preview: "Résumé the café notes."),
        ]
        let index = HistorySearchIndex(rows, today: Self.today, calendar: Self.calendar)
        func found(_ query: String) -> [Int] {
            let tokens = HistorySearchIndex.tokens(query)
            return rows.enumerated().filter { index.matches($0.element.id, tokens: tokens) }.map { $0.offset + 1 }
        }
        #expect(found("expo") == [1])
        #expect(found("xport") == [])
        #expect(found("chrome") == [2])
        #expect(found("github") == [2])
        #expect(found("yesterday") == [2])
        #expect(found("today export") == [1])
        #expect(found("november") == [1, 2, 3])
        #expect(found("nov 27") == [3])
        #expect(found("2026-11-30") == [1])
        #expect(found("cafe resume") == [3])
        #expect(found("") == [1, 2, 3])
    }

    // MARK: Inline diff

    @Test func diffStrikesRemovedWordsAndKeepsTheSpacesPlain() {
        let diff = HistoryDiff.make(before: "Okay so um, I want to stream the rows like to disk.",
                                    after: "I want to stream the rows to disk.")
        #expect(diff.removed == 4)
        #expect(diff.added == 0)
        #expect(diff.paragraphs.count == 1)
        let runs = diff.paragraphs[0]
        #expect(runs.first == HistoryDiff.Run("Okay so um,", .removed))
        #expect(runs.filter { $0.kind == .removed }.map(\.text) == ["Okay so um,", "like"])
        // Joining the runs rebuilds the text with single spaces; no space is ever struck
        #expect(runs.map(\.text).joined() == "Okay so um, I want to stream the rows like to disk.")
        #expect(runs.allSatisfy { $0.kind == .same || !$0.text.hasPrefix(" ") && !$0.text.hasSuffix(" ") })
    }

    @Test func diffMarksDictionaryFixesAndKeepsParagraphs() {
        let terms = HistoryDiff.dictionaryKeys(["Postgres", "Next.js"])
        let diff = HistoryDiff.make(before: "Move the post grass schema.\nThen deploy it.",
                                    after: "Move the Postgres schema.\n\nThen deploy it now.", dictionaryTerms: terms)
        #expect(diff.dictionary == 1)
        #expect(diff.added == 1)
        #expect(diff.paragraphs.count == 2)
        #expect(diff.paragraphs[0].contains(HistoryDiff.Run("Postgres", .dictionary)))
        #expect(diff.paragraphs[0].contains(HistoryDiff.Run("post grass", .removed)))
        #expect(HistoryDiff.plain("One.\n\nTwo three.").paragraphs.count == 2)
        #expect(HistoryDiff.plain("One.\n\nTwo three.").words == 3)
    }

    // MARK: Detail

    static func record(status: TakeStatus = .inserted, raw: String? = "Um, set up the super base client.",
                       final: String? = "Set up the Supabase client.", audio: Double = 30, skip: SkipReason? = nil,
                       fallback: FallbackReason? = nil, mode: DictationMode = .dictation, selection: String? = nil) -> HistoryRecord {
        var timings = StageTimings()
        timings.finalizeMs = 40
        timings.encodeMs = 10
        timings.whisperMs = 300
        timings.whisperRequests = 3
        timings.rulesMs = 5
        timings.cleanupMs = skip == nil ? 400 : nil
        timings.guardMs = 20
        timings.insertMs = 30
        timings.totalMs = 805
        let date = calendar.date(bySettingHour: 13, minute: 9, second: 0, of: today.start(in: calendar)) ?? Date()
        return HistoryRecord(id: UUID(), createdAt: date, status: status, mode: mode, appBundleID: "com.google.Chrome",
                             appName: "Google Chrome", domain: "claude.ai", style: .aiChat, audioSeconds: audio,
                             voicedSeconds: audio * 0.8, rawText: raw, rulesText: raw, finalText: final,
                             selectionOriginal: selection, insertion: status == .inserted ? .pasted : nil,
                             skipReason: skip, fallbackReason: fallback, timings: timings,
                             usage: TokenUsage(promptTokens: 892, completionTokens: 169),
                             cleanupModel: "qwen/qwen3.8-27b")
    }

    @Test func detailStagesRunInPipelineOrderFromKeyUp() {
        let detail = HistoryDetailData(record: Self.record(), hasAudio: true, today: Self.today, calendar: Self.calendar)
        #expect(detail.stages.map(\.kind) == HistoryStage.Kind.allCases)
        #expect(detail.stages.map(\.start) == [0, 40, 50, 350, 355, 755, 775])
        #expect(detail.stages[2].note == "last of 3 chunks")
        #expect(detail.stages[4].note == "qwen3 · 892 → 169 tokens")
        #expect(detail.stagesScaleMs == 805)
        #expect(detail.chip.text == "Inserted")
        #expect(detail.contextLine.hasPrefix("Today at "))
        #expect(detail.contextLine.hasSuffix(" · claude.ai · AI chat"))
        #expect(detail.wordsPerMinute != nil)
        #expect(detail.teachPair == TeachPair(heard: "super base", term: "Supabase"))
    }

    @Test func skippedCleanupShowsItsReasonAndShortTakesHaveNoPace() {
        let detail = HistoryDetailData(record: Self.record(raw: "Yes.", final: "Yes.", audio: 2, skip: .shortAndClean),
                                       hasAudio: false, today: Self.today, calendar: Self.calendar)
        #expect(detail.stages[4].ms == nil)
        #expect(detail.stages[4].note == "short and clean")
        #expect(detail.skippedLabel == "Cleanup skipped: short and clean")
        #expect(detail.wordsPerMinute == nil)
        #expect(!detail.diff.hasChanges)
        #expect(detail.note?.hasPrefix("Short, clean takes") == true)
        #expect(detail.teachPair == nil)
    }

    @Test func failedTakesExplainAndRemovedTextIsNamed() {
        var failed = Self.record(status: .failed, raw: nil, final: nil)
        failed.failureReason = .offline
        let detail = HistoryDetailData(record: failed, hasAudio: true, today: Self.today, calendar: Self.calendar)
        #expect(detail.chip.tone == .warn)
        #expect(detail.note == "Could not transcribe: you were offline. The audio is kept, so you can retry.")
        #expect(!detail.canInsert)
        let removed = HistoryDetailData(record: Self.record(raw: nil, final: nil), hasAudio: false, today: Self.today,
                                        calendar: Self.calendar)
        #expect(removed.textRemoved)
    }

    @Test func paceIsOfSpokenWordsAndNeverOfACommandResult() {
        // A 300-word Command Mode result over 9.6 s of voice is not a speaking pace.
        let result = Array(repeating: "Ship the release notes today.", count: 60).joined(separator: " ")
        let command = Self.record(raw: "rewrite this as a formal email", final: result, audio: 12, mode: .command,
                                  selection: "Ship it.")
        let detail = HistoryDetailData(record: command, hasAudio: false, today: Self.today, calendar: Self.calendar)
        #expect(detail.words == 300 && detail.wordsPerMinute == nil)
        // Text removed by the history setting: the row's stored spoken words, not its final words (60 s voiced).
        let removed = HistoryDetailData(record: Self.record(raw: nil, final: nil, audio: 75), words: 110, rawWords: 130,
                                        hasAudio: false, today: Self.today, calendar: Self.calendar)
        #expect(removed.words == 110 && abs((removed.wordsPerMinute ?? 0) - 130) < 1e-9)
    }

    @Test func commandModeComparesTheSelectionWithTheResult() {
        let record = Self.record(raw: "make it shorter", final: "Ship it.", mode: .command, selection: "We should ship it now.")
        let detail = HistoryDetailData(record: record, hasAudio: false, today: Self.today, calendar: Self.calendar)
        #expect(detail.diff.removed > 0)
        #expect(detail.contextLine.contains("Command Mode"))
        #expect(detail.teachPair == nil)
        #expect(!detail.canCleanAgain)
    }

    // MARK: Teach Yapnip

    @Test func teachChecksEverydayWordsTermsAndMoves() {
        let common = TeachCheck.check(heard: "the", term: "Thea", terms: [], owners: [:])
        #expect(common.notes == [.everydayWord("the")])
        let isTerm = TeachCheck.check(heard: "postgres", term: "Postgres SQL", terms: ["Postgres"], owners: [:])
        #expect(isTerm.problem == .heardIsTerm("Postgres"))
        let moves = TeachCheck.check(heard: "super base", term: "Supabase", terms: [], owners: ["super base": "Superbase"])
        #expect(moves.notes == [.movesFrom("Superbase")])
        #expect(TeachCheck.check(heard: "x", term: String(repeating: "a", count: 61), terms: [], owners: [:]).problem == .tooLong)
        #expect(TeachDraft.nextWord(after: "super", in: ["set", "up", "super", "base", "now"]) == "base")
        #expect(TeachDraft.nextWord(after: "now", in: ["set", "now"]) == nil)
        #expect(TeachDraft.unique(["Run", "the", "run", "tests"]) == ["Run", "the", "tests"])
    }

    // MARK: Drawing helpers

    @Test func waterfallNotesGoInsideThenAfterThenBefore() {
        let inside = HistoryWaterfall.place(note: "qwen3", x: 10, bar: 200, width: 400)
        #expect(inside.inside && inside.x == 17)
        let after = HistoryWaterfall.place(note: "last of 3 chunks", x: 10, bar: 20, width: 400)
        #expect(!after.inside && after.x == 36)
        let before = HistoryWaterfall.place(note: "qwen3 · 892 → 169 tokens", x: 300, bar: 90, width: 400)
        #expect(!before.inside && before.x < 300 && before.x >= 0)
    }

    @Test func waveformResamplesToTheBarsDrawn() {
        #expect(HistoryWaveform.resample([], to: 4) == [0.12, 0.12, 0.12, 0.12])
        #expect(HistoryWaveform.resample([0.1, 0.9, 0.2, 0.4], to: 2) == [0.9, 0.4])
        #expect(HistoryWaveform.resample([0.5], to: 3).count == 3)
    }

    // MARK: Scale

    @Test func tenThousandRowsFilterAndGroupQuickly() {
        let apps = ["com.conductor.app", "com.google.Chrome", "com.apple.mail"]
        let rows = (0..<10_000).map { n in
            Self.take(n, daysAgo: n / 40, hour: 23 - (n % 40) / 2, app: apps[n % 3], name: nil,
                      preview: n % 7 == 0 ? "Profile the export path." : "Keep the public interface the same.")
        }
        let start = Date()
        let index = HistorySearchIndex(rows, today: Self.today, calendar: Self.calendar)
        let tokens = HistorySearchIndex.tokens("export")
        let visible = rows.filter { index.matches($0.id, tokens: tokens) }
        let sections = HistoryList.sections(rows, today: Self.today, calendar: Self.calendar)
        _ = HistoryList.scopes(rows)
        let elapsed = Date().timeIntervalSince(start)
        #expect(visible.count == 1_429)
        #expect(sections.count == 250)
        // Debug build on a shared machine; the app runs this off the main actor
        #expect(elapsed < 5)
    }
}
