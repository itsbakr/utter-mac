import SwiftUI

/// Type roles (DESIGN 3). Each role is named for the macOS text style whose default size it uses, set as a fixed
/// SF Pro size: on macOS the text style fonts add about 2 pt of leading per line, which the dense rows and stat
/// tiles of the design do not have. Numbers always add `.monospacedDigit()`. Nothing is set below 10 pt.
public enum HubFont {
    /// SF Rounded bold for display figures: 60 (plate), 34 to 40 (card heroes), 28 to 32 (stat tiles).
    public static func display(_ size: CGFloat) -> Font { .system(size: size, weight: .bold, design: .rounded) }
    /// Unit after a display figure ("min", "days", "words"), SF Rounded semibold.
    public static func displayUnit(_ size: CGFloat = 14) -> Font { .system(size: size, weight: .semibold, design: .rounded) }

    /// 24 bold rounded: the inline large toolbar title, the greeting, empty-state headlines.
    public static var title: Font { .system(size: 24, weight: .bold, design: .rounded) }
    /// 17 bold rounded (`.title2`): History detail app name.
    public static var title2: Font { .system(size: 17, weight: .bold, design: .rounded) }
    /// 15 bold rounded (`.title3`): suggestion and tip headlines.
    public static var title3: Font { .system(size: 15, weight: .bold, design: .rounded) }
    /// 15 semibold (`.title3`): pane section headlines.
    public static var title3Plain: Font { .system(size: 15, weight: .semibold) }
    /// 13 semibold (`.headline`): card titles, row titles, table values.
    public static var headline: Font { .system(size: 13, weight: .semibold) }
    /// 13 regular (`.body`): take previews, settings rows.
    public static var body: Font { .system(size: 13) }
    public static var bodyMedium: Font { .system(size: 13, weight: .medium) }
    public static var bodySemibold: Font { .system(size: 13, weight: .semibold) }
    /// 12 (`.callout`): previews, descriptions, buttons.
    public static var callout: Font { .system(size: 12) }
    public static var calloutMedium: Font { .system(size: 12, weight: .medium) }
    public static var calloutSemibold: Font { .system(size: 12, weight: .semibold) }
    /// 11 (`.subheadline`): meta lines, legends, captions.
    public static var subheadline: Font { .system(size: 11) }
    public static var subheadlineMedium: Font { .system(size: 11, weight: .medium) }
    public static var subheadlineSemibold: Font { .system(size: 11, weight: .semibold) }
    /// 10 medium (`.footnote`): axis labels, tags, the smallest text.
    public static var footnote: Font { .system(size: 10, weight: .medium) }
    public static var footnoteSemibold: Font { .system(size: 10, weight: .semibold) }
    /// 10 semibold, set uppercase with 0.7 tracking by `Eyebrow`.
    public static var eyebrow: Font { .system(size: 10, weight: .semibold) }
    /// Keycap labels, SF Rounded semibold.
    public static func keycap(compact: Bool = false) -> Font {
        .system(size: compact ? 10 : 11, weight: .semibold, design: .rounded)
    }
    /// Shortcut hint inside a button ("Copy ⌘C").
    public static var shortcutHint: Font { .system(size: 10.5, weight: .medium) }
}
