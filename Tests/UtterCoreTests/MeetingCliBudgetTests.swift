import Foundation
import Testing
@testable import UtterCore

/// Offline estimates with fixed Groq routes and the live chunker's targets.
@Suite struct MeetingCliBudgetTests {
    typealias Load = MeetingCliBudget.Load

    // MARK: Per meeting

    @Test(arguments: [
        (30, Load(typical: 720, worst: 1_800), Load(typical: 990, worst: 1_800), 29, 60),
        (60, Load(typical: 1_440, worst: 3_600), Load(typical: 1_980, worst: 3_600), 57, 120),
        (120, Load(typical: 2_880, worst: 7_200), Load(typical: 3_960, worst: 7_200), 114, 240),
    ])
    func backgroundMeetingRoundsEachTrackUp(minutes: Int, me: Load, them: Load, requests: Int, worstRequests: Int) {
        let budget = MeetingCliBudget(minutes: minutes)
        #expect(close(budget.me, me) && close(budget.them, them))
        #expect(budget.requests == MeetingCliBudget.Requests(typical: requests, worst: worstRequests))
    }

    // MARK: Peak rolling hour

    @Test func theSplitExceedsTheHourOnBothModels() throws {
        let budget = MeetingCliBudget(minutes: 60)
        let hour = budget.hour(.split)
        let turbo = try #require(hour.first { $0.model == .turbo })
        let v3 = try #require(hour.first { $0.model == .v3 })
        #expect(close(turbo.typical, 1_440) && close(turbo.worst, 3_600) && close(turbo.worstWithDictation, 5_000))
        #expect(close(v3.typical, 1_980) && close(v3.worst, 3_600) && v3.dictation == 0)
        #expect(budget.verdict(.split) == .over(.turbo))
    }

    @Test func bothOnV3ExceedsTheHour() throws {
        let budget = MeetingCliBudget(minutes: 60)
        let v3 = try #require(budget.hour(.bothOnV3).first { $0.model == .v3 })
        #expect(close(v3.typical, 3_420) && close(v3.worst, 7_200))
        #expect(budget.verdict(.bothOnV3) == .over(.v3))
    }

    @Test func bothOnTurboBreaksWithDictation() throws {
        let budget = MeetingCliBudget(minutes: 60)
        let turbo = try #require(budget.hour(.bothOnTurbo).first { $0.model == .turbo })
        #expect(close(turbo.typicalWithDictation, 4_820) && close(turbo.worstWithDictation, 8_600))
        #expect(budget.verdict(.bothOnTurbo) == .over(.turbo))
    }

    @Test func aLongerMeetingHasTheSamePeakHour() {
        let hour = MeetingCliBudget(minutes: 60)
        let twoHours = MeetingCliBudget(minutes: 120)
        for routing in MeetingCliBudget.Routing.allCases {
            #expect(hour.hour(routing) == twoHours.hour(routing))
            #expect(hour.verdict(routing) == twoHours.verdict(routing))
        }
    }

    @Test func halfAnHourWithNoDictationStillReachesTheReserve() {
        let budget = MeetingCliBudget(minutes: 30, dictationHourSeconds: 0)
        #expect(budget.verdict(.split) == .intoReserve(.v3))
        #expect(budget.verdict(.bothOnTurbo) == .over(.turbo))
        #expect(budget.verdict(.bothOnV3) == .over(.v3))
        #expect(MeetingCliBudget(minutes: 20, dictationHourSeconds: 0).verdict(.split) == .fits)
    }

