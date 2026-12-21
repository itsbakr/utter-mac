import SwiftUI

/// The pane strip (DESIGN 8.11): five 58 high items, a 26 icon tile over an 11 pt label; the selected item is
/// raised like the sidebar selection. Behaves as a tab bar for VoiceOver and the keyboard.
struct SettingsPaneStrip: View {
    @Environment(\.hubPalette) private var p
    @Binding var pane: HubSettingsPane
    /// Panes with a problem get a small amber dot (a missing permission, no Groq key).
    let attention: Set<HubSettingsPane>

    var body: some View {
        HStack(spacing: 4) {
            ForEach(HubSettingsPane.allCases) { item in
                let on = item == pane
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { pane = item }
                } label: {
                    VStack(spacing: 5) {
                        IconTile(item.symbol, tile: item.tile, size: 26, glyph: 12.5)
                            .overlay(alignment: .topTrailing) {
                                if attention.contains(item) {
                                    Circle().fill(p.warn).frame(width: 8, height: 8)
                                        .overlay(Circle().strokeBorder(p.cardTop, lineWidth: 1.5))
                                        .offset(x: 3, y: -3)
                                }
                            }
                        Text(item.title).font(.system(size: 11, weight: on ? .semibold : .medium))
                            .foregroundStyle(on ? p.text : p.text2)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 58)
                    .background { if on { RaisedSelectionBackground(radius: 12) } }
                    .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.title + (attention.contains(item) ? ", needs attention" : ""))
                .accessibilityAddTraits(on ? [.isSelected, .isButton] : .isButton)
            }
        }
        .padding(5)
        .background {
            let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
            shape.fill(p.isDark ? Color.white.opacity(0.04) : Color.white.opacity(0.55))
                .shadow(color: p.isDark || p.highContrast ? .clear : Color(hex: 0x2A1A8F, alpha: 0.06), radius: 10, y: 4)
                .overlay(shape.strokeBorder(p.isDark ? Color.white.opacity(0.07) : Color.white.opacity(0.95), lineWidth: 1))
                .overlay(shape.strokeBorder(p.highContrast ? p.hairline : .clear, lineWidth: 1))
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Settings panes")
    }
}

/// A form card (DESIGN 8.11): an eyebrow, a tactile card of rows, and an optional footer line.
struct SettingsFormCard<Trailing: View, Content: View>: View {
    let title: String
    let footer: String?
    let trailing: Trailing
    let content: Content

    init(_ title: String, footer: String? = nil, @ViewBuilder trailing: () -> Trailing, @ViewBuilder content: () -> Content) {
        self.title = title
        self.footer = footer
        self.trailing = trailing()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title) { trailing }
            VStack(spacing: 0) { content }
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(CardBackground(radius: HubRadius.card))
                .accessibilityElement(children: .contain)
                .accessibilityLabel(title)
            if let footer { SectionFooter(footer) }
        }
    }
}

extension SettingsFormCard where Trailing == EmptyView {
    init(_ title: String, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title, footer: footer, trailing: { EmptyView() }, content: content)
    }
}

/// A form row: a 26 icon tile, a 13 medium title that wraps instead of truncating, an optional 11 pt description,
/// the control trailing and a hairline inset to the text. About 52 high.
struct SettingsRow<Control: View>: View {
    @Environment(\.hubPalette) private var p
    let symbol: String
    let tile: HubTile
    let title: String
    let detail: String?
    let badge: String?
    let warning: Bool
    let divider: Bool
    let control: Control

    init(_ symbol: String, tile: HubTile, title: String, detail: String? = nil, badge: String? = nil, warning: Bool = false,
         divider: Bool = true, @ViewBuilder control: () -> Control) {
        self.symbol = symbol
        self.tile = tile
        self.title = title
        self.detail = detail
        self.badge = badge
        self.warning = warning
        self.divider = divider
        self.control = control()
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                IconTile(symbol, tile: tile, size: 26)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(title).font(HubFont.bodyMedium).foregroundStyle(p.text)
                            .fixedSize(horizontal: false, vertical: true)
                        if let badge { HubTag(badge, tone: .accent) }
                    }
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

extension SettingsRow where Control == EmptyView {
    init(_ symbol: String, tile: HubTile, title: String, detail: String? = nil, divider: Bool = true) {
        self.init(symbol, tile: tile, title: title, detail: detail, divider: divider) { EmptyView() }
    }
}

/// A row-wide hairline inset to the text, for content placed between rows.
struct SettingsRowDivider: View {
    @Environment(\.hubPalette) private var p
    var inset: CGFloat = 38

