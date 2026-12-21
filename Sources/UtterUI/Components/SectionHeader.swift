import SwiftUI

/// Section label: 10 semibold, uppercase, tracking 0.7, `text3` unless coloured (DESIGN 3).
public struct Eyebrow: View {
    @Environment(\.hubPalette) private var p
    let text: String
    let symbol: String?
    let color: Color?

    public init(_ text: String, symbol: String? = nil, color: Color? = nil) {
        self.text = text
        self.symbol = symbol
        self.color = color
    }

    public var body: some View {
        HStack(spacing: 6) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 10.5, weight: .bold)).accessibilityHidden(true)
            }
            Text(text.uppercased()).font(HubFont.eyebrow).tracking(0.7)
        }
        .foregroundStyle(color ?? p.text3)
        .fixedSize()
        .accessibilityLabel(text)
        .accessibilityAddTraits(.isHeader)
    }
}

/// An eyebrow above a group of cards or a form card, with an optional trailing caption or control, and an
/// optional footer line under the group (DESIGN 8.11, "Form card").
public struct SectionHeader<Trailing: View>: View {
    @Environment(\.hubPalette) private var p
    let title: String
    let trailing: Trailing

    public init(_ title: String, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.trailing = trailing()
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Eyebrow(title)
            Spacer(minLength: 8)
            trailing
        }
        .padding(.horizontal, 4)
    }
}

extension SectionHeader where Trailing == EmptyView {
    public init(_ title: String) {
        self.init(title) { EmptyView() }
    }
}

/// A one-line caption under a group: a fact and its consequence (DESIGN 14).
public struct SectionFooter: View {
    @Environment(\.hubPalette) private var p
    let text: String

    public init(_ text: String) {
        self.text = text
    }

    public var body: some View {
        Text(text)
            .font(HubFont.subheadline)
            .foregroundStyle(p.text3)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4)
    }
}
