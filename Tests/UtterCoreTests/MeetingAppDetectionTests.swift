import Foundation
import Testing
@testable import UtterCore

// Call detection's small rules in the app (SPEC 14.2, 14.18): which apps a browser's page reading covers, the
// meeting windows `CallProbe` remembers, when `CallMonitor`'s poll sends a snapshot, when the permissions are read
// again, and the offer's log line. Processes, apps and window numbers are made up; nothing reads the HAL, the
// window server or Accessibility.

private let chrome = "com.google.Chrome"
private let meetApp = "com.google.Chrome.app.kjgfgldnnfoeklkmfkjfagphfepbbdan"
private let teamsApp = "com.google.Chrome.app.cifhbcnohmdccbgoicgdjpfamggdegmo"
private let edge = "com.microsoft.edgemac"
private let origin = Date(timeIntervalSinceReferenceDate: 800_000_000)

/// Above the highest PID macOS gives, so no test process can be a real one.
private func process(_ pid: Int32, _ bundleID: String?, name: String? = nil, input: Bool = false,
                     output: Bool = false) -> AudioProcessInfo {
    AudioProcessInfo(pid: pid, bundleID: bundleID, processName: name, isRunningInput: input, isRunningOutput: output)
}

private func snapshot(_ processes: [AudioProcessInfo], at seconds: TimeInterval = 0) -> AudioProcessSnapshot {
    AudioProcessSnapshot(at: origin.addingTimeInterval(seconds), processes: processes)
}

@Suite struct MeetingAppDetectionTests {
    // MARK: Installed web apps

    @Test func aBrowsersInstalledWebAppsAreItsOwn() {
        #expect(MeetingAppDetection.isInstalledApp(meetApp, of: chrome))
        #expect(MeetingAppDetection.isInstalledApp("com.microsoft.edgemac.app.abc", of: edge))
        // Bundle IDs compare without case, as Launch Services does.
        #expect(MeetingAppDetection.isInstalledApp("com.google.chrome.app.abc", of: chrome))
        // The browser itself, its helpers, another channel's apps and a bare prefix are not.
        #expect(!MeetingAppDetection.isInstalledApp(chrome, of: chrome))
        #expect(!MeetingAppDetection.isInstalledApp("com.google.Chrome.helper", of: chrome))
        #expect(!MeetingAppDetection.isInstalledApp("com.google.Chrome.app.", of: chrome))
        #expect(!MeetingAppDetection.isInstalledApp("com.google.Chrome.canary.app.abc", of: chrome))
        #expect(!MeetingAppDetection.isInstalledApp("com.google.Chromeapp.abc", of: chrome))
        #expect(!MeetingAppDetection.isInstalledApp(meetApp, of: edge))
        #expect(!MeetingAppDetection.isInstalledApp(meetApp, of: ""))
    }

    @Test func theRunningInstalledAppsOfOneBrowser() {
        let running = [teamsApp, chrome, "us.zoom.xos", meetApp, "com.microsoft.edgemac.app.abc", meetApp]
        #expect(MeetingAppDetection.installedApps(of: chrome, running: running) == [teamsApp, meetApp].sorted())
        #expect(MeetingAppDetection.installedApps(of: edge, running: running) == ["com.microsoft.edgemac.app.abc"])
        #expect(MeetingAppDetection.installedApps(of: "org.mozilla.firefox", running: running).isEmpty)
    }

