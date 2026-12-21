// Zoom's meeting window match and its video tile words, in Zoom's languages, and the outermost .app in a process's
// path follow Yogurt (github.com/FrigadeHQ/yogurt, app/native/yogurt-mac/main.swift `callWindows` and
// `enclosingAppId`, app/src/main/callNames/parse.ts `ZOOM` and `zoomTile`, commit e48167c, MIT, Copyright (c) 2026
// Frigade).
import Foundation

/// What call detection knows about apps (SPEC 14.2): which app owns a process's audio, which apps are call apps or
/// browsers, what a browser page says about a call, and which of Zoom's windows is a meeting with people in it.
/// Tables and string checks only; `CallDetector` asks it, `CallMonitor` and `CallProbe` feed it. Pages, titles and
/// names are never kept.
///
/// Bundle IDs were read from installed apps' Info.plist where present (Zoom, FaceTime, Phone, Discord, Slack,
/// WhatsApp, the Mac Telegram, Chrome, Safari). Teams, Webex, Signal, Arc, Dia, Edge, Brave, Firefox, Vivaldi and
/// Opera match the app lists of Yogurt and SystemAudioKit. Webex Meetings' `com.webex.meetingmanager` is the ID the
/// University of Wisconsin-Madison screen capture profile grants Webex (kb.wisc.edu/124636), the part of Webex
/// Meetings that shares the screen in a meeting. Tuple, Telegram Desktop, Chrome Beta and Safari Technology Preview
/// follow their vendors' builds; they stay because a wrong reverse-DNS ID never matches another app.
public enum MeetingAppCatalog {
    // MARK: Owners

    /// The apps that may own a process's audio (SPEC 14.2), first match wins: empty to ignore it, more
    /// than one only for a WebKit process whose host is unknown. `running` maps the bundle ID of every running app
    /// to its localized name. An app installed from a Chromium browser counts as that browser
    /// (`browser(forInstalledApp:)`). `CallDetector` can still move avconferenced to Phone or to a bound call.
    public static func owners(of process: AudioProcessInfo, running: [String: String]) -> [String] {
        let id = process.bundleID.flatMap { $0.isEmpty ? nil : $0 }
        let enclosing = process.enclosingAppBundleID.flatMap { $0.isEmpty ? nil : $0 }
        if process.pid == ownPID || id == AppIdentity.bundleID || enclosing == AppIdentity.bundleID { return [] }
        if let id, isIgnored(id) { return [] }
        if isConferenceDaemon(process) {
            if running[faceTime] != nil { return [faceTime] }
            return running[phone] != nil ? [phone] : [faceTime]
        }
        if isCallServices(process) { return [phone] }
        if let id, isWebKitService(id) {
            if let enclosing { return [enclosing] }
            return webKitHosts(running)
        }
        if let id, id.hasPrefix("us.zoom.") { return [zoom] }
        // Firefox's content processes; a known enclosing app (Nightly, Developer Edition) is the truth.
        if id == "org.mozilla.plugincontainer" { return [enclosing ?? "org.mozilla.firefox"] }
        if let enclosing, enclosing != id { return [browser(forInstalledApp: enclosing) ?? enclosing] }
        if let id, let helper = id.range(of: ".helper", options: .caseInsensitive), helper.lowerBound > id.startIndex {
            return [String(id[..<helper.lowerBound])]
        }
        guard let id else { return [] }
        return [browser(forInstalledApp: id) ?? id]
    }

    /// The Chromium browser an installed web app belongs to: Chrome, Edge, Brave and other Chromium browsers give
    /// each installed app (Google Meet, Teams) a small app of its own, bundle ID "<browser>.app.<app id>"
    /// ("com.google.Chrome.app.<app id>"), with its own Dock icon and windows, while the browser's own helpers run
    /// its pages and their audio. Nil for any other bundle ID.
    public static func browser(forInstalledApp bundleID: String) -> String? {
        chromiumBrowsers.first { browser in
            let prefix = browser + ".app."
            return bundleID.count > prefix.count
                && bundleID.range(of: prefix, options: [.anchored, .caseInsensitive]) != nil
        }
    }

