import Foundation
import UtterCore
import UtterUI

/// Every page reads the same fictional takes from a throwaway history store.
@MainActor
final class RenderFixture {
    let now: Date
    let calendar: Calendar
    let records: [HistoryRecord]
    let store: HistoryStore
    let folder: URL

    /// Takes the History proofs select: an email, a long note with a dictionary fix and a one-word reply.
    let selectedTakeID: TakeID
    let longTakeID: TakeID
    let oneWordTakeID: TakeID

    static let firstName: String? = nil
    static let typingWPM = 40

    init() throws {
        calendar = Calendar.current
        let today = calendar.date(from: DateComponents(year: 2026, month: 11, day: 30)) ?? Date()
        now = calendar.date(bySettingHour: 15, minute: 52, second: 0, of: today) ?? today
        var records: [HistoryRecord] = []
        // Generate earlier activity from a fixed schedule. Both text and timings are illustrative.
        for (day, count) in [5, 8, 3, 6, 7, 4, 8, 6, 4, 3].enumerated() {
            for slot in 0..<count {
                let index = records.count
                let take = index == 13 ? SampleTake.longNote : SampleTake.earlier[index % SampleTake.earlier.count]
                records.append(Self.record(index: index, take: take, dayOffset: day - 10, hour: 9 + slot,
                                           minute: (index * 13) % 60, today: today, calendar: calendar))
            }
        }
        longTakeID = Self.id(13)
        selectedTakeID = Self.id(records.count + 5)
        oneWordTakeID = Self.id(records.count + 6)
        for (slot, take) in SampleTake.today.enumerated() {
            let minutes = 9 * 60 + slot * 45
            records.append(Self.record(index: records.count, take: take, dayOffset: 0, hour: minutes / 60,
                                       minute: minutes % 60, today: today, calendar: calendar))
        }
        self.records = records
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("yapnip-render-\(UUID().uuidString)")
        store = try HistoryStore(url: folder.appendingPathComponent("history.sqlite"), calendar: calendar)
    }

    /// Writes the records; call once before reading.
    func load() async throws {
        try await store.upsert(records)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: folder)
    }

    static func id(_ index: Int) -> TakeID {
        UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", index)) ?? UUID()
    }

    private static func record(index: Int, take: SampleTake, dayOffset: Int, hour: Int, minute: Int,
                               today: Date, calendar: Calendar) -> HistoryRecord {
        let day = calendar.date(byAdding: .day, value: dayOffset, to: today) ?? today
        let createdAt = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
        let words = take.text.split(whereSeparator: { $0.isWhitespace }).count
        let audio = Double(words) / (2.0 + Double(index % 5) * 0.15)
        let skip = words < 10
        let chunks = Int(ceil(audio / 15))
        let fixed = take.raw.contains("harbor light")
        var timings = StageTimings()
        timings.recordSeconds = audio
        timings.finalizeMs = 40
        timings.encodeMs = 10 + audio
        timings.whisperMs = 250 + 10 * audio
        timings.whisperRequests = chunks
        timings.rulesMs = 3
        timings.cleanupMs = skip ? nil : 150 + 5 * Double(words)
        timings.guardMs = skip ? 0 : 2
        timings.insertMs = 30
        timings.totalMs = 333 + 11 * audio + (timings.cleanupMs ?? 0) + (timings.guardMs ?? 0)
        return HistoryRecord(
            id: id(index), createdAt: createdAt, status: .inserted, mode: .dictation,
            appBundleID: take.app.bundleID, appName: take.app.rawValue,
            domain: take.app == .safari ? "example.org" : nil, style: take.app.style,
            audioSeconds: audio, voicedSeconds: audio * 0.86, uploadedSeconds: audio * 0.9,
            chunkTexts: [take.raw], rawText: take.raw, rulesText: fixed ? take.text : take.raw,
            llmOutput: skip ? nil : take.text, finalText: take.text, insertion: .pasted,
            skipReason: skip ? .shortAndClean : nil, timings: timings,
            usage: skip ? nil : TokenUsage(promptTokens: 400 + words, completionTokens: words + 8),
            whisperModel: .turbo, cleanupModel: skip ? nil : GroqEndpoint.cleanupModel, dictionaryUses: fixed ? 1 : 0)
    }

    // MARK: Values the pages read

    var today: LocalDay { LocalDay(now, calendar: calendar) }

    /// Groq's day began at the last UTC midnight.
    var groqDayRecords: [HistoryRecord] {
        let start = HomeQuota.nextGroqMidnight(after: now).addingTimeInterval(-86_400)
        return records.filter { $0.createdAt >= start && $0.createdAt <= now }
    }

    var quota: HomeQuota {
        let groq = groqDayRecords
        let turbo = WhisperUsage(model: .turbo,
                                 billedSecondsLastHour: groq.filter { now.timeIntervalSince($0.createdAt) <= 3_600 }
                                     .reduce(0) { $0 + $1.audioSeconds },
                                 billedSecondsToday: groq.reduce(0) { $0 + $1.audioSeconds },
                                 requestsToday: groq.reduce(0) { $0 + $1.timings.whisperRequests })
        let summary = QuotaSummary(chatRequestsToday: groq.filter { $0.usage != nil }.count,
                                   chatTokensToday: groq.reduce(0) { $0 + ($1.usage?.totalTokens ?? 0) },
                                   whisperUsage: [.turbo: turbo])
        return HomeQuota(summary: summary, limits: .freePlan, now: now)
    }

    func sidebar(todayTakes: Int, firstRun: Bool = false) -> HubSidebarData {
        HubSidebarData(status: .ready, historyToday: firstRun ? 0 : todayTakes, dictionaryWords: firstRun ? 0 : DictionaryFixtureWords.count,
                       dictionarySuggestions: firstRun ? 0 : DictionaryFixtureWords.suggestions(now: now).count,
                       snippets: firstRun ? 0 : 9, scratchpadNotes: firstRun ? 0 : 6,
                       triggerKey: "⌥", triggerSide: "right", microphoneName: "Built-in Microphone",
                       groqShare: firstRun ? 0 : quota.tightestShare)
    }
}
