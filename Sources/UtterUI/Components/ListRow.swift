import SwiftUI

/// Selected list row: `accentWash` at 75% with an accent edge at 22% (dark 35%), radius 10 (DESIGN 8.8).
public struct RowSelectionBackground: View {
    @Environment(\.hubPalette) private var p
    let selected: Bool

    public init(selected: Bool) {
        self.selected = selected
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: HubRadius.row, style: .continuous)
        if selected {
            shape.fill(p.accentWash.opacity(0.75))
                .overlay(shape.strokeBorder(p.accent.opacity(p.isDark ? 0.35 : 0.22), lineWidth: 1))
        }
    }
}

extension View {
    /// The selected-row wash behind a list row.
    public func hubRowSelection(_ selected: Bool) -> some View {
        background(RowSelectionBackground(selected: selected))
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A hairline between rows, inset to the text column.
public struct RowSeparator: View {
    let leadingInset: CGFloat

    public init(leadingInset: CGFloat = 0) {
        self.leadingInset = leadingInset
    }

    public var body: some View {
        HubDivider().padding(.leading, leadingInset)
    }
}

/// A general list row: leading icon, a title with an optional subtitle line, trailing content. Pages with
/// bespoke rows (takes, snippets, notes) build on the same padding and selection.
public struct HubListRow<Leading: View, Trailing: View>: View {
    @Environment(\.hubPalette) private var p
    let title: String
    let subtitle: String?
    let selected: Bool
    let leading: Leading
    let trailing: Trailing

    public init(_ title: String, subtitle: String? = nil, selected: Bool = false, @ViewBuilder leading: () -> Leading,
                @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.subtitle = subtitle
        self.selected = selected
        self.leading = leading()
        self.trailing = trailing()
    }

    public var body: some View {
        HStack(spacing: 12) {
            leading
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(HubFont.headline).foregroundStyle(p.text).lineLimit(1)
                if let subtitle {
                    Text(subtitle).font(HubFont.callout).foregroundStyle(p.text2).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .hubRowSelection(selected)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Clips content to the space it gets, pinned to the top, and fades the last visible 48 pt into the card when
/// the content continues below (DESIGN 8.8). A short card shows fewer rows rather than squeezing them.
public struct OverflowFade<Content: View>: View {
    @Environment(\.hubPalette) private var p
    let fadeColor: Color?
    let content: Content

    /// `fadeColor` defaults to the card's bottom colour.
    public init(fadeColor: Color? = nil, @ViewBuilder content: () -> Content) {
        self.fadeColor = fadeColor
        self.content = content()
    }

    public var body: some View {
        let color = fadeColor ?? p.card
        OverflowFadeLayout {
            content
            LinearGradient(colors: [color.opacity(0), color], startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .clipped()
    }
}

/// Places the content at its ideal height from the top, and the fade at the bottom only when that height is
/// more than the space given.
private struct OverflowFadeLayout: Layout {
    static let fadeHeight: CGFloat = 48

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let ideal = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: proposal.width ?? ideal.width, height: proposal.height ?? ideal.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let content = subviews.first else { return }
        let ideal = content.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        content.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: ideal.height))
        guard subviews.count > 1 else { return }
        let overflows = ideal.height > bounds.height + 0.5
        let height = overflows ? min(Self.fadeHeight, bounds.height) : 0
        subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.maxY - height), anchor: .topLeading,
                          proposal: ProposedViewSize(width: bounds.width, height: height))
    }
}
