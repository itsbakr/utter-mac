import SwiftUI
import UtterCore

/// The plate hero (NOTETAKER.md 7.1). At rest it says what Notetaker does, with Start notes, the meeting chord
/// and "Offer when a call starts". While notes are taken it shows the meeting, its timer, You and Them as live
/// voice bars, Stop and Open notes. The bars draw the live levels of `MeetingLiveMeter` and are dots when nothing
/// is heard, so the plate shows real data as on Home (DESIGN 1.1). Only the timer and the bars read the meter.
struct NotetakerPageHero: View {
    let hero: NotetakerHeroState
    let canStart: Bool
    let now: Date
    let actions: NotetakerActions
    let meter: MeetingLiveMeter?

    static let height: CGFloat = 188

    var body: some View {
        PlateCard {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 10) {
                    eyebrow
                    Spacer(minLength: 8)
                    if hero.live == nil, canStart {
                        PlateSwitch(label: "Offer when a call starts",
                                    isOn: Binding(get: { hero.offerWhenCallStarts }, set: actions.setOfferWhenCallStarts))
                            .help("Shows a card that offers to take notes when a call app starts using your mic")
                    }
                }
                .frame(height: 22)
                HStack(alignment: .center, spacing: 18) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(hero.live?.title ?? NotetakerPageText.heroHeadline)
                            .font(HubFont.display(26))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                        Text(hero.live.map { NotetakerPageText.liveMessage($0) } ?? NotetakerPageText.heroMessage)
                            .font(HubFont.callout)
                            .foregroundStyle(.white.opacity(0.74))
                            .lineSpacing(1.5)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(minWidth: 180, maxWidth: 290, alignment: .leading)
                    .layoutPriority(1)
                    .accessibilityElement(children: .combine)
                    NotetakerPageLevelBars(meter: meter, recording: hero.live != nil, paused: hero.live?.paused ?? false)
                        .opacity(hero.live?.paused == true ? 0.45 : 1)
                }
                .padding(.top, 8)
                Spacer(minLength: 10)
                buttons
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Notetaker")
    }

    @ViewBuilder private var eyebrow: some View {
        if let live = hero.live {
            HStack(spacing: 6) {
                if live.paused {
                    Image(systemName: "pause.fill").font(.system(size: 9.5, weight: .bold)).foregroundStyle(.white)
                } else {
                    Circle().fill(Color.red).frame(width: 8, height: 8)
                        .overlay(Circle().strokeBorder(.white.opacity(0.55), lineWidth: 1))
                }
                Text(live.paused ? "PAUSED" : "RECORDING").font(HubFont.eyebrow).tracking(0.8).foregroundStyle(.white.opacity(0.86))
                    .accessibilityLabel(live.paused ? "Paused" : "Recording")
                HeroClock(meter: meter, fallback: now.timeIntervalSince(live.startedAt))
            }
            .accessibilityElement(children: .combine)
        } else {
            HStack(spacing: 6) {
                Image(systemName: "person.2.wave.2.fill").font(.system(size: 10.5, weight: .bold)).foregroundStyle(HubBrand.peach)
                    .accessibilityHidden(true)
                Text("NOTETAKER").font(HubFont.eyebrow).tracking(0.8).foregroundStyle(.white.opacity(0.78))
                    .accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder private var buttons: some View {
        HStack(spacing: 10) {
            if let live = hero.live {
                Button(action: actions.stopNotes) {
                    HStack(spacing: 6) {
                        Image(systemName: "stop.fill").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.red)
                            .accessibilityHidden(true)
                        Text("Stop")
                    }
                }
                .buttonStyle(PlateButtonStyle(filled: true))
                .accessibilityLabel("Stop notes")
                Button { actions.openMeeting(live.id) } label: { HubButtonLabel("Open notes", symbol: "macwindow") }
                    .buttonStyle(PlateButtonStyle(filled: false))
            } else {
                Button(action: actions.startNotes) { HubButtonLabel("Start notes", symbol: "record.circle") }
                    .buttonStyle(PlateButtonStyle(filled: true))
                    .disabled(!canStart)
            }
            if let keys = hero.shortcutKeys {
                HStack(spacing: 4) {
                    Text("or press").font(HubFont.subheadline).foregroundStyle(.white.opacity(0.7))
                    ForEach(Array(keys.enumerated()), id: \.offset) { _, key in KeyCap(key, onPlate: true) }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Shortcut: \(keys.map(KeyNames.spoken).joined(separator: " "))")
            }
        }
    }
}

/// You and Them as voice bars on the plate, newest on the right: You white to lilac, Them white to peach (the
/// track hues on the plate). Each tick of the meter's clock shifts the current levels in; silence is dots, and so
/// is the hero at rest. Renders never tick, so they draw the meter's levels across a fixed ripple instead.
struct NotetakerPageLevelBars: View {
    @Environment(\.hubRenderMode) private var renderMode
    let meter: MeetingLiveMeter?
    /// Notes are being taken; while not paused, new levels shift in.
    let recording: Bool
    let paused: Bool
    @State private var history: [TrackLevels] = []

    static let capacity = 48
    private static let barWidth: CGFloat = 4
    private static let gap: CGFloat = 3
    private static let rowHeight: CGFloat = 26
    private static let labelWidth: CGFloat = 34

    var body: some View {
        GeometryReader { geo in
            let count = Int((geo.size.width - Self.labelWidth - 8 + Self.gap) / (Self.barWidth + Self.gap))
            // Too narrow for a readable strip: the eyebrow still says Recording
            if count >= 8 {
                let samples = samples(count: count)
                VStack(alignment: .trailing, spacing: 6) {
                    row(.me, samples: samples)
                    row(.them, samples: samples)
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .trailing)
            }
        }
        .frame(height: Self.rowHeight * 2 + 6)
        .onChange(of: meter?.elapsed) {
            guard recording, !paused, let meter else { return }
            history.append(meter.levels)
            if history.count > Self.capacity { history.removeFirst(history.count - Self.capacity) }
        }
        // The next meeting starts from silence
        .onChange(of: recording) { _, isRecording in
            if !isRecording { history = [] }
        }
        .accessibilityHidden(true)
    }

    /// The newest `count` levels, padded with silence on the left.
    private func samples(count: Int) -> [TrackLevels] {
        var source = history
        if source.isEmpty, renderMode, recording, let meter { source = Self.ripple(meter.levels, count: count) }
        let tail = Array(source.suffix(count))
        return Array(repeating: TrackLevels.silent, count: count - tail.count) + tail
    }

    /// The current levels across a fixed ripple, so a render shows speech of that loudness.
    static func ripple(_ levels: TrackLevels, count: Int) -> [TrackLevels] {
        (0..<count).map { index in
            let x = Double(index)
            let you = 0.5 + 0.5 * sin(x * 0.83 + 0.4) * cos(x * 0.29)
            let them = 0.5 + 0.5 * sin(x * 0.61 + 2.1) * cos(x * 0.47 + 0.9)
            return TrackLevels(me: levels.me * Float(0.2 + 0.8 * you), them: levels.them * Float(0.2 + 0.8 * them))
        }
    }

    private func row(_ track: Track, samples: [TrackLevels]) -> some View {
        HStack(spacing: 8) {
            Text(track.label).font(HubFont.subheadlineSemibold).foregroundStyle(HubBrand.onPlateLabel)
                .frame(width: Self.labelWidth, alignment: .trailing)
            HStack(alignment: .center, spacing: Self.gap) {
                ForEach(Array(samples.enumerated()), id: \.offset) { _, sample in bar(sample[track], track: track) }
            }
        }
        .frame(height: Self.rowHeight)
    }

    @ViewBuilder private func bar(_ level: Float, track: Track) -> some View {
        let height = CGFloat(min(max(level, 0), 1)) * Self.rowHeight
        if height < Self.barWidth + 1 {
            Circle().fill(.white.opacity(0.28)).frame(width: Self.barWidth, height: Self.barWidth)
        } else {
            Capsule()
                .fill(LinearGradient(colors: track == .me ? [.white, HubBrand.lilac] : HubBrand.voiceBar,
                                     startPoint: .top, endPoint: .bottom))
                .frame(width: Self.barWidth, height: height)
        }
    }
}

/// The recorded time beside "RECORDING", read from the meter (pauses excluded).
private struct HeroClock: View {
    let meter: MeetingLiveMeter?
    let fallback: TimeInterval

    var body: some View {
        let seconds = meter?.elapsed ?? fallback
        Text(NotetakerPageText.clock(seconds))
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.white)
            .accessibilityLabel(NotetakerPageText.spokenClock(seconds))
    }
}

/// A switch on the plate: the system switch tinted peach in the app, drawn in renders.
private struct PlateSwitch: View {
    @Environment(\.hubRenderMode) private var renderMode
    let label: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 8) {
            Text(label).font(HubFont.calloutMedium).foregroundStyle(.white.opacity(0.86))
                .accessibilityHidden(true)
            if renderMode {
                ZStack(alignment: isOn ? .trailing : .leading) {
                    Capsule().fill(isOn ? HubBrand.peach : Color.white.opacity(0.22))
                    Circle().fill(.white).shadow(color: .black.opacity(0.22), radius: 1.5, y: 1).padding(2)
                }
                .frame(width: 32, height: 19)
                .accessibilityLabel(label)
            } else {
                Toggle(label, isOn: $isOn)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .controlSize(.small)
                    .tint(HubBrand.peach)
            }
        }
    }
}

/// Buttons on the plate: white with plate ink (the main action), or a translucent white outline.
private struct PlateButtonStyle: ButtonStyle {
    let filled: Bool

    func makeBody(configuration: Configuration) -> some View {
        PlateButtonBody(configuration: configuration, filled: filled)
    }
}

private struct PlateButtonBody: View {
    @Environment(\.isEnabled) private var isEnabled
    let configuration: ButtonStyleConfiguration
    let filled: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: HubRadius.button, style: .continuous)
        configuration.label
            .font(HubFont.calloutSemibold)
            .foregroundStyle(filled ? Color(hex: 0x3A22B8) : Color.white)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background {
                if filled {
                    shape.fill(Color.white.opacity(0.96)).shadow(color: Color(hex: 0x1A0F5C, alpha: 0.30), radius: 3, y: 2)
                } else {
                    shape.fill(Color.white.opacity(0.14)).overlay(shape.strokeBorder(Color.white.opacity(0.24), lineWidth: 1))
                }
            }
            .overlay { if configuration.isPressed { shape.fill(Color.black.opacity(0.1)) } }
            .opacity(isEnabled ? 1 : 0.55)
            .contentShape(shape)
            .fixedSize()
    }
}
