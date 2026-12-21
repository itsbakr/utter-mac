import Foundation

/// Insights, Home and the local "today" (SPEC 9.10): SQL over the v2 columns, never `record_json`.
/// Each entry point first measures rows an older build left unmeasured (`backfillPending`).
extension HistoryStore {
    /// The report of `range`, which ends today (the local calendar day of `now`).
    public func insights(range: InsightsRange, typingWPM: Int = 40, now: Date = Date()) -> InsightsReport {
        backfillPending()
        let today = LocalDay(now, calendar: calendar)
        let allDays = dayTotals()
        let dayOne = allDays.filter { $0.value.isActive }.keys.min()
        let start = InsightsAggregator.firstDay(of: range, today: today, dayOne: dayOne)
        return InsightsAggregator.report(rows: rows(from: start, through: today), allDays: allDays,
                                         rolling: rollingPace(), range: range, today: today,
                                         typingWPM: typingWPM, firstWeekday: calendar.firstWeekday)
    }

    /// Takes, words and time of one local day.
    public func dayTotals(_ day: LocalDay) -> DayTotals {
        backfillPending()
        return dayTotals(from: day, through: day)[day] ?? DayTotals(day: day)
    }

    /// Today's totals on the local calendar, for the menu and Home. The Groq day in `QuotaSummary` is a
    /// different day (UTC) and is never shown as "today".
    public func today(now: Date = Date()) -> DayTotals {
        dayTotals(LocalDay(now, calendar: calendar))
    }

    public func home(typingWPM: Int = 40, now: Date = Date(), recentLimit: Int = 8) -> HomeSnapshot {
        backfillPending()
        let today = LocalDay(now, calendar: calendar)
        let allDays = dayTotals()
        let todayTotals = allDays[today] ?? DayTotals(day: today)
        let previousWeek = (1...7).reduce(0) { $0 + (allDays[today.adding(days: -$1)]?.words ?? 0) }
        var byHour = [Int](repeating: 0, count: 24)
        for row in rows(from: today, through: today) where row.deliveredDictation {
            let hour = calendar.component(.hour, from: Date(timeIntervalSince1970: row.createdAt))
            if byHour.indices.contains(hour) { byHour[hour] += row.words }
        }
        return HomeSnapshot(
            today: todayTotals, wordsByHour: byHour, sevenDayAverageWords: Double(previousWeek) / 7,
            lastFourteenDays: LocalDay.span(today.adding(days: -13), today).map { allDays[$0] ?? DayTotals(day: $0) },
            streak: InsightsAggregator.streak(allDays: allDays, today: today, rangeStart: today.adding(days: -6)),
            timeSavedToday: todayTotals.timeSaved(typingWPM: typingWPM),
            todayTakes: summaries(day: today, limit: 500), recent: summaries(limit: recentLimit))
    }

    /// History rows from columns only, newest first: every row, or the rows of one local day. Rows still being
    /// recorded or processed are left out.
    public func summaries(day: LocalDay? = nil, limit: Int = 200, offset: Int = 0) -> [TakeSummary] {
        var sql = """
            SELECT id, created_at, local_day, status, mode, app_bundle_id, app_name, domain, style,
                   substr(COALESCE(NULLIF(final_text, ''), raw_text), 1, 200), audio_seconds, voiced_seconds, words,
                   total_ms, skip_reason, fallback_reason, raw_words, removed_words, changed_words, added_words,
                   filler_words
            FROM takes WHERE status NOT IN ('recording', 'processing')
            """
        var values: [SQLValue] = []
        if let day {
            sql += " AND local_day = ?"
            values.append(.text(day.description))
        }
        sql += " ORDER BY created_at DESC LIMIT ? OFFSET ?"
        values += [.int(max(0, limit)), .int(max(0, offset))]
        guard let statement = try? db.prepare(sql), (try? statement.bind(values)) != nil else { return [] }
        var out: [TakeSummary] = []
        while (try? statement.step()) == true {
            guard let id = statement.text(0).flatMap(UUID.init(uuidString:)),
                  let status = statement.text(3).flatMap(TakeStatus.init(rawValue:)) else { continue }
            let createdAt = Date(timeIntervalSince1970: statement.double(1))
            out.append(TakeSummary(
                id: id, createdAt: createdAt,
                day: statement.text(2).flatMap(LocalDay.init) ?? LocalDay(createdAt, calendar: calendar),
                status: status, mode: statement.text(4).flatMap(DictationMode.init(rawValue:)) ?? .dictation,
                appBundleID: statement.text(5), appName: statement.text(6), domain: statement.text(7),
                style: statement.text(8).flatMap(AppStyle.init(rawValue:)) ?? .general, preview: statement.text(9),
                audioSeconds: statement.double(10), voicedSeconds: statement.double(11), words: statement.int(12),
                totalMs: statement.optionalDouble(13),
                skipReason: statement.text(14).flatMap(SkipReason.init(rawValue:)),
                fallbackReason: statement.text(15).flatMap(FallbackReason.init(rawValue:)),
                counts: Self.counts(statement, from: 16, finalWords: statement.int(12))))
        }
        return out
    }

    // MARK: - Rows

