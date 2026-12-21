import Foundation
import Testing
@testable import UtterCore

/// Which microphone a take records from (SPEC 5.12). Device names and UIDs are made up.
@Suite struct InputDeviceChooserTests {
    private let builtIn = AudioInputDevice(uid: "builtin", name: "MacBook Microphone", transport: .builtIn)
    private let headset = AudioInputDevice(uid: "bt:headset", name: "Zentrix Buds", transport: .bluetooth)
    private let usb = AudioInputDevice(uid: "usb:desk", name: "Quorbel Desk Mic", transport: .usb)
    private let virtual = AudioInputDevice(uid: "virtual:loop", name: "Plinth Loop", transport: .virtual, inputChannels: 2)
    private let aggregate = AudioInputDevice(uid: "aggregate:1", name: "Plinth Deck", transport: .aggregate)

    private func choose(_ devices: [AudioInputDevice], defaultUID: String?, selected: String? = nil,
                        preferBuiltIn: Bool = true, lidClosed: Bool = false) -> InputDeviceChooser.Choice {
        InputDeviceChooser.choose(devices: devices, defaultUID: defaultUID, selectedUID: selected,
                                  preferBuiltIn: preferBuiltIn, clamshellClosed: lidClosed)
    }

    @Test func noSelectionFollowsTheDefault() {
        #expect(choose([builtIn, usb], defaultUID: usb.uid) == .init(device: nil, reason: .systemDefault))
    }

    @Test func aConnectedSelectionWins() {
        #expect(choose([builtIn, headset, usb], defaultUID: headset.uid, selected: usb.uid)
            == .init(device: usb, reason: .selected))
    }

    @Test func aMissingSelectionFallsBack() {
        #expect(choose([builtIn], defaultUID: builtIn.uid, selected: usb.uid)
            == .init(device: nil, reason: .selectedMissing))
        // The fallback still prefers the built-in mic over a Bluetooth default.
        #expect(choose([builtIn, headset], defaultUID: headset.uid, selected: usb.uid)
            == .init(device: builtIn, reason: .selectedMissing))
    }

    @Test func bluetoothDefaultPrefersTheBuiltInMicWithTheLidOpen() {
        #expect(choose([builtIn, headset], defaultUID: headset.uid) == .init(device: builtIn, reason: .preferredBuiltIn))
    }

    @Test func lidClosedKeepsTheBluetoothDefault() {
        #expect(choose([builtIn, headset], defaultUID: headset.uid, lidClosed: true)
            == .init(device: nil, reason: .systemDefault))
    }

    @Test func noBuiltInMicOrPreferenceOffKeepsTheDefault() {
        #expect(choose([headset, usb], defaultUID: headset.uid) == .init(device: nil, reason: .systemDefault))
        #expect(choose([builtIn, headset], defaultUID: headset.uid, preferBuiltIn: false)
            == .init(device: nil, reason: .systemDefault))
    }

    @Test func anExplicitBluetoothSelectionIsRespected() {
        #expect(choose([builtIn, headset], defaultUID: builtIn.uid, selected: headset.uid)
            == .init(device: headset, reason: .selected))
    }

    @Test func virtualAndAggregateDevicesAreNeverAutoChosen() {
        // A Bluetooth default with no built-in mic: the virtual and aggregate devices are not picked for it.
        #expect(choose([virtual, aggregate, headset], defaultUID: headset.uid) == .init(device: nil, reason: .systemDefault))
        #expect(choose([virtual, builtIn], defaultUID: virtual.uid) == .init(device: nil, reason: .systemDefault))
        #expect(choose([virtual], defaultUID: nil, selected: virtual.uid) == .init(device: virtual, reason: .selected))
    }

    @Test func zeroChannelDevicesAreIgnored() {
        var silent = usb
        silent.inputChannels = 0
        #expect(choose([builtIn, silent], defaultUID: builtIn.uid, selected: silent.uid)
            == .init(device: nil, reason: .selectedMissing))
        var deafBuiltIn = builtIn
        deafBuiltIn.inputChannels = 0
        #expect(choose([deafBuiltIn, headset], defaultUID: headset.uid) == .init(device: nil, reason: .systemDefault))
    }

    @Test func theDefaultFlagStandsInForAMissingDefaultUID() {
        var flagged = headset
        flagged.isDefault = true
        #expect(choose([builtIn, flagged], defaultUID: nil) == .init(device: builtIn, reason: .preferredBuiltIn))
    }

    @Test func statusNamesTheDeviceInUse() {
        let snapshot = InputDeviceSnapshot(devices: [builtIn, headset], defaultUID: headset.uid)
        let preferred = InputDeviceStatus(snapshot: snapshot,
                                          choice: InputDeviceChooser.choose(snapshot, selectedUID: nil, preferBuiltIn: true))
        #expect(preferred.inUse == builtIn && !preferred.inUseIsBluetooth)
        #expect(preferred.defaultDevice == headset)
        let following = InputDeviceStatus(snapshot: snapshot,
                                          choice: InputDeviceChooser.choose(snapshot, selectedUID: nil, preferBuiltIn: false))
        #expect(following.inUse == headset && following.inUseIsBluetooth)
        #expect(InputDeviceStatus().inUse == nil && !InputDeviceStatus().inUseIsBluetooth)
    }

    @Test func newSettingsDecodeOverAnOldBlob() {
        let old = Data(#"{"triggerSide":"left","pasteLastEnabled":false}"#.utf8)
        let settings = Settings.decode(old)
        #expect(settings.inputDeviceUID == nil && settings.inputDeviceName == nil && settings.preferBuiltInMic)
        #expect(settings.undoCleanupEnabled && settings.undoCleanupChord == .undoCleanupDefault)
        #expect(settings.gestureConfig.undoCleanup == .undoCleanupDefault)

        var picked = Settings()
        picked.inputDeviceUID = usb.uid
        picked.inputDeviceName = usb.name
        picked.undoCleanupEnabled = false
        let decoded = Settings.decode(picked.encoded())
        #expect(decoded == picked && decoded.gestureConfig.undoCleanup == nil)
    }
}
