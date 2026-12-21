import SwiftUI

/// The brand voice bars, white to peach, as on the app icon. Heights are fractions of `height`.
public struct VoiceBars: View {
    let heights: [CGFloat]
    let barWidth: CGFloat
    let gap: CGFloat
    let height: CGFloat
    let colors: [Color]

    public init(_ heights: [CGFloat] = [0.55, 0.85, 0.40, 1.0, 0.62, 0.78, 0.45], barWidth: CGFloat = 3, gap: CGFloat = 2,
                height: CGFloat = 18, colors: [Color] = HubBrand.voiceBarSmall) {
        self.heights = heights
        self.barWidth = barWidth
        self.gap = gap
        self.height = height
        self.colors = colors
    }

    public var body: some View {
        HStack(alignment: .center, spacing: gap) {
            ForEach(Array(heights.enumerated()), id: \.offset) { _, h in
                Capsule()
                    .fill(LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom))
                    .frame(width: barWidth, height: max(barWidth, height * h))
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// A small plate square with voice bars: the talk card and other "spoken" marks (DESIGN 1.1).
public struct PlateMark: View {
    @Environment(\.hubPalette) private var p
    let size: CGFloat

    public init(size: CGFloat = 34) {
        self.size = size
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.265, style: .continuous)
        shape
            .fill(LinearGradient(colors: [HubBrand.plateTop, HubBrand.plateMid], startPoint: .top, endPoint: .bottom))
            .overlay(VoiceBars([0.45, 0.8, 1.0, 0.6, 0.85], barWidth: size * 0.074, gap: size * 0.059, height: size * 0.47))
            .overlay(shape.strokeBorder(.white.opacity(0.25), lineWidth: 0.75))
            .frame(width: size, height: size)
            .shadow(color: HubBrand.plateShadow.opacity(0.30), radius: 3, y: 2)
            .accessibilityHidden(true)
    }
}

/// What you say, drawn as a small voice pill on the plate (DESIGN 8.16): snippet triggers in art, the heard-as
/// illustration. 26 high, 24 in rows.
public struct SpokenChip: View {
    let text: String
    let height: CGFloat

    public init(_ text: String, height: CGFloat = 26) {
        self.text = text
        self.height = height
    }

    public var body: some View {
        HStack(spacing: 6) {
            VoiceBars([0.5, 0.9, 0.65, 1.0], barWidth: 2.2, gap: 1.8, height: 11, colors: HubBrand.voiceBarSmall)
            Text(text).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
        }
        .padding(.horizontal, 10)
        .frame(height: height)
        .background(Capsule().fill(LinearGradient(colors: [HubBrand.plateTop, HubBrand.plateMid], startPoint: .top, endPoint: .bottom)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.25), lineWidth: 1))
        .shadow(color: HubBrand.plateShadow.opacity(0.28), radius: 4, y: 2)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Say \(text)")
    }
}
