import Foundation
import Testing
@testable import UtterCore

// Synthetic timelines for call detection and the end of a call (SPEC 14.2, 14.4). Times are seconds from a fixed
// start. Ticks go only at the detector's own deadlines, as the coordinator sends them, so a missing deadline shows
// as a missing event. No HAL and no Accessibility: snapshots, pages and window readings are made up.

private let origin = Date(timeIntervalSinceReferenceDate: 800_000_000)
private func date(_ s: TimeInterval) -> Date { origin.addingTimeInterval(s) }
private func seconds(_ d: Date) -> TimeInterval { (d.timeIntervalSince(origin) * 1000).rounded() / 1000 }

private let zoom = "us.zoom.xos"
private let chrome = "com.google.Chrome"
private let safari = "com.apple.Safari"
private let meetWebApp = "com.apple.Safari.WebApp.5C2B1A0E-0000-4000-8000-000000000001"
private let slack = "com.tinyspeck.slackmacgap"
private let whatsApp = "net.whatsapp.WhatsApp"
private let signal = "org.whispersystems.signal-desktop"
private let telegram = "ru.keepcoder.Telegram"
private let faceTime = "com.apple.FaceTime"
private let phone = "com.apple.mobilephone"

private let names: [String: String] = [
    zoom: "zoom.us", chrome: "Google Chrome", safari: "Safari", slack: "Slack", whatsApp: "WhatsApp", signal: "Signal",
    telegram: "Telegram", "com.apple.finder": "Finder",
]
private let zoomApp = CallApp(bundleID: zoom, name: "Zoom")
private let chromeApp = CallApp(bundleID: chrome, name: "Google Chrome")
private let ready = CallDetector.Policy(offersOn: true, setupComplete: true, nudgeShown: true)

private let meetURL = "https://meet.google.com/abc-defg-hij"
private let meetTitle = "Meet \u{2013} abc-defg-hij"
private let docsURL = "https://docs.google.com/document/d/1/edit"
private let docsTitle = "Garden plan - Google Docs"

private struct Entry: Equatable, CustomStringConvertible {
    let time: TimeInterval
    let event: CallDetector.Event

    init(_ time: TimeInterval, _ event: CallDetector.Event) {
        self.time = time
        self.event = event
    }

    var description: String { "\(time): \(event)" }

    var isOffer: Bool { if case .offer = event { true } else { false } }
    var isEnd: Bool {
        switch event {
        case .callEnded, .callBack: true
        default: false
        }
    }
    var isWindowProbe: Bool { if case .probeWindow = event { true } else { false } }
}

/// A detector driven like the coordinator drives it: inputs at given times, a tick at every deadline between them.
private struct Timeline {
    private(set) var detector: CallDetector
    var running: [String: String]
    private(set) var now: TimeInterval = 0
    private(set) var log: [Entry] = []
    private(set) var deadline: Date?
    private var hal: [String: AudioProcessInfo] = [:]

    init(_ policy: CallDetector.Policy = ready, running: [String: String] = names) {
        detector = CallDetector(policy: policy)
        self.running = running
    }

    var offers: [Entry] { log.filter(\.isOffer) }
    var ends: [Entry] { log.filter(\.isEnd) }
    var withoutWindowReads: [Entry] { log.filter { !$0.isWindowProbe } }

    func times(of event: CallDetector.Event) -> [TimeInterval] {
        log.filter { $0.event == event }.map(\.time)
    }

    func log(from s: TimeInterval) -> [Entry] {
        log.filter { $0.time >= s }
    }

    func probes(_ id: String) -> [TimeInterval] { times(of: .probe(bundleID: id)) }

