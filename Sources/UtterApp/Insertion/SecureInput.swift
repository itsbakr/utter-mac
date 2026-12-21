// Adapted from Yap Sources/Services/SecureInput.swift, MIT, Copyright (c) 2026 Frigade, Inc.
import AppKit
import Carbon
import IOKit

/// Secure Event Input blocks synthetic keystrokes system-wide: while it is on, a posted Cmd+V vanishes.
enum SecureInput {
    static var isEnabled: Bool { IsSecureEventInputEnabled() }

    static func holderPID() -> pid_t? {
        guard isEnabled else { return nil }
        // The property lives on the registry root, not under IOResources.
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        guard root != 0 else { return nil }
        defer { IOObjectRelease(root) }

        guard let property = IORegistryEntryCreateCFProperty(root, "IOConsoleUsers" as CFString,
                                                             kCFAllocatorDefault, 0)?.takeRetainedValue(),
              let sessions = property as? [[String: Any]]
        else { return nil }

        for session in sessions {
            if let pid = session["kCGSSessionSecureInputPID"] as? Int, pid != 0 { return pid_t(pid) }
        }
        return nil
    }

    /// A hint only: the PID can be wrong when a background process turned secure input on.
    static func holderName() -> String? {
        guard let pid = holderPID() else { return nil }
        return NSRunningApplication(processIdentifier: pid)?.localizedName ?? "pid \(pid)"
    }
}
