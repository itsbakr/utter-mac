import SwiftUI

/// One option of a `HubSegmented` control.
public struct HubSegment<Value: Hashable>: Identifiable {
    public var value: Value
    public var title: String
    public var count: Int?
    public var symbol: String?

    public var id: Value { value }

    public init(_ value: Value, _ title: String, count: Int? = nil, symbol: String? = nil) {
        self.value = value
        self.title = title
        self.count = count
        self.symbol = symbol
    }
}

/// Segmented control (DESIGN 8.11): a capsule track with 24 high items; the selected item is a raised capsule.
/// Ranges ("7 days, 30 days, All time"), diff views and list filters.
public struct HubSegmented<Value: Hashable>: View {
    @Environment(\.hubPalette) private var p
    @Binding var selection: Value
    let segments: [HubSegment<Value>]
    let label: String

    public init(_ label: String, selection: Binding<Value>, segments: [HubSegment<Value>]) {
        self.label = label
        _selection = selection
        self.segments = segments
    }

    public var body: some View {
        HStack(spacing: 2) {
            ForEach(segments) { segment in
                let on = segment.value == selection
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { selection = segment.value }
                } label: {
                    HStack(spacing: 5) {
                        if let symbol = segment.symbol {
                            Image(systemName: symbol).font(.system(size: 10.5, weight: .semibold)).accessibilityHidden(true)
                        }
                        Text(segment.title).font(.system(size: 12, weight: on ? .semibold : .medium))
                        if let count = segment.count {
                            Text(count.formatted()).font(.system(size: 12, weight: on ? .semibold : .medium)).monospacedDigit()
                        }
                    }
                    .foregroundStyle(on ? p.text : p.text2)
                    .padding(.horizontal, 12)
                    .frame(height: 24)
                    .background {
                        if on {
                            Capsule().fill(p.segmentSelected)
                                .shadow(color: p.isDark ? Color.black.opacity(0.3) : Color(hex: 0x6A4426, alpha: 0.10), radius: 2, y: 1)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Capsule().fill(p.segmentTrack))
        .overlay(Capsule().strokeBorder(p.hairline, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

/// A switch: the system switch in the app (tinted with the accent), drawn in renders (DESIGN 8.11).
public struct HubSwitch: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubRenderMode) private var renderMode
    let label: String
    @Binding var isOn: Bool

    public init(_ label: String, isOn: Binding<Bool>) {
        self.label = label
        _isOn = isOn
    }

    public var body: some View {
        if renderMode {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule().fill(isOn
                    ? AnyShapeStyle(LinearGradient(colors: [HubBrand.buttonTop, HubBrand.buttonBase], startPoint: .top, endPoint: .bottom))
                    : AnyShapeStyle(p.isDark ? Color.white.opacity(0.14) : Color(hex: 0x16122E, alpha: 0.12)))
                Circle().fill(.white)
                    .shadow(color: .black.opacity(0.22), radius: 1.5, y: 1)
                    .padding(2)
            }
            .frame(width: 34, height: 20)
            .accessibilityLabel(label)
        } else {
            Toggle(label, isOn: $isOn)
                .toggleStyle(.switch)
                .labelsHidden()
                .tint(p.accent)
        }
    }
}

/// A pop-up menu: the system pop-up button in the app, drawn in renders (26 high, radius 7).
public struct HubPopUp<Value: Hashable>: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubRenderMode) private var renderMode
    let label: String
    @Binding var selection: Value
    let options: [(value: Value, title: String)]
    let width: CGFloat?

    public init(_ label: String, selection: Binding<Value>, options: [(value: Value, title: String)], width: CGFloat? = nil) {
        self.label = label
        _selection = selection
        self.options = options
        self.width = width
    }

    public var body: some View {
        if renderMode {
            let shape = RoundedRectangle(cornerRadius: HubRadius.buttonCompact, style: .continuous)
            HStack(spacing: 8) {
                Text(options.first { $0.value == selection }?.title ?? "").font(HubFont.callout).foregroundStyle(p.text).lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(p.text3)
            }
            .padding(.horizontal, 10)
            .frame(width: width, height: 26)
            .background(ControlBackground(shape))
            .fixedSize(horizontal: width == nil, vertical: true)
        } else {
            Picker(label, selection: $selection) {
                ForEach(options, id: \.value) { option in Text(option.title).tag(option.value) }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .frame(width: width)
        }
    }
}

/// A slider: the system slider in the app, drawn in renders (4 pt track, accent fill, 16 pt white knob).
public struct HubSlider: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubRenderMode) private var renderMode
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double?

    public init(_ label: String, value: Binding<Double>, in range: ClosedRange<Double>, step: Double? = nil) {
        self.label = label
        _value = value
        self.range = range
        self.step = step
    }

    public var body: some View {
        if renderMode {
            let fraction = (value - range.lowerBound) / max(0.0001, range.upperBound - range.lowerBound)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(p.track).frame(height: 4)
                    Capsule().fill(p.accent).frame(width: geo.size.width * fraction, height: 4)
                    Circle().fill(.white)
                        .shadow(color: .black.opacity(0.25), radius: 1.5, y: 1)
                        .overlay(Circle().strokeBorder(p.hairline, lineWidth: 0.5))
                        .frame(width: 16, height: 16)
                        .offset(x: max(0, geo.size.width * fraction - 8))
                }
                .frame(maxHeight: .infinity)
            }
            .frame(height: 20)
            .accessibilityLabel(label)
        } else if let step {
            Slider(value: $value, in: range, step: step) { Text(label) }.labelsHidden().tint(p.accent)
        } else {
            Slider(value: $value, in: range) { Text(label) }.labelsHidden().tint(p.accent)
        }
    }
}