    /// Moves to `s`, ticking at each deadline on the way.
    mutating func run(to s: TimeInterval) {
        var ticks = 0
        while let next = deadline, seconds(next) <= s {
            ticks += 1
            guard ticks < 5_000 else {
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

    mutating func send(_ input: CallDetector.Input) {
        let output = detector.handle(input)
        log += output.events.map { Entry(now, $0) }
        deadline = output.nextDeadline
    }

    /// The app's own process with new mic and output flags, then a snapshot at `s`.
    mutating func set(_ s: TimeInterval, _ id: String, mic: Bool? = nil, out: Bool? = nil) {
        var process = hal[id] ?? AudioProcessInfo(pid: Self.pid(id), bundleID: id, isRunningInput: false, isRunningOutput: false)
        if let mic { process.isRunningInput = mic }
        if let out { process.isRunningOutput = out }
        hal[id] = process
        snapshot(s)
    }

    /// Any process, under a key of the test's choosing, then a snapshot at `s`.
    mutating func put(_ s: TimeInterval, _ process: AudioProcessInfo, as key: String) {
        hal[key] = process
        snapshot(s)
    }

    mutating func snapshot(_ s: TimeInterval) {
        run(to: s)
        let processes = hal.keys.sorted().compactMap { hal[$0] }
        send(.snapshot(AudioProcessSnapshot(at: date(s), processes: processes), running: running))
    }

    mutating func front(_ s: TimeInterval, _ id: String?) {
        run(to: s)
        send(.frontmost(bundleID: id, at: date(s)))
    }

    mutating func page(_ s: TimeInterval, _ id: String, url: String?, focused: String?, others: [String] = [],
                       readAt: TimeInterval? = nil) {
        run(to: s)
        send(.page(BrowserPageInfo(bundleID: id, url: url, focusedTitle: focused, otherTitles: others,
                                   readAt: date(readAt ?? s))))
    }

    mutating func window(_ s: TimeInterval, _ id: String = zoom, present: Bool, people: Bool = false,
                         readAt: TimeInterval? = nil) {
        run(to: s)
        send(.callWindow(bundleID: id, present: present, people: people, at: date(readAt ?? s)))
    }

    mutating func voice(_ s: TimeInterval, _ track: Track) {
        run(to: s)
        send(.voiced(track, at: date(s)))
    }

    /// Voice on one track every `step` seconds from `from` through `to`.
    mutating func talk(_ track: Track, from: TimeInterval, to: TimeInterval, every step: TimeInterval = 10) {
        for s in stride(from: from, through: to, by: step) { voice(s, track) }
    }

    mutating func start(_ s: TimeInterval, bound: CallApp?) {
        run(to: s)
        send(.meetingStarted(bound: bound, at: date(s)))
    }

    mutating func stop(_ s: TimeInterval) {
        run(to: s)
        send(.meetingStopped(at: date(s)))
    }

    mutating func answer(_ s: TimeInterval, _ id: String, _ answer: CallDetector.Answer) {
        run(to: s)
        send(.answered(bundleID: id, answer, at: date(s)))
    }

    /// Take notes on the app's offer: the answer, then the start the coordinator makes.
    mutating func take(_ s: TimeInterval, _ app: CallApp) {
        answer(s, app.bundleID, .took)
        start(s, bound: app)
    }

    mutating func keepGoing(_ s: TimeInterval) {
        run(to: s)
        send(.keepGoing(at: date(s)))
    }

    mutating func startFailed(_ s: TimeInterval, _ id: String?) {
        run(to: s)
        send(.startFailed(bundleID: id, at: date(s)))
    }

    mutating func sleep(_ s: TimeInterval) {
        run(to: s)
        send(.sleep(at: date(s)))
    }

    mutating func wake(_ s: TimeInterval) {
        run(to: s)
        send(.wake(at: date(s)))
    }

    mutating func policy(_ s: TimeInterval, _ policy: CallDetector.Policy) {
        run(to: s)
        send(.policy(policy))
    }

    private static func pid(_ id: String) -> Int32 {
        // Above the highest PID macOS gives, so no made-up process is the test runner itself.
        Int32(id.unicodeScalars.reduce(7) { ($0 &* 31 &+ Int($1.value)) % 30_000 } + 100_000)
    }
}

private func webKit(_ pid: Int32, enclosing: String? = nil, mic: Bool, out: Bool) -> AudioProcessInfo {
    AudioProcessInfo(pid: pid, bundleID: "com.apple.WebKit.GPU", enclosingAppBundleID: enclosing,
                     processName: "com.apple.WebKit.GPU", isRunningInput: mic, isRunningOutput: out)
}

@Suite struct CallDetectorTests {}

// MARK: - Offers

extension CallDetectorTests {
    @Suite struct Offers {
        @Test func zoomOnTheMicThreeSecondsIsOfferedOnce() {
            var t = Timeline()
            t.set(0, zoom, mic: true, out: true)
            #expect(t.deadline == date(3))
            t.run(to: 2.9)
            #expect(t.log.isEmpty)
            t.run(to: 300)
            #expect(t.log == [Entry(3, .offer(zoomApp, micOff: false))])
        }

        @Test func zoomOnTheMicUnderThreeSecondsIsNotOffered() {
            var t = Timeline()
            t.set(0, zoom, mic: true, out: true)
            t.set(2.9, zoom, mic: false, out: false)
            t.run(to: 600)
            #expect(t.log.isEmpty)
        }

        @Test func aNativeAppOffTheMic120SecondsIsOfferedAgain() {
            var t = Timeline()
            t.set(0, zoom, mic: true, out: true)
            t.answer(5, zoom, .notThisCall)
            t.set(10, zoom, mic: false)
            t.set(130, zoom, mic: true)
            t.run(to: 300)
            #expect(t.times(of: .offer(zoomApp, micOff: false)) == [3, 133])
        }

        @Test func aNativeAppOffTheMic119SecondsIsTheSameCall() {
            var t = Timeline()
            t.set(0, zoom, mic: true, out: true)
            t.answer(5, zoom, .notThisCall)
            t.set(10, zoom, mic: false)
            t.set(129, zoom, mic: true)
            t.run(to: 300)
            #expect(t.times(of: .offer(zoomApp, micOff: false)) == [3])
        }

        /// Zoom keeps playing the call the whole time, so only the mic decides.
        @Test func notThisCallSuppressesUntilANewCallAndKeepsThe120SecondRule() {
            var t = Timeline()
            t.set(0, zoom, mic: true, out: true)
            t.answer(4, zoom, .notThisCall)
            t.run(to: 100)
            #expect(t.offers.count == 1)
            // 20 s off the mic is a new call after a stop, not after Not this call.
            t.set(100, zoom, mic: false)
            t.set(120, zoom, mic: true)
            t.run(to: 200)
            #expect(t.offers.count == 1)
            t.set(200, zoom, mic: false)
            t.set(320, zoom, mic: true)
            t.run(to: 400)
            #expect(t.times(of: .offer(zoomApp, micOff: false)) == [3, 323])
        }

        @Test func theNeverListAndOffersOffGiveNothing() {
            var never = Timeline(CallDetector.Policy(offersOn: true, setupComplete: true, nudgeShown: true, neverOffer: [zoom]))
            never.set(0, zoom, mic: true, out: true)
            never.run(to: 60)
            #expect(never.log.isEmpty)

            var off = Timeline(CallDetector.Policy(offersOn: false, setupComplete: true, nudgeShown: true))
            off.set(0, zoom, mic: true, out: true)
            off.set(0, chrome, mic: true)
            off.run(to: 60)
            // Not even a page read: its answer could change nothing.
            #expect(off.log.isEmpty)
        }

        @Test func theNeverListAndOffersOffWithdrawAnOpenOffer() {
            var t = Timeline()
            t.set(0, zoom, mic: true, out: true)
            t.set(0, slack, mic: true, out: true)
            t.run(to: 5)
            #expect(t.offers.count == 2)
            t.policy(5, CallDetector.Policy(offersOn: true, setupComplete: true, nudgeShown: true, neverOffer: [zoom]))
            #expect(t.log(from: 5) == [Entry(5, .withdraw(bundleID: zoom))])
            t.policy(6, CallDetector.Policy(offersOn: false, setupComplete: true, nudgeShown: true))
            #expect(t.log(from: 6) == [Entry(6, .withdraw(bundleID: slack))])
            // Offers back on during the same call: nothing until a new call.
            t.policy(7, ready)
            t.run(to: 100)
            #expect(t.log(from: 7).isEmpty)
        }

        @Test func setupIncompleteGivesOneNudgeEver() {
            var t = Timeline(CallDetector.Policy(offersOn: true, setupComplete: false, nudgeShown: false))
            t.set(0, zoom, mic: true, out: true)
            t.run(to: 3)
            #expect(t.log == [Entry(3, .nudge(zoomApp))])
            t.answer(5, zoom, .notNow)
            t.set(10, zoom, mic: false)
            t.set(200, zoom, mic: true)
            t.set(200, slack, mic: true, out: true)
            t.run(to: 400)
            #expect(t.log.count == 1)

            // The coordinator stores setupNudgeShown; a detector made later starts with it.
            var later = Timeline(CallDetector.Policy(offersOn: true, setupComplete: false, nudgeShown: true))
            later.set(0, zoom, mic: true, out: true)
            later.set(0, chrome, mic: true)
            later.run(to: 60)
            #expect(later.log.isEmpty)
        }

        @Test func theNudgeIsWithdrawnLikeAnOffer() {
            var t = Timeline(CallDetector.Policy(offersOn: true, setupComplete: false, nudgeShown: false))
            t.set(0, zoom, mic: true, out: true)
            t.set(6, zoom, mic: false)
            t.run(to: 60)
            #expect(t.log == [Entry(3, .nudge(zoomApp)), Entry(10, .withdraw(bundleID: zoom))])
        }

        @Test func thePolicyComesFromTheSettings() {
            var settings = NotetakerSettings()
            settings.offerWhenCallStarts = false
            settings.setupNudgeShown = true
            settings.neverOfferBundleIDs = [zoom, zoom, slack]
            #expect(CallDetector.Policy(settings: settings, setupComplete: true)
                == CallDetector.Policy(offersOn: false, setupComplete: true, nudgeShown: true, neverOffer: [zoom, slack]))
        }
    }
}

// MARK: - Messaging apps and browsers

extension CallDetectorTests {
    @Suite struct AppKinds {
        @Test(arguments: [whatsApp, signal, telegram, slack])
        func aVoiceMessageIsNeverOffered(_ id: String) {
            var t = Timeline()
            t.set(0, id, mic: true)
            t.set(30, id, mic: false)
            t.run(to: 300)
            #expect(t.log.isEmpty)
        }

        @Test(arguments: [whatsApp, signal, telegram, slack])
        func aMessagingCallWithTheMicAndSoundIsOffered(_ id: String) {
            var t = Timeline()
            t.set(0, id, mic: true)
            t.set(5, id, out: true)
            t.run(to: 60)
            #expect(t.log == [Entry(8, .offer(CallApp(bundleID: id, name: names[id] ?? id), micOff: false))])
        }

        /// At once, then after 5, 10, 20 and 40 s, then every minute for as long as the mic run lasts.
        @Test func aBrowserWithNoCallSignIsReadLessAndLessOftenAndNotOffered() {
            var t = Timeline()
            t.set(0, chrome, mic: true)
            for s in [0.1, 5.1, 15.1, 35.1, 75.1, 135.1, 195.1] { t.page(s, chrome, url: docsURL, focused: docsTitle) }
            t.run(to: 200)
            #expect(t.log == [0, 5, 15, 35, 75, 135, 195].map { Entry($0, .probe(bundleID: chrome)) })
        }

        @Test func aMeetTabBehindADocsTabIsOffered() {
            var t = Timeline()
            t.set(0, chrome, mic: true)
            t.page(0.2, chrome, url: docsURL, focused: docsTitle, others: ["Inbox (3)", meetTitle])
            t.run(to: 30)
            #expect(t.log == [Entry(0, .probe(bundleID: chrome)), Entry(3, .offer(chromeApp, micOff: false))])
        }

        @Test func aTeamsChatInAnotherWindowIsNoCallSign() {
            var t = Timeline()
            t.set(0, chrome, mic: true)
            for s in [0.2, 5.2, 15.2] {
                t.page(s, chrome, url: docsURL, focused: docsTitle, others: ["Chat | Microsoft Teams"])
            }
            t.run(to: 16)
            #expect(t.offers.isEmpty)
            #expect(t.probes(chrome) == [0, 5, 15])
        }

        @Test func aTeamsChatInTheFocusedWindowIsOffered() {
            var t = Timeline()
            t.set(0, chrome, mic: true)
            t.page(0.2, chrome, url: "https://teams.microsoft.com/v2/", focused: "Chat | Microsoft Teams")
            t.run(to: 30)
            #expect(t.offers == [Entry(3, .offer(chromeApp, micOff: false))])
        }

        @Test func aCallSignSeenOnceCountsForTheRestOfTheMicRun() {
            var t = Timeline()
            t.set(0, chrome, mic: true)
            t.page(1, chrome, url: meetURL, focused: meetTitle)
            // The user moved to another tab before the offer: the sign still counts, and no more reads are made.
            t.page(2, chrome, url: docsURL, focused: docsTitle)
            t.run(to: 60)
            #expect(t.log == [Entry(0, .probe(bundleID: chrome)), Entry(3, .offer(chromeApp, micOff: false))])
        }

        @Test func aSignFoundLateOffersAtOnce() {
            var t = Timeline()
            t.set(0, chrome, mic: true)
            t.page(0.2, chrome, url: docsURL, focused: docsTitle)
            t.page(5.2, chrome, url: meetURL, focused: meetTitle)
            #expect(t.offers == [Entry(5.2, .offer(chromeApp, micOff: false))])
        }

        @Test func aReadingFromBeforeTheMicRunDoesNotCount() {
            var t = Timeline()
            t.set(0, chrome, mic: true)
            t.set(1, chrome, mic: false)
            t.set(2, chrome, mic: true)
            t.page(2.1, chrome, url: meetURL, focused: meetTitle, readAt: 0.5)
            t.run(to: 10)
            #expect(t.offers.isEmpty)
        }
    }
}

// MARK: - Calls joined with the mic off

extension CallDetectorTests {
    @Suite struct MicOff {
        @Test func aMeetCallInTheFrontBrowserPlayingTenSecondsIsOfferedWithTheMicOff() {
            var t = Timeline()
            t.front(0, chrome)
            t.set(0, chrome, out: true)
            t.page(0.3, chrome, url: meetURL, focused: meetTitle)
            t.run(to: 9.9)
            #expect(t.offers.isEmpty)
            t.run(to: 60)
            #expect(t.log == [Entry(0, .probe(bundleID: chrome)), Entry(10, .offer(chromeApp, micOff: true))])
        }

        @Test func aBrowserNotInFrontIsNeitherReadNorOffered() {
            var t = Timeline()
            t.front(0, "com.apple.finder")
            t.set(0, chrome, out: true)
            t.run(to: 60)
            #expect(t.log.isEmpty)
        }

        @Test func aBrowserThatLeftTheFrontIsOfferedWhenItComesBack() {
            var t = Timeline()
            t.front(0, chrome)
            t.set(0, chrome, out: true)
            t.page(0.3, chrome, url: meetURL, focused: meetTitle)
            t.front(5, "com.apple.finder")
            t.run(to: 30)
            #expect(t.offers.isEmpty)
            t.front(30, chrome)
            // The sign was found in this output run: no new read, the offer comes at once.
            #expect(t.log == [Entry(0, .probe(bundleID: chrome)), Entry(30, .offer(chromeApp, micOff: true))])
        }

        @Test func aWeakSignOrAStrongOneBehindTheFocusedWindowIsNotEnough() {
            var t = Timeline()
            t.front(0, chrome)
            t.set(0, chrome, out: true)
            for s in stride(from: 0.3, through: 50.3, by: 10) {
                t.page(s, chrome, url: "https://teams.microsoft.com/v2/", focused: "Chat | Microsoft Teams", others: [meetTitle])
            }
            t.run(to: 120)
            #expect(t.offers.isEmpty)
        }

        @Test func soundStoppingBeforeTenSecondsGivesNothing() {
            var t = Timeline()
            t.front(0, chrome)
            t.set(0, chrome, out: true)
            t.page(0.3, chrome, url: meetURL, focused: meetTitle)
            t.set(8, chrome, out: false)
            t.run(to: 60)
            #expect(t.offers.isEmpty)
        }

        @Test func aVideoSiteGetsSixReadsAndNoOffer() {
            var t = Timeline()
            t.front(0, chrome)
            t.set(0, chrome, out: true)
            for s in stride(from: 0.3, through: 50.3, by: 10) {
                t.page(s, chrome, url: "https://videos.example.com/watch/1", focused: "Cooking with Ana - Videos")
            }
            t.run(to: 600)
            #expect(t.probes(chrome) == [0, 10, 20, 30, 40, 50])
            #expect(t.offers.isEmpty)
        }

        @Test func zoomPlayingWithItsMeetingWindowIsOfferedWithTheMicOff() {
            var t = Timeline()
            t.set(0, zoom, out: true)
            t.window(0.2, present: true, people: true)
            t.run(to: 60)
            #expect(t.log == [Entry(0, .probeWindow(bundleID: zoom)), Entry(10, .offer(zoomApp, micOff: true))])
        }

        @Test func zoomPlayingWithoutItsMeetingWindowIsNotOffered() {
            var t = Timeline()
            t.set(0, zoom, out: true)
            for s in stride(from: 0.2, through: 50.2, by: 10) { t.window(s, present: false) }
            t.run(to: 600)
            #expect(t.times(of: .probeWindow(bundleID: zoom)) == [0, 10, 20, 30, 40, 50])
            #expect(t.offers.isEmpty)
        }

        @Test func aMicOffOfferIsWithdrawnWhenTheSoundStops() {
            var t = Timeline()
            t.front(0, chrome)
            t.set(0, chrome, out: true)
            t.page(0.3, chrome, url: meetURL, focused: meetTitle)
            t.set(20, chrome, out: false)
            t.run(to: 60)
            #expect(t.log(from: 1) == [Entry(10, .offer(chromeApp, micOff: true)), Entry(24, .withdraw(bundleID: chrome))])
        }
    }
}

// MARK: - Which app owns the audio

extension CallDetectorTests {
    @Suite struct Mapping {
        @Test func aWebViewInAnotherAppIsNeverOffered() {
            var t = Timeline()
            t.put(0, webKit(100_900, enclosing: "com.example.launcher", mic: true, out: true), as: "webkit")
            t.run(to: 120)
            #expect(t.log.isEmpty)
        }

        @Test func webKitWithAKnownHostCountsAsThatApp() {
            var t = Timeline()
            t.put(0, webKit(100_901, enclosing: safari, mic: true, out: true), as: "webkit")
            t.page(0.2, safari, url: meetURL, focused: meetTitle)
            t.run(to: 10)
            #expect(t.log == [Entry(0, .probe(bundleID: safari)),
                              Entry(3, .offer(CallApp(bundleID: safari, name: "Safari"), micOff: false))])
        }

        @Test func anUnknownWebKitHostIsTheSafariWindowOrWebAppShowingTheCall() {
            var t = Timeline(running: [safari: "Safari", meetWebApp: "Google Meet", "com.apple.finder": "Finder"])
            t.put(0, webKit(100_902, mic: true, out: true), as: "webkit")
            #expect(t.log == [Entry(0, .probe(bundleID: safari)), Entry(0, .probe(bundleID: meetWebApp))])
            t.page(0.2, safari, url: docsURL, focused: docsTitle)
            t.page(0.3, meetWebApp, url: meetURL, focused: meetTitle)
            t.run(to: 30)
            #expect(t.offers == [Entry(3, .offer(CallApp(bundleID: meetWebApp, name: "Google Meet"), micOff: false))])
            // The web app took the process for this mic run: Safari is no longer read.
            #expect(t.probes(safari) == [0])
        }

        @Test func anUnknownWebKitHostWithNoSafariRunningIsIgnored() {
            var t = Timeline(running: ["com.apple.finder": "Finder"])
            t.put(0, webKit(100_903, mic: true, out: true), as: "webkit")
            t.run(to: 60)
            #expect(t.log.isEmpty)
        }

        @Test func avconferencedIsFaceTimeWhileItRunsElsePhone() {
            let process = AudioProcessInfo(pid: 100_300, bundleID: "com.apple.avconferenced", processName: "avconferenced",
                                           isRunningInput: true, isRunningOutput: true)
            var faceTimeCall = Timeline(running: [faceTime: "FaceTime", phone: "Phone"])
            faceTimeCall.put(0, process, as: "av")
            faceTimeCall.run(to: 10)
            #expect(faceTimeCall.offers == [Entry(3, .offer(CallApp(bundleID: faceTime, name: "FaceTime"), micOff: false))])

            var phoneCall = Timeline(running: [phone: "Phone"])
            phoneCall.put(0, process, as: "av")
            phoneCall.run(to: 10)
            #expect(phoneCall.offers == [Entry(3, .offer(CallApp(bundleID: phone, name: "Phone"), micOff: false))])
        }

        @Test func callservicesdIsPhoneEvenWithPhoneClosed() {
            var t = Timeline(running: [:])
            t.put(0, AudioProcessInfo(pid: 100_301, bundleID: nil, processName: "callservicesd", isRunningInput: true,
                                      isRunningOutput: true), as: "calls")
            t.run(to: 10)
            #expect(t.offers == [Entry(3, .offer(CallApp(bundleID: phone, name: "Phone"), micOff: false))])
        }

        @Test func chromeHelpersCountAsChrome() {
            var t = Timeline()
            t.put(0, AudioProcessInfo(pid: 100_400, bundleID: "com.google.Chrome.helper", enclosingAppBundleID: chrome,
                                      processName: "Google Chrome Helper", isRunningInput: true, isRunningOutput: false),
                  as: "helper")
            #expect(t.log == [Entry(0, .probe(bundleID: chrome))])
        }

        @Test func uttersOwnProcessIsIgnoredByBundleIDAndByPID() {
            var t = Timeline()
            t.put(0, AudioProcessInfo(pid: 100_500, bundleID: AppIdentity.bundleID, isRunningInput: true, isRunningOutput: true),
                  as: "utter")
            t.put(0, AudioProcessInfo(pid: ProcessInfo.processInfo.processIdentifier, bundleID: zoom, isRunningInput: true,
                                      isRunningOutput: true), as: "self")
            t.run(to: 60)
            #expect(t.log.isEmpty)
        }
    }
}

