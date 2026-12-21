import SwiftUI

/// A 180 degree speed gauge (DESIGN 9.3): a 12 pt arc on `track` with a gradient from `accent` to `peachMark`
/// ending at the value, a white-ringed peach knob, minor ticks every tenth of a major step outside the arc and
/// one reference notch ("Typing 40") with its label outside. The figure and its unit sit inside the arc as real
/// text. Built as a `GaugeStyle`, so VoiceOver reads the gauge's value.
public struct SpeedGauge: View {
    @Environment(\.hubPalette) private var p
    let value: Double
    let maxValue: Double
    let marker: Double?
    let markerLabel: String
    let unit: String
    let diameter: CGFloat

    /// `marker` is the reference value (typing speed), drawn as a notch labelled `markerLabel`.
    public init(value: Double, maxValue: Double = 160, marker: Double? = nil, markerLabel: String = "Typing",
                unit: String = "words per minute", diameter: CGFloat = 168) {
        self.value = value
        self.maxValue = maxValue
        self.marker = marker
        self.markerLabel = markerLabel
        self.unit = unit
        self.diameter = diameter
    }

    public var body: some View {
        Gauge(value: min(value, maxValue), in: 0...maxValue) {
            Text(unit)
        } currentValueLabel: {
            Text(Int(value.rounded()).formatted())
        }
        .gaugeStyle(HubArcGaugeStyle(marker: marker.map { $0 / maxValue }, markerValue: marker,
                                     markerLabel: markerLabel, diameter: diameter))
        .accessibilityLabel("Speaking pace")
        .accessibilityValue("\(Int(value.rounded())) \(unit)")
    }
}

/// The arc drawing of `SpeedGauge`, usable with any `Gauge`.
public struct HubArcGaugeStyle: GaugeStyle {
    let marker: Double?
    let markerValue: Double?
    let markerLabel: String
    let diameter: CGFloat

    public init(marker: Double? = nil, markerValue: Double? = nil, markerLabel: String = "", diameter: CGFloat = 168) {
        self.marker = marker
        self.markerValue = markerValue
        self.markerLabel = markerLabel
        self.diameter = diameter
    }

    public func makeBody(configuration: Configuration) -> some View {
        ArcGaugeBody(fraction: configuration.value, marker: marker, markerValue: markerValue, markerLabel: markerLabel,
                     diameter: diameter, figure: configuration.currentValueLabel, label: configuration.label)
    }
}

private struct ArcGaugeBody<Figure: View, Label: View>: View {
    @Environment(\.hubPalette) private var p
    let fraction: Double
    let marker: Double?
    let markerValue: Double?
    let markerLabel: String
    let diameter: CGFloat
    let figure: Figure
    let label: Label
    let line: CGFloat = 12

    var body: some View {
        ZStack(alignment: .bottom) {
            arc
                .frame(width: diameter, height: diameter)
                .frame(width: diameter, height: diameter * 0.55, alignment: .top)
            VStack(spacing: -2) {
                figure.font(HubFont.display(38)).monospacedDigit().foregroundStyle(p.text)
                label.font(HubFont.subheadlineMedium).foregroundStyle(p.text3)
            }
            .offset(y: 8)
        }
    }

    private var arc: some View {
        GeometryReader { geo in
            let d = geo.size.width
            let r = d / 2 - line / 2
            let c = CGPoint(x: d / 2, y: d / 2)
            let f = min(1, max(0, fraction))
            let vAngle = Angle.degrees(180 + 180 * f)
            ZStack {
                ForEach(0...16, id: \.self) { i in
                    let a = Angle.degrees(180 + Double(i) * 180 / 16)
                    let major = i % 4 == 0
                    Path { path in
                        path.move(to: point(c, r + line / 2 + 4, a))
                        path.addLine(to: point(c, r + line / 2 + (major ? 9 : 7), a))
                    }
                    .stroke(p.text3.opacity(major ? 0.55 : 0.28), style: StrokeStyle(lineWidth: major ? 1.5 : 1, lineCap: .round))
                }
                Circle().trim(from: 0.5, to: 1)
                    .stroke(p.track, style: StrokeStyle(lineWidth: line, lineCap: .round))
                    .padding(line / 2)
                Circle().trim(from: 0.5, to: 0.5 + 0.5 * f)
                    .stroke(AngularGradient(stops: [
                        .init(color: p.accent, location: 0.5),
                        .init(color: p.isDark ? Color(hex: 0xA894FF) : Color(hex: 0x9C7BFF), location: 0.5 + 0.22 * max(f, 0.01)),
                        .init(color: p.peachMark, location: 0.5 + 0.5 * max(f, 0.01)),
                    ], center: .center), style: StrokeStyle(lineWidth: line, lineCap: .round))
                    .padding(line / 2)
                if let marker {
                    let mAngle = Angle.degrees(180 + 180 * min(1, max(0, marker)))
                    Path { path in
                        path.move(to: point(c, r - line / 2 - 1, mAngle))
                        path.addLine(to: point(c, r + line / 2 + 1, mAngle))
                    }
                    .stroke(p.isDark ? p.card : Color.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    VStack(alignment: .trailing, spacing: 0) {
                        Text(markerLabel).font(HubFont.footnote).foregroundStyle(p.text3)
                        if let markerValue {
                            Text(Int(markerValue).formatted()).font(.system(size: 11, weight: .semibold)).monospacedDigit()
                                .foregroundStyle(p.text2)
                        }
                    }
                    .fixedSize()
                    .frame(width: 60, alignment: .trailing)
                    .position(x: c.x + (r + 30) * cos(mAngle.radians) - 18, y: c.y + (r + 30) * sin(mAngle.radians) + 2)
                }
                Circle()
                    .fill(p.isDark ? p.cardTop : Color.white)
                    .frame(width: line + 4, height: line + 4)
                    .overlay(Circle().strokeBorder(p.peachMark, lineWidth: 3))
                    .shadow(color: p.shadowNear, radius: 2, y: 1)
                    .position(point(c, r, vAngle))
            }
        }
        .accessibilityHidden(true)
    }

    private func point(_ c: CGPoint, _ radius: CGFloat, _ angle: Angle) -> CGPoint {
        CGPoint(x: c.x + radius * cos(angle.radians), y: c.y + radius * sin(angle.radians))
    }
}
