// Telling a meeting window on another Space or full screen from one that closed, by its window number
// (`_AXUIElementGetWindow`) and the window server's list, and finding Zoom's video tiles as described tab groups
// within 14 levels, follow Yogurt (github.com/FrigadeHQ/yogurt, app/native/yogurt-mac/main.swift `windowNumber`,
// `callWindowOutOfSight`, `axCopy`, commit e48167c, MIT, Copyright (c) 2026 Frigade). Its meeting window match and
// tile words live in `MeetingAppCatalog`, credited there.
import AppKit
import ApplicationServices
import UtterCore

/// Accessibility reads for call detection (SPEC 14.2): what a browser shows (the focused window's URL and title,
/// every other window's title and every tab's title, the windows of its installed web apps included) and whether
/// Zoom's meeting window is there with people in it. Each read has a 250 ms messaging timeout; without permission,
/// or once an app stops answering, a read is nil, which the detector takes as no evidence. AX elements and
/// remembered window numbers never leave the actor. Nothing read here is stored, logged or sent: a reading goes to
/// `CallDetector`, which keeps only whether it showed a call.
actor CallProbe {
    /// Each app's meeting window numbers in its current process and the current meeting: every one seen, while the
    /// window server has it.
    private var meetingWindows: [String: MeetingWindowNumbers] = [:]

    /// How deep the web area that carries the URL may sit under a window.
    private static let webAreaDepth = 12
    /// How deep a window's tab strip may sit.
    private static let tabGroupDepth = 6
    /// How deep Zoom's video tiles may sit in its meeting window.
    private static let tileDepth = 14
    /// Elements one search may visit, so a huge page costs a bounded number of messages.
    private static let searchBudget = 600
    /// Elements the tile search may visit across Zoom's meeting windows, as Yogurt measured for Zoom's tree.
    private static let tileBudget = 1_500

    init() {}

    /// A browser's or Safari web app's page; nil when it is not running, without Accessibility permission, or
    /// when it did not answer in time. Meet or Teams installed from Chrome or Edge runs as its own app,
    /// "<browser>.app.<id>", which hosts its windows: their titles count as the browser's, and the one in front is the
    /// focused window, URL included. Their windows have no tab strip to search.
    func page(of bundleID: String) -> BrowserPageInfo? {
        let readAt = Date()
        guard AXIsProcessTrusted(), let pid = Self.pid(of: bundleID) else { return nil }
        let workspace = NSWorkspace.shared
        let running = workspace.runningApplications.compactMap(\.bundleIdentifier)
        let installed = MeetingAppDetection.installedApps(of: bundleID, running: running)
        let focusedApp = MeetingAppDetection.focusedApp(of: bundleID, installedApps: installed,
                                                        frontmost: workspace.frontmostApplication?.bundleIdentifier)
        var page = PageReading()
        let ax = AXReader()
        Self.read(pid, focused: true, tabs: true, ax, into: &page)
        guard !ax.unresponsive else { return nil }
        let browserURL = focusedApp == bundleID ? nil : page.url
        if focusedApp != bundleID {
            if let title = page.focusedTitle { page.otherTitles.append(title) }
            page.url = nil
            page.focusedTitle = nil
        }
        // An installed web app that does not answer only leaves its own windows out.
        for app in installed {
            guard let appPID = Self.pid(of: app) else { continue }
            Self.read(appPID, focused: focusedApp == app, tabs: false, AXReader(), into: &page)
        }
        return BrowserPageInfo(bundleID: bundleID, url: page.url, focusedTitle: page.focusedTitle,
                               otherTitles: page.otherTitles, otherURLs: browserURL.map { [$0] } ?? [],
                               readAt: readAt)
    }

    /// Whether the app's meeting window is there (minimised, on another Space, full screen or hidden during a
    /// screen share counts) and, when `people` asks for it, whether it shows at least one video tile; the tile
    /// search is the costly part, so the detector asks only while the answer can change something. `meeting` is the
    /// live meeting, nil between meetings: the windows remembered belong to it. Nil for an app without a known
    /// meeting window, without permission, or when the app did not answer in time.
    func meetingWindow(of bundleID: String, people wantsPeople: Bool = true,
                       meeting live: MeetingID? = nil) -> (present: Bool, people: Bool)? {
        guard MeetingAppCatalog.hasCallWindow(bundleID), AXIsProcessTrusted(), let pid = Self.pid(of: bundleID) else {
            return nil
        }
        let ax = AXReader()
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, AXReader.messagingTimeout)
        let windows = Self.children(of: app, Self.windowsAttribute, ax)
        let meeting = windows.filter {
            MeetingAppCatalog.isMeetingWindow(of: bundleID, identifier: ax.string($0, Self.identifierAttribute),
                                              title: ax.string($0, AXName.title))
        }
        guard !ax.unresponsive else { return nil }
        // A relaunched app, or another meeting, starts with nothing remembered.
        var remembered = MeetingWindowNumbers.continuing(meetingWindows[bundleID], pid: pid, meeting: live)
        defer { meetingWindows[bundleID] = remembered.isEmpty ? nil : remembered }
        if !meeting.isEmpty {
            if remembered.saw(Set(meeting.compactMap(Self.windowNumber))) {
                remembered.prune(alive: Self.windowNumbers(of: pid))
            }
            guard wantsPeople else { return (true, false) }
            var budget = Self.tileBudget
            let people = meeting.contains { window in
                Self.first(under: window, depth: Self.tileDepth, budget: &budget, ax) { element in
                    ax.string(element, AXName.role) == Self.tabGroupRole
                        && ax.string(element, Self.descriptionAttribute).map(MeetingAppCatalog.isVideoTile) == true
                } != nil
            }
            guard !ax.unresponsive else { return nil }
            return (true, people)
        }
        // Accessibility lists only the current Space's windows, and not the main window Zoom hides while the user
        // shares their screen: a remembered meeting window the window server still has counts as present. Its tiles
        // cannot be read from here. With nothing remembered, the window server's list is not read.
        guard remembered.needsWindowList else { return (false, false) }
        let listed = Set(windows.compactMap(Self.windowNumber))
        return (remembered.present(listed: listed, alive: Self.windowNumbers(of: pid)), false)
    }

    // MARK: Helpers

    /// What a page reading gathered across the browser and its installed web apps.
    private struct PageReading {
        var url: String?
        var focusedTitle: String?
        var otherTitles: [String] = []
    }

    private static let mainWindowAttribute = "AXMainWindow"
    private static let windowsAttribute = "AXWindows"
    private static let childrenAttribute = "AXChildren"
    private static let identifierAttribute = "AXIdentifier"
    private static let descriptionAttribute = "AXDescription"
    private static let tabGroupRole = "AXTabGroup"
    private static let radioButtonRole = "AXRadioButton"

    /// One app's windows: with `focused`, its focused window's URL (searched to depth 12) and title; every other
    /// window's title; with `tabs`, every tab's title in each window's tab strip.
    private static func read(_ pid: pid_t, focused isFocusedApp: Bool, tabs: Bool, _ ax: AXReader,
                             into page: inout PageReading) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, AXReader.messagingTimeout)
        let focused = isFocusedApp
            ? (ax.element(app, AXName.focusedWindow) ?? ax.element(app, mainWindowAttribute)) : nil
        if let focused {
            page.focusedTitle = ax.string(focused, AXName.title)
            var budget = searchBudget
            if let area = first(under: focused, role: AXName.webArea, depth: webAreaDepth, budget: &budget, ax) {
                page.url = ax.url(area, AXName.url)?.absoluteString
            }
        }
        for window in children(of: app, windowsAttribute, ax) {
            let isFocused = focused.map { CFEqual($0, window) } ?? false
            if !isFocused, let title = ax.string(window, AXName.title), !title.isEmpty {
                page.otherTitles.append(title)
            }
            guard tabs else { continue }
            // The browser's own tab strip sits above the page, so the first tab group found is the strip.
            var budget = searchBudget
            guard let strip = first(under: window, role: tabGroupRole, depth: tabGroupDepth, budget: &budget, ax) else {
                continue
            }
            for tab in children(of: strip, childrenAttribute, ax) where ax.string(tab, AXName.role) == radioButtonRole {
                if let title = ax.string(tab, AXName.title) ?? ax.string(tab, descriptionAttribute), !title.isEmpty {
                    page.otherTitles.append(title)
                }
            }
        }
    }

    /// The app's process; the first one when several run.
    private static func pid(of bundleID: String) -> pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first { !$0.isTerminated }?.processIdentifier
    }

    private static func children(of element: AXUIElement, _ attribute: String, _ ax: AXReader) -> [AXUIElement] {
        guard let value = ax.raw(element, attribute), CFGetTypeID(value) == CFArrayGetTypeID() else { return [] }
        return (value as? [AXUIElement]) ?? []
    }

    private static func first(under root: AXUIElement, role: String, depth: Int, budget: inout Int,
                              _ ax: AXReader) -> AXUIElement? {
        first(under: root, depth: depth, budget: &budget, ax) { ax.string($0, AXName.role) == role }
    }

    /// Breadth first, at most `depth` levels below `root` and `budget` elements in all.
    private static func first(under root: AXUIElement, depth: Int, budget: inout Int, _ ax: AXReader,
                              where matches: (AXUIElement) -> Bool) -> AXUIElement? {
        var level = [root]
        for _ in 0..<depth {
            var next: [AXUIElement] = []
            for element in level {
                for child in children(of: element, Self.childrenAttribute, ax) {
                    guard budget > 0, !ax.unresponsive else { return nil }
                    budget -= 1
                    if matches(child) { return child }
                    next.append(child)
                }
            }
            guard !next.isEmpty else { return nil }
            level = next
        }
        return nil
    }

    private typealias WindowNumberFunction = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError

    /// `_AXUIElementGetWindow` is private: looked up once, and skipped when it is missing, so a macOS without it
    /// leaves meeting windows without numbers (one on another Space then reads as gone) instead of keeping Yapnip
    /// from launching.
    private static let windowNumberFunction: WindowNumberFunction? = MeetingAppDetection.symbol("_AXUIElementGetWindow")
        .map { unsafeBitCast($0, to: WindowNumberFunction.self) }

    /// The window server's number for an Accessibility window; private, but stable for years.
    private static func windowNumber(_ window: AXUIElement) -> CGWindowID? {
        guard let function = windowNumberFunction else { return nil }
        var number: CGWindowID = 0
        return function(window, &number) == .success && number != 0 ? number : nil
    }

    /// Every window number the process owns, on any Space. Numbers and owners only: no titles, so no prompt.
    private static func windowNumbers(of pid: pid_t) -> Set<CGWindowID> {
        let list = (CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]]) ?? []
        return Set(list.compactMap { info -> CGWindowID? in
            guard (info[kCGWindowOwnerPID as String] as? Int) == Int(pid),
                  let number = info[kCGWindowNumber as String] as? Int else { return nil }
            return CGWindowID(number)
        })
    }
}
