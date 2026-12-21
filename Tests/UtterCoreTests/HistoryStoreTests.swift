import Foundation
import Testing
@testable import UtterCore

@Suite struct HistoryStoreTests {
    private let now = Date()
    private let day: TimeInterval = 86_400

    private func makeStore() throws -> (HistoryStore, URL) {
        let dir = FileManager.default.temporaryDirectory.appending(path: "utter-history-\(UUID().uuidString)")
        let url = dir.appending(path: "history.sqlite")
        return (try HistoryStore(url: url), dir)
    }

    private func record(_ status: TakeStatus, ago: TimeInterval = 60, text: String? = "Ship the fix tonight.",
                        app: String = "com.conductor.app", audio: String? = nil, seconds: Double = 8,
                        totalMs: Double? = nil, retryAfter: Date? = nil, retryCount: Int = 0) -> HistoryRecord {
        var timings = StageTimings()
        timings.totalMs = totalMs
        timings.whisperMs = totalMs.map { $0 / 2 }
        timings.cleanupMs = totalMs.map { $0 / 3 }
        return HistoryRecord(id: TakeID(), createdAt: now.addingTimeInterval(-ago), status: status, mode: .dictation,
                             appBundleID: app, appName: app == "com.conductor.app" ? "Conductor" : "Chrome",
                             style: .general, audioFile: audio, audioSeconds: seconds, voicedSeconds: seconds * 0.8,
                             rawText: text.map { "um " + $0 }, finalText: text, timings: timings,
                             usage: TokenUsage(promptTokens: 650, completionTokens: 20), dictionaryUses: 1,
                             retryCount: retryCount, retryAfter: retryAfter)
    }

