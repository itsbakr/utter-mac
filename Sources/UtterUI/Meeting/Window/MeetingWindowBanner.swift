import SwiftUI
import UtterCore

/// The one banner under the header (SPEC 14.16): the most urgent of `MeetingWindowState.banners`, which the app
/// orders. A tinted strip with the banner's symbol, one line and its consequence, its buttons, and an × for the
/// banners that can be dismissed. Status colours always come with a symbol and words (DESIGN 12).
struct MeetingWindowBannerView: View {
    @Environment(\.hubPalette) private var p
    let banner: MeetingBanner
    let action: @MainActor (MeetingBanner, MeetingBannerAction) -> Void

    var body: some View {
        let copy = MeetingWindowText.bannerCopy(banner)
        let shape = RoundedRectangle(cornerRadius: HubRadius.well, style: .continuous)
        HStack(spacing: 10) {
            Image(systemName: copy.symbol)
                .font(.system(size: 11.5, weight: .bold))
                .foregroundStyle(symbolColor(copy.tone))
                .frame(width: 26, height: 26)
                .background(Circle().fill(p.isDark ? Color.white.opacity(0.08) : Color.white.opacity(0.75)))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(copy.title)
                    .font(HubFont.calloutSemibold)
                    .foregroundStyle(p.text)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail = copy.detail {
                    Text(detail)
                        .font(HubFont.subheadline)
                        .foregroundStyle(p.text2)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            ForEach(copy.choices) { choice in
                Button(choice.title) { action(banner, choice.action) }
                    .buttonStyle(.hub(.bordered, compact: true))
            }
            if copy.dismissable {
                Button { action(banner, .dismiss) } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(p.text3)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.hubPlain)
                .help("Dismiss")
                .accessibilityLabel("Dismiss")
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, copy.dismissable ? 6 : 10)
        .padding(.vertical, 8)
        .frame(minHeight: 46)
        .background(shape.fill(p.chipBackground(copy.tone)))
        .overlay(shape.strokeBorder(edge(copy.tone), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(copy.title)
    }

    private func symbolColor(_ tone: ChipTone) -> Color {
        switch tone {
        case .accent: p.accent
        case .peach: p.peachMark
        case .good: p.good
        case .warn: p.warn
        case .danger: p.danger
        case .neutral: p.text2
        }
    }

    private func edge(_ tone: ChipTone) -> Color {
        switch tone {
        case .neutral: p.hairline
        default: symbolColor(tone).opacity(p.isDark ? 0.30 : 0.24)
        }
    }
}
