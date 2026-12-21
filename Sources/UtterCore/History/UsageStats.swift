import Foundation

/// Aggregation helpers for `UsageStats` (the type itself lives in Shared/HistoryTypes.swift).
/// Counts come from SQL aggregates and percentiles from the timing columns; record JSON is never decoded.
enum UsageStatsAggregator {
    static func bucket(forAudioSeconds seconds: Double) -> LengthBucket {
        seconds <= 15 ? .upTo15s : (seconds <= 60 ? .from15to60s : .over60s)
    }

    /// Nearest-rank p50 and p90; nil for no values.
    static func percentiles(_ values: [Double]) -> LatencyPercentiles? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        func rank(_ p: Double) -> Double {
            sorted[min(sorted.count - 1, max(0, Int((p * Double(sorted.count)).rounded(.up)) - 1))]
        }
        return LatencyPercentiles(p50Ms: rank(0.5), p90Ms: rank(0.9), count: sorted.count)
    }

    static func stats(db: SQLiteDB, since: Date, until: Date, typingWPM: Int) -> UsageStats {
        var stats = UsageStats()
        let range: [SQLValue] = [.double(since.timeIntervalSince1970), .double(until.timeIntervalSince1970)]
        let done = "status IN ('inserted', 'copied') AND created_at >= ? AND created_at < ?"

        var voiced = 0.0
        var audio = 0.0
        var skipped = 0
        each(db, """
            SELECT COUNT(*), COALESCE(SUM(words), 0), COALESCE(SUM(voiced_seconds), 0), COALESCE(SUM(audio_seconds), 0),
                   COALESCE(SUM(skip_reason IS NOT NULL), 0), COALESCE(SUM(dictionary_uses), 0),
                   COALESCE(SUM(snippet_uses), 0)
            FROM takes WHERE \(done)
            """, range) { row in
            stats.takes = row.int(0)
            stats.words = row.int(1)
            voiced = row.double(2)
            audio = row.double(3)
            skipped = row.int(4)
            stats.dictionaryUses = row.int(5)
            stats.snippetUses = row.int(6)
        }
        if voiced > 0 { stats.wordsPerMinute = Double(stats.words) / (voiced / 60) }
        if stats.takes > 0 { stats.llmSkipRate = Double(skipped) / Double(stats.takes) }
        if typingWPM > 0 {
            stats.minutesSavedVsTyping = max(0, Double(stats.words) / Double(typingWPM) - audio / 60)
        }

        each(db, """
            SELECT date(created_at, 'unixepoch', 'localtime'), COUNT(*), SUM(words) FROM takes WHERE \(done) GROUP BY 1
            """, range) { row in
            let parts = (row.text(0) ?? "").split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3,
                  let day = Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
            else { return }
            stats.takesPerDay[day] = row.int(1)
            stats.wordsPerDay[day] = row.int(2)
        }

        each(db, """
            SELECT COALESCE(app_name, app_bundle_id, 'Unknown'), COUNT(*) FROM takes WHERE \(done)
            GROUP BY 1 ORDER BY 2 DESC, 1 LIMIT 8
            """, range) { row in
            stats.topApps.append(AppCount(name: row.text(0) ?? "Unknown", count: row.int(1)))
        }
        each(db, "SELECT style, COUNT(*) FROM takes WHERE \(done) GROUP BY 1", range) { row in
            if let style = row.text(0).flatMap(AppStyle.init(rawValue:)) { stats.styleCounts[style] = row.int(1) }
        }
        each(db, "SELECT fallback_reason, COUNT(*) FROM takes WHERE \(done) AND fallback_reason IS NOT NULL GROUP BY 1",
             range) { row in
            if let reason = row.text(0).flatMap(FallbackReason.init(rawValue:)) { stats.fallbackCounts[reason] = row.int(1) }
        }

        var total: [LengthBucket: [Double]] = [:]
        var whisper: [LengthBucket: [Double]] = [:]
        var cleanup: [LengthBucket: [Double]] = [:]
        each(db, "SELECT audio_seconds, total_ms, whisper_ms, cleanup_ms FROM takes WHERE \(done)", range) { row in
            let bucket = bucket(forAudioSeconds: row.double(0))
            if let v = row.optionalDouble(1) { total[bucket, default: []].append(v) }
            if let v = row.optionalDouble(2) { whisper[bucket, default: []].append(v) }
            if let v = row.optionalDouble(3) { cleanup[bucket, default: []].append(v) }
        }
        stats.totalLatency = total.compactMapValues(percentiles)
        stats.whisperLatency = whisper.compactMapValues(percentiles)
        stats.cleanupLatency = cleanup.compactMapValues(percentiles)
        return stats
    }

    private static func each(_ db: SQLiteDB, _ sql: String, _ values: [SQLValue], _ body: (Statement) -> Void) {
        guard let statement = try? db.prepare(sql), (try? statement.bind(values)) != nil else { return }
        while (try? statement.step()) == true { body(statement) }
    }
}
