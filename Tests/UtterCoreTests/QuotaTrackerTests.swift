import Foundation
import Testing
@testable import UtterCore

@Suite struct QuotaTrackerTests {
    private let chat = GroqEndpoint.cleanupModel
    private let t0 = Date(timeIntervalSince1970: 1_795_000_000)   // a fixed instant

    @Test(arguments: [
        ("29m31.2s", 1_771.2), ("7.66s", 7.66), ("120ms", 0.12), ("1h0m0s", 3_600.0), ("2", 2.0), ("2m59.56s", 179.56),
    ])
    func goDurations(_ text: String, _ seconds: Double) throws {
        let parsed = try #require(RateLimitSnapshot.parseDuration(text))
        #expect(abs(parsed - seconds) < 0.0001)
    }

    @Test func badDurations() {
        for text in ["", "1h30", "-3", "abc", "5x", "nan"] {
            #expect(RateLimitSnapshot.parseDuration(text) == nil, "\(text)")
        }
    }

    @Test func headerParsingIsCaseInsensitive() {
        let snapshot = RateLimitSnapshot.parse(headers: [
            "X-RateLimit-Limit-Requests": "1000", "x-ratelimit-remaining-requests": "998",
            "x-ratelimit-reset-requests": "2m52.8s", "x-ratelimit-limit-tokens": "8000",
            "x-ratelimit-remaining-tokens": "7300", "x-ratelimit-reset-tokens": "5.25s", "Retry-After": "7",
        ], now: t0)
        #expect(snapshot.limitRequests == 1_000 && snapshot.remainingRequests == 998)
        #expect(snapshot.resetRequests == 172.8 && snapshot.limitTokens == 8_000 && snapshot.remainingTokens == 7_300)
        #expect(snapshot.resetTokens == 5.25 && snapshot.retryAfter == 7 && snapshot.receivedAt == t0)
        #expect(RateLimitSnapshot.parse(headers: [:]).limitRequests == nil)
    }

    @Test func cooldownAfterRateLimitWaitsForOneRequest() {
        var daily = RateLimitSnapshot(limitRequests: 100, remainingRequests: 0, resetRequests: 86_400, retryAfter: 4)
        #expect(daily.cooldownAfterRateLimit == 4)
        daily.retryAfter = nil
        #expect(daily.cooldownAfterRateLimit == 864)
        #expect(RateLimitSnapshot(remainingTokens: 0, resetTokens: 9).cooldownAfterRateLimit == 9)
        #expect(RateLimitSnapshot(retryAfter: 3).cooldownAfterRateLimit == 3)
    }

    @Test func rateLimitCooldownAndOneNoticePerCooldown() async {
        let quota = QuotaTracker()
        #expect(await quota.chatGate(model: chat, estimatedTokens: 1_000, at: t0) == .allow)
        await quota.recordRateLimited(model: chat, retryAfter: 20, at: t0)
        #expect(await quota.chatGate(model: chat, estimatedTokens: 1_000, at: t0.addingTimeInterval(5)) == .skip(.cooldown))
        #expect(await quota.shouldNotify(model: chat, at: t0.addingTimeInterval(1)))
        #expect(await !quota.shouldNotify(model: chat, at: t0.addingTimeInterval(2)))
        #expect(await quota.cooldownRemaining(model: chat, at: t0.addingTimeInterval(10)) == 10)
        #expect(await quota.chatGate(model: chat, estimatedTokens: 1_000, at: t0.addingTimeInterval(21)) == .allow)
        #expect(await quota.cooldownRemaining(model: chat, at: t0.addingTimeInterval(21)) == nil)
        // A new cooldown notifies again.
        await quota.recordRateLimited(model: chat, retryAfter: 30, at: t0.addingTimeInterval(40))
        #expect(await quota.shouldNotify(model: chat, at: t0.addingTimeInterval(41)))
    }

