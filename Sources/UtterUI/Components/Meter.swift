import SwiftUI

/// A thin meter: a rounded fill on a `track` capsule with a white inner highlight (DESIGN 8.10). 6 pt (4 in the
/// sidebar). A non-zero value always draws at least `minFill` (10 pt) so it never reads as a dot.
public struct HubMeter: View {
    @Environment(\.hubPalette) private var p
    let fraction: Double
    let height: CGFloat
    let color: Color?
    let minFill: CGFloat

    public init(_ fraction: Double, height: CGFloat = 6, color: Color? = nil, minFill: CGFloat = 10) {
        self.fraction = min(1, max(0, fraction.isFinite ? fraction : 0))
        self.height = height
        self.color = color
        self.minFill = minFill
    }

    public var body: some View {
        let fill = color ?? p.accent
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(p.track)
                if fraction > 0 {
                    Capsule()
                        .fill(LinearGradient(colors: [fill.opacity(0.85), fill], startPoint: .leading, endPoint: .trailing))
                        .frame(width: min(geo.size.width, max(minFill, geo.size.width * fraction)))
                        .overlay(Capsule().inset(by: 0.5).strokeBorder(
                            LinearGradient(colors: [Color.white.opacity(0.35), .clear], startPoint: .top, endPoint: .bottom), lineWidth: 1))
                }
            }
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityValue(HubFormat.percent(fraction))
    }
}