    @Test func reservesFollowConfiguredLimitsUnlessExplicitlyOverridden() {
        var limits = QuotaLimits.freePlan
        limits.whisperAudioSecondsPerHour = 3_600
        limits.whisperAudioSecondsPerDay = 14_400
        limits.whisperRequestsPerMinute = 15
        limits.whisperRequestsPerDay = 200
        var budget = MeetingCliBudget(minutes: 60, limits: limits)
        #expect(budget.reserve == .init(turboHourSeconds: 900, turboDaySeconds: 2_880, v3HourSeconds: 450,
                                        requestsPerMinute: 3, requestsPerDay: 30))
        #expect(budget.dailyMeetingRequests == 170)
        budget.limits = .freePlan
        #expect(budget.reserve == WhisperBudget().reserve && budget.dailyMeetingRequests == 85)
        let custom = WhisperBudget.Reserve(requestsPerDay: 40)
        #expect(MeetingCliBudget(minutes: 60, limits: limits, reserve: custom).dailyMeetingRequests == 160)
    }

    // MARK: Minutes and days

    @Test func visibleWindowUsesShorterChunksAndMoreRequests() {
        let budget = MeetingCliBudget(minutes: 60)
        #expect(budget.requestsPerMinutePerTrack == 2)
        #expect(budget.peakRequestsPerMinute.turbo == 8 && budget.peakRequestsPerMinute.v3 == 2)
        #expect(budget.requests(for: .me) == .init(typical: 24, worst: 60))
        #expect(budget.requests(for: .them) == .init(typical: 33, worst: 60))
        #expect(budget.requests(for: .me, windowVisible: true) == .init(typical: 48, worst: 120))
        #expect(budget.requests(for: .them, windowVisible: true) == .init(typical: 66, worst: 120))
        #expect(budget.visibleRequests == .init(typical: 114, worst: 240))
    }

    @Test func dailyAudioIsIndependentOfTheRequestCap() {
        var budget = MeetingCliBudget(minutes: 120)
        let day = Double(QuotaLimits.freePlan.whisperAudioSecondsPerDay)
        #expect(close(budget.me.typical / day, 0.4) && close(budget.them.typical / day, 0.55))
        #expect(close(budget.them.worst / day, 1))
        let hours = budget.hoursBeforeDailyCap
        #expect(close(hours.v3.typical, 7_200 / 1_980) && close(hours.v3.worst, 2))
        #expect(close(hours.turbo.typical, 1_700 / 1_440) && close(hours.turbo.worst, 1_700 / 3_600))
        #expect(budget.themRequestsPerHour == 33)
        budget.limits.whisperRequestsPerDay = 50
        #expect(budget.dailyMeetingRequests == 43)
        #expect(budget.hoursBeforeDailyCap.v3 == hours.v3 && budget.hoursBeforeDailyCap.turbo == hours.turbo)
    }

    // MARK: The report

    @Test func theReportDistinguishesFixedCloudRoutesAndDailyLimits() {
        let report = MeetingCliBudget(minutes: 60).report
        #expect(report.hasPrefix("Groq-only estimate for a 60 min meeting with fixed routes."))
        #expect(report.contains("excludes on-device transcription and automatic balancing"))
        #expect(report.contains("60 s in the background and 30 s with the window visible"))
        #expect(report.contains("Up to 85 of 100 for meetings"))
        #expect(report.contains("Dictation keeps 15."))
        let rows = report.split(separator: "\n").map { $0.split(separator: " ").joined(separator: " ") }
        #expect(rows.contains("Background, turbo 24 60"))
        #expect(rows.contains("Background, v3 33 60"))
        #expect(rows.contains("Background, both tracks 57 120"))
        #expect(rows.contains("Visible, turbo 48 120 over"))
        #expect(rows.contains("Visible, v3 66 120 over"))
        #expect(rows.contains("Visible, both tracks 114 240"))
        #expect(report.contains("1,440 s  80%"))
        #expect(report.contains("1,980 s  110% over"))
        #expect(report.contains("peaks at 8 of 10 on turbo and 2 of 10 on v3"))
        #expect(report.contains("Daily audio only, 7,200 s per model"))
        #expect(report.contains("120 requests against a daily cap of 100"))
        #expect(report.contains("1,350 s on turbo and 1,575 s on v3"))
    }

    @Test func optionsCarryOver() {
        let budget = MeetingCliBudget(MeetingCliBudgetOptions(minutes: 45, meShare: 0.5, themShare: 0.6,
                                                              dictationHourSeconds: 600))
        #expect(budget.minutes == 45 && budget.meShare == 0.5 && budget.themShare == 0.6)
        #expect(budget.dictationHourSeconds == 600 && budget.limits == .freePlan)
        #expect(close(budget.me, Load(typical: 1_350, worst: 2_700)))
    }

    @Test func numbersReadTheSameInEveryLocale() {
        #expect(MeetingCliText.grouped(1_234_567) == "1,234,567" && MeetingCliText.grouped(-1_234) == "-1,234")
        #expect(MeetingCliText.grouped(999) == "999" && MeetingCliText.grouped(0) == "0")
        #expect(MeetingCliText.number(8) == "8" && MeetingCliText.number(14.545) == "14.5")
        #expect(MeetingCliText.number(16.18) == "16.2" && MeetingCliText.number(1_999.96) == "2,000")
        #expect(MeetingCliText.percent(27.5) == "27.5%" && MeetingCliText.seconds(1_440.4) == "1,440 s")
        #expect(MeetingCliText.row("a", ["b", "c"], width: 3, cell: 4) == "a  b   c")
        #expect(MeetingCliText.pad("long", 2) == "long ")
    }

    private func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-6 }

    private func close(_ a: Load, _ b: Load) -> Bool { close(a.typical, b.typical) && close(a.worst, b.worst) }
}
