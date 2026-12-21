import Foundation
import Testing
import UtterCore
@testable import UtterUI

/// What Settings shows for the microphone (SPEC 5.12): the pop-up entries, its label, the in-use line and when
/// the built-in preference applies. Device names are made up.
@Suite struct MicrophoneChoicesTests {
    private let builtIn = AudioInputDevice(uid: "builtin", name: "MacBook Air Microphone", transport: .builtIn)
    private let headset = AudioInputDevice(uid: "bt", name: "AirPods Pro", transport: .bluetooth)
    private let usb = AudioInputDevice(uid: "usb", name: "Quorbel Desk Mic", transport: .usb)
    private let virtual = AudioInputDevice(uid: "loop", name: "Plinth Loop", transport: .virtual)

    private func choices(_ devices: [AudioInputDevice], defaultUID: String, selected: String? = nil,
                         savedName: String? = nil, preferBuiltIn: Bool = true) -> MicrophoneChoices {
        let snapshot = InputDeviceSnapshot(devices: devices, defaultUID: defaultUID)
        let status = InputDeviceStatus(snapshot: snapshot, choice: InputDeviceChooser.choose(
            snapshot, selectedUID: selected, preferBuiltIn: preferBuiltIn))
        return MicrophoneChoices(status: status, selectedUID: selected, savedName: savedName)
    }

    @Test func systemDefaultComesFirstThenEveryInputWithItsTransport() {
        let menu = choices([builtIn, headset, usb, virtual], defaultUID: headset.uid)
        #expect(menu.options.map(\.title) == ["System default (AirPods Pro)", "MacBook Air Microphone", "AirPods Pro",
                                              "Quorbel Desk Mic", "Plinth Loop (virtual)"])
        #expect(menu.options.map(\.symbol) == ["mic", "laptopcomputer", "airpodspro", "cable.connector", "waveform"])
        #expect(menu.options.first?.uid == nil)
    }

    @Test func headsetDefaultSkippedForTheBuiltInMic() {
        let menu = choices([builtIn, headset], defaultUID: headset.uid)
        #expect(menu.label == "MacBook Air Microphone" && menu.compactLabel == "MacBook Air")
        #expect(menu.detail == "Bluetooth default skipped")
        #expect(menu.showsBuiltInPreference && !menu.isWarning)
        let off = choices([builtIn, headset], defaultUID: headset.uid, preferBuiltIn: false)
        #expect(off.label == "AirPods Pro" && off.detail == "System input, unless you pick one")
    }

    @Test func aMissingPickedMicIsListedAndNamedWithItsFallback() {
        let menu = choices([builtIn], defaultUID: builtIn.uid, selected: usb.uid, savedName: usb.name)
        #expect(menu.isWarning && menu.label == "Quorbel Desk Mic")
        #expect(menu.detail == "Not connected. Using MacBook Air Microphone")
        let missing = menu.options.last
        #expect(missing?.uid == usb.uid && missing?.isMissing == true && missing?.title == "Quorbel Desk Mic (not connected)")
        #expect(!menu.showsBuiltInPreference)
    }

    @Test func aPickedMicHidesTheBuiltInPreference() {
        let menu = choices([builtIn, headset, usb], defaultUID: headset.uid, selected: usb.uid)
        #expect(menu.label == "Quorbel Desk Mic" && menu.detail == "Kept when the default changes")
        #expect(!menu.showsBuiltInPreference && !menu.isWarning)
        #expect(menu.options.count == 4)
    }

    @Test func desktopsWithoutABuiltInMicNeverShowThePreference() {
        let menu = choices([headset, usb], defaultUID: usb.uid)
        #expect(!menu.showsBuiltInPreference && menu.label == "Quorbel Desk Mic")
    }

    @Test func noMicrophoneAtAll() {
        let menu = MicrophoneChoices(status: InputDeviceStatus(), selectedUID: nil)
        #expect(menu.options.map(\.title) == ["System default"])
        #expect(menu.label == "No microphone" && menu.detail == "No microphone found")
    }

    @Test func shortNamesDropTheMicrophoneSuffix() {
        #expect(MicrophoneChoices.shortName("MacBook Air Microphone") == "MacBook Air")
        #expect(MicrophoneChoices.shortName("Quorbel Desk Mic") == "Quorbel Desk Mic")
        #expect(MicrophoneChoices.shortName(" Microphone") == " Microphone")
    }

    @Test func headsetSymbolsFollowTheName() {
        func symbol(_ name: String) -> String {
            MicrophoneChoices.symbol(for: AudioInputDevice(uid: name, name: name, transport: .bluetooth))
        }
        #expect(symbol("AirPods Max") == "airpodsmax" && symbol("AirPods") == "airpods")
        #expect(symbol("Zentrix Buds") == "headphones")
    }
}