    @Test func chatUsagePerModelKeepsMeetingModelsOutOfDictationsDay() async {
        let quota = QuotaTracker()
        let small = GroqEndpoint.meetingSmallModel
        await quota.recordChat(model: chat, usage: TokenUsage(promptTokens: 600, completionTokens: 100), rateLimit: nil, at: t0)
        await quota.recordChat(model: small, usage: TokenUsage(promptTokens: 3_000, completionTokens: 500),
                               rateLimit: RateLimitSnapshot(remainingTokens: 4_500), at: t0.addingTimeInterval(10))
        await quota.recordChat(model: small, usage: TokenUsage(promptTokens: 2_000, completionTokens: 300), rateLimit: nil,
                               at: t0.addingTimeInterval(50))
        let usage = await quota.chatUsage(model: small, at: t0.addingTimeInterval(75))
        #expect(usage.requestsToday == 2 && usage.tokensToday == 5_800)
        #expect(usage.requestsLastMinute == 1 && usage.tokensLastMinute == 2_300)
        #expect(usage.snapshot?.remainingTokens == 4_500 && usage.cooldownUntil == nil)
        #expect(await quota.chatUsage(model: GroqEndpoint.meetingLargeModel, at: t0) == ChatModelUsage(model: GroqEndpoint.meetingLargeModel))

        await quota.recordRateLimited(model: small, retryAfter: 20, at: t0.addingTimeInterval(80))
        #expect(await quota.chatUsage(model: small, at: t0.addingTimeInterval(85)).cooldownUntil == t0.addingTimeInterval(100))
        // Home and the sidebar describe dictation: the meeting model's tokens and cooldown are not theirs
        let summary = await quota.summary(at: t0.addingTimeInterval(85))
        #expect(summary.chatRequestsToday == 1 && summary.chatTokensToday == 700)
        #expect(summary.cooldowns.isEmpty && !summary.leanMode)
    }

    @Test func noticesOutsideCooldownsAreTenMinutesApart() async {
        let quota = QuotaTracker()
        #expect(await quota.shouldNotify(model: chat, at: t0))
        #expect(await !quota.shouldNotify(model: chat, at: t0.addingTimeInterval(300)))
        #expect(await quota.shouldNotify(model: chat, at: t0.addingTimeInterval(601)))
    }

    @Test func longCooldownsPersistShortOnesDoNot() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "utter-quota-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appending(path: "quota.json")
        let now = Date()
        let first = QuotaTracker(fileURL: file)
        await first.recordRateLimited(model: chat, retryAfter: 7_200, at: now)
        await first.recordRateLimited(model: WhisperModel.turbo.rawValue, retryAfter: 60, at: now)
        await first.recordWhisper(model: .turbo, audioSeconds: 4, rateLimit: nil, at: now)
        await first.flush()
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect((attributes[.posixPermissions] as? Int) == 0o600)

