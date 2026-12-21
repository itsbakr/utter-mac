import Foundation
import Testing
@testable import UtterCore

@Suite struct WhisperBudgetTests {
    /// 08:00 UTC, so a three hour simulation stays on one Groq day.
    private let t0 = Date(timeIntervalSince1970: 1_796_025_600)
    private let budget = WhisperBudget()

    private func route(_ track: Track, _ preferred: WhisperModel, billed: Double = 30,
                       _ usage: [WhisperModel: WhisperUsage] = [:], local: Bool = false) -> WhisperRoute {
        budget.route(track: track, billedSeconds: billed, preferred: preferred, usage: usage, localAvailable: local, now: t0)
    }

    // MARK: - Routing

    @Test func themFallsToTurboThenOnDeviceThenWaits() {
        #expect(route(.them, .v3, local: true) == .groq(.v3))
        let v3Full = WhisperUsage(model: .v3, billedSecondsLastHour: 1_565, requestsLastHour: 26)
        #expect(route(.them, .v3, [.v3: v3Full], local: true) == .groq(.turbo))
        let turboFull = WhisperUsage(model: .turbo, billedSecondsLastHour: 1_330, requestsLastHour: 22)
        #expect(route(.them, .v3, [.v3: v3Full, .turbo: turboFull], local: true) == .local)
        #expect(route(.them, .v3, [.v3: v3Full, .turbo: turboFull]) == .wait(until: t0.addingTimeInterval(60)))
    }

    @Test func youFallsToV3ThenWaits() {
        #expect(route(.me, .turbo) == .groq(.turbo))
        let turboFull = WhisperUsage(model: .turbo, billedSecondsLastHour: 1_350)
        #expect(route(.me, .turbo, [.turbo: turboFull]) == .groq(.v3))
        let v3Cooling = WhisperUsage(model: .v3, cooldownUntil: t0.addingTimeInterval(25))
        #expect(route(.me, .turbo, [.turbo: turboFull, .v3: v3Cooling]) == .wait(until: t0.addingTimeInterval(25)))
        // A track set to v3 falls back to turbo the same way.
        #expect(route(.me, .v3, [.v3: WhisperUsage(model: .v3, billedSecondsLastHour: 1_575)]) == .groq(.turbo))
    }

    @Test func reservesLeaveDictationItsShare() {
        func block(_ model: WhisperModel, _ usage: WhisperUsage) -> WhisperBudget.Block? {
            budget.block(model: model, billedSeconds: 30, usage: usage, now: t0)
        }
        #expect(block(.turbo, WhisperUsage(model: .turbo, billedSecondsLastHour: 1_320)) == nil)
        #expect(block(.turbo, WhisperUsage(model: .turbo, billedSecondsLastHour: 1_321)) != nil)
        #expect(block(.v3, WhisperUsage(model: .v3, billedSecondsLastHour: 1_545)) == nil)
        #expect(block(.v3, WhisperUsage(model: .v3, billedSecondsLastHour: 1_546)) != nil)
        #expect(block(.turbo, WhisperUsage(model: .turbo, billedSecondsToday: 5_730)) == nil)
        #expect(block(.turbo, WhisperUsage(model: .turbo, billedSecondsToday: 5_731)) == .daily(until: t0.addingTimeInterval(57_600)))
        #expect(block(.v3, WhisperUsage(model: .v3, billedSecondsToday: 7_170)) == nil)
        #expect(block(.v3, WhisperUsage(model: .v3, billedSecondsToday: 7_171)) != nil)
        #expect(block(.v3, WhisperUsage(model: .v3, requestsToday: 84)) == nil)
        #expect(block(.v3, WhisperUsage(model: .v3, requestsToday: 85)) == .daily(until: t0.addingTimeInterval(57_600)))
        #expect(budget.meetingHourSeconds(.turbo) == 1_350 && budget.meetingHourSeconds(.v3) == 1_575)
        #expect(budget.meetingDaySeconds(.turbo) == 5_760 && budget.meetingDaySeconds(.v3) == 7_200)
    }

