import SwiftUI
import UtterCore

/// The setup card that takes the hero's place until both sides were heard once (NOTETAKER.md 2.3): System audio,
/// Microphone, the consent checkbox with the recording-laws line, and Test both sides with live You and Them
/// meters and its result lines. The next step's button is the prominent one; the test waits for both
/// permissions. Every button goes out through `actions.setupAction`.
struct NotetakerPageSetupCard: View {
    @Environment(\.hubPalette) private var p
    let setup: NotetakerSetupState
    let actions: NotetakerActions
    let meter: MeetingLiveMeter?

    var body: some View {
        let next = NotetakerPageText.nextStep(setup)
        VStack(alignment: .leading, spacing: 0) {
            CardHeader(NotetakerPageText.setupTitle, symbol: "checklist", tile: .indigo) {
                Text(NotetakerPageText.setupProgress(setup))
                    .font(HubFont.subheadlineMedium)
                    .monospacedDigit()
                    .foregroundStyle(p.text3)
            }
            .padding(.bottom, 2)
            ForEach(Array(NotetakerSetupStep.allCases.enumerated()), id: \.element) { index, step in
                SetupRow(step: step, number: index + 1, setup: setup, isNext: step == next, actions: actions, meter: meter)
                RowSeparator(leadingInset: 36)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(NotetakerPageText.setupFooter)
                    .font(HubFont.subheadline)
                    .foregroundStyle(p.text3)
                    .lineSpacing(1)
                    .fixedSize(horizontal: false, vertical: true)
                CardLink("What leaves your Mac") { actions.openGroqDataControls() }
                    .help("Opens Groq's data controls in your browser")
            }
            .padding(.top, 12)
        }
        .hubCard()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(NotetakerPageText.setupTitle)
    }
}

/// One setup step: a numbered badge (a check when done, an exclamation mark after a refusal), the title and what
/// it does, the help line after a refusal, and the step's button.
private struct SetupRow: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubRenderMode) private var renderMode
    let step: NotetakerSetupStep
    let number: Int
    let setup: NotetakerSetupState
    let isNext: Bool
    let actions: NotetakerActions
    let meter: MeetingLiveMeter?

    var body: some View {
        let state = setup.state(of: step)
        HStack(alignment: .top, spacing: 12) {
            StepBadge(number: number, state: state, isNext: isNext)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(NotetakerPageText.stepTitle(step)).font(HubFont.headline).foregroundStyle(p.text)
                            .accessibilityAddTraits(.isHeader)
                        switch step {
                        case .consent:
                            ConsentCheckbox(isOn: setup.consentAcknowledged) { actions.setupAction(.consent) }
                                .padding(.top, 2)
                        case .test:
                            Text(testDetail).font(HubFont.callout).foregroundStyle(p.text2)
                                .fixedSize(horizontal: false, vertical: true)
                        default:
                            Text(NotetakerPageText.stepDetail(step)).font(HubFont.callout).foregroundStyle(p.text2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    trailing(state)
                }
                // Lines under the title run the full width, under the button too
                switch step {
                case .consent:
                    Text(NotetakerPageText.consentLaw).font(HubFont.subheadline).foregroundStyle(p.text3)
                        .fixedSize(horizontal: false, vertical: true)
                case .test:
                    TestResults(setup: setup, meter: meter)
                default:
                    EmptyView()
                }
                if state == .denied, let help = NotetakerPageText.deniedHelp(step) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 9.5, weight: .semibold))
                            .accessibilityHidden(true)
                        Text(help).font(HubFont.subheadline).lineSpacing(1)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(p.warnText)
                    .padding(.top, 4)
                }
            }
        }
        .padding(.vertical, 11)
        .accessibilityElement(children: .contain)
    }

    private var testDetail: String {
        if setup.testing { return "Playing a short sound. Say hi so \(AppIdentity.name) hears you too." }
        if setup.systemAudio != .done || setup.microphone != .done { return "Turn on system audio and the microphone first" }
        return NotetakerPageText.stepDetail(.test)
    }

    @ViewBuilder private func trailing(_ state: SetupRowState) -> some View {
        switch state {
        case .done:
            if step == .systemAudio || step == .microphone {
                Text("On").font(HubFont.subheadlineSemibold).foregroundStyle(p.goodText).padding(.top, 2)
            }
        case .checking:
            HStack(spacing: 6) {
                if renderMode {
                    Image(systemName: "ellipsis").font(.system(size: 10, weight: .bold)).foregroundStyle(p.text3)
                } else {
                    ProgressView().controlSize(.small)
                }
                Text(step == .test ? "Testing" : "Checking").font(HubFont.subheadlineMedium).foregroundStyle(p.text3)
            }
            .padding(.top, 2)
        case .needsAction, .denied:
            if let title = NotetakerPageText.setupButton(step, in: setup) {
                Button(title) { actions.setupAction(step) }
                    .buttonStyle(.hub(isNext ? .prominent : .bordered, compact: true))
                    .disabled(step == .test && !NotetakerPageText.canRunTest(setup))
                    .accessibilityLabel("\(title), \(NotetakerPageText.stepTitle(step))")
            }
        }
    }
}

/// 24 pt: the step number (filled in the accent for the next step), a check when done, an exclamation mark in
/// honey after a refusal, an ellipsis while checking.
private struct StepBadge: View {
    @Environment(\.hubPalette) private var p
    let number: Int
    let state: SetupRowState
    let isNext: Bool

