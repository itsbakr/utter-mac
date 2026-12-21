import Foundation
import os
import ServiceManagement
import UtterCore

@MainActor
enum LaunchAtLogin {
    static var status: SMAppService.Status { SMAppService.mainApp.status }

    /// Registers or unregisters the running app. Only an installed copy (an .app in ~/Applications or
    /// /Applications) is registered, so a build run from dist/ or .build never becomes the login item.
    /// Returns false when registration failed or the copy is not installed. `.requiresApproval` counts as success:
    /// show `openLoginItemsSettings()` for it.
    @discardableResult static func setEnabled(_ enabled: Bool) -> Bool {
        let service = SMAppService.mainApp
        do {
            if enabled {
                guard isInstalledCopy else {
                    log.info("Launch at login skipped: not running from an Applications folder")
                    return false
                }
                if service.status != .enabled { try service.register() }
            } else if service.status == .enabled || service.status == .requiresApproval {
                try service.unregister()
            }
            return true
        } catch {
            log.error("Launch at login \(enabled ? "register" : "unregister", privacy: .public) failed: \((error as NSError).code, privacy: .public)")
            return false
        }
    }

    static var needsApproval: Bool { status == .requiresApproval }

    static func openLoginItemsSettings() { SMAppService.openSystemSettingsLoginItems() }

    /// The running bundle is an .app directly inside ~/Applications or /Applications.
    static var isInstalledCopy: Bool {
        let bundle = Bundle.main.bundleURL.resolvingSymlinksInPath()
        guard bundle.pathExtension == "app" else { return false }
        let parent = bundle.deletingLastPathComponent().path
        let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path
        return parent == home || parent == "/Applications"
    }

    private static let log = Logger(subsystem: AppIdentity.bundleID, category: "launch-at-login")
}
