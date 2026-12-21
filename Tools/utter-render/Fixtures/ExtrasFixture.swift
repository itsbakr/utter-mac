import SwiftUI
import UtterCore
import UtterUI

extension RenderFixture {
    /// The microphone picker and Undo cleanup rows (SPEC 5.12, 7.7) in the Settings frame, at the default and the
    /// minimum window. Device names are made up.
    func extrasJobs(sidebar: HubSidebarData) -> [RenderJob] {
        [
            RenderJob(name: "extras", size: HubLayout.defaultWindow, section: .settings, sidebar: sidebar,
                      view: AnyView(ExtrasPreview().hubPage("Settings", subtitle: Self.extrasSubtitle))),
            RenderJob(name: "proof-extras-min", size: HubLayout.minimumWindow, section: .settings, sidebar: sidebar,
                      view: AnyView(ExtrasPreview().hubPage("Settings", subtitle: Self.extrasSubtitle))),
        ]
    }

    private static let extrasSubtitle = "Startup, sounds, recording, the pill and the resting bar"
}

/// Microphones shaped like a MacBook with AirPods connected, a USB mic and a virtual device.
enum ExtrasDevices {
    static let builtIn = AudioInputDevice(uid: "BuiltInMicrophoneDevice", name: "Built-in Microphone",
                                          transport: .builtIn)
    static let airPods = AudioInputDevice(uid: "00-11-22-33-44-55:input", name: "AirPods Pro", transport: .bluetooth,
                                          isDefault: true)
    static let usb = AudioInputDevice(uid: "AppleUSBAudioEngine:Studio:1", name: "Studio USB Mic", transport: .usb)
    static let virtual = AudioInputDevice(uid: "LoopbackDevice:1", name: "Loopback Audio", transport: .virtual,
                                          inputChannels: 2)

    static func status(_ devices: [AudioInputDevice], defaultUID: String, selected: String?) -> InputDeviceStatus {
        let snapshot = InputDeviceSnapshot(devices: devices, defaultUID: defaultUID)
        return InputDeviceStatus(snapshot: snapshot,
                                 choice: InputDeviceChooser.choose(snapshot, selectedUID: selected, preferBuiltIn: true))
    }

    /// AirPods are the default, so the built-in mic records and the AirPods keep playing in high quality.
    static let headsetDefault = MicrophoneChoices(
        status: status([builtIn, airPods, usb, virtual], defaultUID: airPods.uid, selected: nil), selectedUID: nil)
    /// The picked USB mic is unplugged: takes use the system default until it is back.
    static let pickedMissing = MicrophoneChoices(
        status: status([builtIn, virtual], defaultUID: builtIn.uid, selected: usb.uid), selectedUID: usb.uid,
        savedName: usb.name)
    /// A picked USB mic, connected.
    static let picked = MicrophoneChoices(
        status: status([builtIn, airPods, usb, virtual], defaultUID: airPods.uid, selected: usb.uid),
        selectedUID: usb.uid, savedName: usb.name)
}

/// Settings in the Warm frame with the rows this build adds: Recording with the microphone (three states) and
/// Anywhere with Undo cleanup, beside the open microphone menu. Inside the page chrome, so it reads the viewport.
private struct ExtrasPreview: View {
    @Environment(\.hubViewport) private var viewport

    var body: some View {
        let narrow = viewport.isNarrow
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 18) {
                group("Recording") {
                    MicrophoneRows(choices: ExtrasDevices.headsetDefault, selection: .constant(nil),
                                   preferBuiltIn: .constant(true), compact: narrow, lastDivider: false)
                }
                group("Recording, picked mic unplugged") {
                    MicrophoneRows(choices: ExtrasDevices.pickedMissing, selection: .constant(ExtrasDevices.usb.uid),
                                   preferBuiltIn: .constant(true), compact: narrow, lastDivider: false)
                }
                group("Recording, a picked mic") {
                    MicrophoneRows(choices: ExtrasDevices.picked, selection: .constant(ExtrasDevices.usb.uid),
                                   preferBuiltIn: .constant(true), compact: narrow, lastDivider: false)
                }
            }
            .frame(maxWidth: .infinity)

            VStack(alignment: .leading, spacing: 18) {
                group("Anywhere", footer: "These work in every app, even with the Hub closed.") {
                    UndoCleanupShortcutRow(keys: ["⌃", "⌥", "Z"], isOn: .constant(true), divider: false)
                }
                group("Microphone menu", footer: "Picked mics are used even when the default changes.") {
                    MenuStandIn(choices: ExtrasDevices.headsetDefault).padding(.vertical, 14)
                }
            }
            .frame(width: narrow ? 330 : 380)
        }
    }

    private func group<Content: View>(_ title: String, footer: String? = nil,
                                      @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title)
            VStack(spacing: 0) { content() }
                .padding(.horizontal, 14)
                .background(CardBackground(radius: HubRadius.card))
            if let footer { SectionFooter(footer) }
        }
    }
}

/// The open pop-up menu, drawn: a render has no real menu. Checkmark, transport icon, title; the system default
/// apart from the devices.
private struct MenuStandIn: View {
    @Environment(\.hubPalette) private var p
    let choices: MicrophoneChoices

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(choices.options.enumerated()), id: \.element.id) { index, option in
                if index == 1 { Rectangle().fill(p.hairline).frame(height: 1).padding(.vertical, 5).padding(.horizontal, 10) }
                row(option, selected: option.uid == choices.selectedUID, highlighted: index == 2)
            }
        }
        .padding(5)
        .background(shape.fill(p.isDark ? Color(hex: 0x332B46) : .white)
            .shadow(color: .black.opacity(p.isDark ? 0.5 : 0.16), radius: 12, y: 6))
        .overlay(shape.strokeBorder(p.hairline, lineWidth: 1))
        .frame(maxWidth: .infinity)
    }

    private func row(_ option: MicrophoneOption, selected: Bool, highlighted: Bool) -> some View {
        HStack(spacing: 7) {
            Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).opacity(selected ? 1 : 0).frame(width: 12)
            Image(systemName: option.symbol).font(.system(size: 12)).frame(width: 18)
            Text(option.title).font(HubFont.body).lineLimit(1)
            Spacer(minLength: 0)
        }
        .foregroundStyle(highlighted ? Color.white : p.text)
        .padding(.horizontal, 8)
        .frame(height: 24)
        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(highlighted ? HubBrand.buttonBase : .clear))
    }
}