// MARK: - Meetings and stops

extension CallDetectorTests {
    @Suite struct Meetings {
        @Test func nothingIsOfferedWhileABoundMeetingIsLive() {
            var t = Timeline()
            t.set(0, zoom, mic: true, out: true)
            t.take(3, zoomApp)
            t.set(10, slack, mic: true, out: true)
            t.set(10, chrome, mic: true)
            t.run(to: 60)
            // Zoom's meeting window is read for rule D; nothing else happens.
            #expect(t.withoutWindowReads == [Entry(3, .offer(zoomApp, micOff: false))])
            #expect(t.times(of: .probeWindow(bundleID: zoom)) == [3, 8, 13, 18, 23, 28, 33, 38, 43, 48, 53, 58])
        }

        @Test func startingFromOneOfferWithdrawsTheOthersForTheRestOfTheirCall() {
            var t = Timeline()
            t.set(0, zoom, mic: true, out: true)
            t.set(1, chrome, mic: true)
            t.page(1.2, chrome, url: meetURL, focused: meetTitle)
            t.run(to: 5)
            #expect(t.offers == [Entry(3, .offer(zoomApp, micOff: false)), Entry(4, .offer(chromeApp, micOff: false))])
            t.take(6, zoomApp)
            #expect(t.log(from: 6).first == Entry(6, .withdraw(bundleID: chrome)))
            #expect(!t.log(from: 6).contains(Entry(6, .withdraw(bundleID: zoom))))
            t.stop(60)
            t.run(to: 300)
            #expect(t.offers.count == 2)
        }