    var body: some View {
        ZStack {
            switch state {
            case .done:
                Circle().fill(p.good)
                Image(systemName: "checkmark").font(.system(size: 10, weight: .heavy)).foregroundStyle(.white)
            case .denied:
                Circle().fill(p.warn)
                Image(systemName: "exclamationmark").font(.system(size: 11, weight: .heavy)).foregroundStyle(.white)
            case .checking:
                Circle().strokeBorder(p.accent.opacity(0.5), lineWidth: 1.5)
                Image(systemName: "ellipsis").font(.system(size: 9, weight: .heavy)).foregroundStyle(p.accentStrong)
            case .needsAction:
                if isNext {
                    Circle().fill(LinearGradient(colors: [HubBrand.buttonTop, HubBrand.buttonBase], startPoint: .top, endPoint: .bottom))
                    Text("\(number)").font(.system(size: 11.5, weight: .bold, design: .rounded)).foregroundStyle(.white)
                } else {
                    Circle().fill(p.control).overlay(Circle().strokeBorder(p.hairline, lineWidth: 1))
                    Text("\(number)").font(.system(size: 11.5, weight: .bold, design: .rounded)).foregroundStyle(p.text2)
                }
            }
        }
        .frame(width: 24, height: 24)
        .accessibilityElement()
        .accessibilityLabel(label)
    }

    private var label: String {
        switch state {
        case .done: "Step \(number), done"
        case .denied: "Step \(number), turned off in System Settings"
        case .checking: "Step \(number), checking"
        case .needsAction: "Step \(number), to do"
        }
    }
}

/// "I'll tell people when I take notes": the system checkbox in the app, drawn in renders. Checking it records
/// the acknowledgement once; it stays checked.
private struct ConsentCheckbox: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubRenderMode) private var renderMode
    let isOn: Bool
    let acknowledge: @MainActor () -> Void

    var body: some View {
        if renderMode {
            HStack(spacing: 7) {
                let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
                ZStack {
                    if isOn {
                        shape.fill(LinearGradient(colors: [HubBrand.buttonTop, HubBrand.buttonBase], startPoint: .top, endPoint: .bottom))
                        Image(systemName: "checkmark").font(.system(size: 8.5, weight: .heavy)).foregroundStyle(.white)
                    } else {
                        shape.fill(p.control).overlay(shape.strokeBorder(p.text3.opacity(0.6), lineWidth: 1))
                    }
                }
                .frame(width: 14, height: 14)
                Text(NotetakerPageText.consentCheckbox).font(HubFont.callout).foregroundStyle(p.text)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(NotetakerPageText.consentCheckbox)
            .accessibilityValue(isOn ? "Checked" : "Unchecked")
        } else {
            Toggle(isOn: Binding(get: { isOn }, set: { if $0 && !isOn { acknowledge() } })) {
                Text(NotetakerPageText.consentCheckbox).font(HubFont.callout).foregroundStyle(p.text)
            }
            .toggleStyle(.checkbox)
        }
    }
}

/// Test both sides: live You and Them meters while the test runs, then one line per side.
private struct TestResults: View {
    @Environment(\.hubPalette) private var p
    let setup: NotetakerSetupState
    let meter: MeetingLiveMeter?

    var body: some View {
        if setup.testing {
            VStack(alignment: .leading, spacing: 5) {
                TestMeter(track: .me, meter: meter)
                TestMeter(track: .them, meter: meter)
            }
            .padding(.top, 5)
        }
        ForEach([Track.me, .them], id: \.self) { track in
            let side = track == .me ? setup.test.you : setup.test.them
            if let text = NotetakerPageText.testLine(track, side) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Image(systemName: symbol(side)).font(.system(size: 9.5, weight: .bold)).foregroundStyle(color(side))
                        .accessibilityHidden(true)
                    Text(text).font(HubFont.subheadlineMedium).foregroundStyle(textColor(side))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 2)
            }
        }
    }

    private func symbol(_ side: NotetakerTestResult.Side) -> String {
        switch side {
        case .working: "checkmark.circle.fill"
        case .blocked: "exclamationmark.triangle.fill"
        case .testing, .untested: "waveform"
        }
    }

    private func color(_ side: NotetakerTestResult.Side) -> Color {
        switch side {
        case .working: p.goodText
        case .blocked: p.warnText
        case .testing, .untested: p.accentStrong
        }
    }

    private func textColor(_ side: NotetakerTestResult.Side) -> Color {
        if case .blocked = side { return p.warnText }
        return p.text2
    }
}

/// A live level as 20 segments: You in the violet hue, Them in peach.
private struct TestMeter: View {
    @Environment(\.hubPalette) private var p
    let track: Track
    let meter: MeetingLiveMeter?

    private static let segments = 20

    var body: some View {
        let level = meter.map { CGFloat(min(max($0.levels[track], 0), 1)) } ?? 0
        let lit = Int((level * CGFloat(Self.segments)).rounded())
        let color = track == .me ? p.accent : p.peachMark
        HStack(spacing: 8) {
            Text(track.label).font(HubFont.subheadlineSemibold).foregroundStyle(track == .me ? p.accentStrong : p.peachText)
                .frame(width: 34, alignment: .leading)
            HStack(spacing: 2) {
                ForEach(0..<Self.segments, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(index < lit ? color : p.track)
                        .frame(width: 5, height: 10)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(track.label) level")
        .accessibilityValue(HubFormat.percent(Double(level)))
    }
}
