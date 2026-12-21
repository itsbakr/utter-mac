import SwiftUI
import UtterCore

/// The Microphone rows of Settings > General > Recording (SPEC 5.12, DESIGN 10.5): the pop-up with every input
/// and its transport icon, the line that says what takes record from, and "Prefer the built-in mic" while the
/// system default is followed. Rows only: they sit in a form card with the other Recording rows.
public struct MicrophoneRows: View {
    let choices: MicrophoneChoices
    @Binding var selection: String?
    @Binding var preferBuiltIn: Bool
    let compact: Bool
    let lastDivider: Bool

    /// `compact` narrows the pop-up for windows under 1,100 pt; `lastDivider` draws the hairline under the last
    /// row when more rows follow in the card.
    public init(choices: MicrophoneChoices, selection: Binding<String?>, preferBuiltIn: Binding<Bool>,
                compact: Bool = false, lastDivider: Bool = true) {
        self.choices = choices
        _selection = selection
        _preferBuiltIn = preferBuiltIn
        self.compact = compact
        self.lastDivider = lastDivider
    }

    public var body: some View {
        ExtrasFormRow("mic.fill", tile: .coral, title: "Microphone", detail: choices.detail, warning: choices.isWarning,
                      divider: choices.showsBuiltInPreference || lastDivider) {
            MicrophonePopUp(choices: choices, selection: $selection, compact: compact)
        }
        if choices.showsBuiltInPreference {
            ExtrasFormRow("airpodspro", tile: .indigo, title: "Prefer the built-in mic with headsets",
                          detail: "Keeps AirPods and other headsets in high-quality playback",
                          divider: lastDivider) {
                HubSwitch("Prefer the built-in mic with headsets", isOn: $preferBuiltIn)
            }
        }
    }
}

/// The Undo cleanup row of Settings > Shortcuts > Anywhere (SPEC 7.7, DESIGN 10.12): the chord as keycaps and
/// a switch. `recorder` replaces the keycaps with the chord recorder when the screen has one.
public struct UndoCleanupShortcutRow<Recorder: View>: View {
    let keys: [String]
    @Binding var isOn: Bool
    let divider: Bool
    let recorder: Recorder?

    public init(keys: [String], isOn: Binding<Bool>, divider: Bool = true, @ViewBuilder recorder: () -> Recorder) {
        self.keys = keys
        _isOn = isOn
        self.divider = divider
        self.recorder = recorder()
    }

    public var body: some View {
        ExtrasFormRow("arrow.uturn.backward", tile: .coral, title: "Undo cleanup", detail: "Puts back what you said",
                      divider: divider) {
            HStack(spacing: 10) {
                if let recorder { recorder } else { KeyCombo(keys, compact: false) }
                HubSwitch("Undo cleanup", isOn: $isOn)
            }
        }
    }
}

extension UndoCleanupShortcutRow where Recorder == EmptyView {
    public init(keys: [String], isOn: Binding<Bool>, divider: Bool = true) {
        self.keys = keys
        _isOn = isOn
        self.divider = divider
        recorder = nil
    }
}

/// The microphone pop-up: the system pop-up menu in the app, with a transport icon per entry and the system
/// default apart; drawn in renders. The closed label names the device takes record from.
struct MicrophonePopUp: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubRenderMode) private var renderMode
    let choices: MicrophoneChoices
    @Binding var selection: String?
    let compact: Bool

    private var width: CGFloat { compact ? 130 : 196 }
    private var label: String { compact ? choices.compactLabel : choices.label }

    var body: some View {
        if renderMode {
            let shape = RoundedRectangle(cornerRadius: HubRadius.buttonCompact, style: .continuous)
            HStack(spacing: 8) {
                if choices.isWarning, !compact {
                    Image(systemName: "mic.slash").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(p.warnText)
                }
                Text(label).font(HubFont.callout).foregroundStyle(choices.isWarning ? p.warnText : p.text)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(p.text3)
            }
            .padding(.horizontal, 10)
            .frame(width: width, height: 26)
            .background(ControlBackground(shape))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Microphone")
            .accessibilityValue(choices.label)
        } else {
            Menu {
                Picker("Microphone", selection: $selection) {
                    Section {
                        ForEach(choices.options.prefix(1)) { item($0) }
                    }
                    Section {
                        ForEach(choices.options.dropFirst()) { item($0) }
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                if choices.isWarning {
                    Label(label, systemImage: "mic.slash").lineLimit(1)
                } else {
                    Text(label).lineLimit(1)
                }
            }
            .frame(width: width)
            .accessibilityLabel("Microphone")
            .accessibilityValue(choices.label)
        }
    }

    private func item(_ option: MicrophoneOption) -> some View {
        Label(option.title, systemImage: option.symbol).tag(option.uid)
    }
}

/// A form row as DESIGN 8 draws it inside a form card: a 26 pt icon tile, a 13 medium title that wraps, an
/// optional 11 pt description, the control at the trailing edge and a hairline inset to the text.
struct ExtrasFormRow<Control: View>: View {
    @Environment(\.hubPalette) private var p
    let symbol: String
    let tile: HubTile
    let title: String
    let detail: String?
    let warning: Bool
    let divider: Bool
    let control: Control

    init(_ symbol: String, tile: HubTile, title: String, detail: String? = nil, warning: Bool = false,
         divider: Bool = true, @ViewBuilder control: () -> Control) {
        self.symbol = symbol
        self.tile = tile
        self.title = title
        self.detail = detail
        self.warning = warning
        self.divider = divider
        self.control = control()
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                IconTile(symbol, tile: tile, size: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(HubFont.bodyMedium).foregroundStyle(p.text)
                        .fixedSize(horizontal: false, vertical: true)
                    if let detail {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            if warning {
                                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 9.5, weight: .semibold))
                                    .accessibilityHidden(true)
                            }
                            Text(detail).font(HubFont.subheadline).lineSpacing(1)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .foregroundStyle(warning ? p.warnText : p.text3)
                    }
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 12)
                control
            }
            .padding(.vertical, 11)
            if divider { Rectangle().fill(p.hairline).frame(height: 1).padding(.leading, 38) }
        }
    }
}
