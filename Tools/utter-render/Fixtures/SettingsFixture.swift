import SwiftUI
import UtterCore
import UtterUI

/// Settings from the fixture: default settings, Groq's day from the synthetic takes, a MacBook microphone, every
/// permission allowed. Device and app names are made up or generic; nothing comes from the running app.
extension RenderFixture {
    /// Settings > General, the page the `settings` render shows.
    func settingsPage() async -> AnyView {
        await settingsPage(.general)
    }

    /// One pane of Settings.
    func settingsPage(_ pane: HubSettingsPane, data: SettingsPageData? = nil) async -> AnyView {
        let resolved: SettingsPageData
        if let data { resolved = data } else { resolved = await settingsData() }
        return AnyView(SettingsPage(pane: .constant(pane), settings: .constant(Self.renderSettings), data: resolved,
                                    search: HubPageSearch(text: .constant(""), prompt: "Search settings")))
    }

    /// Every Settings pane, the minimum window, a missing permission, and the pill sheet; for RenderPages.
    func settingsJobs(sidebar: HubSidebarData) async -> [RenderJob] {
        var jobs: [RenderJob] = []
        for pane in HubSettingsPane.allCases {
            jobs.append(RenderJob(name: "settings-\(pane.rawValue)", size: HubLayout.defaultWindow, section: .settings,
                                  sidebar: sidebar, view: await settingsPage(pane)))
        }
        for pane in [HubSettingsPane.general, .privacy] {
            jobs.append(RenderJob(name: "proof-settings-\(pane.rawValue)-min", size: HubLayout.minimumWindow,
                                  section: .settings, sidebar: sidebar, view: await settingsPage(pane)))
        }
        var missing = await settingsData()
        missing.permissions.accessibility = .needed
        missing.permissions.microphone = .askable
        missing.permissions.hotkeyRunning = false
        missing.permissions.hotkeyProblem = "The trigger key needs Accessibility."
        missing.groqKey = GroqKeyState(hasKey: false)
        missing.permissions.hasGroqKey = false
        // The sidebar says what is missing, as the app's does
        var attention = sidebar
        attention.status = HubStatus(.attention, "Needs Accessibility")
        attention.problem = HubProblem("\(AppIdentity.name) can't hear the trigger key", detail: "Open Permissions",
                                       route: .settings(.permissions))
        jobs.append(RenderJob(name: "proof-settings-permissions-missing", size: HubLayout.defaultWindow, section: .settings,
                              sidebar: attention, view: await settingsPage(.permissions, data: missing)))
        jobs.append(RenderJob(name: "proof-settings-models-nokey", size: HubLayout.defaultWindow, section: .settings,
                              sidebar: attention, view: await settingsPage(.models, data: missing)))
        jobs.append(RenderJob(name: "pill-states", size: PillStatesSheet.size, section: nil, sidebar: sidebar,
                              view: AnyView(PillStatesSheet())))
        return jobs
    }

    /// The defaults, with the bar shown when idle as in the reference.
    static var renderSettings: UtterCore.Settings {
        var settings = UtterCore.Settings()
        settings.pillRestingVisible = true
        return settings
    }

    func settingsData() async -> SettingsPageData {
        let device = AudioInputDevice(uid: "BuiltInMicrophoneDevice", name: "Built-in Microphone", transport: .builtIn,
                                      isDefault: true)
        let snapshot = InputDeviceSnapshot(devices: [device], defaultUID: device.uid)
        let status = InputDeviceStatus(snapshot: snapshot,
                                       choice: InputDeviceChooser.choose(snapshot, selectedUID: nil, preferBuiltIn: true))
        let last = LastApp(bundleID: "com.apple.Safari", name: "Safari")
        let newest = records.filter { $0.status == .inserted }.max { $0.createdAt < $1.createdAt }
        let practice = newest.map { record in
            PracticeResult(audioSeconds: record.audioSeconds,
                           words: record.finalText.map { $0.split(whereSeparator: \.isWhitespace).count } ?? 0,
                           status: record.status, latencyMs: record.timings.totalMs)
        }
        let denylist = UtterCore.Settings.defaultDenylist.map { id in
            DenylistApp(bundleID: id, name: Self.denylistNames[id] ?? id,
                        isInstalled: id == "com.apple.Passwords" || id == "com.apple.keychainaccess", isBuiltIn: true)
        }
        let shortcuts: [ShortcutSlot: ShortcutState] = [
            .pasteLast: ShortcutState(keys: ["⌃", "⌥", "V"], isOn: true),
            .copyLast: ShortcutState(keys: ["⌃", "⌥", "C"], isOn: true),
            .undoCleanup: ShortcutState(keys: ["⌃", "⌥", "Z"], isOn: true),
            .newNote: ShortcutState(keys: ["⌃", "⌥", "N"], isOn: true),
            .toggleMeeting: ShortcutState(keys: ["⌃", "⌥", "M"], isOn: true),
        ]
        return SettingsPageData(
            now: now, microphone: MicrophoneChoices(status: status, selectedUID: nil), triggerSide: "right",
            shortcuts: shortcuts, practice: practice,
            groqKey: GroqKeyState(hasKey: true, status: .valid), quota: quota,
            denylist: denylist, lastApp: last, takeCount: records.count, noteCount: 6, suggestSpellings: true,
            permissions: PermissionsData(microphone: .allowed, accessibility: .allowed, inputMonitoring: .notNeeded,
                                         microphoneName: device.name, lastApp: last, hotkeyRunning: true,
                                         hasGroqKey: true, checkedAt: now),
            notetaker: notetakerSettingsData(microphones: status))
    }

    private static let denylistNames: [String: String] = [
        "com.1password.1password": "1Password", "com.agilebits.onepassword7": "1Password 7",
        "com.bitwarden.desktop": "Bitwarden", "com.apple.keychainaccess": "Keychain Access",
        "com.apple.Passwords": "Passwords", "com.lastpass.LastPass": "LastPass",
    ]
}
