import Foundation
import Testing
@testable import UtterCore

/// Capture decisions without audio hardware (SPEC 14.6): the zero watchdog's rebuilds, backoff and silent verdict,
/// microphone retry delays, the chosen mic coming back, dropouts, and headphones from data sources, transports and
/// names.
@Suite struct CaptureRulesTests {
    private typealias Watchdog = CaptureRules.ZeroWatchdog
    private static let start = Date(timeIntervalSinceReferenceDate: 100_000)

    /// Observes once a second from `from` up to `to` (seconds after `start`) with a tap that has delivered only zeros
    /// since `zerosSince`, and returns the seconds at which something other than `.none` came back.
    private static func run(_ watchdog: inout Watchdog, from: Int, to: Int, zerosSince: Int = 0,
                            playing: (Int) -> Bool = { _ in true }) -> [(second: Int, action: Watchdog.Action)] {
        var actions: [(second: Int, action: Watchdog.Action)] = []
        for second in from...to {
            let action = watchdog.observe(zeroRun: TimeInterval(second - zerosSince), othersPlaying: playing(second),
                                          at: start.addingTimeInterval(TimeInterval(second)))
            if action != .none { actions.append((second, action)) }
        }
        return actions
    }

    // MARK: Zero watchdog

    @Test func twentySecondsOfZerosWhileOthersPlayRebuilds() {
        var watchdog = Watchdog()
        let actions = Self.run(&watchdog, from: 0, to: 20)
        #expect(actions.map(\.second) == [20] && actions.map(\.action) == [.rebuild])
        #expect(watchdog.rebuilds == 1 && !watchdog.isSilent)
    }

    @Test func rebuildsBackOffSixtyThenEveryHundredTwentySeconds() {
        var watchdog = Watchdog()
        let rebuilds = Self.run(&watchdog, from: 0, to: 460).filter { $0.action == .rebuild }.map(\.second)
        #expect(rebuilds == [20, 80, 200, 320, 440])
    }

    @Test func twoDeafRebuildsMakeSystemAudioSilent() {
        var watchdog = Watchdog()
        let actions = Self.run(&watchdog, from: 0, to: 200)
        // Rebuild at 20 s, deaf by 40 s; rebuild at 80 s, deaf by 100 s: silent. Rebuilds go on every 120 s.
        #expect(actions.map(\.second) == [20, 80, 100, 200])
        #expect(actions.map(\.action) == [.rebuild, .rebuild, .silent, .rebuild])
        #expect(watchdog.isSilent && watchdog.deafRebuilds == 2)
        // The verdict comes once.
        #expect(!Self.run(&watchdog, from: 201, to: 300).contains { $0.action == .silent })
    }

    @Test func soundAfterTheVerdictRecovers() {
        var watchdog = Watchdog()
        _ = Self.run(&watchdog, from: 0, to: 210)
        #expect(watchdog.isSilent)
        // Sound arrives at 215 s, 15 s after the last rebuild.
        #expect(watchdog.observe(zeroRun: 0.5, othersPlaying: true, at: Self.start.addingTimeInterval(215)) == .recovered)
        #expect(!watchdog.isSilent && watchdog.rebuilds == 0 && watchdog.deafRebuilds == 0)
        // A new run of zeros starts a new episode: 20 s again.
        let next = Self.run(&watchdog, from: 216, to: 236, zerosSince: 216)
        #expect(next.map(\.second) == [236] && next.map(\.action) == [.rebuild])
    }

    @Test func soundAfterARebuildEndsTheEpisodeWithoutAVerdict() {
        var watchdog = Watchdog()
        _ = Self.run(&watchdog, from: 0, to: 30)
        #expect(watchdog.rebuilds == 1)
        // The rebuild fixed it: sound at 31 s.
        #expect(watchdog.observe(zeroRun: 0, othersPlaying: true, at: Self.start.addingTimeInterval(31)) == .none)
        #expect(watchdog.rebuilds == 0)
        // Zeros again from 40 s: the next rebuild waits 20 s, not the backoff.
        let actions = Self.run(&watchdog, from: 40, to: 70, zerosSince: 40)
        #expect(actions.map(\.second) == [60])
    }

