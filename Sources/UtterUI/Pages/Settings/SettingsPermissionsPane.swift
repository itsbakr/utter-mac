import SwiftUI
import UtterCore

/// Settings > Permissions (DESIGN 10.14): a summary with Check again, a card per permission with a proof that it
/// works or the steps to allow it, then Secure input and the Groq key in the Keychain.
struct SettingsPermissionsPane: View {
    @Environment(\.hubPalette) private var p
    let data: PermissionsData
    let now: Date
    let actions: SettingsActions

    var body: some View {
        VStack(spacing: 16) {
            summary
            HStack(alignment: .top, spacing: 16) {
                ForEach(SettingsPermission.allCases, id: \.self) { permission in
                    PermissionCard(permission: permission, state: state(permission), data: data, actions: actions)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: 16) {
                secureInput
                keychain
            }
            .fixedSize(horizontal: false, vertical: true)
            SectionFooter("Permissions belong to the app's code signature, so a rebuild signed with the same identity keeps them.")
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func state(_ permission: SettingsPermission) -> PermissionState {
        switch permission {
        case .microphone: data.microphone
        case .accessibility: data.accessibility
        case .inputMonitoring: data.inputMonitoring
        }
    }

    private var summary: some View {
        let missing = data.missing
        let ok = missing.isEmpty && data.hotkeyRunning
        let title = ok ? "\(AppIdentity.name) has what it needs"
            : missing.isEmpty ? "The trigger key is not listening"
            : missing.count == 1 ? "\(AppIdentity.name) needs \(SettingsText.permissionTitle(missing[0]))"
            : "\(AppIdentity.name) needs \(missing.count) permissions"
        let detail = ok
            ? "Checked \(HubFormat.relative(data.checkedAt, to: now)). If one goes missing, \(AppIdentity.name) checks every 2 seconds and starts again once allowed."
            : data.hotkeyProblem ?? "Allow it below. \(AppIdentity.name) checks every 2 seconds and starts again once allowed."
        return HStack(spacing: 14) {
            IconTile(ok ? "checkmark.shield.fill" : "exclamationmark.shield.fill", tile: ok ? .mint : .amber, size: 40, glyph: 19)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(HubFont.title3).foregroundStyle(p.text)
                Text(detail).font(HubFont.callout).foregroundStyle(p.text2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 12)
            Button(action: actions.checkPermissions) { HubButtonLabel("Check again", symbol: "arrow.clockwise") }
                .buttonStyle(.hub(.bordered, compact: true))
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, minHeight: 80)
        .background(CardBackground(radius: HubRadius.card))
    }

    private var secureInput: some View {
        let holder = data.secureInputHolder
        return InfoCard(symbol: "lock.fill", tile: .rose, title: "Secure input",
                        text: "When another app turns on secure input, macOS hides keys from every app. \(AppIdentity.name) pauses, "
                            + "copies the take, and the pill names the app.",
                        status: holder == nil ? ("Off right now", "checkmark", .good) : ("On in \(holder ?? "")", "lock.fill", .warn),
                        foot: holder == nil ? "No app holds it now" : "Takes are copied until \(holder ?? "it") lets go")
    }

    private var keychain: some View {
        let status: (String, String, ChipTone) = data.keychainDenied ? ("Locked", "exclamationmark.triangle.fill", .warn)
            : data.hasGroqKey ? ("Available", "checkmark", .good) : ("No key yet", "key", .neutral)
        let foot = data.keychainDenied ? "Save the key again in Models"
            : data.hasGroqKey ? "Replace or remove it in Models" : "Add one in Models"
        return InfoCard(symbol: "key.fill", tile: .amber, title: "Groq key in your Keychain",
                        text: "Read at launch and when you save a new key. Rebuilds keep access, because the app's "
                            + "signature stays the same.",
                        status: status, foot: foot)
    }
}

/// One permission: tile, status chip, name, why Yapnip needs it, a well with proof that it works (or the steps
/// to allow it), and the System Settings link.
private struct PermissionCard: View {
    @Environment(\.hubPalette) private var p
    let permission: SettingsPermission
    let state: PermissionState
    let data: PermissionsData
    let actions: SettingsActions

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                IconTile(symbol, tile: tile, size: 40, glyph: 18)
                Spacer()
                switch state {
                case .allowed: HubChip("Allowed", symbol: "checkmark", tone: .good)
                case .notNeeded: HubChip("Not needed", tone: .neutral)
                case .askable, .needed: HubChip("Needed", symbol: "exclamationmark.triangle.fill", tone: .warn)
                }
            }
            Text(SettingsText.permissionTitle(permission)).font(HubFont.title3).foregroundStyle(p.text)
                .padding(.top, 14)
            Text(SettingsText.permissionWhy(permission)).font(HubFont.callout).foregroundStyle(p.text2).lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 5)
            Spacer(minLength: 14)
            proof
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
                .background(WellBackground(radius: 10))
            HStack(spacing: 10) {
                if state == .askable {
                    Button("Allow…") { actions.requestPermission(permission) }.buttonStyle(.hub(.prominent, compact: true))
                }
                SettingsLink("Open System Settings") { actions.openSystemSettings(permission) }
            }
            .padding(.top, 12)
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .frame(minHeight: 262)
        .background(CardBackground(radius: HubRadius.card))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(SettingsText.permissionTitle(permission))
    }

