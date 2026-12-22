import SwiftUI
import UtterCore

/// The pill while notes are being taken (NOTETAKER.md 7.3, SPEC 14.16, DESIGN 8.19): a 34 high capsule in the pill
/// ink with the system red dot (a pause glyph while paused), the recorded time in monospaced digits and two
/// three-bar mini meters, You in the violet hue and Them in the peach hue. A slash takes the place of You's bars
/// while the mic is muted, and of Them's while the call's audio arrives silent, which also turns the edge amber.
/// A click opens the meeting window; the context menu has Pause, Mute my mic and Stop. Levels and time come from
/// `MeetingLiveMeter`. The app shows it in the pill panel (which never takes focus) while no dictation take runs.
public struct MeetingPillView: View {
    let state: MeetingPillState
    let meter: MeetingLiveMeter
    let actions: MeetingPillActions

    public init(state: MeetingPillState, meter: MeetingLiveMeter, actions: MeetingPillActions = .init()) {
        self.state = state
        self.meter = meter
        self.actions = actions
    }

    /// You's hue and Them's on the ink, the same in both appearances (the ink is).
    private static var youColor: Color { HubPalette.dark.accent }
    private static var themColor: Color { HubPalette.dark.peachMark }

    public var body: some View {
        HStack(spacing: 9) {
            if state.paused {
                Image(systemName: "pause.fill")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(HubPillInk.warn)
                    .frame(width: 9)
            } else {
                Circle().fill(Color.red).frame(width: 8, height: 8)
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.3), lineWidth: 0.75))
            }
            Text(MeetingWindowText.timer(seconds: meter.elapsed))
                .font(.system(size: 12, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(state.paused ? HubPillInk.text2 : HubPillInk.text)
            Rectangle().fill(Color.white.opacity(0.14)).frame(width: 1, height: 14)
            HStack(spacing: 7) {
                miniMeter(.me)
                miniMeter(.them)
            }
        }
        .padding(.leading, 13)
        .padding(.trailing, 14)
        .frame(height: 34)
        .hubPill(warning: state.systemAudioSilent || state.captureProblem)
        .contentShape(Capsule())
        .onTapGesture { actions.open() }
        .contextMenu {
            Button(state.paused ? "Resume" : "Pause") { actions.pause(!state.paused) }
            Button(state.micMuted ? "Unmute my mic" : "Mute my mic") { actions.muteMicrophone(!state.micMuted) }
            Divider()
            Button("Stop notes") { actions.stop() }
        }
        .fixedSize()
        .help(state.captureProblem ? "Check recording in the notes window"
              : state.systemAudioSilent ? "\(AppIdentity.name) can't hear the call. Click to open the notes"
              : "Taking notes: violet is you, peach is the call. Click to open the notes")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.accessibilityLabel(state, elapsed: meter.elapsed))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { actions.open() }
        .accessibilityAction(named: state.paused ? "Resume" : "Pause") { actions.pause(!state.paused) }
        .accessibilityAction(named: state.micMuted ? "Unmute my mic" : "Mute my mic") {
            actions.muteMicrophone(!state.micMuted)
        }
        .accessibilityAction(named: "Stop notes") { actions.stop() }
    }

    private func miniMeter(_ track: Track) -> some View {
        let off = track == .me ? state.micMuted : state.systemAudioSilent
        return Group {
            if off {
                Image(systemName: track == .me ? "mic.slash.fill" : "speaker.slash.fill")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(track == .me ? HubPillInk.text2 : HubPillInk.warn)
                    .frame(width: 13, height: 12)
            } else {
                MeetingWindowLevelBars(level: state.paused ? 0 : meter.levels[track], count: 3,
                                       color: track == .me ? Self.youColor : Self.themColor, unlitOpacity: 0.28,
                                       height: 12)
            }
        }
    }

    /// What VoiceOver reads: "Taking notes, 12 minutes, 31 seconds", then "your mic is muted" and "the call's
    /// audio is silent" when they apply; "Notes paused" while paused.
    nonisolated static func accessibilityLabel(_ state: MeetingPillState, elapsed: TimeInterval) -> String {
        var parts = [state.paused ? "Notes paused" : "Taking notes", MeetingWindowText.spoken(seconds: elapsed)]
        if state.micMuted { parts.append("your mic is muted") }
        if state.systemAudioSilent { parts.append("the call's audio is silent") }
        if state.captureProblem { parts.append("check recording in the notes window") }
        return parts.joined(separator: ", ")
    }
}