    @Test func nothingHappensWhileNothingElsePlays() {
        var watchdog = Watchdog()
        #expect(Self.run(&watchdog, from: 0, to: 600, playing: { _ in false }).isEmpty)
        // Others start playing at 600 s, ten minutes into the zeros: 20 s of playing are still needed.
        let actions = Self.run(&watchdog, from: 601, to: 640, playing: { $0 >= 610 })
        #expect(actions.map(\.second) == [630])
    }

    @Test func playingMustLastTwentySecondsWithoutABreak() {
        var watchdog = Watchdog()
        // Output toggles every 15 s: never 20 s in a row, so no rebuild.
        #expect(Self.run(&watchdog, from: 0, to: 300, playing: { ($0 / 15) % 2 == 0 }).isEmpty)
    }

    @Test func aRebuildIsJudgedOnlyOnPlayingTime() {
        var watchdog = Watchdog()
        // Rebuild at 20 s, then nothing plays from 30 to 90 s.
        let actions = Self.run(&watchdog, from: 0, to: 129, playing: { $0 < 30 || $0 >= 90 })
        // The second rebuild needs 20 s of playing again (110 s), which is also when the first is judged deaf.
        #expect(actions.map(\.second) == [20, 110] && actions.allSatisfy { $0.action == .rebuild })
        #expect(watchdog.deafRebuilds == 1 && !watchdog.isSilent)
        // The second is judged 20 playing seconds later: silent.
        #expect(watchdog.observe(zeroRun: 130, othersPlaying: true, at: Self.start.addingTimeInterval(130)) == .silent)
        #expect(watchdog.deafRebuilds == 2 && watchdog.isSilent)
    }

    /// R8: with System Audio Recording granted, rebuilds go on as before, but the silent verdict waits until zeros
    /// have played for five minutes, so a quiet call is not called deaf after 100 s.
    @Test func aGrantedPermissionHoldsTheSilentVerdictForFiveMinutesOfZeros() {
        var watchdog = Watchdog(silentAfter: Watchdog.grantedSilentAfter)
        let actions = Self.run(&watchdog, from: 0, to: 330)
        #expect(actions.map(\.second) == [20, 80, 200, 300, 320])
        #expect(actions.map(\.action) == [.rebuild, .rebuild, .rebuild, .silent, .rebuild])
        // Others stopping in between restart the wait.
        var paused = Watchdog(silentAfter: Watchdog.grantedSilentAfter)
        let broken = Self.run(&paused, from: 0, to: 400, playing: { $0 < 250 || $0 >= 260 })
        #expect(!broken.contains { $0.action == .silent } && paused.deafRebuilds >= 2)
        #expect(Watchdog(silentAfter: -4).silentAfter == 0 && Watchdog(silentAfter: .nan).silentAfter == 0)
    }

    @Test func oddZeroRunsCountAsNoZeros() {
        var watchdog = Watchdog()
        #expect(watchdog.observe(zeroRun: -.infinity, othersPlaying: true, at: Self.start) == .none)
        #expect(watchdog.observe(zeroRun: .nan, othersPlaying: true, at: Self.start.addingTimeInterval(30)) == .none)
        #expect(watchdog.rebuilds == 0)
    }

    // MARK: Microphone retries

    @Test func micRetriesWaitOneTwoFourThenFiveSeconds() {
        #expect((1...8).map(CaptureRules.micRetryDelay(attempt:)) == [1, 2, 4, 5, 5, 5, 5, 5])
        #expect(CaptureRules.micRetryDelay(attempt: 0) == 1 && CaptureRules.micRetryDelay(attempt: -3) == 1)
        #expect(CaptureRules.micRetryDelay(attempt: 10_000) == 5)
    }

    // MARK: Chosen mic and rings

