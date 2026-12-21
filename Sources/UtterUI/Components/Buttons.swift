import SwiftUI

/// Push buttons (DESIGN 8.4): prominent (the button gradient with an inner highlight), bordered (warm white with
/// a hairline and contact shadow) and danger (bordered with its label in `danger`). Radius 8, 28 high; compact is
/// radius 7, 26 high. Use with `HubButtonLabel` for the symbol, title, shortcut hint and menu chevron.
public struct HubButtonStyle: ButtonStyle {
    public enum Kind: Sendable { case prominent, bordered, danger }

    let kind: Kind
    let compact: Bool

    public init(_ kind: Kind = .bordered, compact: Bool = false) {
        self.kind = kind
        self.compact = compact
    }

    public func makeBody(configuration: Configuration) -> some View {
        HubButtonBody(configuration: configuration, kind: kind, compact: compact)
    }
}

extension ButtonStyle where Self == HubButtonStyle {
    public static var hubProminent: HubButtonStyle { HubButtonStyle(.prominent) }
    public static var hubBordered: HubButtonStyle { HubButtonStyle(.bordered) }
    public static var hubDanger: HubButtonStyle { HubButtonStyle(.danger) }
    public static func hub(_ kind: HubButtonStyle.Kind, compact: Bool = false) -> HubButtonStyle {
        HubButtonStyle(kind, compact: compact)
    }
}

private struct HubButtonBody: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.isEnabled) private var isEnabled
    let configuration: ButtonStyleConfiguration
    let kind: HubButtonStyle.Kind
    let compact: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: compact ? HubRadius.buttonCompact : HubRadius.button, style: .continuous)
        configuration.label
            .font(HubFont.calloutSemibold)
            .foregroundStyle(kind == .prominent ? Color.white : kind == .danger ? p.danger : p.text)
            .environment(\.hubOnAccent, kind == .prominent)
            .padding(.horizontal, compact ? 10 : 12)
            .frame(height: compact ? 26 : 28)
            .background {
                if kind == .prominent {
                    ZStack {
                        shape.fill(LinearGradient(colors: [HubBrand.buttonTop, HubBrand.buttonBase], startPoint: .top, endPoint: .bottom))
                            .shadow(color: HubBrand.plateShadow.opacity(p.isDark ? 0.5 : 0.32), radius: 4, y: 2)
                        shape.inset(by: 0.5).strokeBorder(
                            LinearGradient(colors: [Color.white.opacity(p.highContrast ? 0 : 0.45), .clear], startPoint: .top, endPoint: .center),
                            lineWidth: 1)
                    }
                } else {
                    ZStack {
                        shape.fill(LinearGradient(colors: [p.controlTop, p.controlBase], startPoint: .top, endPoint: .bottom))
                            .shadow(color: p.shadowNear, radius: 1, y: 1)
                        shape.strokeBorder(p.hairline, lineWidth: 1)
                        shape.inset(by: 1).strokeBorder(LinearGradient(colors: [p.highlight, .clear], startPoint: .top, endPoint: .center),
                                                        lineWidth: 1)
                    }
                }
            }
            .overlay {
                if configuration.isPressed { shape.fill(Color.black.opacity(p.isDark ? 0.18 : 0.08)) }
            }
            .opacity(isEnabled ? 1 : 0.5)
            .contentShape(shape)
            .fixedSize()
    }
}

/// The content of a Hub button: symbol, title, an optional shortcut hint and a menu chevron.
public struct HubButtonLabel: View {
    let title: String
    let symbol: String?
    let shortcut: String?
    let menu: Bool

    public init(_ title: String, symbol: String? = nil, shortcut: String? = nil, menu: Bool = false) {
        self.title = title
        self.symbol = symbol
        self.shortcut = shortcut
        self.menu = menu
    }

    public var body: some View {
        HStack(spacing: 6) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).accessibilityHidden(true)
            }
            Text(title)
            if let shortcut { OnAccentShortcutHint(text: shortcut) }
            if menu {
                Image(systemName: "chevron.down").font(.system(size: 8.5, weight: .bold)).opacity(0.6).accessibilityHidden(true)
            }
        }
    }
}

private struct OnAccentShortcutHint: View {
    @Environment(\.hubOnAccent) private var onAccent
    let text: String
    var body: some View { ShortcutHint(text, onAccent: onAccent) }
}

/// Square icon button, 26 to 28, radius 7, for overflow menus and narrow layouts (DESIGN 8.4). Give the button
/// an accessibility label and a help tag.
public struct HubIconButtonStyle: ButtonStyle {
    let size: CGFloat

    public init(size: CGFloat = 28) {
        self.size = size
    }

    public func makeBody(configuration: Configuration) -> some View {
        HubIconButtonBody(configuration: configuration, size: size)
    }
}

extension ButtonStyle where Self == HubIconButtonStyle {
    public static var hubIcon: HubIconButtonStyle { HubIconButtonStyle() }
    public static func hubIcon(size: CGFloat) -> HubIconButtonStyle { HubIconButtonStyle(size: size) }
}

private struct HubIconButtonBody: View {
    @Environment(\.hubPalette) private var p
    let configuration: ButtonStyleConfiguration
    let size: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: HubRadius.buttonCompact, style: .continuous)
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(p.text2)
            .frame(width: size, height: size)
            .background {
                shape.fill(p.control).shadow(color: p.shadowNear, radius: 1, y: 1)
                    .overlay(shape.strokeBorder(p.hairline, lineWidth: 1))
            }
            .overlay { if configuration.isPressed { shape.fill(Color.black.opacity(0.08)) } }
            .contentShape(shape)
    }
}

/// A plain button for list rows and footer actions: dims while pressed, and to 40% when disabled, since its
/// label sets its own colours.
public struct HubPlainButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        HubPlainBody(configuration: configuration)
    }
}

private struct HubPlainBody: View {
    @Environment(\.isEnabled) private var isEnabled
    let configuration: ButtonStyleConfiguration

    var body: some View {
        configuration.label
            .contentShape(Rectangle())
            .opacity(!isEnabled ? 0.4 : configuration.isPressed ? 0.7 : 1)
    }
}

extension ButtonStyle where Self == HubPlainButtonStyle {
    public static var hubPlain: HubPlainButtonStyle { HubPlainButtonStyle() }
}

private struct HubOnAccentKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True inside a prominent button: shortcut hints switch to white at 72%.
    public var hubOnAccent: Bool {
        get { self[HubOnAccentKey.self] }
        set { self[HubOnAccentKey.self] = newValue }
    }
}