    var body: some View {
        Rectangle().fill(p.hairline).frame(height: 1).padding(.leading, inset)
    }
}

/// An anywhere chord as keycaps that a click records again ("Press keys", Escape cancels), then its switch.
struct ShortcutControl: View {
    @Environment(\.hubPalette) private var p
    let title: String
    let state: ShortcutState
    let onRecord: @MainActor () -> Void
    let onToggle: @MainActor (Bool) -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onRecord) {
                Group {
                    if state.recording {
                        Text("Press keys")
                            .font(HubFont.calloutSemibold)
                            .foregroundStyle(p.accentStrong)
                            .padding(.horizontal, 8)
                            .frame(height: 22)
                            .background(Capsule().fill(p.accentWash))
                            .overlay(Capsule().strokeBorder(p.accent.opacity(0.45), lineWidth: 1))
                    } else {
                        HStack(spacing: 3) {
                            ForEach(Array(state.keys.enumerated()), id: \.offset) { _, key in KeyCap(key) }
                        }
                    }
                }
                .opacity(state.isOn || state.recording ? 1 : 0.5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(state.recording ? "Press the new keys, or Escape to keep these" : "Click to record new keys")
            .accessibilityLabel(state.recording ? "\(title), waiting for keys" : "\(title) keys, \(state.keys.joined())")
            .accessibilityHint("Records new keys")
            HubSwitch(title, isOn: Binding(get: { state.isOn }, set: onToggle))
        }
    }
}

/// The listening pill, the cleaning pill and the idle bar over a tiny desktop (DESIGN 10.5).
struct SettingsPillPreview: View {
    @Environment(\.hubPalette) private var p
    let triggerSide: String?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        ZStack(alignment: .bottom) {
            shape.fill(PillWallpaper.gradient(dark: p.isDark))
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(p.isDark ? Color(hex: 0x2E2A3A) : Color.white.opacity(0.92))
                .overlay(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 4) {
                            ForEach([0xFF5F57, 0xFEBC2E, 0x28C840] as [UInt32], id: \.self) { c in
                                Circle().fill(Color(hex: c)).frame(width: 5, height: 5)
                            }
                        }
                        ForEach([0.9, 0.7, 0.8], id: \.self) { w in
                            Capsule().fill(p.isDark ? Color.white.opacity(0.16) : Color(hex: 0x16122E, alpha: 0.12))
                                .frame(width: 200 * w, height: 4)
                        }
                    }
                    .padding(8)
                }
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(p.isDark ? Color.white.opacity(0.08) : Color(hex: 0x6B4A2B, alpha: 0.08), lineWidth: 1))
                .padding(.horizontal, 26)
                .padding(.top, 14)
                .padding(.bottom, 64)
            HStack(alignment: .center, spacing: 14) {
                VStack(spacing: 6) {
                    PillCapsule(.listening(quotaWarning: false))
                    caption("Talking")
                }
                VStack(spacing: 6) {
                    PillCapsule(.working(.cleaning, command: false))
                    caption("After you let go")
                }
                VStack(spacing: 6) {
                    RestingBar(RestingBarState(triggerSide: triggerSide)).frame(height: 34)
                    caption("Idle bar")
                }
            }
            .padding(.bottom, 8)
        }
        .frame(height: 150)
        .clipShape(shape)
        .overlay(shape.strokeBorder(p.hairline, lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Preview: the pill while you talk, the pill while cleanup runs, and the idle bar")
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(HubFont.footnote).foregroundStyle(p.text2)
    }
}

/// A trailing "Open System Settings ↗" style link: accent text with an arrow, a real button.
struct SettingsLink: View {
    @Environment(\.hubPalette) private var p
    let title: String
    let external: Bool
    let action: () -> Void

    init(_ title: String, external: Bool = true, action: @escaping () -> Void) {
        self.title = title
        self.external = external
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Text(title).font(HubFont.calloutSemibold)
                Image(systemName: external ? "arrow.up.right" : "chevron.right").font(.system(size: 9, weight: .bold))
            }
            .foregroundStyle(p.accentStrong)
            .frame(minHeight: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}
