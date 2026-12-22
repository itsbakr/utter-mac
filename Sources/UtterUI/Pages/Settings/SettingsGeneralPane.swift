import SwiftUI
import UtterCore

/// Settings > General (DESIGN 10.5): Startup, Sounds, Recording; the pill and the bar with a live preview, and the
/// typing speed Insights compares against.
struct SettingsGeneralPane: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubViewport) private var viewport
    @Binding var settings: UtterCore.Settings
    let data: SettingsPageData
    let actions: SettingsActions

    var body: some View {
        let narrow = viewport.isNarrow
        HStack(alignment: .top, spacing: 16) {
            VStack(spacing: 18) {
                startup
                sounds
                recording(narrow: narrow)
            }
            .frame(maxWidth: .infinity)

            VStack(spacing: 18) {
                pillAndBar
                SettingsFormCard("Insights", footer: "Time saved and the pace gauge compare against this.") {
                    // The pop-up fits its value ("120 words a minute"); the title wraps instead
                    SettingsRow("keyboard.fill", tile: .coral, title: "Typing speed", divider: false) {
                        HubPopUp("Typing speed", selection: $settings.typingWPMForStats,
                                 options: SettingsText.typingOptions(current: settings.typingWPMForStats))
                            .fixedSize()
                    }
                }
            }
            .frame(width: narrow ? 330 : 380)
        }
    }

    private var narrow: Bool { viewport.isNarrow }

    private var startup: some View {
        SettingsFormCard("Startup") {
            SettingsRow("power", tile: .mint, title: "Launch at login", detail: loginDetail,
                        warning: settings.launchAtLogin && data.loginNote != nil) {
                HStack(spacing: 10) {
                    if settings.launchAtLogin, data.loginNote == .needsApproval {
                        Button("Open Login Items", action: actions.openLoginItems).buttonStyle(.hub(.bordered, compact: true))
                    }
                    HubSwitch("Launch at login", isOn: Binding(get: { settings.launchAtLogin }, set: actions.setLaunchAtLogin))
                }
            }
            SettingsRow("pause.fill", tile: .amber, title: "Pause \(AppIdentity.name)", detail: "Ignore the trigger key until you turn this off",
                        divider: false) {
                HubSwitch("Pause \(AppIdentity.name)", isOn: Binding(get: { settings.paused }, set: actions.setPaused))
            }
        }
    }

    private var loginDetail: String {
        guard settings.launchAtLogin else { return "\(AppIdentity.name) starts quietly in the menu bar" }
        switch data.loginNote {
        case .notInstalled: return "Starts at login once \(AppIdentity.name) runs from Applications"
        case .needsApproval: return "Waiting for your approval in System Settings"
        case nil: return "\(AppIdentity.name) starts quietly in the menu bar"
        }
    }

    private var sounds: some View {
        SettingsFormCard("Sounds") {
            SettingsRow("speaker.wave.2.fill", tile: .rose, title: "Start, stop and cancel sounds",
                        detail: "Short cues so you know when \(AppIdentity.name) is listening") {
                HubSwitch("Start, stop and cancel sounds", isOn: $settings.soundsEnabled)
            }
            SettingsRow("slider.horizontal.3", tile: .slate, title: "Volume", divider: false) {
                HStack(spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "speaker.fill").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(p.text3)
                            .accessibilityHidden(true)
                        HubSlider("Volume", value: $settings.soundVolume, in: 0...1).frame(width: 120)
                        Image(systemName: "speaker.wave.3.fill").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(p.text3)
                            .accessibilityHidden(true)
                    }
                    Button(action: actions.playSound) { HubButtonLabel("Play", symbol: "play.fill") }
                        .buttonStyle(.hub(.bordered, compact: true))
                        .accessibilityLabel("Play the start sound")
                }
                .disabled(!settings.soundsEnabled)
            }
        }
    }

    private func recording(narrow: Bool) -> some View {
        SettingsFormCard("Recording") {
            MicrophoneRows(choices: data.microphone,
                           selection: Binding(get: { settings.inputDeviceUID }, set: actions.selectMicrophone),
                           preferBuiltIn: $settings.preferBuiltInMic, compact: narrow, lastDivider: true)
            SettingsRow("timer", tile: .blue, title: "Longest take", detail: "A take stops and pastes on its own at this length") {
                HubPopUp("Longest take", selection: $settings.maxTakeSeconds,
                         options: SettingsText.maxTakeOptions(current: settings.maxTakeSeconds), width: 124)
            }
            SettingsRow("hand.tap.fill", tile: .violet, title: "Start the mic after the minimum hold",
                        detail: "Off keeps your first syllable when you start talking at once", divider: false) {
                HubSwitch("Start the mic after the minimum hold", isOn: $settings.startMicAfterHold)
            }
        }
    }

    private var pillAndBar: some View {
        SettingsFormCard("The pill and the bar", footer: "Drag the pill or the bar sideways to move it. Neither takes focus.") {
            SettingsPillPreview(triggerSide: data.triggerSide)
                .padding(.top, 14)
                .padding(.bottom, 4)
            SettingsRow("capsule.fill", tile: .violet, title: "Show the pill while dictating") {
                HubSwitch("Show the pill while dictating", isOn: $settings.pillEnabled)
            }
            SettingsRow("rectangle.bottomhalf.inset.filled", tile: .slate, title: "Show the \(AppIdentity.name) bar when idle",
                        detail: data.restingBarClicks
                            ? "A small bar at the bottom of the screen. Hover to see it, click to dictate hands-free."
                            : "A small bar at the bottom of the screen. Hover to see it and what you can do.") {
                HubSwitch("Show the \(AppIdentity.name) bar when idle", isOn: $settings.pillRestingVisible)
                    .disabled(!settings.pillEnabled)
            }
            SettingsRow("eye.slash.fill", tile: .amber, title: "Hide both for a while", divider: settings.pillOffsetX != nil) {
                HubPopUp("Hide both for a while", selection: hideSelection,
                         options: SettingsText.hideOptions(hiddenUntil: settings.pillHiddenUntil, now: data.now),
                         width: narrow ? 112 : 132)
            }
            if settings.pillOffsetX != nil {
                SettingsRow("arrow.left.and.right", tile: .blue, title: "Moved to the side", detail: "The pill and the bar keep this spot",
                            divider: false) {
                    Button("Centre") { settings.pillOffsetX = nil }.buttonStyle(.hub(.bordered, compact: true))
                        .accessibilityLabel("Move the pill back to the centre")
                }
            }
        }
    }

    /// 0 shows both again, a duration hides them from now, -1 is the hide already running.
    private var hideSelection: Binding<Int> {
        Binding(get: {
            guard let until = settings.pillHiddenUntil, until > data.now else { return 0 }
            return -1
        }, set: { value in
            switch value {
            case -1: break
            case 0: actions.hidePill(nil)
            default: actions.hidePill(TimeInterval(value))
            }
        })
    }
}