        @Test func aWithdrawnOfferComesBackOnceInACall() {
            var t = Timeline()
            t.set(0, zoom, mic: true, out: true)
            t.set(10, zoom, mic: false)
            t.set(15, zoom, mic: true)
            t.set(20, zoom, mic: false)
            t.set(25, zoom, mic: true)
            t.run(to: 100)
            #expect(t.withoutWindowReads == [Entry(3, .offer(zoomApp, micOff: false)), Entry(14, .withdraw(bundleID: zoom)),
                              Entry(18, .offer(zoomApp, micOff: false)), Entry(24, .withdraw(bundleID: zoom))])
        }

        @Test func aMeetingStartedWithNoAppBindsTheFirstAppThatPassesAnOfferTest() {
            var native = Timeline()
            native.start(0, bound: nil)
            native.set(5, zoom, mic: true, out: true)
            native.run(to: 20)
            #expect(native.withoutWindowReads == [Entry(8, .bind(zoomApp))])

            var messaging = Timeline()
            messaging.start(0, bound: nil)
            messaging.set(5, slack, mic: true)
            messaging.set(9, slack, out: true)
            messaging.run(to: 30)
            #expect(messaging.log == [Entry(12, .bind(CallApp(bundleID: slack, name: "Slack")))])

            var browser = Timeline()
            browser.start(0, bound: nil)
            browser.set(5, chrome, mic: true)
            browser.page(5.2, chrome, url: meetURL, focused: meetTitle)
            browser.run(to: 30)
            #expect(browser.log == [Entry(5, .probe(bundleID: chrome)), Entry(8, .bind(chromeApp))])

            var micOff = Timeline()
            micOff.start(0, bound: nil)
            micOff.front(1, chrome)
            micOff.set(5, chrome, out: true)
            micOff.page(5.2, chrome, url: meetURL, focused: meetTitle)
            micOff.run(to: 30)
            #expect(micOff.log == [Entry(5, .probe(bundleID: chrome)), Entry(15, .bind(chromeApp))])

            var window = Timeline()
            window.start(0, bound: nil)
            window.set(5, zoom, out: true)
            window.window(5.2, present: true, people: true)
            window.run(to: 15)
            #expect(window.log == [Entry(5, .probeWindow(bundleID: zoom)), Entry(15, .bind(zoomApp)),
                                   Entry(15, .probeWindow(bundleID: zoom))])
        }

        @Test func aStopDuringACallKeepsItOfferedUntilTheAppIsOffTheMic15Seconds() {
            var t = Timeline()
            t.set(0, zoom, mic: true, out: true)
            t.run(to: 4)
            // The shortcut starts notes while the offer shows: it goes, and Zoom is bound.
            t.start(5, bound: nil)
            #expect(t.log(from: 5).filter { !$0.isWindowProbe } == [Entry(5, .withdraw(bundleID: zoom)), Entry(5, .bind(zoomApp))])
            t.stop(60)
            t.run(to: 100)
            #expect(t.offers.count == 1)
            t.set(100, zoom, mic: false)
            t.set(114, zoom, mic: true)
            t.run(to: 130)
            #expect(t.offers.count == 1)
            t.set(130, zoom, mic: false)
            t.set(150, zoom, mic: true)
            t.run(to: 160)
            #expect(t.offers.last == Entry(153, .offer(zoomApp, micOff: false)))
        }

        @Test func aCallEndedStopWithTheAppBackOnTheMicLaterIsOfferedAgain() {
            var t = Timeline()
            t.set(0, zoom, mic: true, out: true)
            t.take(3, zoomApp)
            t.voice(10, .them)
            t.set(20, zoom, mic: false)
            t.run(to: 60)
            #expect(t.ends == [Entry(40, .callEnded(zoomApp, .quiet))])
            t.stop(70)
            t.set(130, zoom, mic: true)
            t.run(to: 140)
            #expect(t.offers.map(\.time) == [3, 133])
        }

        @Test func afterAStopWhileRuleDHeldTheWindowBackWithPeopleOffersAgain() {
            var t = Timeline()
            t.set(0, zoom, mic: true, out: true)
            t.take(3, zoomApp)
            t.window(3.2, present: true, people: true)
            t.window(10, present: false)
            t.window(18, present: false)
            #expect(t.ends == [Entry(18, .callEnded(zoomApp, .windowGone))])
            // The card's countdown runs out with Zoom still on the mic; the meeting window was read last at 48.
            t.stop(50)
            t.window(50.2, present: false)
            t.run(to: 60)
            #expect(t.times(of: .probeWindow(bundleID: zoom)).filter { $0 > 48 } == [50, 60])
            #expect(t.offers.count == 1)
            t.window(60.2, present: true, people: true)
            #expect(t.offers.last == Entry(60.2, .offer(zoomApp, micOff: false)))
        }

        @Test func noWindowRechecksAfterAStopWhenZoomLeftTheMic() {
            var t = Timeline()
            t.set(0, zoom, mic: true, out: true)
            t.take(3, zoomApp)
            t.window(3.2, present: true, people: true)
            t.window(10, present: false)
            t.window(18, present: false)
            t.set(20, zoom, mic: false, out: false)
            t.stop(25)
            t.run(to: 100)
            #expect(t.times(of: .probeWindow(bundleID: zoom)).filter { $0 >= 25 }.isEmpty)
        }
    }
}

// MARK: - The end of a call

