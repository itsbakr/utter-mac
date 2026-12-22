import Foundation

/// Call detection's small rules in the app (SPEC 14.2, 14.18): which windows a browser's page reading covers, when
/// `CallMonitor`'s poll sends a snapshot, when the permissions are read again before an offer, and what the offer's
/// log line says. Pure, so the app's `CallProbe`, `CallMonitor` and `MeetingCoordinator+Detect` stay glue.
public enum MeetingAppDetection {
    // MARK: Installed web apps

    /// Whether `bundleID` is an installed web app of `browser`: Chrome, Edge, Brave and Vivaldi run each one as its
    /// own app, "<browser>.app.<id>" (com.google.Chrome.app.kjgfgldnnfoeklkmfkjfagphfepbbdan), whose windows the
    /// browser's own process does not list.
    public static func isInstalledApp(_ bundleID: String, of browser: String) -> Bool {
        MeetingAppCatalog.browser(forInstalledApp: bundleID)?.caseInsensitiveCompare(browser) == .orderedSame
    }

    /// The installed web apps of `browser` among the running apps, sorted and without repeats.
    public static func installedApps(of browser: String, running: [String]) -> [String] {
        Array(Set(running.filter { isInstalledApp($0, of: browser) })).sorted()
    }

    /// The app whose focused window is the page's focused window: the browser's installed web app in front, when
    /// one is, else the browser itself.
    public static func focusedApp(of browser: String, installedApps: [String], frontmost: String?) -> String {
        guard let frontmost, installedApps.contains(frontmost) else { return browser }
        return frontmost
    }

    // MARK: Snapshots

    /// Two process lists say the same, whatever their order: the poll then has nothing new to send.
    public static func sameProcesses(_ previous: [AudioProcessInfo]?, _ current: [AudioProcessInfo]) -> Bool {
        guard let previous, previous.count == current.count else { return false }
        return Set(previous) == Set(current)
    }

    /// A process started using the mic or the output since the last snapshot: every offer begins with such a run,
    /// so the coordinator reads the permissions again first (SPEC 14.3).
    public static func audioStarted(previous: AudioProcessSnapshot?, current: AudioProcessSnapshot) -> Bool {
        let before = runs(previous?.processes ?? [])
        return !runs(current.processes).isSubset(of: before)
    }

    /// The processes running input, for the offer's log line.
    public static func micHolders(_ snapshot: AudioProcessSnapshot?) -> Int {
        (snapshot?.processes ?? []).filter(\.isRunningInput).count
    }

    // MARK: Log

    /// The offer's line in the detection log (SPEC 14.18): the offered app's bundle ID, whether its mic is off and
    /// how many processes hold the mic. Never a process name, a path or another app's bundle ID.
    public static func offerLog(_ app: CallApp, micOff: Bool, snapshot: AudioProcessSnapshot?) -> String {
        "offer: \(app.bundleID), mic off \(micOff), mic holders \(micHolders(snapshot))"
    }

    // MARK: Private symbols

    /// A private function's address, looked up at run time in every loaded image (`RTLD_DEFAULT`), so a macOS that
    /// drops it leaves the feature without it instead of keeping Yapnip from launching. Nil when it is missing.
    public static func symbol(_ name: String) -> UnsafeMutableRawPointer? {
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), name)
    }

    /// Each process's running input and output as separate runs.
    private static func runs(_ processes: [AudioProcessInfo]) -> Set<Run> {
        var runs = Set<Run>()
        for process in processes {
            if process.isRunningInput { runs.insert(Run(pid: process.pid, input: true)) }
            if process.isRunningOutput { runs.insert(Run(pid: process.pid, input: false)) }
        }
        return runs
    }

    private struct Run: Hashable {
        var pid: Int32
        var input: Bool
    }
}

/// The meeting windows an app showed, by window number (SPEC 14.2), as `CallProbe` remembers them: every number a
/// reading listed in one process during one meeting (or between two meetings), kept while the window server still
/// has it. A meeting window that Accessibility no longer lists (on another Space, full screen, or hidden while the
/// user shares their screen) reads as present while one of them is alive, so the main window that gave way to
/// Zoom's floating video window still counts after that floating window is gone. With nothing remembered, a reading
/// needs no window list at all.
public struct MeetingWindowNumbers: Sendable, Equatable {
    public private(set) var numbers: Set<UInt32>
    /// The app's process the numbers belong to.
    public let pid: Int32
    /// The meeting they were seen in; nil for the time between meetings.
    public let meeting: MeetingID?

    /// Past this many remembered numbers, a reading prunes the closed windows' numbers (`prune(alive:)`).
    public static let pruneAbove = 16

    public init(_ numbers: Set<UInt32> = [], pid: Int32 = 0, meeting: MeetingID? = nil) {
        self.numbers = numbers
        self.pid = pid
        self.meeting = meeting
    }

    /// What a reading of the process `pid` during `meeting` (nil between meetings) goes on with: `previous` when it
    /// belongs to the same process and the same meeting, else nothing. A relaunched app has new windows, and a window
    /// an app keeps hidden after one meeting never reads as present between meetings or in the next one.
    public static func continuing(_ previous: MeetingWindowNumbers?, pid: Int32, meeting: MeetingID?)
        -> MeetingWindowNumbers {
        guard let previous, previous.pid == pid, previous.meeting == meeting else {
            return MeetingWindowNumbers(pid: pid, meeting: meeting)
        }
        return previous
    }

    public var isEmpty: Bool { numbers.isEmpty }

    /// A reading that finds no meeting window reads the window server's list only while a number is remembered.
    public var needsWindowList: Bool { !numbers.isEmpty }

    /// A reading listed these meeting windows: they join the ones remembered. True when so many are remembered that
    /// the closed ones should go, through `prune(alive:)`.
    public mutating func saw(_ listed: Set<UInt32>) -> Bool {
        numbers.formUnion(listed.subtracting([0]))
        return numbers.count > Self.pruneAbove
    }

    /// Forgets the windows the window server no longer has.
    public mutating func prune(alive: Set<UInt32>) {
        numbers.formIntersection(alive)
    }

    /// A reading that found no meeting window among `listed`, the numbers of every window Accessibility lists for
    /// the app: present while a remembered meeting window is still alive but not listed. Closed windows are
    /// forgotten.
    public mutating func present(listed: Set<UInt32>, alive: Set<UInt32>) -> Bool {
        prune(alive: alive)
        return !numbers.subtracting(listed).isEmpty
    }
}