    func rows(from start: LocalDay, through end: LocalDay) -> [InsightRow] {
        let sql = """
            SELECT created_at, local_day, status, mode, app_bundle_id, app_name, domain, style, audio_seconds,
                   voiced_seconds, words, raw_words, removed_words, changed_words, added_words, filler_words,
                   skip_reason, fallback_reason, total_ms, whisper_ms, cleanup_ms, finalize_ms, encode_ms, rules_ms,
                   guard_ms, insert_ms, dictionary_uses, snippet_uses
            FROM takes WHERE local_day >= ? AND local_day <= ?
            """
        guard let statement = try? db.prepare(sql),
              (try? statement.bind([.text(start.description), .text(end.description)])) != nil else { return [] }
        var out: [InsightRow] = []
        while (try? statement.step()) == true {
            guard let day = statement.text(1).flatMap(LocalDay.init),
                  let status = statement.text(2).flatMap(TakeStatus.init(rawValue:)) else { continue }
            var timings = StageTimings()
            timings.totalMs = statement.optionalDouble(18)
            timings.whisperMs = statement.optionalDouble(19)
            timings.cleanupMs = statement.optionalDouble(20)
            timings.finalizeMs = statement.optionalDouble(21)
            timings.encodeMs = statement.optionalDouble(22)
            timings.rulesMs = statement.optionalDouble(23)
            timings.guardMs = statement.optionalDouble(24)
            timings.insertMs = statement.optionalDouble(25)
            out.append(InsightRow(
                createdAt: statement.double(0), day: day, status: status,
                mode: statement.text(3).flatMap(DictationMode.init(rawValue:)) ?? .dictation,
                bundleID: statement.text(4), appName: statement.text(5), domain: statement.text(6),
                style: statement.text(7).flatMap(AppStyle.init(rawValue:)) ?? .general,
                audioSeconds: statement.double(8), voicedSeconds: statement.double(9), words: statement.int(10),
                counts: Self.counts(statement, from: 11, finalWords: statement.int(10)),
                skipReason: statement.text(16).flatMap(SkipReason.init(rawValue:)),
                fallbackReason: statement.text(17).flatMap(FallbackReason.init(rawValue:)), timings: timings,
                dictionaryUses: statement.int(26), snippetUses: statement.int(27)))
        }
        return out
    }

    /// Delivered totals per local day, with the no-speech takes: every day, or the days from `start` through `end`.
    func dayTotals(from start: LocalDay? = nil, through end: LocalDay? = nil) -> [LocalDay: DayTotals] {
        var sql = """
            SELECT local_day, COALESCE(SUM(status <> 'noSpeech'), 0),
                   COALESCE(SUM(CASE WHEN status <> 'noSpeech' AND mode = 'dictation' THEN words ELSE 0 END), 0),
                   COALESCE(SUM(CASE WHEN status <> 'noSpeech' AND mode = 'dictation' THEN audio_seconds ELSE 0 END), 0),
                   COALESCE(SUM(CASE WHEN status <> 'noSpeech' AND mode = 'dictation' THEN voiced_seconds ELSE 0 END), 0),
                   COALESCE(SUM(status = 'noSpeech'), 0)
            FROM takes WHERE status IN ('inserted', 'copied', 'noSpeech') AND local_day IS NOT NULL
            """
        var values: [SQLValue] = []
        if let start {
            sql += " AND local_day >= ?"
            values.append(.text(start.description))
        }
        if let end {
            sql += " AND local_day <= ?"
            values.append(.text(end.description))
        }
        sql += " GROUP BY local_day"
        guard let statement = try? db.prepare(sql), (try? statement.bind(values)) != nil else { return [:] }
        var out: [LocalDay: DayTotals] = [:]
        while (try? statement.step()) == true {
            guard let day = statement.text(0).flatMap(LocalDay.init) else { continue }
            out[day] = DayTotals(day: day, takes: statement.int(1), words: statement.int(2),
                                 audioSeconds: statement.double(3), voicedSeconds: statement.double(4),
                                 noSpeechTakes: statement.int(5))
        }
        return out
    }

    /// Spoken words and voiced seconds of the newest delivered dictation takes with voiced audio.
    private func rollingPace(limit: Int = Insights.rollingPaceTakes) -> [(words: Int, voiced: Double)] {
        guard let statement = try? db.prepare("""
            SELECT COALESCE(raw_words, words), voiced_seconds FROM takes
            WHERE status IN ('inserted', 'copied') AND mode = 'dictation' AND voiced_seconds > 0
            ORDER BY created_at DESC LIMIT ?
            """), (try? statement.bind([.int(limit)])) != nil else { return [] }
        var out: [(words: Int, voiced: Double)] = []
        while (try? statement.step()) == true { out.append((statement.int(0), statement.double(1))) }
        return out
    }

    /// The five count columns from `index` on; nil while `raw_words` is NULL (never measured).
    private static func counts(_ statement: Statement, from index: Int32, finalWords: Int) -> TakeCounts? {
        guard !statement.isNull(index) else { return nil }
        return TakeCounts(rawWords: statement.int(index), finalWords: finalWords,
                          removedWords: statement.int(index + 1), changedWords: statement.int(index + 2),
                          addedWords: statement.int(index + 3), fillerWords: statement.int(index + 4))
    }
}