extension CallDetectorTests {
    @Suite struct Ends {
        /// Zoom bound with the mic and sound on from 0.
        private func zoomMeeting() -> Timeline {
            var t = Timeline()
            t.set(0, zoom, mic: true, out: true)
            t.start(0, bound: zoomApp)
            return t
        }

        @Test func ruleAFiresAtItsThresholdAndNotASecondBefore() {
            var silence = zoomMeeting()
            silence.voice(100, .them)
            silence.set(120, zoom, mic: false)
            silence.run(to: 129)
            #expect(silence.ends.isEmpty)
            silence.run(to: 130)
            #expect(silence.ends == [Entry(130, .callEnded(zoomApp, .quiet))])

            var mic = zoomMeeting()
            mic.voice(100, .me)
            mic.set(140, zoom, mic: false)
            mic.run(to: 143)
            #expect(mic.ends.isEmpty)
            mic.run(to: 144)
            #expect(mic.ends == [Entry(144, .callEnded(zoomApp, .quiet))])
        }

        @Test func ruleBFiresAtItsThresholdAndNotASecondBefore() {
            var t = zoomMeeting()
            t.set(100, zoom, mic: false, out: false)
            t.talk(.me, from: 100, to: 114, every: 1)
            t.run(to: 114.9)
            #expect(t.ends.isEmpty)
            t.run(to: 115)
            #expect(t.ends == [Entry(115, .callEnded(zoomApp, .closed))])
        }

        /// Meet ends, a tab keeps the browser playing (B never holds) and the room keeps talking on You (A never holds);
        /// nothing is heard on Them, so C ends the call at 5 minutes.
        @Test func ruleCEndsACallAfterWhichOnlyTheRoomTalks() {
            var t = Timeline()
            t.set(0, chrome, mic: true, out: true)
            t.page(0.2, chrome, url: meetURL, focused: meetTitle)
            t.take(3, chromeApp)
            t.voice(50, .them)
            t.set(60, chrome, mic: false)
            t.talk(.me, from: 60, to: 350)
            t.run(to: 359)
            #expect(t.ends.isEmpty)
            t.run(to: 360)
            #expect(t.ends == [Entry(360, .callEnded(chromeApp, .away))])
        }

        /// A muted listener whose browser let the mic go still hears the others on Them: C stays quiet however long.
        @Test func aMutedListenerHearingOthersNeverGetsRuleC() {
            var t = Timeline()
            t.set(0, chrome, mic: true, out: true)
            t.page(0.2, chrome, url: meetURL, focused: meetTitle)
            t.take(3, chromeApp)
            t.set(60, chrome, mic: false)
            t.talk(.them, from: 60, to: 1_800, every: 20)
            t.run(to: 1_800)
            #expect(t.ends.isEmpty)
        }

        @Test func ruleDFiresAtItsThresholdEvenWithZoomOnTheMic() {
            var t = zoomMeeting()
            t.window(0.2, present: true, people: true)
            t.window(10, present: false)
            t.window(17, present: false)
            #expect(t.ends.isEmpty)
            t.window(18, present: false)
            #expect(t.ends == [Entry(18, .callEnded(zoomApp, .windowGone))])
        }

        @Test func aRuleACardClosesOnVoiceAndShowsAgainWhenAHoldsAgain() {
            var t = zoomMeeting()
            t.voice(100, .them)
            t.set(120, zoom, mic: false)
            t.run(to: 130)
            t.voice(140, .me)
            #expect(t.ends == [Entry(130, .callEnded(zoomApp, .quiet)), Entry(140, .callBack(bundleID: zoom))])
            t.run(to: 200)
            #expect(t.ends.last == Entry(170, .callEnded(zoomApp, .quiet)))
        }

        @Test func aRuleACardClosesWhenTheAppIsBackOnTheMic() {
            var t = zoomMeeting()
            t.set(120, zoom, mic: false)
            t.run(to: 130)
            t.set(135, zoom, mic: true)
            #expect(t.ends == [Entry(124, .callEnded(zoomApp, .quiet)), Entry(135, .callBack(bundleID: zoom))])
        }

        @Test func aRuleBCardClosesWhenTheOutputIsBack() {
            var t = zoomMeeting()
            t.set(100, zoom, mic: false, out: false)
            t.talk(.me, from: 100, to: 114, every: 1)
            t.run(to: 115)
            t.set(120, zoom, out: true)
            #expect(t.ends == [Entry(115, .callEnded(zoomApp, .closed)), Entry(120, .callBack(bundleID: zoom))])
        }

        @Test func aRuleCCardClosesOnTheMicOrThemVoiceButNotOnYou() {
            var t = Timeline()
            t.set(0, chrome, mic: true, out: true)
            t.page(0.2, chrome, url: meetURL, focused: meetTitle)
            t.take(3, chromeApp)
            t.voice(50, .them)
            t.set(60, chrome, mic: false)
            t.talk(.me, from: 60, to: 360)
            #expect(t.ends == [Entry(360, .callEnded(chromeApp, .away))])
            t.voice(365, .them)
            #expect(t.ends.last == Entry(365, .callBack(bundleID: chrome)))
            t.talk(.me, from: 370, to: 430)
            #expect(t.ends.last == Entry(425, .callEnded(chromeApp, .away)))
            t.set(440, chrome, mic: true)
            #expect(t.ends.last == Entry(440, .callBack(bundleID: chrome)))
        }

        @Test func aRuleDCardClosesOnlyWhenTheWindowIsSeenAgain() {
            var t = zoomMeeting()
            t.window(0.2, present: true, people: true)
            t.window(10, present: false)
            t.window(18, present: false)
            t.voice(20, .me)
            t.voice(21, .them)
            t.window(23, present: false)
            #expect(t.ends == [Entry(18, .callEnded(zoomApp, .windowGone))])
            t.window(28, present: true)
            #expect(t.ends.last == Entry(28, .callBack(bundleID: zoom)))
        }

        @Test func ruleDNeedsPeopleFirstAndFreshGoneReadings() {
            // Never seen with people: gone readings say nothing.
            var noPeople = zoomMeeting()
            noPeople.window(1, present: true, people: false)
            for s in stride(from: 10.0, through: 60, by: 5) { noPeople.window(s, present: false) }
            #expect(noPeople.ends.isEmpty)

            // One gone reading, then only nil readings (never fed): no evidence that it stayed gone.
            var single = zoomMeeting()
            single.window(1, present: true, people: true)
            single.window(10, present: false)
            single.run(to: 120)
            #expect(single.ends.isEmpty)

            // Gone readings while Keep going snoozes, then only nil ones (never fed): when the snooze ends the newest
            // is too old to end the call. A fresh gone reading then does, with no present reading between.
            var stale = zoomMeeting()
            stale.window(1, present: true, people: true)
            stale.keepGoing(2)
            stale.window(3, present: true, people: true)
            stale.window(10, present: false)
            stale.window(18, present: false)
            stale.run(to: 700)
            #expect(stale.ends.isEmpty)
            stale.window(705, present: false)
            #expect(stale.ends == [Entry(705, .callEnded(zoomApp, .windowGone))])

            // A reading older than the last one is ignored.
            var late = zoomMeeting()
            late.window(1, present: true, people: true)
            late.window(10, present: false)
            late.window(12, present: true, people: true, readAt: 5)
            late.window(18, present: false)
            #expect(late.ends == [Entry(18, .callEnded(zoomApp, .windowGone))])
        }

        @Test func rulesAAndCNeverEndACallBoundWithTheMicOff() {
            var t = Timeline()
            t.front(0, chrome)
            t.set(0, chrome, out: true)
            t.page(0.3, chrome, url: meetURL, focused: meetTitle)
            t.run(to: 10)
            t.take(10, chromeApp)
            t.run(to: 1_200)
            #expect(t.ends.isEmpty)
            t.set(1_200, chrome, out: false)
            t.run(to: 1_300)
            #expect(t.ends == [Entry(1_215, .callEnded(chromeApp, .closed))])
        }

        @Test func aMutedStretchWithTheAppOnTheMicAndItsWindowPresentEndsNothing() {
            var t = zoomMeeting()
            for s in stride(from: 0.2, through: 180.2, by: 5) { t.window(s, present: true, people: true) }
            t.run(to: 181)
            #expect(t.ends.isEmpty)
        }

