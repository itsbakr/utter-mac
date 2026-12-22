import Foundation
import Testing
import UtterCore
@testable import UtterUI

/// Settings and Styles page logic: pop-up options that keep stored values, the settings search, the style catalog
/// against the style resolver, and rules applied to the style cards. App names and sites are generic.
@Suite struct SettingsPageTests {
    @Test func modelNameReadsLikeTheModelCard() {
        #expect(SettingsText.modelName("qwen/qwen3.8-27b") == "qwen3.8 27B")
        #expect(SettingsText.modelName("llama-3.3-70b") == "llama-3.3 70B")
        #expect(SettingsText.modelName("whisper-large-v3") == "whisper-large-v3")
    }

    @Test func popUpsKeepAStoredValueOutsideTheList() {
        #expect(SettingsText.maxTakeOptions(current: 600).map(\.value) == [120, 300, 600, 900])
        let custom = SettingsText.maxTakeOptions(current: 450)
        #expect(custom.map(\.value) == [120, 300, 450, 600, 900])
        #expect(custom[2].title == "450 seconds")
        #expect(SettingsText.minutes(60) == "1 minute")
        #expect(SettingsText.typingOptions(current: 45).contains { $0.value == 45 && $0.title == "45 words a minute" })
        #expect(SettingsText.doubleTapOptions.first?.value == 250)
        #expect(SettingsText.doubleTapOptions.last?.value == 600)
    }

