import AppKit
import SwiftUI

/// Installed app icons by bundle ID, looked up once through Launch Services and kept for the session.
@MainActor
public enum AppIconCache {
    private static var icons: [String: NSImage] = [:]
    private static var names: [String: String] = [:]

    /// The app's icon, or the generic app icon when the app is not installed.
    public static func icon(bundleID: String?) -> NSImage {
        guard let bundleID, !bundleID.isEmpty else { return generic }
        if let icon = icons[bundleID] { return icon }
        let icon = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            .map { NSWorkspace.shared.icon(forFile: $0.path) } ?? generic
        icons[bundleID] = icon
        return icon
    }

    /// The app's display name from Launch Services, nil when it is not installed.
    public static func name(bundleID: String) -> String? {
        if let name = names[bundleID] { return name }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        names[bundleID] = name
        return name
    }

    private static let generic: NSImage = NSWorkspace.shared.icon(for: .applicationBundle)
}

/// A real app icon by bundle ID at a given size (DESIGN 8.8: 30 on Home rows, 26 in History, 22 overlapping in
/// Styles). Decorative: rows name the app in text.
public struct AppIconView: View {
    let bundleID: String?
    let size: CGFloat

    public init(bundleID: String?, size: CGFloat = 28) {
        self.bundleID = bundleID
        self.size = size
    }

    public var body: some View {
        Image(nsImage: AppIconCache.icon(bundleID: bundleID))
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// Several app icons overlapping, each with a card-coloured ring (Styles cards, "Never dictate into").
public struct AppIconStack: View {
    @Environment(\.hubPalette) private var p
    let bundleIDs: [String]
    let size: CGFloat

    public init(bundleIDs: [String], size: CGFloat = 22) {
        self.bundleIDs = bundleIDs
        self.size = size
    }

    public var body: some View {
        HStack(spacing: -size * 0.3) {
            ForEach(bundleIDs, id: \.self) { id in
                AppIconView(bundleID: id, size: size)
                    .background(Circle().fill(p.cardTop).padding(size * 0.08))
            }
        }
        .accessibilityHidden(true)
    }
}
