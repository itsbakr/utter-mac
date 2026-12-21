import Foundation
import Testing
@testable import UtterCore

// The length cap and the silence card count recorded time (SPEC 14.4). Times are wall-clock seconds from a fixed
// start; ticks go only at the deadlines MeetingSafety gives, as the coordinator sends them.

private let origin = Date(timeIntervalSinceReferenceDate: 800_000_000)
private func date(_ s: TimeInterval) -> Date { origin.addingTimeInterval(s) }
private func seconds(_ d: Date) -> TimeInterval { (d.timeIntervalSince(origin) * 1000).rounded() / 1000 }

private struct Mark: Equatable, CustomStringConvertible {
    let time: TimeInterval
    let event: MeetingSafety.Event

    init(_ time: TimeInterval, _ event: MeetingSafety.Event) {
        self.time = time
        self.event = event
    }

    var description: String { "\(time): \(event)" }
}

/// MeetingSafety driven like the coordinator drives it: inputs at given times, a tick at every deadline between.
private struct Recording {
    private(set) var safety: MeetingSafety
    private(set) var now: TimeInterval = 0
    private(set) var log: [Mark] = []
    private(set) var deadline: Date?

    init(cap: TimeInterval = 100_000, silence: TimeInterval = 100_000) {
        safety = MeetingSafety(config: MeetingSafety.Config(lengthCap: cap, silenceLimit: silence))
    }

    func log(from s: TimeInterval) -> [Mark] { log.filter { $0.time >= s } }

    mutating func run(to s: TimeInterval) {
        var ticks = 0
        while let next = deadline, seconds(next) <= s {
            ticks += 1
            guard ticks < 1_000 else {
                Issue.record("the deadline kept coming back")
                return
            }
            now = max(now, seconds(next))
            send(.tick(next))
            if let later = deadline, later <= next {
                Issue.record("a tick at \(seconds(next)) left the deadline at \(seconds(later))")
                return
            }
        }
        now = max(now, s)
    }

    mutating func send(_ input: MeetingSafety.Input) {
        let output = safety.handle(input)
        log += output.events.map { Mark(now, $0) }
        deadline = output.nextDeadline
    }

    mutating func at(_ s: TimeInterval, _ input: (Date) -> MeetingSafety.Input) {
        run(to: s)
        send(input(date(s)))
    }

    /// New settings, then the tick at the current time the coordinator sends after an input that has no time.
    mutating func config(_ s: TimeInterval, cap: TimeInterval, silence: TimeInterval = 100_000) {
        run(to: s)
        send(.config(MeetingSafety.Config(lengthCap: cap, silenceLimit: silence)))
        send(.tick(date(s)))
    }
}

@Suite struct MeetingSafetyTests {
    // MARK: Length cap

    @Test func theCapWarnsAndStopsInRecordedTimeWithPausesSkipped() {
        var r = Recording(cap: 3_600)
        r.at(0, MeetingSafety.Input.started)
        #expect(r.deadline == date(3_300))
        r.at(1_000, MeetingSafety.Input.paused)
        #expect(r.deadline == nil)
        r.run(to: 1_599)
        r.at(1_600, MeetingSafety.Input.resumed)
        #expect(r.deadline == date(3_900))
        r.run(to: 3_899)
        #expect(r.log.isEmpty)
        r.run(to: 3_900)
        #expect(r.log == [Mark(3_900, .capWarning(minutesLeft: 5))])
        r.run(to: 4_199)
        #expect(r.log.count == 1)
        r.run(to: 4_200)
        #expect(r.log == [Mark(3_900, .capWarning(minutesLeft: 5)), Mark(4_200, .capReached)])
        r.run(to: 20_000)
        #expect(r.log.count == 2)
    }

    @Test func keepGoingOnTheWarningAddsAnHour() {
        var r = Recording(cap: 3_600)
        r.at(0, MeetingSafety.Input.started)
        r.run(to: 3_300)
        r.at(3_310, MeetingSafety.Input.extendCap)
        r.run(to: 7_199)
        #expect(r.log == [Mark(3_300, .capWarning(minutesLeft: 5)), Mark(6_900, .capWarning(minutesLeft: 5))])
        r.run(to: 7_200)
        #expect(r.log.last == Mark(7_200, .capReached))
    }

    @Test func aSettingsChangeKeepsTheExtensions() {
        var r = Recording(cap: 3_600)
        r.at(0, MeetingSafety.Input.started)
        r.at(10, MeetingSafety.Input.extendCap)
        r.config(20, cap: 1_800)
        r.run(to: 6_000)
        #expect(r.log == [Mark(5_100, .capWarning(minutesLeft: 5)), Mark(5_400, .capReached)])
    }

    @Test func aCapLoweredPastItsWarningWarnsWithTheMinutesLeft() {
        var late = Recording(cap: 7_200)
        late.at(0, MeetingSafety.Input.started)
        late.config(3_000, cap: 3_120)
        late.run(to: 4_000)
        #expect(late.log == [Mark(3_000, .capWarning(minutesLeft: 2)), Mark(3_120, .capReached)])

        // Lowered below the time already recorded: it stops at once, with no warning first.
        var past = Recording(cap: 7_200)
        past.at(0, MeetingSafety.Input.started)
        past.config(3_000, cap: 1_800)
        #expect(past.log == [Mark(3_000, .capReached)])
    }