    @Test func hideOptionsShowTheRunningHide() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(SettingsText.hideOptions(hiddenUntil: nil, now: now).first?.title == "Don't hide")
        let hidden = SettingsText.hideOptions(hiddenUntil: now.addingTimeInterval(600), now: now)
        #expect(hidden[0].value == -1)
        #expect(hidden[0].title.hasPrefix("Until "))
        #expect(hidden[1].value == 0 && hidden[1].title == "Show now")
        // A hide that already ended is not offered
        #expect(SettingsText.hideOptions(hiddenUntil: now.addingTimeInterval(-1), now: now).first?.value == 0)
    }

    @Test func keyStatusNeverClaimsAKeyThatIsMissing() {
        #expect(SettingsText.keyStatus(GroqKeyState(hasKey: false)).text == "Needed")
        #expect(SettingsText.keyStatus(GroqKeyState(hasKey: true)).text == "Saved")
        #expect(SettingsText.keyStatus(GroqKeyState(hasKey: true, status: .valid)).text == "Connected")
        #expect(SettingsText.keyStatus(GroqKeyState(hasKey: true, status: .invalid)).tone == .danger)
        #expect(SettingsText.keyStatus(GroqKeyState(hasKey: true, keychainDenied: true, status: .valid)).text == "Keychain locked")
    }

    @Test func searchMatchesWordStartsAcrossPanes() {
        func titles(_ query: String) -> [String] { SettingsSearchEntry.all.filter { $0.matches(query) }.map(\.title) }
        #expect(titles("mic").contains("Microphone"))
        #expect(titles("groq key").contains("Groq API key"))
        #expect(titles("GROQ KEY").contains("Groq key in your Keychain"))
        #expect(titles("delete") == ["Delete all meetings", "Delete all history", "Delete all notes"])
        #expect(titles("zzz").isEmpty)
        #expect(titles("   ").isEmpty)
        #expect(Set(SettingsSearchEntry.all.map(\.id)).count == SettingsSearchEntry.all.count)
    }

    @Test func notetakerSearchEntriesLandOnTheNotetakerPaneRows() {
        let entries = SettingsSearchEntry.all.filter { $0.pane == .notetaker }
        // Every entry is a row of the pane, in the pane's order, and every row can be found
        #expect(entries.map(\.title) == SettingsText.NotetakerRow.allCases.map(\.rawValue))
        for row in SettingsText.NotetakerRow.allCases {
            #expect(row.entry.pane == .notetaker, "\(row.rawValue)")
            #expect(row.entry.title == row.rawValue)
            #expect(!row.entry.detail.isEmpty, "\(row.rawValue) has no search words")
        }
        func panes(_ query: String) -> Set<HubSettingsPane> {
            Set(SettingsSearchEntry.all.filter { $0.matches(query) }.map(\.pane))
        }
        #expect(panes("consent") == [.notetaker])
        #expect(panes("system audio") == [.notetaker])
        #expect(panes("test both sides") == [.notetaker])
        #expect(panes("meeting microphone") == [.notetaker])
        #expect(SettingsSearchEntry.all.filter { $0.matches("meeting audio") }.map(\.title).contains("Meeting audio"))
    }

    @Test func notetakerPopUpsKeepAStoredValueOutsideTheList() {
        #expect(SettingsText.lengthCapOptions(current: 120).map(\.value) == NotetakerSettings.lengthCapChoices)
        let cap = SettingsText.lengthCapOptions(current: 90)
        #expect(cap.map(\.value) == [30, 60, 90, 120, 180, 240])
        #expect(cap.map(\.title) == ["30 minutes", "1 hour", "1 hour 30 minutes", "2 hours", "3 hours", "4 hours"])
        #expect(SettingsText.silenceOptions(current: 15).map(\.value) == NotetakerSettings.silenceChoices)
        #expect(SettingsText.silenceOptions(current: 5).first.map { [$0.value: $0.title] } == [5: "5 minutes"])
        #expect(SettingsText.silenceOptions(current: 0).map(\.value) == NotetakerSettings.silenceChoices)
        #expect(SettingsText.duration(minutes: 1) == "1 minute")
        #expect(SettingsText.duration(minutes: 61) == "1 hour 1 minute")
        #expect(MeetingTranscriptMode.allCases.map(SettingsText.transcriptMode) == ["While you talk", "After the meeting"])
        #expect(MeetingAudioRetention.allCases.map(SettingsText.meetingAudioRetention)
            == ["Until transcribed", "7 days", "30 days", "Forever"])
        #expect(MeetingNotesRetention.allCases.map(SettingsText.meetingNotesRetention) == ["30 days", "90 days", "1 year", "Forever"])
    }

    @Test func missingPermissionsInCardOrder() {
        var data = PermissionsData(microphone: .allowed, accessibility: .allowed, inputMonitoring: .notNeeded,
                                   microphoneName: "Mic", lastApp: nil, hotkeyRunning: true, hasGroqKey: true,
                                   checkedAt: Date())
        #expect(data.missing.isEmpty)
        data.inputMonitoring = .needed
        data.microphone = .askable
        #expect(data.missing == [.microphone, .inputMonitoring])
    }

    // MARK: Styles

    @Test func everyCatalogEntryResolvesToItsCard() {
        var seen: Set<String> = []
        for style in StyleCatalog.order {
            for target in StyleCatalog.targets(for: style) {
                let resolved = target.kind == .app
                    ? StyleResolver.resolve(bundleID: target.value, domain: nil, windowTitle: nil, overrides: [])
                    : StyleResolver.resolve(bundleID: nil, domain: target.value, windowTitle: nil, overrides: [])
                #expect(resolved == style, "\(target.value)")
                #expect(seen.insert(target.value).inserted, "\(target.value) is on two cards")
            }
        }
        #expect(StyleCatalog.targets(for: .general).map(\.name) == ["Conductor"])
        #expect(StyleCatalog.targets(for: .raw).isEmpty)
        #expect(StyleCatalog.targets(for: .code).filter { $0.kind == .app }.count == 12)
    }

    @Test func listsNameTwoThenCount() {
        #expect(StyleCatalog.list([]) == "")
        #expect(StyleCatalog.list(["Mail"]) == "Mail")
        #expect(StyleCatalog.list(["Mail", "Gmail"]) == "Mail and Gmail")
        #expect(StyleCatalog.list(["Mail", "Gmail", "Outlook"]) == "Mail, Gmail and Outlook")
        #expect(StyleCatalog.list(["A", "B", "C", "D", "E"]) == "A, B and 3 more")
    }

    @Test func sitesAreNormalized() {
        #expect(StyleCatalog.normalizedDomain(" https://www.Linear.app/team/issues ") == "linear.app")
        #expect(StyleCatalog.normalizedDomain("docs.example.com:8080?x=1") == "docs.example.com")
    }

    @Test func rulesMoveAppsBetweenCards() {
        var settings = Settings()
        settings.styleOverrides = [
            StyleOverride(match: .bundleID, value: "com.apple.Notes", style: .raw),
            StyleOverride(match: .bundleID, value: "com.tinyspeck.slackmacgap", style: .general),
            StyleOverride(match: .domain, value: "linear.app", style: .chat),
        ]
        settings.insertionOverrides = ["com.example.editor": .accessibility]
        let names = ["com.apple.Notes": "Notes", "com.tinyspeck.slackmacgap": "Slack", "com.example.editor": "Editor"]
        let rules = StyleRule.rules(in: settings) { names[$0] ?? $0 }
        #expect(rules.map(\.target.name) == ["Notes", "Slack", "linear.app", "Editor"])
        #expect(rules[3].style == nil && rules[3].insertion == .accessibility)
        #expect(rules[1].automaticStyle == .chat)

        let data = StylesPageData(styleCounts: [.general: 57, .aiChat: 5], installed: ["com.conductor.app", "com.apple.MobileSMS"],
                                  lastApp: nil)
        let general = StyleCardData(style: .general, rules: rules, data: data)
        #expect(general.usedIn == "Conductor, Slack and every app not listed")
        #expect(general.takes == 57)
        let chat = StyleCardData(style: .chat, rules: rules, data: data)
        #expect(!chat.targets.contains { $0.value == "com.tinyspeck.slackmacgap" })
        #expect(chat.targets.first?.name == "Messages")
        #expect(chat.targets.contains { $0.value == "linear.app" })
        #expect(chat.icons == ["com.apple.MobileSMS"])
        let raw = StyleCardData(style: .raw, rules: rules, data: data)
        #expect(raw.usedIn == "Notes, by your rule")
        #expect(StyleCardData(style: .raw, rules: [], data: data).usedIn == "Only apps you pick in a rule")
        #expect(StyleCardData(style: .email, rules: [], data: data).takes == 0)
    }

    @Test func settingAndRemovingRules() {
        var settings = Settings()
        let site = StyleTarget(.site, "linear.app", name: "linear.app")
        let app = StyleTarget(.app, "com.example.editor", name: "Editor")
        settings.setStyle(.chat, for: site)
        settings.setStyle(.code, for: app)
        settings.insertionOverrides[app.value] = .accessibility
        #expect(settings.styleOverrides.count == 2)
        settings.setStyle(.email, for: site)
        #expect(settings.styleOverrides.first { $0.value == "linear.app" }?.style == .email)
        settings.setStyle(nil, for: site)
        #expect(!settings.styleOverrides.contains { $0.value == "linear.app" })
        settings.removeRules(for: app)
        #expect(settings.styleOverrides.isEmpty)
        #expect(settings.insertionOverrides.isEmpty)
    }

    @Test func restingBarSaysWhatAClickDoes() {
        #expect(RestingBarState().accessibilityLabel == "Yapnip. Click to dictate hands-free")
        #expect(RestingBarState(clickToDictate: false).accessibilityLabel == "Yapnip. Hold the trigger key to dictate")
        #expect(RestingBarState(paused: true).accessibilityLabel == "Yapnip is paused")
        #expect(PillCapsule.clock(84) == "1:24")
        #expect(PillCapsule.clock(-3) == "0:00")
        #expect(PillCapsule.workTitle(.cleaning, command: true) == "Working")
    }
}