    @Test func twoRequestsAMinuteStayFree() {
        #expect(budget.block(model: .turbo, billedSeconds: 15, usage: WhisperUsage(model: .turbo, requestsLastMinute: 7),
                             now: t0) == nil)
        #expect(budget.block(model: .turbo, billedSeconds: 15, usage: WhisperUsage(model: .turbo, requestsLastMinute: 8),
                             now: t0) == .requestsPerMinute(until: t0.addingTimeInterval(7.5)))
    }

    @Test func reserveTracksChangesToThePlanUnlessOverridden() {
        var budget = WhisperBudget()
        #expect(budget.reserve == WhisperBudget.Reserve())
        budget.limits.whisperAudioSecondsPerHour = 600
        budget.limits.whisperAudioSecondsPerDay = 2_000
        budget.limits.whisperRequestsPerMinute = 5
        budget.limits.whisperRequestsPerDay = 20
        #expect(budget.reserve == .init(turboHourSeconds: 150, turboDaySeconds: 400, v3HourSeconds: 75,
                                        requestsPerMinute: 1, requestsPerDay: 3))
        budget.reserve.requestsPerDay = 5
        budget.limits.whisperRequestsPerDay = 40
        #expect(budget.reserve.requestsPerDay == 5)
        #expect(budget.block(model: .v3, billedSeconds: 30, usage: .init(model: .v3, requestsToday: 35),
                             now: t0) == .daily(until: t0.addingTimeInterval(57_600)))
    }

    @Test func balancesModelUseBeforeItRunsOut() {
        #expect(route(.them, .v3, [.v3: .init(model: .v3, requestsToday: 19)]) == .groq(.v3))
        #expect(route(.them, .v3, [.v3: .init(model: .v3, requestsToday: 20)]) == .groq(.turbo))
        #expect(route(.me, .turbo, [.turbo: .init(model: .turbo, billedSecondsLastHour: 300)]) == .groq(.v3))
        let shared = RateLimitSnapshot(limitRequests: 100, remainingRequests: 70, receivedAt: t0)
        #expect(route(.me, .turbo, [.turbo: .init(model: .turbo, snapshot: shared)]) == .groq(.v3))
        #expect(route(.me, .turbo, [.turbo: .init(model: .turbo, snapshot: shared),
                                    .v3: .init(model: .v3, requestsToday: 10)]) == .groq(.v3))
        #expect(route(.me, .turbo, [.turbo: .init(model: .turbo, snapshot: shared),
                                    .v3: .init(model: .v3, requestsToday: 25)]) == .groq(.turbo))
    }

    @Test func serverRequestsRefillGraduallyAndIncludePendingUploads() {
        // Three slots are reserved on a 20-request bucket. Two refills are needed to send another meeting chunk.
        let snapshot = RateLimitSnapshot(limitRequests: 20, remainingRequests: 2, resetRequests: 180, receivedAt: t0)
        var usage = WhisperUsage(model: .v3, snapshot: snapshot)
        func block(after seconds: TimeInterval) -> WhisperBudget.Block? {
            budget.block(model: .v3, billedSeconds: 30, usage: usage, now: t0.addingTimeInterval(seconds))
        }
        #expect(block(after: 0) == .daily(until: t0.addingTimeInterval(20)))
        #expect(block(after: 19) == .daily(until: t0.addingTimeInterval(20)))
        #expect(block(after: 20) == nil)
        usage.requestsInFlight = 1
        #expect(block(after: 20) == .daily(until: t0.addingTimeInterval(30)))
        #expect(block(after: 30) == nil)
        // Local usage can still block a request until midnight even if Groq will refill first.
        usage.requestsToday = 96
        #expect(block(after: 0) == .daily(until: t0.addingTimeInterval(57_600)))
    }

    @Test func aCooldownSendsTheChunkToTheOtherModel() {
        let cooling = WhisperUsage(model: .v3, cooldownUntil: t0.addingTimeInterval(30))
        #expect(route(.them, .v3, [.v3: cooling]) == .groq(.turbo))
        let both = [WhisperModel.v3: cooling, .turbo: WhisperUsage(model: .turbo, cooldownUntil: t0.addingTimeInterval(90))]
        #expect(route(.them, .v3, both) == .wait(until: t0.addingTimeInterval(30)))
        // An expired cooldown no longer counts.
        #expect(route(.them, .v3, [.v3: WhisperUsage(model: .v3, cooldownUntil: t0)]) == .groq(.v3))
    }

    @Test func everyRequestCountsAsTenSeconds() {
        #expect(budget.block(model: .v3, billedSeconds: 3, usage: WhisperUsage(model: .v3, billedSecondsLastHour: 1_565),
                             now: t0) == nil)
        #expect(budget.block(model: .v3, billedSeconds: 3, usage: WhisperUsage(model: .v3, billedSecondsLastHour: 1_566),
                             now: t0) != nil)
        #expect(WhisperBudget.billed(3) == 10 && WhisperBudget.billed(31.5) == 31.5 && WhisperBudget.billed(.nan) == 10)
    }

    @Test func aSpentDayWaitsForMidnightUTC() {
        let spent: [WhisperModel: WhisperUsage] = [
            .v3: WhisperUsage(model: .v3, billedSecondsToday: 7_195),
            .turbo: WhisperUsage(model: .turbo, billedSecondsToday: 5_755),
        ]
        #expect(route(.them, .v3, billed: 10, spent) == .wait(until: t0.addingTimeInterval(16 * 3_600)))
    }

    // MARK: - Meetings within the free plan (NOTETAKER.md 3.3)

    struct Scenario: Sendable, CustomTestStringConvertible {
        let minutes: Int
        /// Uploaded share of the meeting per track after trimming: typical 40% and 55%, worst 100%.
        let meShare: Double
        let themShare: Double
        let target: Double

        var testDescription: String { "\(minutes) min, You \(Int(meShare * 100))%, Them \(Int(themShare * 100))%, \(Int(target)) s" }
    }

    static let scenarios: [Scenario] = [30, 60, 120].flatMap { minutes in
        [Scenario(minutes: minutes, meShare: 0.4, themShare: 0.55, target: 60),
         Scenario(minutes: minutes, meShare: 1, themShare: 1, target: 60)]
    } + [Scenario(minutes: 120, meShare: 1, themShare: 1, target: 30)]

    private struct Tally {
        var chunks = 0
        var sent = 0
        var fallbacks = 0
        var waits = 0
    }

    /// Sends every chunk of a meeting, one request at a time per track as the transcriber does, and 15 dictation
    /// takes (the full hourly reserve) through the budget and `QuotaTracker`. Checks after every
    /// request that meetings stayed inside the reserves and that dictation always had room.
    private func simulate(_ scenario: Scenario, preferred: [Track: WhisperModel] = [.me: .turbo, .them: .v3],
                          budget: WhisperBudget = WhisperBudget()) async -> Tally {
        let quota = QuotaTracker(limits: budget.limits)
        let end = Double(scenario.minutes * 60)
        var arrivals: [(at: Double, track: Track)] = []
        for (track, share) in [(Track.me, scenario.meShare), (.them, scenario.themShare)] {
            var at = scenario.target / share
            while at <= end {
                arrivals.append((at, track))
                at += scenario.target / share
            }
        }
        arrivals.sort { $0.at < $1.at }
        var takes = (0..<15).map { Double(60 + $0 * 240) }
        var queued: [Track: Int] = [.me: 0, .them: 0]
        var ready: [Track: Double] = [.me: 0, .them: 0]
        var tally = Tally(chunks: arrivals.count)
        while true {
            let busy = Track.allCases.filter { queued[$0, default: 0] > 0 }.map { ready[$0, default: 0] }
            let at = min(arrivals.first?.at ?? .infinity, takes.first ?? .infinity, busy.min() ?? .infinity)
            guard at.isFinite else { break }
            let now = t0.addingTimeInterval(at)
            while let take = takes.first, take <= at {
                takes.removeFirst()
                await quota.recordWhisper(model: .turbo, audioSeconds: budget.reserve.turboHourSeconds / 15,
                                          rateLimit: nil, at: now)
                let hour = await quota.whisperUsage(model: .turbo, at: now).billedSecondsLastHour
                #expect(hour <= Double(budget.limits.whisperAudioSecondsPerHour), "dictation had no room at \(at) s")
            }
            while let arrival = arrivals.first, arrival.at <= at {
                arrivals.removeFirst()
                queued[arrival.track, default: 0] += 1
            }
            for track in Track.allCases where queued[track, default: 0] > 0 && ready[track, default: 0] <= at {
                var usage: [WhisperModel: WhisperUsage] = [:]
                for model in WhisperModel.allCases { usage[model] = await quota.whisperUsage(model: model, at: now) }
                let model = preferred[track] ?? .turbo
                switch budget.route(track: track, billedSeconds: scenario.target, preferred: model, usage: usage,
                                    localAvailable: false, now: now) {
                case .groq(let chosen):
                    await quota.recordWhisper(model: chosen, audioSeconds: scenario.target, rateLimit: nil, at: now)
                    queued[track, default: 0] -= 1
                    ready[track] = at + 1
                    tally.sent += 1
                    if chosen != model { tally.fallbacks += 1 }
                    let after = await quota.whisperUsage(model: chosen, at: now)
                    #expect(after.billedSecondsLastHour <= budget.meetingHourSeconds(chosen) + 0.001)
                    #expect(after.billedSecondsToday <= budget.meetingDaySeconds(chosen) + 0.001)
                    #expect(after.requestsToday <= budget.limits.whisperRequestsPerDay - budget.reserve.requestsPerDay)
                    #expect(after.requestsLastMinute
                        <= budget.limits.whisperRequestsPerMinute - budget.reserve.requestsPerMinute)
                case .wait(let until):
                    tally.waits += 1
                    ready[track] = max(at + 1, until.timeIntervalSince(t0))
                case .local:
                    Issue.record("no on-device route was offered")
                    queued[track, default: 0] -= 1
                }
            }
        }
        return tally
    }

    @Test(arguments: scenarios)
    func meetingsAndDictationNeverCrossTheReserves(_ scenario: Scenario) async {
        let tally = await simulate(scenario)
        #expect(tally.chunks > 0 && tally.sent == tally.chunks)
        if scenario.meShare == 1 || scenario.minutes > 30 {
            #expect(tally.waits > 0)
        } else {
            #expect(tally.waits == 0)
        }
    }

    @Test func whenTheBudgetBindsMeetingsStillLeaveTheReserves() async {
        // Half the free hourly allowance and both tracks on turbo force model switches and a backlog.
        var limits = QuotaLimits()
        limits.whisperAudioSecondsPerHour = 900
        let scenario = Scenario(minutes: 180, meShare: 1, themShare: 1, target: 60)
        let tally = await simulate(scenario, preferred: [.me: .turbo, .them: .turbo], budget: WhisperBudget(limits: limits))
        #expect(tally.fallbacks > 0 && tally.waits > 0)
        #expect(tally.sent == tally.chunks && tally.chunks == 360)
    }
}
