import SwiftUI

/// The colour tokens of one appearance (DESIGN 2.2 to 2.6). Light is warm paper; dark is plum ink with its own
/// chosen values, not an inversion. Views read it with `@Environment(\.hubPalette)`; `.hubTheme()` picks it.
public struct HubPalette: Sendable {
    public let isDark: Bool
    /// Increase Contrast: no ambient shadows or inner highlights, stronger strokes (DESIGN 6).
    public let highContrast: Bool
    /// Reduce Transparency or Increase Contrast: no canvas glows (DESIGN 7).
    public let showsGlow: Bool

    // Surfaces
    public let canvas: Color
    public let canvasGlow: Color
    public let canvasGlowWarm: Color
    public let sidebarTop: Color
    public let sidebarBottom: Color
    public let cardTop: Color
    public let card: Color
    public let highlight: Color
    public let inset: Color
    public let insetStroke: Color
    public let control: Color
    public let controlTop: Color
    public let controlBase: Color
    public let hairline: Color
    public let track: Color
    public let selection: Color
    public let selectionStroke: Color
    public let shadowNear: Color
    public let shadowFar: Color
    /// Neutral chip and tag fill.
    public let neutralWash: Color
    /// Segmented control track.
    public let segmentTrack: Color
    public let segmentSelected: Color
    public let warmCardTop: Color
    public let warmCardBottom: Color

    // Text
    public let text: Color
    public let text2: Color
    public let text3: Color

    // Accent and status
    public let accent: Color
    public let accentStrong: Color
    public let accentWash: Color
    public let peachMark: Color
    public let peachText: Color
    public let peachWash: Color
    public let good: Color
    public let goodText: Color
    public let goodWash: Color
    public let warn: Color
    public let warnText: Color
    public let warnWash: Color
    public let danger: Color
    public let dangerWash: Color

    // Data series (DESIGN 2.4): one meaning on every screen
    public let seriesWhisper: Color
    public let seriesCleanup: Color
    public let seriesOther: Color
    public let seriesDictionary: Color

    // Diff text (DESIGN 2.6)
    public let diffPane: Color
    public let diffRemoved: Color
    public let diffAdded: Color
    public let diffDictionary: Color

    /// Heatmap ramp (DESIGN 2.5): step 0 (no words) to step 5, "more" always furthest from the surface.
    public let ramp: [Color]
    /// Keycap cap gradient and its base (DESIGN 8.3).
    public let keycapTop: Color
    public let keycapBottom: Color
    public let keycapBase: Color
    public let keycapStroke: Color