    /// R3: the chosen mic is tried again only while the default stands in for it, and only when it has just come back.
    @Test func theChosenMicIsTriedAgainWhenItComesBack() {
        #expect(CaptureRules.retryChosenMic(chosen: true, onDefault: true, wasConnected: false, isConnected: true))
        #expect(!CaptureRules.retryChosenMic(chosen: true, onDefault: true, wasConnected: true, isConnected: true))
        #expect(!CaptureRules.retryChosenMic(chosen: true, onDefault: false, wasConnected: false, isConnected: true))
        #expect(!CaptureRules.retryChosenMic(chosen: false, onDefault: true, wasConnected: false, isConnected: true))
        #expect(!CaptureRules.retryChosenMic(chosen: true, onDefault: true, wasConnected: true, isConnected: false))
    }

    /// R4: an overflow that loses 300 ms or more is a dropout, at any rate.
    @Test func aDropoutIsAnOverflowOfThreeHundredMilliseconds() {
        #expect(CaptureRules.isDropout(droppedSamples: 14_400, sampleRate: 48_000))
        #expect(!CaptureRules.isDropout(droppedSamples: 14_399, sampleRate: 48_000))
        #expect(CaptureRules.isDropout(droppedSamples: 4_800, sampleRate: 16_000))
        #expect(!CaptureRules.isDropout(droppedSamples: 0, sampleRate: 16_000))
        #expect(!CaptureRules.isDropout(droppedSamples: 99_999, sampleRate: 0))
    }

    // MARK: Headphones

    @Test func builtInDataSourcesDecideFirst() {
        #expect(CaptureRules.isHeadphones(dataSource: "hdpn", transport: "bltn", name: "Built-in Output") == true)
        #expect(CaptureRules.isHeadphones(dataSource: "ispk", transport: "bltn", name: "Built-in Output") == false)
        #expect(CaptureRules.isHeadphones(dataSource: "espk", transport: "bltn", name: nil) == false)
        // The data source wins over a name.
        #expect(CaptureRules.isHeadphones(dataSource: "hdpn", transport: "bltn", name: "Speakers") == true)
    }

    @Test func bluetoothCountsAsHeadphonesUnlessTheNameSaysSpeaker() {
        #expect(CaptureRules.isHeadphones(dataSource: nil, transport: "blue", name: "Ana's Earphones") == true)
        #expect(CaptureRules.isHeadphones(dataSource: nil, transport: "blea", name: "Trail Mix") == true)
        #expect(CaptureRules.isHeadphones(dataSource: nil, transport: "blue", name: "Ben's Bluetooth Speaker") == false)
        #expect(CaptureRules.isHeadphones(dataSource: nil, transport: "blue", name: "Kitchen SOUNDBAR") == false)
        #expect(CaptureRules.isHeadphones(dataSource: nil, transport: "bluetooth", name: nil) == true)
    }

    @Test func namesDecideForOtherTransports() {
        #expect(CaptureRules.isHeadphones(dataSource: nil, transport: "bltn", name: "MacBook Air Speakers") == false)
        #expect(CaptureRules.isHeadphones(dataSource: nil, transport: "bltn", name: "External Headphones") == true)
        #expect(CaptureRules.isHeadphones(dataSource: nil, transport: "usb ", name: "USB Headset") == true)
        #expect(CaptureRules.isHeadphones(dataSource: nil, transport: "usb", name: "Desk AirPods Max") == true)
        #expect(CaptureRules.isHeadphones(dataSource: nil, transport: "usb", name: "Studio Buds") == true)
        #expect(CaptureRules.isHeadphones(dataSource: nil, transport: "usb", name: "USB Audio Device") == nil)
        #expect(CaptureRules.isHeadphones(dataSource: nil, transport: "virt", name: "Loopback") == nil)
        #expect(CaptureRules.isHeadphones(dataSource: nil, transport: nil, name: nil) == nil)
    }

    @Test func displaysTVsAndAirPlayAreSpeakers() {
        #expect(CaptureRules.isHeadphones(dataSource: nil, transport: "hdmi", name: "Living Room TV") == false)
        #expect(CaptureRules.isHeadphones(dataSource: nil, transport: "dprt", name: "Studio Display") == false)
        #expect(CaptureRules.isHeadphones(dataSource: nil, transport: "airp", name: "Kitchen") == false)
        // Unless the name says headphones (a display's headphone jack).
        #expect(CaptureRules.isHeadphones(dataSource: nil, transport: "hdmi", name: "Display Headphones") == true)
    }
}