    private var symbol: String {
        switch permission {
        case .microphone: "mic.fill"
        case .accessibility: "accessibility"
        case .inputMonitoring: "keyboard.fill"
        }
    }

    private var tile: HubTile {
        switch permission {
        case .microphone: .coral
        case .accessibility: .blue
        case .inputMonitoring: .violet
        }
    }

    @ViewBuilder private var proof: some View {
        if state.isMissing {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "list.number").font(.system(size: 11, weight: .semibold)).foregroundStyle(p.warnText)
                    .frame(width: 18)
                Text(steps).font(HubFont.subheadlineMedium).foregroundStyle(p.text2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            HStack(spacing: 10) {
                art.frame(width: 64, height: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(proofTitle).font(HubFont.subheadlineMedium).foregroundStyle(p.text2).lineLimit(1)
                    Text(proofDetail).font(HubFont.footnote).foregroundStyle(p.text3).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private var steps: String {
        switch permission {
        case .microphone: state == .askable ? "Click Allow, then OK in the macOS prompt."
            : "In Privacy & Security › Microphone, turn on \(AppIdentity.name)."
        case .accessibility: "In Privacy & Security › Accessibility, turn on \(AppIdentity.name)."
        case .inputMonitoring: "In Privacy & Security › Input Monitoring, turn on \(AppIdentity.name)."
        }
    }

    private var proofTitle: String {
        switch permission {
        case .microphone: data.microphoneName
        case .accessibility: data.lastApp.map { "Pastes into \($0.name)" } ?? "Pastes where you type"
        case .inputMonitoring: data.hotkeyRunning ? "Key listener running" : "Key listener stopped"
        }
    }

    private var proofDetail: String {
        let key = data.triggerSide.map { "\(data.triggerKey) \($0)" } ?? data.triggerKey
        switch permission {
        case .microphone: return "Only while you hold \(key)"
        case .accessibility: return data.lastApp == nil ? "The app in front gets the take" : "The last app you were in"
        case .inputMonitoring: return data.hotkeyRunning ? "Hears \(key) in any app" : "Allow Accessibility first"
        }
    }

    @ViewBuilder private var art: some View {
        switch permission {
        case .microphone:
            VoiceBars([0.3, 0.55, 0.9, 1.0, 0.7, 0.45, 0.6, 0.3], barWidth: 3, gap: 2.5, height: 22,
                      colors: [p.accent.opacity(0.7), p.accent])
        case .accessibility:
            HStack(spacing: 5) {
                AppIconView(bundleID: data.lastApp?.bundleID, size: 16)
                HStack(spacing: 1) {
                    Capsule().fill(p.text3.opacity(0.35)).frame(width: 22, height: 3)
                    Rectangle().fill(p.accent).frame(width: 1.5, height: 11)
                }
                .padding(.horizontal, 5).frame(height: 18)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(p.diffPane))
                .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(p.accent.opacity(0.45), lineWidth: 1))
            }
        case .inputMonitoring:
            KeyCap(data.triggerKey, detail: data.triggerSide)
        }
    }
}

/// A wide card for one fact: tile, title, status chip, a sentence and a footnote.
private struct InfoCard: View {
    @Environment(\.hubPalette) private var p
    let symbol: String
    let tile: HubTile
    let title: String
    let text: String
    let status: (String, String, ChipTone)
    let foot: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            IconTile(symbol, tile: tile, size: 32, glyph: 15)
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(title).font(HubFont.headline).foregroundStyle(p.text)
                    Spacer()
                    HubChip(status.0, symbol: status.1, tone: status.2)
                }
                Text(text).font(HubFont.callout).foregroundStyle(p.text2).lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                HStack(spacing: 5) {
                    Image(systemName: "clock").font(.system(size: 9.5, weight: .semibold)).accessibilityHidden(true)
                    Text(foot).font(HubFont.subheadlineMedium)
                }
                .foregroundStyle(p.text3)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .frame(minHeight: 144)
        .background(CardBackground(radius: HubRadius.card))
        .accessibilityElement(children: .combine)
    }
}