    @Test func theInstalledAppInFrontHoldsTheFocusedWindow() {
        let installed = [meetApp, teamsApp]
        #expect(MeetingAppDetection.focusedApp(of: chrome, installedApps: installed, frontmost: meetApp) == meetApp)
        #expect(MeetingAppDetection.focusedApp(of: chrome, installedApps: installed, frontmost: chrome) == chrome)
        // Another app in front leaves the browser's own focused window as the page's.
        #expect(MeetingAppDetection.focusedApp(of: chrome, installedApps: installed, frontmost: "us.zoom.xos")
            == chrome)
        #expect(MeetingAppDetection.focusedApp(of: chrome, installedApps: installed, frontmost: nil) == chrome)
        // An app in front that is not one of this browser's running apps is not its window.
        #expect(MeetingAppDetection.focusedApp(of: chrome, installedApps: [teamsApp], frontmost: meetApp) == chrome)
    }

    // MARK: Meeting windows

    @Test func everyMeetingWindowSeenIsRemembered() {
        var windows = MeetingWindowNumbers()
        #expect(!windows.needsWindowList)
        // The main meeting window, then the floating video window Zoom shows during a share.
        let grewMain = windows.saw([41])
        let grewFloating = windows.saw([77])
        #expect(!grewMain && !grewFloating)
        #expect(windows.numbers == [41, 77])
        #expect(windows.needsWindowList)
        // Zero is no window.
        _ = windows.saw([0])
        #expect(windows.numbers == [41, 77])
    }

    @Test func aHiddenMeetingWindowStaysPresentAfterTheLatestOneCloses() {
        var windows = MeetingWindowNumbers()
        _ = windows.saw([41])
        _ = windows.saw([77])
        // The share ends: the floating window closes, the main window is alive but Accessibility does not list it.
        let hidden = windows.present(listed: [12], alive: [41, 12])
        #expect(hidden)
        #expect(windows.numbers == [41])
        // Listed again but no longer a meeting window (Zoom's home window): not present.
        let listed = windows.present(listed: [41, 12], alive: [41, 12])
        #expect(!listed)
        // Closed: forgotten, so the next reading needs no window list.
        let closed = windows.present(listed: [12], alive: [12])
        #expect(!closed)
        #expect(windows.isEmpty)
        #expect(!windows.needsWindowList)
    }

    @Test func windowsAreRememberedForOneMeetingInOneProcess() {
        let meeting = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let next = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        var windows = MeetingWindowNumbers.continuing(nil, pid: 101_001, meeting: meeting)
        #expect(windows.isEmpty)
        _ = windows.saw([41, 77])
        // The same meeting in the same process goes on with every window it saw.
        #expect(MeetingWindowNumbers.continuing(windows, pid: 101_001, meeting: meeting).numbers == [41, 77])
        // A window the app keeps hidden after the meeting never reads as present between meetings or in the next one.
        #expect(MeetingWindowNumbers.continuing(windows, pid: 101_001, meeting: nil).isEmpty)
        #expect(MeetingWindowNumbers.continuing(windows, pid: 101_001, meeting: next).isEmpty)
        // A relaunched app has new windows.
        #expect(MeetingWindowNumbers.continuing(windows, pid: 101_002, meeting: meeting).isEmpty)
        // Readings between meetings go on with each other.
        var between = MeetingWindowNumbers.continuing(nil, pid: 101_001, meeting: nil)
        _ = between.saw([12])
        #expect(MeetingWindowNumbers.continuing(between, pid: 101_001, meeting: nil).numbers == [12])
        #expect(MeetingWindowNumbers.continuing(between, pid: 101_001, meeting: meeting).isEmpty)
    }

    @Test func manyRememberedWindowsAskForAPrune() {
        var windows = MeetingWindowNumbers()
        var asked = false
        for number in 1...UInt32(MeetingWindowNumbers.pruneAbove) {
            let grew = windows.saw([number])
            asked = asked || grew
        }
        #expect(!asked)
        let full = windows.saw([500])
        #expect(full)
        windows.prune(alive: [3, 500, 900])
        #expect(windows.numbers == [3, 500])
    }

    // MARK: Snapshots

    @Test func thePollSendsOnlyAChangedList() {
        let zoom = process(101_001, "us.zoom.xos", input: true, output: true)
        let chromeAudio = process(101_002, "com.google.Chrome.helper", output: true)
        #expect(!MeetingAppDetection.sameProcesses(nil, [zoom]))
        #expect(!MeetingAppDetection.sameProcesses(nil, []))
        #expect(MeetingAppDetection.sameProcesses([zoom, chromeAudio], [chromeAudio, zoom]))
        #expect(MeetingAppDetection.sameProcesses([], []))
        var muted = zoom
        muted.isRunningInput = false
        #expect(!MeetingAppDetection.sameProcesses([zoom, chromeAudio], [muted, chromeAudio]))
        #expect(!MeetingAppDetection.sameProcesses([zoom], [zoom, chromeAudio]))
        #expect(!MeetingAppDetection.sameProcesses([zoom, zoom], [zoom, chromeAudio]))
    }

    @Test func audioStartingReadsThePermissionsAgain() {
        let idle = process(101_001, "us.zoom.xos")
        let onMic = process(101_001, "us.zoom.xos", input: true)
        let both = process(101_001, "us.zoom.xos", input: true, output: true)
        let music = process(101_003, "com.example.player", output: true)
        #expect(MeetingAppDetection.audioStarted(previous: nil, current: snapshot([onMic])))
        #expect(!MeetingAppDetection.audioStarted(previous: nil, current: snapshot([idle])))
        #expect(MeetingAppDetection.audioStarted(previous: snapshot([idle]), current: snapshot([onMic], at: 1)))
        #expect(MeetingAppDetection.audioStarted(previous: snapshot([onMic]), current: snapshot([both], at: 1)))
        #expect(MeetingAppDetection.audioStarted(previous: snapshot([onMic]), current: snapshot([onMic, music], at: 1)))
        // Nothing new, or audio stopping, reads nothing.
        #expect(!MeetingAppDetection.audioStarted(previous: snapshot([onMic]), current: snapshot([onMic], at: 10)))
        #expect(!MeetingAppDetection.audioStarted(previous: snapshot([both, music]), current: snapshot([onMic], at: 1)))
        #expect(!MeetingAppDetection.audioStarted(previous: snapshot([onMic]), current: snapshot([], at: 1)))
    }

    // MARK: Log

    @Test func theOfferLineHasTheAppAndCountsOnly() {
        let app = CallApp(bundleID: "us.zoom.xos", name: "Zoom")
        let processes = [process(101_001, "us.zoom.xos", name: "zoom.us", input: true),
                         process(101_004, nil, name: "Ben's recorder", input: true),
                         process(101_005, "com.example.secret-player", name: "player", output: true)]
        let line = MeetingAppDetection.offerLog(app, micOff: false, snapshot: snapshot(processes))
        #expect(line == "offer: us.zoom.xos, mic off false, mic holders 2")
        for leak in ["zoom.us", "Ben", "recorder", "com.example", "player", "Zoom"] {
            #expect(!line.contains(leak), "\(leak)")
        }
        #expect(MeetingAppDetection.offerLog(app, micOff: true, snapshot: nil)
            == "offer: us.zoom.xos, mic off true, mic holders 0")
        #expect(MeetingAppDetection.micHolders(snapshot(processes)) == 2)
    }

    // MARK: Private symbols

    @Test func aMissingPrivateFunctionIsNilNotACrash() {
        #expect(MeetingAppDetection.symbol("dlsym") != nil)
        #expect(MeetingAppDetection.symbol("_UtterNoSuchFunctionForTests") == nil)
    }
}
