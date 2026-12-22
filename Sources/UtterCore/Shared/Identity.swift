import Foundation

/// The app name and bundle ID live here and in scripts/app-identity.env. A rename edits both.
public enum AppIdentity {
    public static let name = "Yapnip"
    // Stable across the Utter → Yapnip rename for Keychain access, preferences and login items.
    public static let bundleID = "io.github.itsbakr.utter"
    public static let fallbackVersion = "0.2.0"

    public static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? fallbackVersion
    }

    /// Groq's Cloudflare blocks some default client User-Agents, so every request sends this one.
    public static var userAgent: String { "\(name)/\(version) (macOS)" }

    /// Written into `eventSourceUserData` of every CGEvent Yapnip posts, so its own tap ignores them.
    public static let syntheticEventTag: Int64 = 0x5554_5452
}
