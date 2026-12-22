import AppKit
import SwiftUI

/// Spacing scale (DESIGN 4).
public enum HubSpace {
    public static let xxs: CGFloat = 4
    public static let xs: CGFloat = 8
    public static let s: CGFloat = 12
    public static let m: CGFloat = 16
    public static let l: CGFloat = 20
    public static let xl: CGFloat = 24
    public static let xxl: CGFloat = 32
    /// Card padding; dense cards and stat tiles use 14.
    public static let card: CGFloat = 18
    public static let cardDense: CGFloat = 14
    /// Gap between cards; the Home hero row uses 12.
    public static let cardGap: CGFloat = 16
}

/// Corner radii (DESIGN 5). All rounded rectangles use the continuous style.
public enum HubRadius {
    public static let window: CGFloat = 16
    public static let plate: CGFloat = 20
    public static let card: CGFloat = 16
    public static let sidebar: CGFloat = 14
    public static let well: CGFloat = 12
    public static let row: CGFloat = 10
    public static let button: CGFloat = 8
    public static let buttonCompact: CGFloat = 7
    public static let keycap: CGFloat = 5
    /// Icon tiles round at 0.3 of their size.
    public static func tile(_ size: CGFloat) -> CGFloat { size * 0.3 }
}

/// Window and page grid (DESIGN 4).
public enum HubLayout {
    public static let defaultWindow = CGSize(width: 1180, height: 780)
    public static let minimumWindow = CGSize(width: 1040, height: 700)
    /// Below this window width pages switch to their narrow layout.
    public static let narrowWindowWidth: CGFloat = 1100
    /// Sidebar column, including its 8 pt inset.
    public static let sidebarWidth: CGFloat = 244
    public static let sidebarInset: CGFloat = 8
    /// Content margins.
    public static let leadingMargin: CGFloat = 28
    public static let trailingMargin: CGFloat = 24
    public static let bottomMargin: CGFloat = 24
    /// Toolbar row: 12 top, 44 high; content starts 14 below it.
    public static let toolbarTop: CGFloat = 12
    public static let toolbarHeight: CGFloat = 44
    public static let contentTop: CGFloat = 14

    /// Content width that corresponds to the narrow window threshold.
    public static var narrowContentWidth: CGFloat {
        narrowWindowWidth - sidebarWidth - leadingMargin - trailingMargin
    }
}

/// The size a page's content gets inside its margins, under the toolbar. Pages that fill the window (Home,
/// History) size their flexible cards from it; inside a scroll view it is the visible size, not the content size.
public struct HubViewport: Sendable, Equatable {
    public var width: CGFloat
    public var height: CGFloat

    public init(width: CGFloat, height: CGFloat) {
        self.width = width
        self.height = height
    }

    /// The viewport of a window of `size` in the reference layout (sidebar, toolbar row and margins removed).
    public init(window size: CGSize) {
        width = size.width - HubLayout.sidebarWidth - HubLayout.leadingMargin - HubLayout.trailingMargin
        height = size.height - HubLayout.toolbarTop - HubLayout.toolbarHeight - HubLayout.contentTop
            - HubLayout.bottomMargin
    }

    /// True below the 1100 pt window width (DESIGN 4: narrower side columns, fewer stat tiles).
    public var isNarrow: Bool { width < HubLayout.narrowContentWidth - 0.5 }

    public static let reference = HubViewport(window: HubLayout.defaultWindow)
}

private struct HubViewportKey: EnvironmentKey {
    static let defaultValue = HubViewport.reference
}

private struct HubRenderModeKey: EnvironmentKey {
    static let defaultValue = false
}

private struct HubBrandIconKey: EnvironmentKey {
    static var defaultValue: NSImage? { nil }
}

extension EnvironmentValues {
    /// The page content's visible size, set by the page container.
    public var hubViewport: HubViewport {
        get { self[HubViewportKey.self] }
        set { self[HubViewportKey.self] = newValue }
    }

    /// True when drawing into an image (yapnip-render): views that AppKit backs (text fields, system switches,
    /// lists, scroll views, toolbars) are replaced by drawn stand-ins of the same size.
    public var hubRenderMode: Bool {
        get { self[HubRenderModeKey.self] }
        set { self[HubRenderModeKey.self] = newValue }
    }

    /// The app icon for the sidebar brand row: `NSApp.applicationIconImage` in the app, the brand PNG in renders.
    public var hubBrandIcon: NSImage? {
        get { self[HubBrandIconKey.self] }
        set { self[HubBrandIconKey.self] = newValue }
    }
}