        let second = QuotaTracker(fileURL: file)
        #expect(await (second.cooldownRemaining(model: chat, at: now) ?? 0) > 7_000)
        #expect(await second.cooldownRemaining(model: WhisperModel.turbo.rawValue, at: now) == nil)
        #expect(await second.summary(at: now).whisperRequestsToday == 1)
    }

    @Test func leanModeThresholds() async {
        let quota = QuotaTracker()
        await quota.recordChat(model: chat, usage: TokenUsage(promptTokens: 150_000, completionTokens: 9_000),
                               rateLimit: nil, at: t0.addingTimeInterval(-120))
        #expect(await quota.chatGate(model: chat, estimatedTokens: 1_000, at: t0) == .allow)
        await quota.recordChat(model: chat, usage: TokenUsage(promptTokens: 1_000, completionTokens: 0),
                               rateLimit: nil, at: t0.addingTimeInterval(-90))
        #expect(await quota.chatGate(model: chat, estimatedTokens: 1_000, at: t0) == .allowLean)
        #expect(await quota.summary(at: t0).leanMode)

        let fewRequests = QuotaTracker()
        await fewRequests.recordChat(model: chat, usage: nil, rateLimit: RateLimitSnapshot(remainingRequests: 9, receivedAt: t0),
                                     at: t0)
        #expect(await fewRequests.chatGate(model: chat, estimatedTokens: 500, at: t0.addingTimeInterval(1)) == .allowLean)
        #expect(await fewRequests.chatGate(model: chat, estimatedTokens: 500, at: t0.addingTimeInterval(60)) == .allow)
    }

    @Test func firstCleanupOnTheNewPlanKeepsCleaningAndARefillEndsLeanMode() async {
        let quota = QuotaTracker()
        let first = RateLimitSnapshot(limitRequests: 100, remainingRequests: 99, resetRequests: 864, receivedAt: t0)
        await quota.recordChat(model: chat, usage: nil, rateLimit: first, at: t0)
        #expect(await quota.chatGate(model: chat, estimatedTokens: 500, at: t0) == .allow)
        #expect(await !quota.summary(at: t0).leanMode)

        let depleted = RateLimitSnapshot(limitRequests: 100, remainingRequests: 9, resetRequests: 91 * 864,
                                         receivedAt: t0)
        await quota.recordChat(model: chat, usage: nil, rateLimit: depleted, at: t0)
        #expect(await quota.chatGate(model: chat, estimatedTokens: 500, at: t0.addingTimeInterval(863)) == .allowLean)
        #expect(await quota.chatGate(model: chat, estimatedTokens: 500, at: t0.addingTimeInterval(864)) == .allow)
        #expect(await !quota.summary(at: t0.addingTimeInterval(864)).leanMode)
    }

    @Test func perModelRequestsUseTheTighterOfLocalAndOrganizationBudgets() async throws {
        let quota = QuotaTracker()
        let scarce = RateLimitSnapshot(limitRequests: 100, remainingRequests: 2, resetRequests: 98 * 864, receivedAt: t0)
        await quota.recordWhisper(model: .turbo, audioSeconds: 4, rateLimit: scarce, at: t0)
        await quota.recordWhisper(model: .v3, audioSeconds: 17, rateLimit: nil, at: t0)
        let now = t0.addingTimeInterval(865)
        let summary = await quota.summary(at: now)
        let turbo = try #require(summary.requestBudgets[WhisperModel.turbo.rawValue])
        #expect(turbo.used == 1 && turbo.limit == 100 && turbo.remaining == 3 && turbo.serverRemaining == 3)
        #expect(turbo.nextRefill == t0.addingTimeInterval(2 * 864))
        #expect(summary.requestBudgets[WhisperModel.v3.rawValue]?.remaining == 99)
        #expect(summary.whisperUsage[.turbo]?.billedSecondsLastHour == 10)
        #expect(summary.whisperUsage[.v3]?.billedSecondsToday == 17)
        let usage = try #require(summary.whisperUsage[.turbo])
        #expect(usage.requestBudget(limits: .freePlan, at: now, inFlight: 2).remaining == 1)
        var custom = QuotaLimits.freePlan
        custom.whisperRequestsPerDay = 3
        #expect(usage.requestBudget(limits: custom, at: now).remaining == 2)
    }

    @Test func aSpentOrganizationBucketBlocksCleanupUntilTheFirstRefill() async {
        let quota = QuotaTracker()
        let empty = RateLimitSnapshot(limitRequests: 100, remainingRequests: 0, resetRequests: 86_400, receivedAt: t0)
        await quota.recordChat(model: chat, usage: nil, rateLimit: empty, at: t0)
        #expect(await quota.chatGate(model: chat, estimatedTokens: 50, at: t0) == .skip(.cooldown))
        #expect(await quota.chatGate(model: chat, estimatedTokens: 50, at: t0.addingTimeInterval(864)) == .allowLean)
    }

    @Test func newestOrganizationBucketSpansTheLocalMidnightReset() async throws {
        let lateEvening = Date(timeIntervalSince1970: 1_796_082_600) // 23:50 UTC
        let quota = QuotaTracker()
        let low = RateLimitSnapshot(limitRequests: 100, remainingRequests: 0, resetRequests: 86_400,
                                    receivedAt: lateEvening)
        await quota.recordChat(model: chat, usage: nil, rateLimit: low, at: lateEvening)
        let older = RateLimitSnapshot(limitRequests: 100, remainingRequests: 99, resetRequests: 864,
                                      receivedAt: lateEvening.addingTimeInterval(-1))
        await quota.recordChat(model: chat, usage: nil, rateLimit: older, at: lateEvening)
        let nextDay = lateEvening.addingTimeInterval(610)
        let summary = await quota.summary(at: nextDay)
        let requests = try #require(summary.requestBudgets[chat])
        #expect(requests.used == 0 && requests.remaining == 0 && summary.leanMode)
        #expect(requests.nextRefill == lateEvening.addingTimeInterval(864))
        #expect(await quota.chatGate(model: chat, estimatedTokens: 500, at: nextDay) == .skip(.cooldown))
        #expect(await quota.chatGate(model: chat, estimatedTokens: 500,
                                    at: lateEvening.addingTimeInterval(864)) == .allowLean)
    }

    @Test func partialHeadersConstrainRequestsWithoutInventingARefillRate() {
        let noLimit = RateLimitSnapshot(remainingRequests: 0, resetRequests: 86_400, receivedAt: t0)
        let now = RequestBudget(limit: 100, used: 2, snapshot: noLimit, at: t0)
        #expect(now.remaining == 0 && now.refillInterval == nil)
        #expect(now.nextRefill == t0.addingTimeInterval(60))
        let later = RequestBudget(limit: 100, used: 2, snapshot: noLimit, at: t0.addingTimeInterval(60))
        #expect(later.remaining == 98 && later.serverRemaining == nil)
        let limitOnly = RateLimitSnapshot(limitRequests: 50, receivedAt: t0)
        let capped = RequestBudget(limit: 100, used: 2, snapshot: limitOnly, at: t0, inFlight: 1)
        #expect(capped.limit == 50 && capped.remaining == 47)
        let stale = RequestBudget(limit: 100, used: 2, snapshot: limitOnly, at: t0.addingTimeInterval(86_400))
        #expect(stale.limit == 100 && stale.remaining == 98)
    }

    @Test func tokensPerMinuteGateFromHeaders() async {
        let quota = QuotaTracker()
        let snapshot = RateLimitSnapshot(remainingTokens: 600, resetTokens: 30, receivedAt: t0)
        await quota.recordChat(model: chat, usage: nil, rateLimit: snapshot, at: t0)
        #expect(await quota.chatGate(model: chat, estimatedTokens: 1_200, at: t0.addingTimeInterval(1)) == .skip(.tokensPerMinute))
        #expect(await quota.chatGate(model: chat, estimatedTokens: 500, at: t0.addingTimeInterval(1)) == .allow)
        // The bucket refills within 2 s: call anyway.
        #expect(await quota.chatGate(model: chat, estimatedTokens: 1_200, at: t0.addingTimeInterval(28.5)) == .allow)
    }

    @Test func tokensPerMinuteGateFromTheLocalWindow() async {
        let quota = QuotaTracker()
        await quota.recordChat(model: chat, usage: TokenUsage(promptTokens: 7_000, completionTokens: 300), rateLimit: nil,
                               at: t0)
        #expect(await quota.chatGate(model: chat, estimatedTokens: 1_000, at: t0.addingTimeInterval(10)) == .skip(.tokensPerMinute))
        #expect(await quota.chatGate(model: chat, estimatedTokens: 1_000, at: t0.addingTimeInterval(61)) == .allow)
    }

    @Test func dailyLimitsSkip() async {
        var limits = QuotaLimits()
        limits.chatRequestsPerDay = 2
        let quota = QuotaTracker(limits: limits)
        await quota.recordChat(model: chat, usage: nil, rateLimit: nil, at: t0)
        await quota.recordChat(model: chat, usage: nil, rateLimit: nil, at: t0)
        #expect(await quota.chatGate(model: chat, estimatedTokens: 10, at: t0.addingTimeInterval(120)) == .skip(.cooldown))
    }

    @Test func summaryBillsTenSecondMinimumAndRollsDays() async {
        let quota = QuotaTracker()
        await quota.recordTake(at: t0)
        await quota.recordWhisper(model: .turbo, audioSeconds: 3, rateLimit: nil, at: t0)
        await quota.recordWhisper(model: .v3, audioSeconds: 42, rateLimit: nil, at: t0)
        await quota.recordChat(model: chat, usage: TokenUsage(promptTokens: 700, completionTokens: 60), rateLimit: nil, at: t0)
        let today = await quota.summary(at: t0)
        #expect(today.takesToday == 1 && today.whisperRequestsToday == 2 && today.whisperAudioSecondsToday == 52)
        #expect(today.chatRequestsToday == 1 && today.chatTokensToday == 760 && !today.leanMode)
        let tomorrow = await quota.summary(at: t0.addingTimeInterval(86_400))
        #expect(tomorrow.takesToday == 0 && tomorrow.whisperRequestsToday == 0 && tomorrow.chatTokensToday == 0)
    }

    // MARK: - Whisper rolling windows (SPEC 14.10)

    private func temporaryQuotaFile() throws -> (dir: URL, file: URL) {
        let dir = FileManager.default.temporaryDirectory.appending(path: "utter-quota-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return (dir, dir.appending(path: "quota.json"))
    }

    @Test func whisperUsageRollsTheHourAndTheMinute() async {
        let quota = QuotaTracker()
        await quota.recordWhisper(model: .turbo, audioSeconds: 30, rateLimit: nil, at: t0)
        await quota.recordWhisper(model: .turbo, audioSeconds: 4, rateLimit: nil, at: t0.addingTimeInterval(30))
        await quota.recordWhisper(model: .v3, audioSeconds: 20, rateLimit: nil, at: t0.addingTimeInterval(70))
        #expect(await quota.whisperUsage(model: .turbo, at: t0.addingTimeInterval(75))
            == WhisperUsage(model: .turbo, billedSecondsLastHour: 40, requestsLastHour: 2, requestsLastMinute: 1,
                            billedSecondsToday: 40, requestsToday: 2))
        let later = await quota.whisperUsage(model: .turbo, at: t0.addingTimeInterval(3_601))
        #expect(later.billedSecondsLastHour == 10 && later.requestsLastHour == 1 && later.requestsLastMinute == 0)
        #expect(later.billedSecondsToday == 40 && later.requestsToday == 2)
        #expect(await quota.whisperUsage(model: .v3, at: t0.addingTimeInterval(75)).billedSecondsLastHour == 20)
    }

    @Test func whisperUsageCarriesTheCooldownAndKnowsWhenTheHourFrees() async {
        let quota = QuotaTracker()
        await quota.recordRateLimited(model: WhisperModel.v3.rawValue, retryAfter: 20, at: t0)
        #expect(await quota.whisperUsage(model: .v3, at: t0.addingTimeInterval(5)).cooldownUntil == t0.addingTimeInterval(20))
        #expect(await quota.whisperUsage(model: .v3, at: t0.addingTimeInterval(21)).cooldownUntil == nil)
        for minute in 0..<3 {
            await quota.recordWhisper(model: .v3, audioSeconds: 100, rateLimit: nil, at: t0.addingTimeInterval(Double(minute) * 60))
        }
        // 300 s in the hour: down to 150 once the first two requests leave it.
        #expect(await quota.whisperHourFrees(model: .v3, toSeconds: 150, at: t0.addingTimeInterval(600))
            == t0.addingTimeInterval(3_660))
        #expect(await quota.whisperHourFrees(model: .v3, toSeconds: 300, at: t0.addingTimeInterval(600))
            == t0.addingTimeInterval(600))
        #expect(await quota.whisperHourFrees(model: .turbo, toSeconds: 0, at: t0) == t0)
    }

    @Test func theRollingHourSpansMidnight() async {
        // 23:50 UTC, then 00:05: a new Groq day, the same rolling hour.
        let lateEvening = Date(timeIntervalSince1970: 1_796_082_600)
        let quota = QuotaTracker()
        await quota.recordWhisper(model: .turbo, audioSeconds: 25, rateLimit: nil, at: lateEvening)
        let usage = await quota.whisperUsage(model: .turbo, at: lateEvening.addingTimeInterval(900))
        #expect(usage.billedSecondsLastHour == 25 && usage.requestsLastHour == 1)
        #expect(usage.billedSecondsToday == 0 && usage.requestsToday == 0)
    }

    @Test func theRollingHourSurvivesARelaunch() async throws {
        let (dir, file) = try temporaryQuotaFile()
        defer { try? FileManager.default.removeItem(at: dir) }
        let now = Date()
        let first = QuotaTracker(fileURL: file)
        await first.recordWhisper(model: .v3, audioSeconds: 42, rateLimit: nil, at: now.addingTimeInterval(-600))
        await first.recordWhisper(model: .v3, audioSeconds: 3, rateLimit: nil, at: now)
        await first.flush()
        let second = QuotaTracker(fileURL: file)
        let usage = await second.whisperUsage(model: .v3, at: now)
        #expect(usage.billedSecondsLastHour == 52 && usage.requestsLastHour == 2)
    }

    @Test func aQuotaFileFromBeforeTheRollingHourStillLoads() async throws {
        let (dir, file) = try temporaryQuotaFile()
        defer { try? FileManager.default.removeItem(at: dir) }
        let old = #"{"version":1,"day":"\#(QuotaTracker.dayKey(Date()))","takes":3,"models":{"whisper-large-v3-turbo":"#
            + #"{"requests":2,"audioSeconds":25,"tokens":0}},"snapshots":{},"cooldowns":{}}"#
        try Data(old.utf8).write(to: file)
        let quota = QuotaTracker(fileURL: file)
        let summary = await quota.summary()
        #expect(summary.takesToday == 3 && summary.whisperRequestsToday == 2 && summary.whisperAudioSecondsToday == 25)
        let usage = await quota.whisperUsage(model: .turbo)
        #expect(usage.requestsToday == 2 && usage.billedSecondsLastHour == 0 && usage.requestsLastHour == 0)
    }

    @Test func theNewFileStillReadsInThePreviousVersion() async throws {
        // The ledger as the previous release declares it, without the rolling hour.
        struct PreviousLedger: Decodable {
            struct ModelDay: Decodable {
                var requests: Int
                var audioSeconds: Double
                var tokens: Int
            }

            var version: Int
            var day: String
            var takes: Int
            var models: [String: ModelDay]
            var snapshots: [String: RateLimitSnapshot]
            var cooldowns: [String: Date]
        }
        let (dir, file) = try temporaryQuotaFile()
        defer { try? FileManager.default.removeItem(at: dir) }
        let quota = QuotaTracker(fileURL: file)
        await quota.recordTake()
        await quota.recordWhisper(model: .turbo, audioSeconds: 12, rateLimit: nil)
        await quota.flush()
        let data = try Data(contentsOf: file)
        #expect(String(decoding: data, as: UTF8.self).contains("whisperHour"))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let previous = try decoder.decode(PreviousLedger.self, from: data)
        #expect(previous.version == 1 && previous.takes == 1)
        #expect(previous.models[WhisperModel.turbo.rawValue]?.audioSeconds == 12)
    }
}
