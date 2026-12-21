import SwiftUI

public enum ChipTone: Sendable, Hashable {
    case accent, peach, good, warn, danger, neutral
}

extension HubPalette {
    func chipForeground(_ tone: ChipTone) -> Color {
        switch tone {
        case .accent: accentStrong
        case .peach: peachText
        case .good: goodText
        case .warn: warnText
        case .danger: danger
        case .neutral: text2
        }
    }

    func chipBackground(_ tone: ChipTone) -> Color {
        switch tone {
        case .accent: accentWash
        case .peach: peachWash
        case .good: goodWash
        case .warn: warnWash
        case .danger: dangerWash
        case .neutral: neutralWash
        }
    }
}

/// Capsule chip, 20 high, 11 semibold text and an optional 9 pt bold symbol (DESIGN 8.2). At most one coloured
/// chip per card. Status chips always carry a symbol and a word.
public struct HubChip: View {
    @Environment(\.hubPalette) private var p
    let text: String
    let symbol: String?
    let tone: ChipTone

    public init(_ text: String, symbol: String? = nil, tone: ChipTone = .accent) {
        self.text = text
        self.symbol = symbol
        self.tone = tone
    }

    public var body: some View {
        HStack(spacing: 4) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 9, weight: .bold)).accessibilityHidden(true)
            }
            Text(text).font(HubFont.subheadlineSemibold).monospacedDigit()
        }
        .foregroundStyle(p.chipForeground(tone))
        .padding(.horizontal, 8)
        .frame(height: 20)
        .background(Capsule().fill(p.chipBackground(tone)))
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// Inline row tag, 16 high, corner 5, 10 medium text: "AI chat", "as spoken", "Fallback" (DESIGN 8.2).
public struct HubTag: View {
    @Environment(\.hubPalette) private var p
    let text: String
    let symbol: String?
    let tone: ChipTone

    public init(_ text: String, symbol: String? = nil, tone: ChipTone = .neutral) {
        self.text = text
        self.symbol = symbol
        self.tone = tone
    }

    public var body: some View {
        HStack(spacing: 3) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 8, weight: .bold)).accessibilityHidden(true)
            }
            Text(text).font(HubFont.footnote)
        }
        .foregroundStyle(p.chipForeground(tone))
        .padding(.horizontal, 6)
        .frame(height: 16)
        .background(RoundedRectangle(cornerRadius: HubRadius.keycap, style: .continuous).fill(p.chipBackground(tone)))
        .fixedSize()
    }
}

/// Scope chip above a list (History apps, filters), 26 high: the selected one uses the button gradient with
/// white text, the others the control surface with an optional app icon or symbol (DESIGN 8.2).
public struct ScopeChip<Icon: View>: View {
    @Environment(\.hubPalette) private var p
    let title: String
    let count: Int?
    let selected: Bool
    let icon: Icon
    let action: () -> Void

    public init(_ title: String, count: Int? = nil, selected: Bool, action: @escaping () -> Void,
                @ViewBuilder icon: () -> Icon) {
        self.title = title
        self.count = count
        self.selected = selected
        self.action = action
        self.icon = icon()
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                icon
                Text(title).font(.system(size: 12, weight: selected ? .semibold : .medium))
                if let count {
                    Text(count.formatted()).font(HubFont.subheadlineMedium).monospacedDigit()
                        .opacity(selected ? 0.8 : 1)
                        .foregroundStyle(selected ? Color.white : p.text3)
                }
            }
            .foregroundStyle(selected ? Color.white : p.text)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background {
                if selected {
                    Capsule().fill(LinearGradient(colors: [HubBrand.buttonTop, HubBrand.buttonBase], startPoint: .top, endPoint: .bottom))
                        .shadow(color: HubBrand.plateShadow.opacity(p.isDark ? 0.5 : 0.28), radius: 3, y: 1.5)
                } else {
                    ControlBackground(Capsule())
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension ScopeChip where Icon == EmptyView {
    public init(_ title: String, count: Int? = nil, selected: Bool, action: @escaping () -> Void) {
        self.init(title, count: count, selected: selected, action: action) { EmptyView() }
    }
}