        @Test func keepGoingSnoozesTenMinutesForEveryRule() {
            var t = zoomMeeting()
            t.set(100, zoom, mic: false, out: false)
            t.talk(.me, from: 100, to: 114, every: 1)
            t.run(to: 115)
            t.keepGoing(120)
            t.set(130, zoom, out: true)
            t.set(140, zoom, out: false)
            t.run(to: 719)
            #expect(t.ends == [Entry(115, .callEnded(zoomApp, .closed))])
            // Zoom played again after Keep going, so B holds at the end of the snooze, and so does A: the card
            // carries B, the first that holds.
            t.run(to: 720)
            #expect(t.ends.last == Entry(720, .callEnded(zoomApp, .closed)))
        }

        @Test func afterKeepGoingRuleCWaitsForTheMic() {
            var t = Timeline()
            t.set(0, chrome, mic: true, out: true)
            t.page(0.2, chrome, url: meetURL, focused: meetTitle)
            t.take(3, chromeApp)
            t.voice(50, .them)
            t.set(60, chrome, mic: false)
            t.talk(.me, from: 60, to: 360)
            t.keepGoing(365)
            t.talk(.me, from: 370, to: 1_000)
            #expect(t.ends == [Entry(360, .callEnded(chromeApp, .away))])
            t.set(1_005, chrome, mic: true)
            t.set(1_010, chrome, mic: false)
            t.talk(.me, from: 1_010, to: 1_310)
            #expect(t.ends.last == Entry(1_310, .callEnded(chromeApp, .away)))
        }

        @Test func afterKeepGoingRuleDWaitsForTheWindow() {
            var t = zoomMeeting()
            t.window(0.2, present: true, people: true)
            t.window(10, present: false)
            t.window(18, present: false)
            t.keepGoing(20)
            for s in stride(from: 25.0, through: 650, by: 5) { t.window(s, present: false) }
            #expect(t.ends == [Entry(18, .callEnded(zoomApp, .windowGone))])
            t.window(700, present: true)
            t.window(710, present: false)
            t.window(718, present: false)
            #expect(t.ends.last == Entry(718, .callEnded(zoomApp, .windowGone)))
        }

        /// With D and B both holding at the end of a snooze, the event carries D.
        @Test func theEventCarriesDBeforeB() {
            var t = zoomMeeting()
            t.window(0.2, present: true, people: true)
            t.window(10, present: false)
            t.window(18, present: false)
            t.keepGoing(20)
            t.window(30, present: true)
            t.set(100, zoom, mic: false, out: false)
            for s in stride(from: 40.0, through: 620, by: 5) { t.window(s, present: false) }
            #expect(t.ends.last == Entry(620, .callEnded(zoomApp, .windowGone)))
        }
    }
}

// MARK: - Which calls a call app has, and which one a meeting binds

private let discord = "com.hnc.Discord"
private let avconferenced = AudioProcessInfo(pid: 100_300, bundleID: "com.apple.avconferenced", processName: "avconferenced",
                                             isRunningInput: true, isRunningOutput: true)

extension CallDetectorTests {
    @Suite struct CallsAndBinding {
        /// A call plays the other side the whole time; the mic alone is a clip, a mic test or a pairing sound.
        @Test(arguments: [zoom, "com.microsoft.teams2", discord, faceTime, "com.cisco.webexmeetingsapp"])
        func aCallAppOnTheMicWithNoSoundIsNoCall(_ id: String) {
            var t = Timeline()
            t.set(0, id, mic: true)
            t.run(to: 300)
            #expect(t.log.isEmpty)
            t.set(300, id, out: true)
            t.run(to: 310)
            #expect(t.offers.map(\.time) == [303])
        }

        @Test func lateBindingPrefersACallThatBeganAroundTheStart() {
            var t = Timeline()
            t.set(0, discord, mic: true, out: true)
            t.answer(5, discord, .notThisCall)
            // Notes start 10 minutes into the Discord call, and Zoom joins right after.
            t.start(600, bound: nil)
            t.set(610, zoom, mic: true, out: true)
            t.run(to: 700)
            #expect(t.log(from: 600).filter { !$0.isWindowProbe } == [Entry(613, .bind(zoomApp))])
        }

        @Test func aCallAlreadyGoingIsBoundThirtySecondsAfterTheStart() {
            var t = Timeline()
            t.set(0, zoom, mic: true, out: true)
            t.answer(5, zoom, .notThisCall)
            t.start(300, bound: nil)
            t.run(to: 329.9)
            #expect(t.log(from: 300).filter { !$0.isWindowProbe }.isEmpty)
            t.run(to: 330)
            #expect(t.log(from: 300).filter { !$0.isWindowProbe } == [Entry(330, .bind(zoomApp))])
            #expect(t.detector.callEndedCountsDown)
        }

        @Test func theFrontmostOfTwoNewCallsIsBound() {
            var t = Timeline()
            t.start(0, bound: nil)
            t.front(1, zoom)
            t.set(5, slack, mic: true, out: true)
            t.set(5, zoom, mic: true, out: true)
            t.run(to: 20)
            #expect(t.withoutWindowReads == [Entry(8, .bind(zoomApp))])
        }

        /// An in-person meeting that takes a FaceTime call 20 minutes in: the call's end asks, and never stops the
        /// notes on its own.
        @Test func aCallBoundLongAfterTheStartEndsWithNoCountdown() {
            let faceTimeApp = CallApp(bundleID: faceTime, name: "FaceTime")
            var t = Timeline(running: [faceTime: "FaceTime"])
            t.start(0, bound: nil)
            t.put(1_200, avconferenced, as: "av")
            t.run(to: 1_210)
            #expect(t.log == [Entry(1_203, .bind(faceTimeApp))])
            #expect(!t.detector.callEndedCountsDown)
            var ended = avconferenced
            ended.isRunningInput = false
            ended.isRunningOutput = false
            t.voice(1_490, .me)
            t.put(1_500, ended, as: "av")
            t.run(to: 1_600)
            #expect(t.ends == [Entry(1_515, .callEnded(faceTimeApp, .closed))])

            // Joined a minute after the start: the call is the meeting's, and its end counts down.
            var early = Timeline()
            early.start(0, bound: nil)
            early.set(60, zoom, mic: true, out: true)
            early.run(to: 70)
            #expect(early.withoutWindowReads == [Entry(63, .bind(zoomApp))])
            #expect(early.detector.callEndedCountsDown)
        }

        @Test func anAppInstalledFromChromeCountsAsChromeInFront() {
            var t = Timeline()
            t.front(0, "com.google.Chrome.app.kjgfgldnnfoeklkmfkjfagphfepbbdan")
            t.set(0, chrome, out: true)
            #expect(t.log == [Entry(0, .probe(bundleID: chrome))])
            t.page(0.3, chrome, url: meetURL, focused: meetTitle)
            t.run(to: 60)
            #expect(t.offers == [Entry(10, .offer(chromeApp, micOff: true))])
        }

        @Test func aMeetingBoundToPhoneKeepsItsCallWhenFaceTimeOpens() {
            let phoneApp = CallApp(bundleID: phone, name: "Phone")
            var t = Timeline(running: [phone: "Phone"])
            t.put(0, avconferenced, as: "av")
            t.run(to: 4)
            #expect(t.offers == [Entry(3, .offer(phoneApp, micOff: false))])
            t.take(4, phoneApp)
            t.running = [phone: "Phone", faceTime: "FaceTime"]
            t.snapshot(60)
            t.run(to: 300)
            #expect(t.ends.isEmpty)
            #expect(t.offers.count == 1)
            #expect(t.detector.isInCall(bundleID: phone) && !t.detector.isInCall(bundleID: faceTime))
        }

        @Test func anIPhoneCallWithFaceTimeOpenIsPhones() {
            var t = Timeline(running: [faceTime: "FaceTime", phone: "Phone"])
            t.put(0, AudioProcessInfo(pid: 100_301, bundleID: "com.apple.TelephonyUtilities", processName: "callservicesd",
                                      isRunningInput: true, isRunningOutput: false), as: "calls")
            t.put(0, avconferenced, as: "av")
            t.run(to: 10)
            #expect(t.offers == [Entry(3, .offer(CallApp(bundleID: phone, name: "Phone"), micOff: false))])
        }
    }
}

// MARK: - Offers that ran out, other meetings, page reads