    public static let light = HubPalette(
        isDark: false, highContrast: false, showsGlow: true,
        canvas: Color(hex: 0xFAF6F0),
        canvasGlow: Color(hex: 0xB9A8FF, alpha: 0.16),
        canvasGlowWarm: Color(hex: 0xFFAE94, alpha: 0.18),
        sidebarTop: Color(hex: 0xF2EBE1),
        sidebarBottom: Color(hex: 0xEDE5D9),
        cardTop: Color(hex: 0xFFFFFF),
        card: Color(hex: 0xFFFDFA),
        highlight: .white,
        inset: Color(hex: 0xF6F1EA),
        insetStroke: Color(hex: 0x6B4A2B, alpha: 0.07),
        control: Color(hex: 0xFFFFFF),
        controlTop: Color(hex: 0xFFFFFF),
        controlBase: Color(hex: 0xFBF7F2),
        hairline: Color(hex: 0x6B4A2B, alpha: 0.10),
        track: Color(hex: 0xF1EBE3),
        selection: Color(hex: 0xFFFFFF),
        selectionStroke: Color(hex: 0x6B4A2B, alpha: 0.06),
        shadowNear: Color(hex: 0x6A4426, alpha: 0.07),
        shadowFar: Color(hex: 0x6A4426, alpha: 0.075),
        neutralWash: Color(hex: 0x16122E, alpha: 0.055),
        segmentTrack: Color(hex: 0x6B4A2B, alpha: 0.06),
        segmentSelected: Color(hex: 0xFFFFFF),
        warmCardTop: Color(hex: 0xFFF3EC),
        warmCardBottom: Color(hex: 0xF6EEFF),
        text: Color(hex: 0x16122E),
        text2: Color(hex: 0x5A5366),
        text3: Color(hex: 0x696274),
        accent: Color(hex: 0x6A50E8),
        accentStrong: Color(hex: 0x5536D6),
        accentWash: Color(hex: 0x7F66F5, alpha: 0.12),
        peachMark: Color(hex: 0xF58A68),
        peachText: Color(hex: 0xB9482A),
        peachWash: Color(hex: 0xF58A68, alpha: 0.14),
        good: Color(hex: 0x2FB57F),
        goodText: Color(hex: 0x16774F),
        goodWash: Color(hex: 0x2FB57F, alpha: 0.13),
        warn: Color(hex: 0xEBA53A),
        warnText: Color(hex: 0x95600C),
        warnWash: Color(hex: 0xEBA53A, alpha: 0.15),
        danger: Color(hex: 0xC4352B),
        dangerWash: Color(hex: 0xE5484D, alpha: 0.10),
        seriesWhisper: Color(hex: 0x6A50F0),
        seriesCleanup: Color(hex: 0xE4643F),
        seriesOther: Color(hex: 0xADA4B4),
        seriesDictionary: Color(hex: 0x14A37A),
        diffPane: Color(hex: 0xFFFEFC),
        diffRemoved: Color(hex: 0xB4482A),
        diffAdded: Color(hex: 0x5B3FE2),
        diffDictionary: Color(hex: 0x0F7F5B),
        ramp: [Color(hex: 0xF3EEE6), Color(hex: 0xB4A2FF), Color(hex: 0x9D87FF),
               Color(hex: 0x7C60F4), Color(hex: 0x5A3DDF), Color(hex: 0x3A22B0)],
        keycapTop: .white,
        keycapBottom: Color(hex: 0xF4EEE6),
        keycapBase: Color(hex: 0xD9CFC2),
        keycapStroke: Color(hex: 0x6B4A2B, alpha: 0.14)
    )

    public static let dark = HubPalette(
        isDark: true, highContrast: false, showsGlow: true,
        canvas: Color(hex: 0x1A1620),
        canvasGlow: Color(hex: 0xB9A8FF, alpha: 0.08),
        canvasGlowWarm: Color(hex: 0xFFAE94, alpha: 0.07),
        sidebarTop: Color(hex: 0x231E2B),
        sidebarBottom: Color(hex: 0x1E1A25),
        cardTop: Color(hex: 0x27222F),
        card: Color(hex: 0x221E29),
        highlight: Color.white.opacity(0.09),
        inset: Color(hex: 0x2D2836),
        insetStroke: Color.white.opacity(0.06),
        control: Color(hex: 0x332D3C),
        controlTop: Color(hex: 0x36303F),
        controlBase: Color(hex: 0x2D2835),
        hairline: Color.white.opacity(0.075),
        track: Color(hex: 0x332D3C),
        selection: Color(hex: 0x2E2838),
        selectionStroke: Color.white.opacity(0.08),
        shadowNear: Color.black.opacity(0.35),
        shadowFar: Color.black.opacity(0.42),
        neutralWash: Color.white.opacity(0.07),
        segmentTrack: Color.white.opacity(0.05),
        segmentSelected: Color(hex: 0x3A3444),
        warmCardTop: Color(hex: 0x2E2538),
        warmCardBottom: Color(hex: 0x2A2028),
        text: Color(hex: 0xF6F1EB),
        text2: Color(hex: 0xB8AFC3),
        text3: Color(hex: 0x9A91A7),
        accent: Color(hex: 0x9C88FF),
        accentStrong: Color(hex: 0xC2B4FF),
        accentWash: Color(hex: 0x7F66F5, alpha: 0.20),
        peachMark: Color(hex: 0xFF9F84),
        peachText: Color(hex: 0xFFB9A2),
        peachWash: Color(hex: 0xF58A68, alpha: 0.20),
        good: Color(hex: 0x3FCB93),
        goodText: Color(hex: 0x7EE0B6),
        goodWash: Color(hex: 0x2FB57F, alpha: 0.20),
        warn: Color(hex: 0xF2B23A),
        warnText: Color(hex: 0xFFD58A),
        warnWash: Color(hex: 0xEBA53A, alpha: 0.20),
        danger: Color(hex: 0xFF8F84),
        dangerWash: Color(hex: 0xE5484D, alpha: 0.18),
        seriesWhisper: Color(hex: 0x8D78FF),
        seriesCleanup: Color(hex: 0xE2775A),
        seriesOther: Color(hex: 0x716979),
        seriesDictionary: Color(hex: 0x27AE7E),
        diffPane: Color(hex: 0x1E1A24),
        diffRemoved: Color(hex: 0xFF9F84),
        diffAdded: Color(hex: 0xA99AFF),
        diffDictionary: Color(hex: 0x4FD6A0),
        ramp: [Color(hex: 0x302A39), Color(hex: 0x5A4AB0), Color(hex: 0x6A57D8),
               Color(hex: 0x806BF5), Color(hex: 0xA391FF), Color(hex: 0xD2C8FF)],
        keycapTop: Color(hex: 0x413A4C),
        keycapBottom: Color(hex: 0x332D3D),
        keycapBase: Color(hex: 0x16131B),
        keycapStroke: Color.white.opacity(0.08)
    )

