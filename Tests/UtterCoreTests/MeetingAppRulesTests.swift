import Foundation
import Testing
@testable import UtterCore

// The app's small rules (SPEC 14.1, 14.2, 14.9, 14.15): debounces, the voice throttle, the probe gate, dictated
// span ends, voice commands, retention changes and Whisper's meeting context.

private let origin = Date(timeIntervalSinceReferenceDate: 800_000_000)
private func at(_ seconds: TimeInterval) -> Date { origin.addingTimeInterval(seconds) }

@Suite struct MeetingAppRulesTests {
    @Test func aRestartDebounceRunsOnceAfterTheLastEvent() throws {
        var debounce = MeetingAppDebounce(delay: 1, mode: .restart)
        let firstTouch = debounce.touch(at: at(0))
        let first = try #require(firstTouch)
        let secondTouch = debounce.touch(at: at(0.5))
        let second = try #require(secondTouch)
        #expect(second.at == at(1.5))
        let stale = debounce.fire(first.token)
        let latest = debounce.fire(second.token)
        let again = debounce.fire(second.token)
        #expect(!stale && latest && !again)
        #expect(debounce.due == nil)
    }

    @Test func aCoalescingDebounceKeepsItsFirstWake() throws {
        var debounce = MeetingAppDebounce(delay: 5, mode: .coalesce)
        let wakeTouch = debounce.touch(at: at(0))
        let wake = try #require(wakeTouch)
        let joined = debounce.touch(at: at(4))
        #expect(joined == nil)
        let ran = debounce.fire(wake.token)
        #expect(ran)
        // After the run, the next line starts a new window
        let nextTouch = debounce.touch(at: at(6))
        let next = try #require(nextTouch)
        #expect(next.at == at(11))
    }

    @Test func cancelDropsThePendingRun() throws {
        var debounce = MeetingAppDebounce(delay: 0.2, mode: .restart)
        let wakeTouch = debounce.touch(at: at(0))
        let wake = try #require(wakeTouch)
        debounce.cancel()
        let ran = debounce.fire(wake.token)
        #expect(!ran)
    }

    @Test func voiceGoesOutOnceASecondPerTrack() {
        var throttle = MeetingAppVoiceThrottle()
        var admitted: [Bool] = []
        admitted.append(throttle.admit(.me, at: at(0)))
        admitted.append(throttle.admit(.me, at: at(0.9)))
        admitted.append(throttle.admit(.them, at: at(0.9)))
        admitted.append(throttle.admit(.me, at: at(1)))
        throttle.reset()
        admitted.append(throttle.admit(.me, at: at(1.2)))
        #expect(admitted == [true, false, true, true, true])
    }

    @Test func oneProbeReadPerAppInFlight() {
        var gate = MeetingAppProbeGate()
        var began: [Bool] = []
        began.append(gate.begin("com.google.Chrome"))
        began.append(gate.begin("com.google.Chrome"))
        began.append(gate.begin("us.zoom.xos"))
        gate.end("com.google.Chrome")
        #expect(!gate.isReading("com.google.Chrome"))
        began.append(gate.begin("com.google.Chrome"))
        #expect(began == [true, false, true, true])
    }

    @Test func aStoppedTakesSpanRunsThreeHundredMillisecondsLonger() {
        #expect(MeetingAppDictation.endNanos(.stop, at: 1_000_000_000) == 1_300_000_000)
        #expect(MeetingAppDictation.endNanos(.cancel, at: 1_000_000_000) == 1_000_000_000)
        #expect(MeetingAppDictation.endNanos(.discardedTap, at: 7) == 7)
    }

    @Test func voiceCommandsStartStopOrSayWhy() {
        #expect(MeetingAppVoiceCommand.action(.startNotes, live: false) == .start)
        #expect(MeetingAppVoiceCommand.action(.startNotes, live: true) == .notice("Already taking notes"))
        #expect(MeetingAppVoiceCommand.action(.stopNotes, live: true) == .stop)
        #expect(MeetingAppVoiceCommand.action(.stopNotes, live: false) == .notice("Not taking notes"))
    }