extension CallDetectorTests {
    @Suite struct OffersAgain {
        /// A Meet lobby: the offer runs out while the user waits, and comes back once the others are heard.
        @Test func anOfferThatRanOutComesBackOnceWhenTheOtherSideIsHeard() {
            var t = Timeline()
            t.set(0, chrome, mic: true)
            t.page(0.2, chrome, url: meetURL, focused: meetTitle)
            t.answer(15, chrome, .expired)
            t.run(to: 59)
            #expect(t.offers.map(\.time) == [3])
            t.set(60, chrome, out: true)
            t.run(to: 70)
            #expect(t.offers.map(\.time) == [3, 63])
            // A second expiry ends offers for this call.
            t.answer(75, chrome, .expired)
            t.set(80, chrome, out: false)
            t.set(90, chrome, out: true)
            t.run(to: 200)
            #expect(t.offers.map(\.time) == [3, 63])
        }

        @Test func anOfferThatRanOutComesBackAtTheNextMicRun() {
            var t = Timeline()
            t.set(0, zoom, mic: true, out: true)
            t.answer(15, zoom, .expired)
            t.set(20, zoom, mic: false)
            t.set(40, zoom, mic: true)
            t.run(to: 60)
            #expect(t.offers.map(\.time) == [3, 43])
        }

        @Test func notThisCallStaysADecline() {
            var t = Timeline()
            t.set(0, chrome, mic: true)
            t.page(0.2, chrome, url: meetURL, focused: meetTitle)
            t.answer(5, chrome, .notThisCall)
            t.set(60, chrome, out: true)
            t.set(70, chrome, mic: false)
            t.set(80, chrome, mic: true)
            t.run(to: 200)
            #expect(t.offers.map(\.time) == [3])
        }

        @Test func anotherMeetingInTheSameBrowserIsANewCall() {
            var t = Timeline()
            t.set(0, chrome, mic: true, out: true)
            t.page(0.2, chrome, url: meetURL, focused: meetTitle)
            t.answer(5, chrome, .notThisCall)
            // Music in another tab keeps Chrome playing between the two meetings.
            t.set(100, chrome, mic: false)
            t.set(160, chrome, mic: true)
            #expect(t.log(from: 160) == [Entry(160, .probe(bundleID: chrome))])
            t.page(160.2, chrome, url: "https://meet.google.com/xyz-abcd-efg",
                   focused: meetTitle.replacingOccurrences(of: "abc-defg-hij", with: "xyz-abcd-efg"))
            t.run(to: 200)
            #expect(t.offers.map(\.time) == [3, 163])
        }

        @Test func theSameMeetingAgainIsTheSameCall() {
            var t = Timeline()
            t.set(0, chrome, mic: true, out: true)
            t.page(0.2, chrome, url: meetURL, focused: meetTitle)
            t.answer(5, chrome, .notThisCall)
            t.set(100, chrome, mic: false)
            t.set(160, chrome, mic: true)
            t.page(160.2, chrome, url: meetURL, focused: meetTitle)
            t.run(to: 400)
            #expect(t.offers.map(\.time) == [3])
            #expect(t.probes(chrome) == [0, 160])
        }

        @Test func offTheMicAndTheOutputThirtySecondsIsANewCall() {
            var t = Timeline()
            t.set(0, zoom, mic: true, out: true)
            t.answer(5, zoom, .notThisCall)
            t.set(100, zoom, mic: false, out: false)
            t.set(129, zoom, mic: true, out: true)
            t.run(to: 140)
            #expect(t.offers.map(\.time) == [3])
            t.set(140, zoom, mic: false, out: false)
            t.set(170, zoom, mic: true, out: true)
            t.run(to: 180)
            #expect(t.offers.map(\.time) == [3, 173])
        }

        @Test func zoomShowingAnotherMeetingIsANewCall() {
            var t = Timeline()
            t.set(0, zoom, mic: true, out: true)
            t.answer(5, zoom, .notThisCall)
            t.set(100, zoom, mic: false, out: false)
            #expect(t.log(from: 100) == [Entry(100, .probeWindow(bundleID: zoom))])
            #expect(!t.detector.needsPeople(bundleID: zoom))
            t.window(100.2, present: false)
            t.set(110, zoom, mic: true, out: true)
            #expect(t.log(from: 110) == [Entry(110, .probeWindow(bundleID: zoom))])
            #expect(t.detector.needsPeople(bundleID: zoom))
            t.window(110.2, present: true, people: true)
            t.run(to: 120)
            #expect(t.offers.map(\.time) == [3, 113])
        }

        @Test func zoomMutedInTheSameMeetingIsTheSameCall() {
            var t = Timeline()
            t.set(0, zoom, mic: true, out: true)
            t.answer(5, zoom, .notThisCall)
            t.set(100, zoom, mic: false)
            t.window(100.2, present: true, people: true)
            t.set(110, zoom, mic: true)
            t.run(to: 200)
            #expect(t.offers.map(\.time) == [3])
            #expect(t.times(of: .probeWindow(bundleID: zoom)) == [100, 105, 110])
        }

        @Test func aBrowserComingToTheFrontIsReadAgainSoon() {
            var t = Timeline()
            t.front(0, "com.apple.finder")
            t.set(0, chrome, mic: true)
            t.run(to: 49)
            #expect(t.probes(chrome) == [0, 5, 15, 35])
            t.front(50, chrome)
            t.run(to: 100)
            #expect(t.probes(chrome) == [0, 5, 15, 35, 50, 60, 80])
        }

        /// The user left the call; the tab still shows the meeting's address and another tab keeps playing.
        @Test func soundLeftFromACallOnTheMicIsNoMicOffCall() {
            var t = Timeline()
            t.front(0, chrome)
            t.set(0, chrome, mic: true, out: true)
            t.page(0.2, chrome, url: meetURL, focused: meetTitle)
            t.run(to: 10)
            #expect(t.offers == [Entry(3, .offer(chromeApp, micOff: false))])
            t.set(100, chrome, mic: false)
            t.page(104.5, chrome, url: meetURL, focused: meetTitle)
            t.run(to: 300)
            #expect(t.log(from: 100) == [Entry(104, .withdraw(bundleID: chrome))])
        }

        @Test func offersStayOnWhenAPermissionIsLostAfterSetup() {
            var settings = NotetakerSettings()
            settings.consentAcknowledged = true
            settings.bothSidesVerifiedAt = origin
            settings.setupNudgeShown = true
            var t = Timeline(CallDetector.Policy(settings: settings, setupComplete: false))
            t.set(0, zoom, mic: true, out: true)
            t.run(to: 10)
            #expect(t.log == [Entry(3, .offer(zoomApp, micOff: false))])

            // Never set up: the one-time nudge, as before.
            var first = Timeline(CallDetector.Policy(settings: NotetakerSettings(), setupComplete: false))
            first.set(0, zoom, mic: true, out: true)
            first.run(to: 10)
            #expect(first.log == [Entry(3, .nudge(zoomApp))])
        }
    }
}

// MARK: - Starts that failed, resumes, sleep, and what the app asks the detector

extension CallDetectorTests {
    @Suite struct StartsAndQueries {
        @Test func aCallJoinedDuringAMeetingIsOfferedRightAfterTheStop() {
            var t = Timeline()
            t.set(0, zoom, mic: true, out: true)
            t.take(3, zoomApp)
            t.set(100, chrome, mic: true)
            t.stop(200)
            #expect(t.log(from: 200).filter { !$0.isWindowProbe } == [Entry(200, .probe(bundleID: chrome))])
            t.page(200.2, chrome, url: meetURL, focused: meetTitle)
            #expect(t.offers.last == Entry(200.2, .offer(chromeApp, micOff: false)))
        }

        @Test func aHuddleJoinedDuringAMeetingIsOfferedAtTheStop() {
            var t = Timeline()
            t.set(0, zoom, mic: true, out: true)
            t.take(3, zoomApp)
            t.set(100, slack, mic: true, out: true)
            t.run(to: 199)
            #expect(t.offers.count == 1)
            t.stop(200)
            #expect(t.offers.last == Entry(200, .offer(CallApp(bundleID: slack, name: "Slack"), micOff: false)))
        }

