import Foundation
import Testing
@testable import UtterCore

// Which app owns a process's audio, which apps are call apps, and what a page says about a call (SPEC 14.2).
// Processes and pages are made up; nothing reads the HAL or Accessibility.

private let safari = "com.apple.Safari"
private let meetWebApp = "com.apple.Safari.WebApp.5C2B1A0E-0000-4000-8000-000000000001"
private let teamsWebApp = "com.apple.Safari.WebApp.5C2B1A0E-0000-4000-8000-000000000002"

/// Above the highest PID macOS gives, so no test process can be the test runner itself.
private func process(_ bundleID: String?, enclosing: String? = nil, name: String? = nil, pid: Int32 = 104_242) -> AudioProcessInfo {
    AudioProcessInfo(pid: pid, bundleID: bundleID, enclosingAppBundleID: enclosing, processName: name,
                     isRunningInput: true, isRunningOutput: false)
}

private func page(url: String? = nil, focused: String? = nil, others: [String] = []) -> BrowserPageInfo {
    BrowserPageInfo(bundleID: "com.google.Chrome", url: url, focusedTitle: focused, otherTitles: others,
                    readAt: Date(timeIntervalSinceReferenceDate: 0))
}

@Suite struct MeetingAppCatalogTests {
    // MARK: Owners