    @Test func aNewStartResetsTheClocks() {
        var r = Recording(cap: 3_600)
        r.at(0, MeetingSafety.Input.started)
        r.at(100, MeetingSafety.Input.extendCap)
        r.at(4_000, MeetingSafety.Input.started)
        r.run(to: 8_000)
        #expect(r.log == [Mark(7_300, .capWarning(minutesLeft: 5)), Mark(7_600, .capReached)])
    }

    // MARK: Silence

    @Test func theSilenceCardComesAtTheLimitAndNotASecondBefore() {
        var r = Recording(silence: 900)
        r.at(0, MeetingSafety.Input.started)
        r.at(100, MeetingSafety.Input.voiced)
        r.run(to: 999)
        #expect(r.log.isEmpty)
        r.run(to: 1_000)
        #expect(r.log == [Mark(1_000, .stillTakingNotes(silentMinutes: 15))])
        // Shown once per silence; voice starts a new one.
        r.run(to: 1_009)
        r.at(1_010, MeetingSafety.Input.voiced)
        r.run(to: 1_909)
        #expect(r.log.count == 1)
        r.run(to: 1_910)
        #expect(r.log.last == Mark(1_910, .stillTakingNotes(silentMinutes: 15)))
    }

    @Test func pausedTimeIsNotSilence() {
        var r = Recording(silence: 900)
        r.at(0, MeetingSafety.Input.started)
        r.at(600, MeetingSafety.Input.paused)
        r.run(to: 1_199)
        #expect(r.log.isEmpty)
        r.at(1_200, MeetingSafety.Input.resumed)
        r.run(to: 1_499)
        #expect(r.log.isEmpty)
        r.run(to: 1_500)
        #expect(r.log == [Mark(1_500, .stillTakingNotes(silentMinutes: 15))])
    }

    @Test func keepGoingSnoozesTheSilenceCardTenMinutes() {
        var r = Recording(silence: 900)
        r.at(0, MeetingSafety.Input.started)
        r.run(to: 900)
        r.at(905, MeetingSafety.Input.keepGoing)
        r.run(to: 1_504)
        #expect(r.log == [Mark(900, .stillTakingNotes(silentMinutes: 15))])
        r.run(to: 1_505)
        #expect(r.log.last == Mark(1_505, .stillTakingNotes(silentMinutes: 25)))
    }

    @Test func voiceAfterKeepGoingWaitsForTheLongerOfTheSnoozeAndTheLimit() {
        var r = Recording(silence: 300)
        r.at(0, MeetingSafety.Input.started)
        r.run(to: 300)
        r.at(310, MeetingSafety.Input.keepGoing)
        r.at(320, MeetingSafety.Input.voiced)
        // The snooze ends at 910, the silence limit after the voice at 620: the later one counts.
        r.run(to: 909)
        #expect(r.log.count == 1)
        r.run(to: 910)
        // 9 min 50 s of silence reads as 9 min: the card never claims more silence than there was.
        #expect(r.log.last == Mark(910, .stillTakingNotes(silentMinutes: 9)))
    }

    // MARK: Settings and stops

    @Test func theSettingsGiveTheLimits() {
        #expect(MeetingSafety.Config(settings: NotetakerSettings())
            == MeetingSafety.Config(lengthCap: 7_200, silenceLimit: 900, capWarningLead: 300, capExtension: 3_600, snooze: 600))
        var settings = NotetakerSettings()
        settings.lengthCapMinutes = 0
        settings.stopAfterSilenceMinutes = 30
        #expect(MeetingSafety.Config(settings: settings) == MeetingSafety.Config(lengthCap: 60, silenceLimit: 1_800))
    }

    @Test func nothingHappensBeforeAStart() {
        var safety = MeetingSafety(config: MeetingSafety.Config(lengthCap: 60, silenceLimit: 60))
        for input: MeetingSafety.Input in [.voiced(at: date(1)), .tick(date(5_000)), .extendCap(at: date(5_001)),
                                           .resumed(at: date(5_002))] {
            let output = safety.handle(input)
            #expect(output.events.isEmpty && output.nextDeadline == nil)
        }
    }

    @Test func mistakenStartThresholds() {
        #expect(MeetingSafety.isMistakenStart(voicedMs: 29_999, words: nil))
        #expect(!MeetingSafety.isMistakenStart(voicedMs: 30_000, words: nil))
        #expect(MeetingSafety.isMistakenStart(voicedMs: 30_000, words: 19))
        #expect(!MeetingSafety.isMistakenStart(voicedMs: 30_000, words: 20))
        #expect(MeetingSafety.isMistakenStart(voicedMs: 12_000, words: 400))
        #expect(!MeetingSafety.isMistakenStart(voicedMs: 600_000, words: 1_500))
    }
}