    /// avconferenced, the daemon that runs the audio of FaceTime calls.
    static func isConferenceDaemon(_ process: AudioProcessInfo) -> Bool {
        process.bundleID == "com.apple.avconferenced" || process.processName == "avconferenced"
    }

    /// callservicesd, which runs iPhone calls through the Mac for the Phone app.
    static func isCallServices(_ process: AudioProcessInfo) -> Bool {
        process.bundleID == "com.apple.TelephonyUtilities" || process.processName == "callservicesd"
    }

    /// FaceTime and Phone, whose calls run in avconferenced.
    static func usesConferenceDaemon(_ bundleID: String) -> Bool {
        bundleID == faceTime || bundleID == phone
    }

    // MARK: Kinds of app

    /// A native call app: offered when it holds the mic and plays sound together (`needsOutput`).
    public static func isCallApp(_ bundleID: String) -> Bool {
        callApps[bundleID] != nil
    }

    /// A browser, Safari web apps included: offered only with a call sign on its page.
    public static func isBrowser(_ bundleID: String) -> Bool {
        browsers[bundleID] != nil || bundleID.hasPrefix(safariWebAppPrefix)
    }

    /// Every call app: a call plays the other side the whole time, and call apps also hold the mic for things that
    /// play nothing (voice messages and clips in Slack, WhatsApp, Signal and Telegram, a mic test, Webex's
    /// proximity pairing), so the mic counts only with sound.
    public static func needsOutput(_ bundleID: String) -> Bool {
        isCallApp(bundleID)
    }

    /// Apps whose meeting window Accessibility can find (rule D and the mic-off offer). Zoom in v1.
    public static func hasCallWindow(_ bundleID: String) -> Bool {
        bundleID == zoom
    }

    /// "Zoom", and "Webex" for Webex Meetings' meeting manager; else the running app's localized name (a Safari web
    /// app's is its site's, "Google Meet"); else the app's known name ("Phone" while the Phone app is closed); else
    /// the bundle ID's last part.
    public static func name(for bundleID: String, running: [String: String]) -> String {
        if bundleID == zoom || bundleID == webexMeetingManager, let known = callApps[bundleID] { return known }
        if let name = running[bundleID]?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty { return name }
        if let known = callApps[bundleID] ?? browsers[bundleID] { return known }
        return bundleID.split(separator: ".").last.map(String.init) ?? bundleID
    }

    // MARK: Process paths

    /// The outermost app bundle in a process's executable path (`proc_pidpath`), which `CallMonitor` reads the
    /// enclosing app from: a helper deep inside Chrome.app gives Chrome.app. Nil for a process outside any app, such
    /// as WebKit's services and the call daemons.
    public static func outermostApp(inPath path: String) -> String? {
        guard let range = path.range(of: ".app/") else { return path.hasSuffix(".app") ? path : nil }
        return String(path[..<range.lowerBound]) + ".app"
    }

    // MARK: Call signs

    /// A strong sign anywhere the probe looked (the focused window's URL and title, every other window and tab
    /// title), or a weak sign in the focused window (its URL and title).
    public static func callSign(_ page: BrowserPageInfo) -> Bool {
        focusedStrongSign(page)
            || page.otherTitles.contains(where: isStrongTitle)
            || page.otherURLs.contains(where: isStrongURL)
            || isWeakURL(page.url)
            || page.focusedTitle.map(isWeakTitle) == true
    }

    /// A strong sign in the focused window: the mic-off test, where a page that is merely open must not count.
    public static func focusedStrongSign(_ page: BrowserPageInfo) -> Bool {
        isStrongURL(page.url) || page.focusedTitle.map(isStrongTitle) == true
    }