    @Test func onlyARetentionChangePurges() {
        let old = NotetakerSettings()
        var new = old
        new.lengthCapMinutes = 60
        #expect(!MeetingAppRetention.purgeNeeded(old: old, new: new))
        new.audioRetention = .days30
        #expect(MeetingAppRetention.purgeNeeded(old: old, new: new))
        new = old
        new.notesRetention = .days90
        #expect(MeetingAppRetention.purgeNeeded(old: old, new: new))
    }

    @Test func pendingAudioWarnsAfterThirtyDays() {
        let meeting = MeetingRecord(title: "Planning", startedAt: origin, endedAt: origin, state: .transcribing,
                                    source: .menu)
        #expect(!MeetingAppRetention.warnsPending(meeting, now: origin.addingTimeInterval(30 * 86_400)))
        #expect(MeetingAppRetention.warnsPending(meeting, now: origin.addingTimeInterval(31 * 86_400)))
    }

    @Test func audioKeptForGapsIsNamedInTheWeekBeforeItGoes() {
        let meeting = MeetingRecord(title: "Planning", startedAt: origin, endedAt: origin, state: .ready, source: .menu)
        #expect(!MeetingAppRetention.warnsPending(meeting, gaps: 2, now: origin.addingTimeInterval(22.9 * 86_400)))
        #expect(MeetingAppRetention.warnsPending(meeting, gaps: 2, now: origin.addingTimeInterval(23 * 86_400)))
        #expect(MeetingAppRetention.warnsPending(meeting, gaps: 1, now: origin.addingTimeInterval(29.9 * 86_400)))
        #expect(!MeetingAppRetention.warnsPending(meeting, gaps: 0, now: origin.addingTimeInterval(29.9 * 86_400)))
    }

    @Test func theMeetingContextNamesTheTitleAndRenamedSpeakers() {
        #expect(MeetingAppTranscript.context(title: "Pricing review", speakers: ["Ana", "Ben", "Ana"])
            == "Meeting: Pricing review. With Ana, Ben.")
        #expect(MeetingAppTranscript.context(title: nil, speakers: ["Ana"]) == "With Ana.")
        #expect(MeetingAppTranscript.context(title: " ", speakers: []) == nil)
    }

    @Test func theContextStaysWithinTwoHundredCharacters() throws {
        let names = (1...40).map { "Person\($0)" }
        let withNames = try #require(MeetingAppTranscript.context(title: "Roadmap", speakers: names))
        #expect(withNames.count <= 200)
        #expect(withNames.hasPrefix("Meeting: Roadmap. With Person1, Person2"))
        #expect(withNames.hasSuffix("."))
        let longTitle = String(repeating: "launch plan ", count: 30)
        let cut = try #require(MeetingAppTranscript.context(title: longTitle, speakers: ["Ana"]))
        #expect(cut.count <= 200)
        #expect(cut.hasPrefix("Meeting: launch plan"))
        #expect(!cut.contains("Ana"))
    }

    @Test func optionsFollowTheSettings() {
        var settings = NotetakerSettings()
        settings.themModel = .turbo
        settings.allowOnDeviceForMe = true
        let id = MeetingID()
        let options = MeetingAppTranscript.options(settings: settings, glossary: "", context: [id: "With Ana."],
                                                   held: [id])
        #expect(options.themModel == .turbo)
        #expect(options.meModel == .turbo)
        #expect(options.allowOnDeviceForMe)
        #expect(options.preferOnDevice && options.onDeviceEnabled)
        settings.preferOnDevice = false
        let cloud = MeetingAppTranscript.options(settings: settings, glossary: nil, context: [:], held: [])
        #expect(!cloud.preferOnDevice && !cloud.onDeviceEnabled)
        #expect(options.glossary == nil)
        #expect(options.context == [id: "With Ana."])
        #expect(options.held == [id])
    }
}
