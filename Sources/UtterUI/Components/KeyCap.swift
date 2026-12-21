import SwiftUI

/// A physical key: top-lit cap on a solid base 1.5 pt below, SF Rounded 11 semibold, 20 high (16 compact)
/// (DESIGN 8.3). One cap per key: Control-Option-V is three caps (`KeyCombo`).
public struct KeyCap: View {
    @Environment(\.hubPalette) private var p
    let label: String
    let detail: String?
    let compact: Bool
    let onPlate: Bool

    /// `detail` is a smaller second word on the same cap ("⌥ right"); `onPlate` draws a translucent cap for
    /// violet surfaces.
    public init(_ label: String, detail: String? = nil, compact: Bool = false, onPlate: Bool = false) {
        self.label = label
        self.detail = detail
        self.compact = compact
        self.onPlate = onPlate
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: HubRadius.keycap, style: .continuous)
        HStack(spacing: 3) {
            Text(label).font(HubFont.keycap(compact: compact))
            if let detail {
                Text(detail).font(.system(size: 10, weight: .semibold, design: .rounded)).opacity(0.75)
            }
        }
        .foregroundStyle(onPlate ? Color.white : p.text)
        .padding(.horizontal, compact ? 4 : 6)
        .frame(minWidth: compact ? 16 : 20)
        .frame(height: compact ? 16 : 20)
        .background {
            if onPlate {
                shape.fill(Color.white.opacity(0.16)).overlay(shape.strokeBorder(Color.white.opacity(0.22), lineWidth: 1))
            } else {
                ZStack {
                    shape.fill(p.keycapBase).offset(y: 1.5)
                    shape.fill(LinearGradient(colors: [p.keycapTop, p.keycapBottom], startPoint: .top, endPoint: .bottom))
                    shape.strokeBorder(p.keycapStroke, lineWidth: 0.75)
                }
            }
        }
        .padding(.bottom, onPlate ? 0 : 1.5)
        .fixedSize()
        .accessibilityLabel(KeyNames.spoken(label) + (detail.map { " \($0)" } ?? ""))
    }
}

/// Several keycaps for one shortcut, 2 pt apart: ["⌃", "⌥", "V"].
public struct KeyCombo: View {
    let keys: [String]
    let compact: Bool

    public init(_ keys: [String], compact: Bool = true) {
        self.keys = keys
        self.compact = compact
    }

    public var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(keys.enumerated()), id: \.offset) { _, key in KeyCap(key, compact: compact) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(keys.map(KeyNames.spoken).joined(separator: " "))
    }
}

/// Shortcut hint inside a button, quieter than a keycap: "Copy ⌘C" (DESIGN 8.3).
public struct ShortcutHint: View {
    @Environment(\.hubPalette) private var p
    let text: String
    let onAccent: Bool

    public init(_ text: String, onAccent: Bool = false) {
        self.text = text
        self.onAccent = onAccent
    }

    public var body: some View {
        Text(text)
            .font(HubFont.shortcutHint)
            .foregroundStyle(onAccent ? Color.white.opacity(0.72) : p.text3)
            .fixedSize()
            .accessibilityHidden(true)
    }
}

/// A label followed by its keys: "Copy ⌘ C". Used in card footers. With an action it is a button.
public struct ShortcutLabel: View {
    @Environment(\.hubPalette) private var p
    let title: String
    let symbol: String?
    let keys: [String]

    public init(_ title: String, symbol: String? = nil, keys: [String]) {
        self.title = title
        self.symbol = symbol
        self.keys = keys
    }

    public var body: some View {
        HStack(spacing: 5) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(p.text2)
                    .accessibilityHidden(true)
            }
            Text(title).font(HubFont.calloutMedium).foregroundStyle(p.text2)
            KeyCombo(keys)
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// Spoken names of key glyphs for VoiceOver.
enum KeyNames {
    static func spoken(_ glyph: String) -> String {
        switch glyph {
        case "⌘": "Command"
        case "⌥": "Option"
        case "⌃": "Control"
        case "⇧": "Shift"
        case "↩": "Return"
        case "⌫": "Delete"
        case "⎋": "Escape"
        case "⇥": "Tab"
        default:
            glyph.count > 1 && glyph.hasPrefix("⌘") ? "Command " + glyph.dropFirst() : glyph
        }
    }
}
