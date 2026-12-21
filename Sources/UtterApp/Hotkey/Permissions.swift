import AppKit
import AVFoundation
import ApplicationServices

/// Accessibility, Input Monitoring and Microphone checks and requests (SPEC 8.2).
enum Permissions {
    static func accessibilityTrusted(prompt: Bool) -> Bool {
        // kAXTrustedCheckOptionPrompt is a C global var that Swift 6 rejects; this is its value.
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": prompt] as CFDictionary)
    }
    static func inputMonitoringGranted() -> Bool { CGPreflightListenEventAccess() }
    static func requestInputMonitoring() -> Bool { CGRequestListenEventAccess() }
    static var microphoneStatus: AVAuthorizationStatus { AVCaptureDevice.authorizationStatus(for: .audio) }
    static func requestMicrophone() async -> Bool { await AVCaptureDevice.requestAccess(for: .audio) }

    @MainActor static func openSettings(_ pane: Pane) {
        guard let url = pane.url else { return }
        NSWorkspace.shared.open(url)
    }

    enum Pane: String {
        case accessibility = "Privacy_Accessibility", inputMonitoring = "Privacy_ListenEvent", microphone = "Privacy_Microphone"

        var url: URL? { URL(string: "x-apple.systempreferences:com.apple.preference.security?\(rawValue)") }
    }

    static var accessibilityTrusted: Bool { AXIsProcessTrusted() }
    static var microphoneAuthorized: Bool { microphoneStatus == .authorized }

    /// Shows the system Accessibility prompt; when still untrusted and `openPane`, opens the pane as well.
    @MainActor @discardableResult
    static func requestAccessibility(openPane: Bool = true) -> Bool {
        if accessibilityTrusted(prompt: true) { return true }
        if openPane { openSettings(.accessibility) }
        return false
    }

    /// Asks once when undetermined; when denied or restricted only the System Settings pane can change it.
    @MainActor
    static func requestMicrophoneOrOpenSettings() async -> Bool {
        switch microphoneStatus {
        case .authorized:
            return true
        case .notDetermined:
            return await requestMicrophone()
        default:
            openSettings(.microphone)
            return false
        }
    }

    struct Snapshot: Sendable, Equatable {
        var accessibility: Bool
        var inputMonitoring: Bool
        var microphone: AVAuthorizationStatus
    }

    /// Never prompts.
    static func snapshot() -> Snapshot {
        Snapshot(accessibility: accessibilityTrusted, inputMonitoring: inputMonitoringGranted(),
                 microphone: microphoneStatus)
    }
}