    @Test func upsertReadAndUpdate() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        var take = record(.recording)
        try await store.upsert(take)
        #expect(await store.record(id: take.id) == take)
        take.status = .inserted
        take.finalText = "Updated text."
        try await store.upsert(take)
        #expect(await store.record(id: take.id)?.finalText == "Updated text.")
        #expect(await store.query(HistoryQuery()).count == 1)
        let mode = try FileManager.default.attributesOfItem(atPath: dir.appending(path: "history.sqlite").path)[.posixPermissions]
        #expect(mode as? Int == 0o600)
    }

    @Test func queriesFilterSearchAndPage() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        try await store.upsert([
            record(.inserted, ago: 300, text: "Deploy the Supabase migration."),
            record(.copied, ago: 200, text: "100% done_with it", app: "com.google.Chrome"),
            record(.failed, ago: 100, text: nil),
            record(.cancelled, ago: 50, text: "Cancelled take."),
        ])
        #expect(await store.query(HistoryQuery(search: "supabase")).map(\.finalText) == ["Deploy the Supabase migration."])
        #expect(await store.query(HistoryQuery(search: "um deploy")).count == 1)     // raw text matches too
        #expect(await store.query(HistoryQuery(search: "100%")).count == 1)
        #expect(await store.query(HistoryQuery(search: "%")).count == 1)              // escaped, not a wildcard
        #expect(await store.query(HistoryQuery(search: "e_w")).count == 1)
        #expect(await store.query(HistoryQuery(statuses: [.failed, .cancelled])).count == 2)
        #expect(await store.query(HistoryQuery(appBundleID: "com.google.Chrome")).count == 1)
        #expect(await store.query(HistoryQuery(since: now.addingTimeInterval(-150))).count == 2)
        let page = await store.query(HistoryQuery(limit: 2, offset: 1))
        #expect(page.map(\.status) == [.failed, .copied])
        #expect(await store.latest(statuses: [.inserted, .copied])?.status == .copied)
        #expect(await store.latest(statuses: []) == nil)
    }

    @Test func matchingIDsSearchTheTextColumnsNewestFirst() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let older = record(.inserted, ago: 300, text: "Deploy the Supabase migration.")
        let newer = record(.copied, ago: 100, text: "Check the supabase logs first.")
        let percent = record(.inserted, ago: 50, text: "100% done_with it")
        try await store.upsert([older, newer, percent, record(.failed, ago: 10, text: nil)])
        #expect(await store.matchingIDs(search: "supabase") == [newer.id, older.id])
        #expect(await store.matchingIDs(search: "um deploy") == [older.id])            // raw text matches too
        #expect(await store.matchingIDs(search: "%") == [percent.id])                   // escaped, not a wildcard
        #expect(await store.matchingIDs(search: "e_w") == [percent.id])
        #expect(await store.matchingIDs(search: "supabase", limit: 1) == [newer.id])
        #expect(await store.matchingIDs(search: "  ").isEmpty)
    }

    @Test func pendingRetries() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let ready = record(.failed, ago: 600, retryAfter: now.addingTimeInterval(-10))
        let noWait = record(.failed, ago: 300)
        let waiting = record(.failed, ago: 60, retryAfter: now.addingTimeInterval(120))
        let exhausted = record(.failed, ago: 60, retryCount: 3)
        let old = record(.failed, ago: 2 * day)
        try await store.upsert([ready, noWait, waiting, exhausted, old, record(.inserted)])
        #expect(await store.pendingRetries(now: now).map(\.id) == [noWait.id, ready.id])
    }

    @Test func markInterrupted() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let recording = record(.recording)
        let processing = record(.processing)
        try await store.upsert([recording, processing, record(.inserted)])
        let marked = await store.markInterrupted()
        #expect(Set(marked.map(\.id)) == [recording.id, processing.id])
        #expect(await store.record(id: recording.id)?.status == .failed)
        #expect(await store.record(id: processing.id)?.failureReason == .interrupted)
        #expect(await store.markInterrupted().isEmpty)
    }

    @Test func purgeAppliesAudioAndTextRetention() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let oldAudio = record(.inserted, ago: 8 * day, audio: "a.m4a")
        let freshAudio = record(.inserted, ago: day, audio: "b.m4a")
        let failedYoung = record(.failed, ago: 12 * 3_600, audio: "c.flac")
        let veryOld = record(.inserted, ago: 40 * day, audio: "d.m4a")
        try await store.upsert([oldAudio, freshAudio, failedYoung, veryOld])

        let oldFailed = record(.failed, ago: 35 * day, audio: "e.flac")
        try await store.upsert(oldFailed)

        let files = await store.purge(audio: .days7, text: .days30, now: now)
        #expect(Set(files) == ["a.m4a", "d.m4a", "e.flac"])
        // Past the text retention a finished take keeps its row for Insights, without text or audio; a take that
        // never finished goes entirely.
        let kept = try #require(await store.record(id: veryOld.id))
        #expect(kept.finalText == nil && kept.rawText == nil && kept.audioFile == nil && kept.audioSeconds == 8)
        #expect(await store.record(id: oldFailed.id) == nil)
        #expect(await store.purge(audio: .days7, text: .days30, now: now).isEmpty)
        #expect(await store.record(id: oldAudio.id)?.audioFile == nil)
        #expect(await store.record(id: oldAudio.id)?.finalText != nil)
        #expect(await store.record(id: freshAudio.id)?.audioFile == "b.m4a")

        // Retention "none": successful audio and text go at once; failed takes keep theirs for 24 hours.
        let noneFiles = await store.purge(audio: .none, text: .none, now: now)
        #expect(noneFiles == ["b.m4a"])
        #expect(await store.record(id: failedYoung.id)?.audioFile == "c.flac")
        let cleared = await store.record(id: freshAudio.id)
        #expect(cleared?.finalText == nil && cleared?.rawText == nil && cleared?.timings.totalMs == nil)
        #expect(cleared?.audioSeconds == 8)
        #expect(await store.purge(audio: .none, text: .none, now: now.addingTimeInterval(day)) == ["c.flac"])
    }

    @Test func pastTheTextRetentionRowsThatNoLongerDecodeGoWhole() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let oldReadable = record(.inserted, ago: 40 * day, audio: "a.m4a")
        let oldNewer = record(.inserted, ago: 40 * day, text: "zebra-quartz-newer-7731", audio: "b.m4a")
        let youngNewer = record(.copied, ago: day, audio: "c.m4a")
        try await store.upsert([oldReadable, oldNewer, youngNewer])
        // A newer build wrote a style this build does not know, so the record no longer decodes here.
        let db = try SQLiteDB(path: dir.appending(path: "history.sqlite").path)
        for take in [oldNewer, youngNewer] {
            var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(take)) as? [String: Any])
            json["style"] = "someFutureStyle"
            try db.run("UPDATE takes SET record_json = ? WHERE id = ?",
                       [.blob(try JSONSerialization.data(withJSONObject: json)), .text(take.id.uuidString)])
        }
        #expect(await store.record(id: oldNewer.id) == nil)

        let files = await store.purge(audio: .days30, text: .days30, now: now)
        #expect(Set(files) == ["a.m4a", "b.m4a"])
        #expect(await store.count() == 2)
        #expect(await store.record(id: oldReadable.id)?.finalText == nil)
        #expect(await store.matchingIDs(search: "zebra-quartz").isEmpty)
        #expect(await store.purge(audio: .days30, text: .days30, now: now).isEmpty)
    }

    @Test func deleteAndDeleteAll() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = record(.inserted)
        try await store.upsert([a, record(.copied)])
        try await store.delete(id: a.id)
        #expect(await store.record(id: a.id) == nil)
        try await store.deleteAll()
        #expect(await store.query(HistoryQuery()).isEmpty)
    }

    @Test func deletedAndScrubbedTextLeavesNoTraceOnDisk() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let deleted = record(.inserted, text: "zebra-quartz-deleted-7731")
        let scrubbed = record(.inserted, text: "zebra-quartz-scrubbed-7731")
        try await store.upsert([deleted, scrubbed, record(.copied)])
        try await store.delete(id: deleted.id)
        _ = await store.purge(audio: .days7, text: .none, now: now)
        let files = (try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil))
        for file in files {
            let bytes = try Data(contentsOf: file)
            #expect(bytes.range(of: Data("zebra-quartz".utf8)) == nil, "\(file.lastPathComponent)")
        }
        // The word counts survive for the stats: 1 for the scrubbed take, 4 for the copied one.
        #expect(await store.stats(since: now.addingTimeInterval(-day)).words == 5)
    }

    @Test func textRetentionAtWriteTime() {
        var take = record(.inserted, text: "Deploy the edge function now.")
        take.selectionOriginal = "old text"
        take.chunkTexts = ["deploy the edge function now"]
        let dropped = take.applyingTextRetention(.none)
        #expect(dropped.finalText == nil && dropped.rawText == nil && dropped.selectionOriginal == nil)
        #expect(dropped.chunkTexts.isEmpty && dropped.droppedTextWords == 5)
        #expect(take.applyingTextRetention(.days30) == take)
        // Failed and cancelled takes keep their text for a retry.
        let failed = record(.failed, text: "Deploy it.")
        #expect(failed.applyingTextRetention(.none) == failed)
    }

    @Test func deliverableRows() {
        #expect(record(.inserted).canDeliverText(hasAudio: false))
        #expect(record(.cancelled, text: nil).canDeliverText(hasAudio: true))
        #expect(!record(.cancelled, text: nil).canDeliverText(hasAudio: false))
        var rawOnly = record(.failed, text: nil)
        rawOnly.rawText = "ship it"
        #expect(rawOnly.canDeliverText(hasAudio: false))
    }

    @Test func statsAggregatesAndPercentiles() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        var rows: [HistoryRecord] = []
        for i in 1...10 { rows.append(record(.inserted, ago: Double(i) * 60, seconds: 10, totalMs: Double(i) * 100)) }
        var skipped = record(.copied, ago: 30, text: "One two three four.", app: "com.google.Chrome", seconds: 40, totalMs: 900)
        skipped.skipReason = .shortAndClean
        skipped.fallbackReason = .timeout
        rows.append(skipped)
        rows.append(record(.failed, ago: 20, seconds: 70, totalMs: 5_000))
        try await store.upsert(rows)

        let stats = await store.stats(since: now.addingTimeInterval(-day), until: now.addingTimeInterval(1), typingWPM: 40)
        #expect(stats.takes == 11)
        #expect(stats.words == 10 * 4 + 4)
        #expect(stats.topApps.first == AppCount(name: "Conductor", count: 10))
        #expect(stats.styleCounts[.general] == 11)
        #expect(abs(stats.llmSkipRate - 1.0 / 11) < 0.0001)
        #expect(stats.fallbackCounts == [.timeout: 1])
        #expect(stats.dictionaryUses == 11)
        #expect(stats.takesPerDay.values.reduce(0, +) == 11)
        #expect(abs(stats.wordsPerMinute - 44.0 / (112.0 / 60.0)) < 0.01)
        let short = try #require(stats.totalLatency[.upTo15s])
        #expect(short == LatencyPercentiles(p50Ms: 500, p90Ms: 900, count: 10))
        #expect(stats.totalLatency[.from15to60s]?.count == 1)
        #expect(stats.totalLatency[.over60s] == nil)                 // failed takes are not counted
        #expect(stats.whisperLatency[.upTo15s]?.p50Ms == 250)
        #expect(stats.minutesSavedVsTyping == 0)                     // 44 words take 1.1 min to type, 2.3 min to say
    }

    @Test func percentileHelper() {
        #expect(UsageStatsAggregator.percentiles([]) == nil)
        #expect(UsageStatsAggregator.percentiles([7]) == LatencyPercentiles(p50Ms: 7, p90Ms: 7, count: 1))
        #expect(UsageStatsAggregator.bucket(forAudioSeconds: 15) == .upTo15s)
        #expect(UsageStatsAggregator.bucket(forAudioSeconds: 60) == .from15to60s)
        #expect(UsageStatsAggregator.bucket(forAudioSeconds: 61) == .over60s)
    }

    @Test func positionAndCounts() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let rows = (0..<500).map { record($0 % 50 == 0 ? .failed : .inserted, ago: Double($0) * 60) }
        try await store.upsert(rows)
        #expect(await store.position(of: rows[0].id) == 0)
        #expect(await store.position(of: rows[321].id) == 321)
        #expect(await store.position(of: TakeID()) == nil)
        #expect(await store.count() == 500)
        #expect(await store.count(statuses: [.failed]) == 10)
        #expect(await store.count(statuses: [.inserted, .failed]) == 500)
        #expect(await store.count(statuses: []) == 0)
    }

    @Test func learningSamplesAreDeliveredDictationWithBothTexts() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let newest = record(.inserted, ago: 60, text: "Open the zentrix dashboard.")
        let older = record(.copied, ago: 3_600, text: "Rename the cache key.")
        var command = record(.inserted, ago: 120, text: "Shorter.")
        command.mode = .command
        var snippet = record(.inserted, ago: 180, text: "Thanks, talk soon.")
        snippet.skipReason = .wholeTakeSnippet
        let failed = record(.failed, ago: 240, text: "Retry this one.")
        let old = record(.inserted, ago: 100 * day, text: "Too old to learn from.")
        try await store.upsert([newest, older, command, snippet, failed, old])

        let samples = await store.learningSamples(since: now.addingTimeInterval(-90 * day))
        #expect(samples.map(\.id) == [newest.id, older.id])
        #expect(samples.first?.raw == "um Open the zentrix dashboard." && samples.first?.final == "Open the zentrix dashboard.")
        #expect(await store.learningSamples(limit: 1).count == 1)
        #expect(await store.learningSamples().count == 3)
    }

    @Test func tenThousandRowSearchIsFast() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let words = ["deploy", "migration", "prompt", "cursor", "review", "branch", "cache", "queue"]
        let rows = (0..<10_000).map { i in
            record(.inserted, ago: Double(i), text: "Please \(words[i % 8]) the \(words[(i / 8) % 8]) item \(i) today.")
        }
        try await store.upsert(rows)
        let start = ContinuousClock.now
        let hits = await store.query(HistoryQuery(search: "item 9999"))
        #expect(ContinuousClock.now - start < .milliseconds(100))
        #expect(hits.count == 1)
    }

    // MARK: Time zone

    /// The default calendar follows the Mac's time zone; a snapshot of `Calendar.current` would keep the zone
    /// from launch, filing every take after a flight on the wrong day (SPEC 9.10).
    @Test func theDefaultCalendarFollowsTheTimeZone() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(await store.calendar == Calendar.autoupdatingCurrent)
        #expect(Calendar.current != Calendar.autoupdatingCurrent)
    }

    /// A zone change reaches an open store. The switch goes to a zone with another name and the same rules as
    /// this Mac's (US/Pacific for America/Los_Angeles), so the tests running alongside see no date move.
    @Test(.enabled(if: Self.twinZone != nil, "needs a second name for this Mac's time zone"))
    func anOpenStoreSeesATimeZoneChange() async throws {
        let twin = try #require(Self.twinZone)
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let previous = NSTimeZone.default
        NSTimeZone.default = twin
        defer { NSTimeZone.default = previous }
        #expect(await store.calendar.timeZone.identifier == twin.identifier)
        var fixed = Calendar(identifier: .gregorian)
        fixed.timeZone = twin
        #expect(await store.today(now: now).day == LocalDay(now, calendar: fixed))
    }

    /// Another name for the system time zone with identical rules, read from the zone files, or nil.
    static let twinZone: TimeZone? = {
        let current = TimeZone.current
        let rules = (current as NSTimeZone).data
        let root = URL(fileURLWithPath: "/usr/share/zoneinfo").resolvingSymlinksInPath()
        guard let names = FileManager.default.enumerator(atPath: root.path) else { return nil }
        for case let name as String in names where name != current.identifier && name.first?.isUppercase == true {
            if let zone = TimeZone(identifier: name), zone.identifier == name, (zone as NSTimeZone).data == rules {
                return zone
            }
        }
        return nil
    }()
}