    /// Which meeting the focused window is in, by its strong sign: the Meet code, Zoom's meeting number, the Slack
    /// huddle, the Jitsi room, the FaceTime link or the Teams meeting in its URL, else the Meet code in its title.
    /// Nil when it shows none. A hash, only compared with another in this run of the app: never logged or kept.
    static func meetingKey(_ page: BrowserPageInfo) -> Int? {
        guard let identity = meetingIdentity(page) else { return nil }
        var hasher = Hasher()
        hasher.combine(identity)
        return hasher.finalize()
    }

    // MARK: Meeting windows

    /// A meeting window of an app with one (`hasCallWindow`, Zoom in v1): an identifier that starts with
    /// "zm.meeting", a title that starts with "Zoom Meeting" or "Zoom Webinar", or the floating video window Zoom
    /// shows instead while the user shares their screen.
    public static func isMeetingWindow(of bundleID: String, identifier: String?, title: String?) -> Bool {
        guard bundleID == zoom else { return false }
        let title = title ?? ""
        return identifier?.hasPrefix("zm.meeting") == true || title.hasPrefix("Zoom Meeting")
            || title.hasPrefix("Zoom Webinar") || title == "zoom floating video window"
    }

    /// A Zoom video tile's accessibility description, "Ana, Computer audio unmuted, Video off": a name, then Zoom's
    /// own status fields, at least one of them an audio status or the active-speaker mark, in any language Zoom
    /// ships. Only says whether a tile is there; the name is never kept.
    public static func isVideoTile(_ description: String) -> Bool {
        var fields = description.precomposedStringWithCompatibilityMapping
            .replacingOccurrences(of: "\u{3001}", with: ",")
            .components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var known = false
        while fields.count > 1, let last = fields.last?.lowercased() {
            if tileAudioWords.contains(last) || tileSpeakerWords.contains(last) {
                known = true
            } else if last.range(of: tileOtherStatus, options: [.regularExpression, .caseInsensitive]) == nil {
                break
            }
            fields.removeLast()
        }
        return known && !fields.joined(separator: ",").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: Tables

    private static let zoom = "us.zoom.xos"
    private static let faceTime = "com.apple.FaceTime"
    static let phone = "com.apple.mobilephone"
    private static let webexMeetingManager = "com.webex.meetingmanager"
    private static let safari = "com.apple.Safari"
    private static let safariWebAppPrefix = "com.apple.Safari.WebApp."
    private static let ownPID = ProcessInfo.processInfo.processIdentifier

    /// Native call apps and their names. `org.telegram.desktop` and `com.tdesktop.Telegram` are builds of Telegram
    /// Desktop; `ru.keepcoder.Telegram` is the Mac-only Telegram.
    private static let callApps: [String: String] = [
        "us.zoom.xos": "Zoom",
        "com.microsoft.teams2": "Microsoft Teams",
        "com.microsoft.teams": "Microsoft Teams",
        "com.apple.FaceTime": "FaceTime",
        "com.apple.mobilephone": "Phone",
        "com.cisco.webexmeetingsapp": "Webex",
        "com.webex.meetingmanager": "Webex",
        "Cisco-Systems.Spark": "Webex",
        "com.hnc.Discord": "Discord",
        "app.tuple.app": "Tuple",
        "com.tinyspeck.slackmacgap": "Slack",
        "net.whatsapp.WhatsApp": "WhatsApp",
        "org.whispersystems.signal-desktop": "Signal",
        "ru.keepcoder.Telegram": "Telegram",
        "org.telegram.desktop": "Telegram",
        "com.tdesktop.Telegram": "Telegram",
    ]

    /// An installed web app's page and audio run in its browser's helpers (`browser(forInstalledApp:)`), so its
    /// sound counts as the browser's; its windows are its own app's.
    private static let browsers: [String: String] = [
        "com.google.Chrome": "Google Chrome",
        "com.google.Chrome.beta": "Google Chrome Beta",
        "company.thebrowser.Browser": "Arc",
        "company.thebrowser.dia": "Dia",
        "com.apple.Safari": "Safari",
        "com.apple.SafariTechnologyPreview": "Safari Technology Preview",
        "com.microsoft.edgemac": "Microsoft Edge",
        "com.brave.Browser": "Brave Browser",
        "org.mozilla.firefox": "Firefox",
        "com.vivaldi.Vivaldi": "Vivaldi",
        "com.operasoftware.Opera": "Opera",
    ]

    /// The browsers above built on Chromium, whose installed web apps get "<browser>.app." bundle IDs.
    private static let chromiumBrowsers = [
        "com.google.Chrome", "com.google.Chrome.beta", "company.thebrowser.Browser", "company.thebrowser.dia",
        "com.microsoft.edgemac", "com.brave.Browser", "com.vivaldi.Vivaldi", "com.operasoftware.Opera",
    ]

    /// Zoom's audio status on a tile, unmuted and muted, in its languages (English, German, Spanish, French, Italian,
    /// Portuguese, Dutch, Swedish, Japanese, Chinese), in lower case after NFKC.
    private static let tileAudioWords: Set<String> = Set([
        "Computer audio unmuted", "Computer audio muted",
        "Bei Computeraudio Stummschaltung deaktiviert", "Bei Computeraudio Stummschaltung aktiviert",
        "Audio de la computadora no silenciado", "Audio de la computadora silenciado",
        "Son de l'ordinateur rétabli", "Ordinateur mis en sourdine",
        "Audio computer attivato", "Audio computer disattivato",
        "Áudio do computador ativado", "Áudio do computador desativado",
        "Computeraudio ingeschakeld", "Computeraudio gedempt",
        "Datorljudet aktiverades", "Datorljudet inaktiverades",
        "ミュート解除されたコンピュータ オーディオ",
        "ミュートされたコンピュータ オーディオ",
        "电脑音频开启", "电脑音频静音",
    ].map(tileWord))

    /// The mark Zoom adds to the tile of the person talking, in the same languages.
    private static let tileSpeakerWords: Set<String> = Set([
        "Active speaker", "Aktiver Sprecher", "Orador activo", "Intervenant actif", "Oratore attivo", "Orador ativo",
        "Actieve spreker", "Aktiv talare",
        "アクティブ スピーカー",
        "当前演讲者",
    ].map(tileWord))

    /// Other status Zoom appends to a tile, which says nothing on its own.
    private static let tileOtherStatus = #"^(video (on|off)|no audio|telephone.*|screen sharing.*|pinned|spotlighted)$"#

    private static func tileWord(_ word: String) -> String {
        word.precomposedStringWithCompatibilityMapping.lowercased()
    }

    /// Dictation, Siri and Voice Memos hold the mic for things that are never calls.
    private static func isIgnored(_ id: String) -> Bool {
        ["com.apple.assistantd", "com.apple.CoreSpeech", "com.apple.cmio.ContinuityCaptureAgent", "com.apple.voicememod",
         "com.apple.VoiceMemos"].contains(id)
            || id.hasPrefix("com.apple.Siri") || id.hasPrefix("com.apple.SpeechRecognitionCore")
    }

    private static func isWebKitService(_ id: String) -> Bool {
        id.hasPrefix("com.apple.WebKit.GPU") || id.hasPrefix("com.apple.WebKit.WebContent")
    }

    /// Safari and every running Safari web app, for a WebKit process whose host is unknown.
    private static func webKitHosts(_ running: [String: String]) -> [String] {
        (running[safari] != nil ? [safari] : []) + running.keys.filter { $0.hasPrefix(safariWebAppPrefix) }.sorted()
    }

    // MARK: Signs

    private static let teamsHosts: Set<String> = ["teams.microsoft.com", "teams.live.com", "teams.cloud.microsoft"]

    /// A Meet tab's title starts "Meet", then the en dash Chrome and Safari show or a hyphen, then the meeting.
    private static let meetTitlePrefixes = ["Meet \u{2013} ", "Meet - "]

    private static func isStrongTitle(_ title: String) -> Bool {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return meetTitlePrefixes.contains { title.hasPrefix($0) } || title == "Zoom Meeting" || title == "Zoom Webinar"
    }

    private static func isWeakTitle(_ title: String) -> Bool {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.hasSuffix("| Microsoft Teams")
            || ["Zoom Meeting", "Zoom Webinar", "Huddle", "Webex", "Whereby"].contains { title.contains($0) }
    }

    private static func isStrongURL(_ url: String?) -> Bool {
        guard let parts = PageURL(url) else { return false }
        switch parts.host {
        case "meet.google.com":
            return parts.path.range(of: #"^/[a-z]{3}-[a-z]{4}-[a-z]{3}(/|$)"#, options: [.regularExpression, .caseInsensitive]) != nil
        case "app.slack.com": return parts.path.contains("/huddle/")
        case "meet.jit.si": return parts.path.count > 1
        case "facetime.apple.com": return parts.path.hasPrefix("/join")
        default: break
        }
        if parts.isHost("zoom.us") { return zoomWebMeeting(parts.path) != nil }
        if teamsHosts.contains(parts.host) {
            return [parts.path, parts.fragment].contains { $0.contains("meetup-join") || $0.contains("/meet/") }
        }
        return false
    }

    /// Zoom's web client in a meeting: its meeting number ("/wc/81234567890/join", "/wc/join/81234567890"), or ""
    /// for the client's own page ("/wc"). Nil for any other page, the one shown after leaving included.
    private static func zoomWebMeeting(_ path: String) -> String? {
        let segments = path.split(separator: "/").map { $0.lowercased() }
        guard segments.first == "wc", !segments.contains("leave") else { return nil }
        guard segments.count > 1 else { return "" }
        let number = segments[1] == "join" && segments.count > 2 ? segments[2] : segments[1]
        return number.allSatisfy { $0.isASCII && $0.isNumber } ? number : nil
    }

    private static func meetingIdentity(_ page: BrowserPageInfo) -> String? {
        if isStrongURL(page.url), let parts = PageURL(page.url) {
            let path = parts.path.lowercased()
            switch parts.host {
            case "meet.google.com": return "meet " + (path.split(separator: "/").first.map(String.init) ?? path)
            case "app.slack.com": return "slack " + parts.path
            case "meet.jit.si": return "jitsi " + path
            case "facetime.apple.com": return "facetime " + parts.path + "#" + parts.fragment
            default: break
            }
            if parts.isHost("zoom.us") {
                if let number = zoomWebMeeting(parts.path), !number.isEmpty { return "zoom " + number }
            } else if teamsHosts.contains(parts.host) {
                let fragment = parts.fragment.split(separator: "?", maxSplits: 1).first.map(String.init) ?? ""
                return "teams " + parts.path + "#" + fragment
            }
        }
        guard let title = page.focusedTitle?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        for prefix in meetTitlePrefixes where title.hasPrefix(prefix) {
            return "meet " + title.dropFirst(prefix.count).lowercased()
        }
        return nil
    }

    private static func isWeakURL(_ url: String?) -> Bool {
        guard let parts = PageURL(url) else { return false }
        return teamsHosts.contains(parts.host)
            || (parts.isHost("discord.com") && parts.path.hasPrefix("/channels/"))
            || parts.isHost("whereby.com")
            || parts.isHost("webex.com")
    }
}

/// The parts of a page URL the call signs look at: the host in lower case, the path and the fragment.
private struct PageURL {
    let host: String
    let path: String
    let fragment: String

    init?(_ text: String?) {
        guard let text, let components = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = components.host?.lowercased(), !host.isEmpty else { return nil }
        self.host = host
        path = components.path
        fragment = components.fragment ?? ""
    }

    /// The domain itself or any subdomain of it.
    func isHost(_ domain: String) -> Bool {
        host == domain || host.hasSuffix("." + domain)
    }
}