    /// The palette for an appearance and the accessibility display settings.
    public static func resolve(dark: Bool, increaseContrast: Bool = false, reduceTransparency: Bool = false) -> HubPalette {
        let base = dark ? HubPalette.dark : HubPalette.light
        guard increaseContrast || reduceTransparency else { return base }
        return base.adjusted(increaseContrast: increaseContrast, reduceTransparency: reduceTransparency)
    }

    private func adjusted(increaseContrast: Bool, reduceTransparency: Bool) -> HubPalette {
        let strong = isDark ? Color.white.opacity(0.25) : Color(hex: 0x6B4A2B, alpha: 0.25)
        return HubPalette(
            isDark: isDark, highContrast: increaseContrast, showsGlow: false,
            canvas: canvas, canvasGlow: .clear, canvasGlowWarm: .clear,
            sidebarTop: sidebarTop, sidebarBottom: sidebarBottom, cardTop: cardTop, card: card,
            highlight: increaseContrast ? .clear : highlight,
            inset: inset, insetStroke: increaseContrast ? strong : insetStroke,
            control: control, controlTop: controlTop, controlBase: controlBase,
            hairline: increaseContrast ? strong : hairline, track: track,
            selection: selection, selectionStroke: increaseContrast ? strong : selectionStroke,
            shadowNear: shadowNear, shadowFar: increaseContrast ? .clear : shadowFar,
            neutralWash: neutralWash, segmentTrack: segmentTrack, segmentSelected: segmentSelected,
            warmCardTop: warmCardTop, warmCardBottom: warmCardBottom,
            text: text, text2: text2, text3: text3,
            accent: accent, accentStrong: accentStrong, accentWash: accentWash,
            peachMark: peachMark, peachText: peachText, peachWash: peachWash,
            good: good, goodText: goodText, goodWash: goodWash,
            warn: warn, warnText: warnText, warnWash: warnWash,
            danger: danger, dangerWash: dangerWash,
            seriesWhisper: seriesWhisper, seriesCleanup: seriesCleanup, seriesOther: seriesOther,
            seriesDictionary: seriesDictionary,
            diffPane: diffPane, diffRemoved: diffRemoved, diffAdded: diffAdded, diffDictionary: diffDictionary,
            ramp: ramp, keycapTop: keycapTop, keycapBottom: keycapBottom, keycapBase: keycapBase,
            keycapStroke: increaseContrast ? strong : keycapStroke
        )
    }
}

private struct HubPaletteKey: EnvironmentKey {
    static let defaultValue = HubPalette.light
}

extension EnvironmentValues {
    /// The Hub's colour tokens. Set by `.hubTheme()` from the colour scheme and accessibility settings.
    public var hubPalette: HubPalette {
        get { self[HubPaletteKey.self] }
        set { self[HubPaletteKey.self] = newValue }
    }
}

/// Resolves the palette from the colour scheme, Increase Contrast and Reduce Transparency.
private struct HubThemeModifier: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        content.environment(\.hubPalette, HubPalette.resolve(dark: scheme == .dark,
                                                             increaseContrast: contrast == .increased,
                                                             reduceTransparency: reduceTransparency))
    }
}

extension View {
    /// Applies the Hub palette for the current appearance. Put it once at the root of each Hub window.
    public func hubTheme() -> some View { modifier(HubThemeModifier()) }
}