        /// A video playing since before the meeting is no call: a Meet call joined after the stop is offered.
        @Test func aVideoPlayingAtTheStopIsNoCall() {
            var t = Timeline()
            t.set(10, chrome, out: true)
            t.set(20, zoom, mic: true, out: true)
            t.take(23, zoomApp)
            t.stop(60)
            t.set(100, chrome, mic: true)
            t.page(100.2, chrome, url: meetURL, focused: meetTitle)
            t.run(to: 120)
            #expect(t.offers == [Entry(23, .offer(zoomApp, micOff: false)), Entry(103, .offer(chromeApp, micOff: false))])
        }

        /// The same for a call app: WhatsApp playing a video, then a WhatsApp call after the stop, the sound unbroken.
        @Test func aCallAppOnlyPlayingSoundAtTheStopHasItsNextCallOffered() {
            var t = Timeline()
            t.set(10, whatsApp, out: true)
            t.set(20, zoom, mic: true, out: true)
            t.take(23, zoomApp)
            t.stop(60)
            t.set(100, whatsApp, mic: true)
            t.run(to: 120)
            #expect(t.offers.map(\.time) == [23, 103])
            #expect(t.offers.last?.event == .offer(CallApp(bundleID: whatsApp, name: "WhatsApp"), micOff: false))
        }

        /// A resume after sleep starts the meeting bound to its app with no answer first.
        @Test func startingNotesWithdrawsTheBoundAppsOwnOffer() {
            var t = Timeline()
            t.set(0, zoom, mic: true, out: true)
            t.run(to: 4)
            t.start(4, bound: zoomApp)
            #expect(t.log(from: 4).first == Entry(4, .withdraw(bundleID: zoom)))
        }

        @Test func aStartThatFailedOffersTheCallAgain() {
            var t = Timeline()
            t.set(0, zoom, mic: true, out: true)
            t.set(1, chrome, mic: true)
            t.page(1.2, chrome, url: meetURL, focused: meetTitle)
            t.run(to: 5)
            t.take(5, zoomApp)
            t.startFailed(6, zoom)
            #expect(t.log(from: 6) == [Entry(6, .offer(zoomApp, micOff: false))])
            // No meeting is live any more: no rule D reads, and Chrome's call stays withdrawn.
            t.run(to: 60)
            #expect(t.times(of: .probeWindow(bundleID: zoom)) == [5])
            #expect(t.offers.map(\.time) == [3, 4, 6])

            // The start never reached the recorder: no meetingStarted came at all.
            var early = Timeline()
            early.set(0, zoom, mic: true, out: true)
            early.answer(5, zoom, .took)
            early.startFailed(5, zoom)
            #expect(early.offers.map(\.time) == [3, 5])

            // A start from the menu that failed: no meeting binds the call that follows, which is offered.
            var menu = Timeline()
            menu.start(0, bound: nil)
            menu.startFailed(1, nil)
            menu.set(5, zoom, mic: true, out: true)
            menu.run(to: 10)
            #expect(menu.log == [Entry(8, .offer(zoomApp, micOff: false))])

            // Another start's failure leaves a live meeting alone.
            var live = Timeline()
            live.start(0, bound: nil)
            live.set(5, zoom, mic: true, out: true)
            live.startFailed(10, chrome)
            live.set(20, zoom, mic: false, out: false)
            live.run(to: 40)
            #expect(live.ends == [Entry(35, .callEnded(zoomApp, .closed))])
        }

        @Test func aCallThatEndedInSleepEndedWhenTheMacSlept() {
            var t = Timeline()
            t.set(0, zoom, mic: true, out: true)
            t.answer(5, zoom, .notThisCall)
            t.sleep(100)
            t.wake(1_000)
            t.set(1_000.5, zoom, mic: false, out: false)
            t.set(1_001, zoom, mic: true, out: true)
            t.run(to: 1_010)
            #expect(t.offers.map(\.time) == [3, 1_004])
        }

        @Test func wakeWaitsForAFreshSnapshotBeforeOffering() {
            var t = Timeline()
            t.set(0, zoom, mic: true, out: true)
            t.sleep(1)
            t.wake(100)
            t.set(100.1, zoom, mic: false, out: false)
            t.run(to: 120)
            #expect(t.offers.isEmpty)
        }

        @Test func unansweredResumeCardReoffersTheCallStillInProgress() {
            var t = Timeline()
            t.set(0, zoom, mic: true, out: true)
            t.take(4, zoomApp)
            t.sleep(10)
            t.stop(10.1)
            t.wake(100)
            t.set(100.1, zoom, mic: true, out: true)
            t.run(to: 160)
            #expect(t.offers.map(\.time) == [3])
            t.send(.reofferAfterSleep(bundleID: zoom, at: date(160)))
            #expect(t.offers.map(\.time) == [3, 160])
        }

        @Test func needsPeopleOnlyWhileTheCountCanChangeSomething() {
            var meeting = Timeline()
            meeting.set(0, zoom, mic: true, out: true)
            meeting.take(3, zoomApp)
            #expect(meeting.detector.needsPeople(bundleID: zoom))
            meeting.window(3.2, present: true, people: true)
            #expect(!meeting.detector.needsPeople(bundleID: zoom))
            #expect(!meeting.detector.needsPeople(bundleID: chrome))
            // A stop while rule D held, with Zoom on the mic: the recheck needs people again.
            meeting.window(10, present: false)
            meeting.window(18, present: false)
            meeting.stop(50)
            #expect(meeting.detector.needsPeople(bundleID: zoom))

            // The mic-off test, until the window is seen.
            var micOff = Timeline()
            micOff.set(0, zoom, out: true)
            #expect(micOff.detector.needsPeople(bundleID: zoom))
            micOff.window(0.2, present: true, people: true)
            #expect(!micOff.detector.needsPeople(bundleID: zoom))
        }

        @Test func aReadingWithoutThePeopleCountKeepsThePeopleSeenBefore() {
            // Zoom joined muted with people in its window; notes start from a Teams offer before Zoom's is due.
            let teams = "com.microsoft.teams2"
            let teamsApp = CallApp(bundleID: teams, name: MeetingAppCatalog.name(for: teams, running: names))
            var t = Timeline()
            t.set(0, teams, mic: true, out: true)
            t.set(0, zoom, out: true)
            t.window(0.2, present: true, people: true)
            t.take(4, teamsApp)
            #expect(!t.detector.needsPeople(bundleID: zoom))
            t.window(20, present: true)
            t.stop(60)
            // Zoom's call began before the notes with people in it, so it counts as offered, unmuted or not.
            t.set(70, zoom, mic: true)
            t.run(to: 100)
            #expect(t.offers == [Entry(3, .offer(teamsApp, micOff: false))])
        }

        @Test func isInCallFollowsTheMicOrTheSoundOfAMicOffCall() {
            var t = Timeline()
            t.set(0, zoom, mic: true, out: true)
            #expect(t.detector.isInCall(bundleID: zoom))
            t.set(10, zoom, mic: false)
            #expect(!t.detector.isInCall(bundleID: zoom))

            var micOff = Timeline()
            micOff.front(0, chrome)
            micOff.set(0, chrome, out: true)
            micOff.page(0.3, chrome, url: meetURL, focused: meetTitle)
            micOff.run(to: 10)
            #expect(micOff.detector.isInCall(bundleID: chrome))
            micOff.set(20, chrome, out: false)
            #expect(!micOff.detector.isInCall(bundleID: chrome))
            #expect(!micOff.detector.isInCall(bundleID: zoom))
        }
    }
}

// MARK: - The end of a call: Keep going and late binding

extension CallDetectorTests.Ends {
    @Test func afterKeepGoingRulesAAndBWaitForTheAppToComeBack() {
        var t = zoomMeeting()
        t.set(100, zoom, mic: false, out: false)
        t.talk(.me, from: 100, to: 114, every: 1)
        t.run(to: 115)
        t.keepGoing(120)
        t.run(to: 2_000)
        #expect(t.ends == [Entry(115, .callEnded(zoomApp, .closed))])
    }

    @Test func ruleACountsSilenceFromTheBinding() {
        var t = Timeline()
        t.start(0, bound: nil)
        t.set(100, zoom, mic: true, out: true)
        t.run(to: 103)
        #expect(t.withoutWindowReads == [Entry(103, .bind(zoomApp))])
        t.set(110, zoom, mic: false)
        t.run(to: 132.9)
        #expect(t.ends.isEmpty)
        t.run(to: 133)
        #expect(t.ends == [Entry(133, .callEnded(zoomApp, .quiet))])
    }
}