    @Test func uttersOwnProcessHasNoOwner() {
        let running = ["us.zoom.xos": "zoom.us"]
        #expect(MeetingAppCatalog.owners(of: process(AppIdentity.bundleID), running: running).isEmpty)
        #expect(MeetingAppCatalog.owners(of: process("us.zoom.xos", pid: ProcessInfo.processInfo.processIdentifier),
                                         running: running).isEmpty)
        #expect(MeetingAppCatalog.owners(of: process("com.apple.WebKit.GPU", enclosing: AppIdentity.bundleID),
                                         running: running).isEmpty)
    }

    @Test(arguments: [
        "com.apple.assistantd", "com.apple.Siri", "com.apple.SiriNCService", "com.apple.CoreSpeech",
        "com.apple.SpeechRecognitionCore.speechrecognitiond", "com.apple.cmio.ContinuityCaptureAgent",
        "com.apple.voicememod", "com.apple.VoiceMemos",
    ])
    func dictationSiriAndVoiceMemosAreIgnored(_ id: String) {
        #expect(MeetingAppCatalog.owners(of: process(id), running: [safari: "Safari"]).isEmpty)
    }

    @Test func avconferencedIsFaceTimeWhileItRunsElsePhone() {
        let daemon = process("com.apple.avconferenced", name: "avconferenced")
        let byName = process(nil, name: "avconferenced")
        let both = ["com.apple.FaceTime": "FaceTime", "com.apple.mobilephone": "Phone"]
        #expect(MeetingAppCatalog.owners(of: daemon, running: both) == ["com.apple.FaceTime"])
        #expect(MeetingAppCatalog.owners(of: byName, running: both) == ["com.apple.FaceTime"])
        #expect(MeetingAppCatalog.owners(of: daemon, running: ["com.apple.mobilephone": "Phone"]) == ["com.apple.mobilephone"])
        #expect(MeetingAppCatalog.owners(of: daemon, running: [:]) == ["com.apple.FaceTime"])
    }

    @Test func iPhoneCallsThroughTheMacArePhone() {
        #expect(MeetingAppCatalog.owners(of: process("com.apple.TelephonyUtilities"), running: [:]) == ["com.apple.mobilephone"])
        #expect(MeetingAppCatalog.owners(of: process(nil, name: "callservicesd"), running: [:]) == ["com.apple.mobilephone"])
    }

    @Test func theCallDaemons() {
        #expect(MeetingAppCatalog.isConferenceDaemon(process("com.apple.avconferenced")))
        #expect(MeetingAppCatalog.isConferenceDaemon(process(nil, name: "avconferenced")))
        #expect(!MeetingAppCatalog.isConferenceDaemon(process("com.apple.TelephonyUtilities")))
        #expect(MeetingAppCatalog.isCallServices(process("com.apple.TelephonyUtilities")))
        #expect(MeetingAppCatalog.isCallServices(process(nil, name: "callservicesd")))
        #expect(!MeetingAppCatalog.isCallServices(process("com.apple.avconferenced")))
        #expect(MeetingAppCatalog.usesConferenceDaemon("com.apple.FaceTime"))
        #expect(MeetingAppCatalog.usesConferenceDaemon("com.apple.mobilephone"))
        #expect(!MeetingAppCatalog.usesConferenceDaemon("us.zoom.xos"))
    }

    @Test func anAppInstalledFromAChromiumBrowserIsThatBrowser() {
        let meet = "kjgfgldnnfoeklkmfkjfagphfepbbdan"
        #expect(MeetingAppCatalog.browser(forInstalledApp: "com.google.Chrome.app.\(meet)") == "com.google.Chrome")
        #expect(MeetingAppCatalog.browser(forInstalledApp: "com.google.Chrome.app.Profile-1-\(meet)") == "com.google.Chrome")
        #expect(MeetingAppCatalog.browser(forInstalledApp: "com.google.Chrome.beta.app.\(meet)") == "com.google.Chrome.beta")
        #expect(MeetingAppCatalog.browser(forInstalledApp: "com.microsoft.edgemac.app.\(meet)") == "com.microsoft.edgemac")
        #expect(MeetingAppCatalog.browser(forInstalledApp: "com.brave.Browser.app.\(meet)") == "com.brave.Browser")
        #expect(MeetingAppCatalog.browser(forInstalledApp: "com.vivaldi.Vivaldi.app.\(meet)") == "com.vivaldi.Vivaldi")
        for id in ["com.google.Chrome", "com.google.Chrome.app.", "com.google.Chrome.helper", "org.mozilla.firefox.app.\(meet)",
                   meetWebApp, "com.example.app.\(meet)", "us.zoom.xos"] {
            #expect(MeetingAppCatalog.browser(forInstalledApp: id) == nil, "\(id)")
        }
        // Anything the installed app plays itself is the browser's too.
        #expect(MeetingAppCatalog.owners(of: process("com.google.Chrome.app.\(meet)"), running: [:]) == ["com.google.Chrome"])
        #expect(MeetingAppCatalog.owners(of: process("app_mode_loader", enclosing: "com.google.Chrome.app.\(meet)"), running: [:])
            == ["com.google.Chrome"])
    }

    @Test func webKitWithAKnownHostIsThatApp() {
        let running = [safari: "Safari", meetWebApp: "Google Meet"]
        #expect(MeetingAppCatalog.owners(of: process("com.apple.WebKit.GPU", enclosing: safari), running: running) == [safari])
        #expect(MeetingAppCatalog.owners(of: process("com.apple.WebKit.WebContent", enclosing: meetWebApp), running: running)
            == [meetWebApp])
        // A web view in a launcher is that app's, and the launcher is no call app.
        let launcher = MeetingAppCatalog.owners(of: process("com.apple.WebKit.GPU", enclosing: "com.example.launcher"),
                                                running: running)
        #expect(launcher == ["com.example.launcher"])
        #expect(!MeetingAppCatalog.isCallApp("com.example.launcher") && !MeetingAppCatalog.isBrowser("com.example.launcher"))
    }

    @Test func webKitWithAnUnknownHostIsSafariAndEveryWebAppThatRuns() {
        let gpu = process("com.apple.WebKit.GPU")
        let all = [teamsWebApp: "Microsoft Teams", safari: "Safari", meetWebApp: "Google Meet", "com.google.Chrome": "Google Chrome"]
        #expect(MeetingAppCatalog.owners(of: gpu, running: all) == [safari, meetWebApp, teamsWebApp])
        #expect(MeetingAppCatalog.owners(of: process("com.apple.WebKit.WebContent"), running: [meetWebApp: "Google Meet"])
            == [meetWebApp])
        #expect(MeetingAppCatalog.owners(of: gpu, running: ["com.google.Chrome": "Google Chrome"]).isEmpty)
    }

    @Test(arguments: ["us.zoom.CptHost", "us.zoom.ZoomAutoUpdater", "us.zoom.xos"])
    func zoomHelpersAreZoom(_ id: String) {
        #expect(MeetingAppCatalog.owners(of: process(id), running: [:]) == ["us.zoom.xos"])
    }

    @Test func firefoxContentProcessesAreFirefoxOrTheBuildThatHostsThem() {
        #expect(MeetingAppCatalog.owners(of: process("org.mozilla.plugincontainer"), running: [:]) == ["org.mozilla.firefox"])
        #expect(MeetingAppCatalog.owners(of: process("org.mozilla.plugincontainer", enclosing: "org.mozilla.nightly"),
                                         running: [:]) == ["org.mozilla.nightly"])
    }

    @Test func helpersGoToTheirEnclosingApp() {
        let chrome = process("com.google.Chrome.helper", enclosing: "com.google.Chrome", name: "Google Chrome Helper")
        #expect(MeetingAppCatalog.owners(of: chrome, running: [:]) == ["com.google.Chrome"])
        let arc = process("company.thebrowser.browser.helper", enclosing: "company.thebrowser.Browser")
        #expect(MeetingAppCatalog.owners(of: arc, running: [:]) == ["company.thebrowser.Browser"])
        let slack = process("com.tinyspeck.slackmacgap.helper", enclosing: "com.tinyspeck.slackmacgap")
        #expect(MeetingAppCatalog.owners(of: slack, running: [:]) == ["com.tinyspeck.slackmacgap"])
    }

    @Test func helpersWithNoEnclosingAppGoToTheNameBeforeHelper() {
        #expect(MeetingAppCatalog.owners(of: process("com.microsoft.teams2.helper"), running: [:]) == ["com.microsoft.teams2"])
        #expect(MeetingAppCatalog.owners(of: process("com.hnc.Discord.helper.Renderer"), running: [:]) == ["com.hnc.Discord"])
        #expect(MeetingAppCatalog.owners(of: process("com.google.Chrome.Helper"), running: [:]) == ["com.google.Chrome"])
    }

    @Test func aProcessWithNoBundleIDAndAnUnknownNameIsIgnored() {
        #expect(MeetingAppCatalog.owners(of: process(nil, name: "coreaudiod"), running: [:]).isEmpty)
        #expect(MeetingAppCatalog.owners(of: process(nil), running: [:]).isEmpty)
        #expect(MeetingAppCatalog.owners(of: process("", name: "mystery"), running: [:]).isEmpty)
    }

    @Test func anythingElseIsItself() {
        #expect(MeetingAppCatalog.owners(of: process("com.hnc.Discord"), running: [:]) == ["com.hnc.Discord"])
        #expect(MeetingAppCatalog.owners(of: process("com.hnc.Discord", enclosing: "com.hnc.Discord"), running: [:])
            == ["com.hnc.Discord"])
        #expect(MeetingAppCatalog.owners(of: process("com.example.recorder"), running: [:]) == ["com.example.recorder"])
    }

    // MARK: Process paths

    @Test func theOutermostAppInAProcessPath() {
        let helper = "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/"
            + "131.0.0.0/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)"
        #expect(MeetingAppCatalog.outermostApp(inPath: helper) == "/Applications/Google Chrome.app")
        #expect(MeetingAppCatalog.outermostApp(inPath: "/Applications/zoom.us.app/Contents/MacOS/zoom.us")
            == "/Applications/zoom.us.app")
        #expect(MeetingAppCatalog.outermostApp(inPath: "/Users/ana/Applications/Google Meet.app/Contents/MacOS/Google Meet")
            == "/Users/ana/Applications/Google Meet.app")
        #expect(MeetingAppCatalog.outermostApp(inPath: "/Applications/Example.app") == "/Applications/Example.app")
        // Outside any app: WebKit's services (their host comes from the responsible process) and the call daemons.
        let webKit = "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.GPU.xpc/"
            + "Contents/MacOS/com.apple.WebKit.GPU"
        #expect(MeetingAppCatalog.outermostApp(inPath: webKit) == nil)
        #expect(MeetingAppCatalog.outermostApp(inPath: "/usr/libexec/avconferenced") == nil)
        #expect(MeetingAppCatalog.outermostApp(inPath: "/Applications/Notes.application/run") == nil)
        #expect(MeetingAppCatalog.outermostApp(inPath: "") == nil)
    }

    // MARK: Kinds and names

    @Test func theKindsOfApp() {
        let callApps = ["us.zoom.xos", "com.microsoft.teams2", "com.microsoft.teams", "com.apple.FaceTime",
                        "com.apple.mobilephone", "com.cisco.webexmeetingsapp", "com.webex.meetingmanager",
                        "Cisco-Systems.Spark", "com.hnc.Discord", "app.tuple.app", "com.tinyspeck.slackmacgap",
                        "net.whatsapp.WhatsApp", "org.whispersystems.signal-desktop", "ru.keepcoder.Telegram",
                        "org.telegram.desktop", "com.tdesktop.Telegram"]
        let browsers = ["com.google.Chrome", "com.google.Chrome.beta", "company.thebrowser.Browser", "company.thebrowser.dia",
                        safari, "com.apple.SafariTechnologyPreview", "com.microsoft.edgemac", "com.brave.Browser",
                        "org.mozilla.firefox", "com.vivaldi.Vivaldi", "com.operasoftware.Opera", meetWebApp]
        for id in callApps {
            #expect(MeetingAppCatalog.isCallApp(id) && !MeetingAppCatalog.isBrowser(id), "\(id)")
            #expect(MeetingAppCatalog.needsOutput(id), "\(id)")
            #expect(MeetingAppCatalog.hasCallWindow(id) == (id == "us.zoom.xos"), "\(id)")
        }
        for id in browsers {
            #expect(MeetingAppCatalog.isBrowser(id) && !MeetingAppCatalog.isCallApp(id), "\(id)")
            #expect(!MeetingAppCatalog.needsOutput(id) && !MeetingAppCatalog.hasCallWindow(id), "\(id)")
        }
        for id in ["com.apple.finder", "com.apple.VoiceMemos", "com.apple.Safari.WebApp", "us.zoom.CptHost"] {
            #expect(!MeetingAppCatalog.isCallApp(id) && !MeetingAppCatalog.isBrowser(id), "\(id)")
        }
    }

    @Test func names() {
        let running = ["us.zoom.xos": "zoom.us", meetWebApp: "Google Meet", "com.hnc.Discord": "  Discord ",
                       "com.apple.mobilephone": ""]
        #expect(MeetingAppCatalog.name(for: "us.zoom.xos", running: running) == "Zoom")
        #expect(MeetingAppCatalog.name(for: "us.zoom.xos", running: [:]) == "Zoom")
        #expect(MeetingAppCatalog.name(for: meetWebApp, running: running) == "Google Meet")
        #expect(MeetingAppCatalog.name(for: "com.hnc.Discord", running: running) == "Discord")
        // Phone closed during an iPhone call, or no name to read: the known name.
        #expect(MeetingAppCatalog.name(for: "com.apple.mobilephone", running: running) == "Phone")
        #expect(MeetingAppCatalog.name(for: "com.microsoft.teams2", running: [:]) == "Microsoft Teams")
        #expect(MeetingAppCatalog.name(for: "com.webex.meetingmanager", running: ["com.webex.meetingmanager": "Meeting Center"])
            == "Webex")
        #expect(MeetingAppCatalog.name(for: "com.example.Recorder", running: [:]) == "Recorder")
    }

    // MARK: Call signs

    @Test(arguments: [
        "https://meet.google.com/abc-defg-hij", "https://meet.google.com/abc-defg-hij?authuser=0",
        "https://meet.google.com/ABC-defg-hij/", "https://us02web.zoom.us/wc/81234567890/join",
        "https://zoom.us/wc/81234567890/start", "https://app.zoom.us/wc", "https://zoom.us/wc/join/81234567890",
        "https://app.slack.com/huddle/T0001/C0002",
        "https://meet.jit.si/GardenPlanning", "https://facetime.apple.com/join#v=1&p=abc",
        "https://teams.microsoft.com/l/meetup-join/19%3ameeting_x%40thread.v2/0", "https://teams.live.com/meet/9312345?p=x",
        "https://teams.cloud.microsoft/meet/123456", "https://teams.microsoft.com/v2/#/meetup-join/19:meeting_x",
    ])
    func strongURLs(_ url: String) {
        #expect(MeetingAppCatalog.focusedStrongSign(page(url: url)))
        #expect(MeetingAppCatalog.callSign(page(url: url)))
    }

    @Test(arguments: [
        "https://teams.microsoft.com/v2/", "https://teams.live.com/v2/#/conversations", "https://discord.com/channels/1/2",
        "https://ptb.discord.com/channels/1/2", "https://whereby.com/ana-room", "https://team.whereby.com/ana-room",
        "https://company.webex.com/meet/ana",
    ])
    func weakURLs(_ url: String) {
        #expect(!MeetingAppCatalog.focusedStrongSign(page(url: url)))
        #expect(MeetingAppCatalog.callSign(page(url: url)))
    }

    @Test(arguments: [
        "https://meet.google.com/", "https://meet.google.com/landing", "https://meet.google.com/abc-defg",
        "https://zoom.us/j/81234567890", "https://notzoom.us/wc/1", "https://app.slack.com/client/T0001/C0002",
        "https://meet.jit.si/", "https://facetime.apple.com/", "https://discord.com/app",
        "https://meet.google.com.example.com/abc-defg-hij", "https://docs.google.com/document/d/1/edit", "not a url", "",
        // Zoom's web client outside a meeting: the page after leaving one, and its own home page.
        "https://app.zoom.us/wc/leave", "https://us02web.zoom.us/wc/81234567890/leave", "https://app.zoom.us/wc/home",
    ])
    func urlsWithNoSign(_ url: String) {
        #expect(!MeetingAppCatalog.callSign(page(url: url)))
    }

    @Test(arguments: ["Meet \u{2013} abc-defg-hij", "Meet - Weekly sync", "Zoom Meeting", " Zoom Webinar "])
    func strongTitlesCountAnywhere(_ title: String) {
        #expect(MeetingAppCatalog.focusedStrongSign(page(focused: title)))
        #expect(MeetingAppCatalog.callSign(page(focused: "Garden plan - Google Docs", others: ["Inbox (3)", title])))
        #expect(!MeetingAppCatalog.focusedStrongSign(page(focused: "Garden plan - Google Docs", others: [title])))
    }

    @Test(arguments: ["Chat | Microsoft Teams", "Huddle with Ana", "Weekly sync - Webex", "Whereby - Ana's room",
                      "Zoom Meeting notes - Google Docs"])
    func weakTitlesCountOnlyInTheFocusedWindow(_ title: String) {
        #expect(MeetingAppCatalog.callSign(page(focused: title)))
        #expect(!MeetingAppCatalog.focusedStrongSign(page(focused: title)))
        #expect(!MeetingAppCatalog.callSign(page(focused: "Garden plan - Google Docs", others: [title])))
    }

    @Test(arguments: ["Meeting notes", "Meetup ideas", "Meet the team - Blog", "zoom meeting", "Ben's huddle board"])
    func titlesWithNoSign(_ title: String) {
        #expect(!MeetingAppCatalog.callSign(page(focused: title, others: [title])))
    }

    @Test func aBackgroundWindowURLCanIdentifyCallAudioButNotAMicOffCall() {
        let reading = BrowserPageInfo(bundleID: "com.google.Chrome", url: nil, focusedTitle: "Inbox",
                                      otherURLs: ["https://meet.google.com/abc-defg-hij"], readAt: Date())
        #expect(MeetingAppCatalog.callSign(reading))
        #expect(!MeetingAppCatalog.focusedStrongSign(reading))
        #expect(MeetingAppCatalog.meetingKey(reading) == nil)
    }

    @Test func theMeetingAPageShows() {
        let meet = MeetingAppCatalog.meetingKey(page(url: "https://meet.google.com/abc-defg-hij?authuser=0"))
        #expect(meet != nil)
        #expect(MeetingAppCatalog.meetingKey(page(url: "https://meet.google.com/ABC-defg-hij/")) == meet)
        #expect(MeetingAppCatalog.meetingKey(page(focused: "Meet - abc-defg-hij")) == meet)
        #expect(MeetingAppCatalog.meetingKey(page(url: "https://meet.google.com/xyz-abcd-efg")) != meet)
        let zoom = MeetingAppCatalog.meetingKey(page(url: "https://us02web.zoom.us/wc/81234567890/join"))
        #expect(zoom != nil && zoom == MeetingAppCatalog.meetingKey(page(url: "https://zoom.us/wc/join/81234567890")))
        #expect(MeetingAppCatalog.meetingKey(page(url: "https://zoom.us/wc/81234567891/join")) != zoom)
        let huddle = MeetingAppCatalog.meetingKey(page(url: "https://app.slack.com/huddle/T0001/C0002"))
        #expect(huddle != nil && huddle != MeetingAppCatalog.meetingKey(page(url: "https://app.slack.com/huddle/T0001/C0003")))
        // No meeting named: no strong sign, Zoom's own page, a Zoom title, a Meet tab behind the focused window.
        #expect(MeetingAppCatalog.meetingKey(page(url: "https://docs.google.com/document/d/1/edit", focused: "Garden plan")) == nil)
        #expect(MeetingAppCatalog.meetingKey(page(url: "https://app.zoom.us/wc")) == nil)
        #expect(MeetingAppCatalog.meetingKey(page(focused: "Zoom Meeting")) == nil)
        #expect(MeetingAppCatalog.meetingKey(page(focused: "Inbox (3)", others: ["Meet - abc-defg-hij"])) == nil)
    }

    // MARK: Zoom's meeting window

    @Test func zoomsMeetingWindows() {
        let zoom = "us.zoom.xos"
        #expect(MeetingAppCatalog.isMeetingWindow(of: zoom, identifier: "zm.meeting.window", title: "Ana's room"))
        #expect(MeetingAppCatalog.isMeetingWindow(of: zoom, identifier: nil, title: "Zoom Meeting"))
        #expect(MeetingAppCatalog.isMeetingWindow(of: zoom, identifier: nil, title: "Zoom Webinar 40-Minutes"))
        #expect(MeetingAppCatalog.isMeetingWindow(of: zoom, identifier: nil, title: "zoom floating video window"))
        #expect(!MeetingAppCatalog.isMeetingWindow(of: zoom, identifier: "zm.home", title: "Zoom Workplace"))
        #expect(!MeetingAppCatalog.isMeetingWindow(of: zoom, identifier: nil, title: nil))
        #expect(!MeetingAppCatalog.isMeetingWindow(of: "com.microsoft.teams2", identifier: "zm.meeting", title: "Zoom Meeting"))
    }

    @Test(arguments: [
        "Ana Ruiz, Computer audio unmuted, Video off", "Ben, Computer audio muted", "Ana, Video on, Active speaker",
        "Ana, Computer audio unmuted, Pinned, Screen sharing", "Ana, Bei Computeraudio Stummschaltung aktiviert",
        "Ana, Son de l'ordinateur rétabli", "Ana\u{3001}\u{7535}\u{8111}\u{97F3}\u{9891}\u{9759}\u{97F3}",
        "Ana\u{FF0C}\u{7535}\u{8111}\u{97F3}\u{9891}\u{5F00}\u{542F}", "Ana, Ruiz, COMPUTER AUDIO MUTED",
    ])
    func zoomVideoTiles(_ description: String) {
        #expect(MeetingAppCatalog.isVideoTile(description))
    }

    @Test(arguments: ["Ana, Video off", "Computer audio muted", "Participants list", "Chat", "", ", Computer audio muted",
                      "Computer audio muted, Ana"])
    func notZoomVideoTiles(_ description: String) {
        #expect(!MeetingAppCatalog.isVideoTile(description))
    }

    @Test func anEmptyReadingHasNoSign() {
        #expect(!MeetingAppCatalog.callSign(page()))
        #expect(!MeetingAppCatalog.focusedStrongSign(page()))
    }
}
