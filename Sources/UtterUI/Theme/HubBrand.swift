import SwiftUI

extension Color {
    /// An sRGB colour from a 0xRRGGBB literal, the form the design tokens are written in (DESIGN 2).
    public init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: alpha)
    }
}

/// Brand colours shared by both appearances (DESIGN 2.1). The plate is the app icon's violet surface; the
/// voice bars run white to peach.
public enum HubBrand {
    public static let peach = Color(hex: 0xFFAE94)
    public static let peachLight = Color(hex: 0xFFE9E1)
    public static let ink = Color(hex: 0x16122E)
    public static let lilac = Color(hex: 0xB9A8FF)
    /// Prominent button, selected scope chip, switch on.
    public static let buttonTop = Color(hex: 0x8C75FF)
    public static let buttonBase = Color(hex: 0x5F43E2)
    /// The plate's own shadow and the prominent button shadow.
    public static let plateShadow = Color(hex: 0x4A2FD0)
    /// Spoken marks on the plate (talk card, spoken chips).
    public static let plateTop = Color(hex: 0x8A72FA)
    public static let plateMid = Color(hex: 0x5A3EDB)
    /// "Words by hour" and other labels on the plate.
    public static let onPlateLabel = Color(hex: 0xD6CCFF)
    /// Voice bars, top to bottom.
    public static let voiceBar: [Color] = [Color(hex: 0xFFFDFB), Color(hex: 0xFFE2D6), peach]
    /// Small voice bars on spoken marks.
    public static let voiceBarSmall: [Color] = [.white, Color(hex: 0xFFF1EA), peach]

    /// The plate gradient, top-left to bottom-right (DESIGN 2.1).
    public static func plateStops(dark: Bool) -> [Gradient.Stop] {
        [
            .init(color: dark ? Color(hex: 0x7A62F0) : Color(hex: 0x8A72FA), location: 0),
            .init(color: dark ? Color(hex: 0x4F34CF) : Color(hex: 0x5A3EDB), location: 0.45),
            .init(color: dark ? Color(hex: 0x24166F) : Color(hex: 0x2A1A86), location: 1),
        ]
    }
}

/// Icon tile gradients, top to bottom (DESIGN 2.7). One tile per concept everywhere.
public enum HubTile: String, Sendable, CaseIterable {
    case violet, coral, blue, mint, amber, rose, teal, indigo, slate, plate

    public var colors: [Color] {
        switch self {
        case .violet: [Color(hex: 0x9C87FF), Color(hex: 0x6247E6)]
        case .coral: [Color(hex: 0xFFBDA4), Color(hex: 0xF27E5B)]
        case .blue: [Color(hex: 0x74BCFF), Color(hex: 0x3A82E6)]
        case .mint: [Color(hex: 0x62D9A8), Color(hex: 0x23A574)]
        case .amber: [Color(hex: 0xFFD27A), Color(hex: 0xEDA02C)]
        case .rose: [Color(hex: 0xFF97BA), Color(hex: 0xE35A8D)]
        case .teal: [Color(hex: 0x74D9E6), Color(hex: 0x2397B4)]
        case .indigo: [Color(hex: 0x8FA2FF), Color(hex: 0x4A5BDB)]
        case .slate: [Color(hex: 0xB3ACBE), Color(hex: 0x7D748A)]
        case .plate: [HubBrand.plateTop, HubBrand.plateMid]
        }
    }

    public var top: Color { colors[0] }
    public var bottom: Color { colors[1] }
}

/// The pill and the resting bar use one ink in both appearances (DESIGN 2.8).
public enum HubPillInk {
    public static let top = Color(hex: 0x29223F)
    public static let base = Color(hex: 0x17132A)
    public static let stroke = Color(hex: 0xA897FF)
    public static let text = Color.white.opacity(0.94)
    public static let text2 = Color.white.opacity(0.66)
    public static let good = Color(hex: 0x5BD9A4)
    public static let warn = Color(hex: 0xFFC560)
    public static let info = Color(hex: 0xC2B4FF)
    public static let commandTop = Color(hex: 0x8A72FA)
    public static let commandBase = Color(hex: 0x4A2FD0)
    public static let stopTop = Color(hex: 0xFFC6B3)
    public static let stopSquare = Color(hex: 0x241B3C)
}
