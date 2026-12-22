import SwiftUI
import UtterCore

/// Settings > Models (DESIGN 10.5): the Groq key with Test, the speech model and upload format, cleanup switches,
/// usage on Groq's day and the limits Yapnip keeps to.
struct SettingsModelsPane: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubViewport) private var viewport
    @Binding var settings: UtterCore.Settings
    let data: SettingsPageData
    let actions: SettingsActions
    @State private var editingLimits = false

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(spacing: 18) {
                GroqKeyCard(state: data.groqKey, actions: actions)
                speech
                cleanup
            }
            .frame(maxWidth: .infinity)

            VStack(spacing: 18) {
                SettingsFormCard("Groq usage by model",
                                 footer: "Lean mode skips optional cleanup at "
                                    + "\(HubFormat.percent(settings.limits.leanAtTokenShare)) of daily tokens or below "
                                    + "\(settings.limits.leanBelowRequests) cleanup requests left.") {
                    GroqUsage(quota: data.quota)
                }
                limits
            }
            .frame(width: viewport.isNarrow ? 300 : 340)
        }
        .sheet(isPresented: $editingLimits) {
            LimitsEditor(limits: $settings.limits) { editingLimits = false }
                .hubTheme()
        }
    }

    private var speech: some View {
        SettingsFormCard("Speech") {
            HStack(spacing: 10) {
                ForEach([WhisperModel.turbo, .v3], id: \.self) { model in
                    ModelOption(model: model, selected: settings.whisperModel == model) { settings.whisperModel = model }
                }
            }
            .padding(.vertical, 12)
            Rectangle().fill(p.hairline).frame(height: 1)
            SettingsRow("waveform.badge.mic", tile: .blue, title: "Upload format", divider: false) {
                HubPopUp("Upload format", selection: $settings.uploadFormat,
                         options: [AudioUploadFormat.flac, .wav].map { ($0, SettingsText.upload($0)) }, width: 150)
            }
        }
    }

    private var cleanup: some View {
        SettingsFormCard("Cleanup") {
            SettingsRow("wand.and.stars", tile: .coral, title: "AI cleanup",
                        detail: "\(SettingsText.modelName(settings.cleanupModel)) removes fillers and false starts and keeps your wording") {
                HubSwitch("AI cleanup", isOn: $settings.cleanupEnabled)
            }
            SettingsRow("text.line.first.and.arrowtriangle.forward", tile: .violet, title: "Clean long takes while you speak",
                        detail: "Takes over a minute and a half land sooner. Uses up to 1.8x the tokens.", badge: "New") {
                HubSwitch("Clean long takes while you speak", isOn: $settings.progressiveCleanupEnabled)
                    .disabled(!settings.cleanupEnabled)
            }
            SettingsRow("return", tile: .slate, title: "\u{201C}Press enter\u{201D} at the end sends Return", divider: false) {
                HubSwitch("Press enter at the end sends Return", isOn: $settings.pressEnterEnabled)
            }
        }
    }

    private var limits: some View {
        let custom = settings.limits != .freePlan
        let l = settings.limits
        return SettingsFormCard(custom ? "Your limits" : "Free plan limits") {
            if custom { HubChip("Custom", tone: .neutral) }
        } content: {
            VStack(spacing: 0) {
                limitRow("Requests and tokens", "A minute", "A day", header: true)
                limitRow("Whisper requests", l.whisperRequestsPerMinute.formatted(), l.whisperRequestsPerDay.formatted())
                limitRow("Chat requests", l.chatRequestsPerMinute.formatted(), l.chatRequestsPerDay.formatted())
                limitRow("Chat tokens", HubFormat.compact(l.chatTokensPerMinute), HubFormat.compact(l.chatTokensPerDay),
                         last: true)
            }
            .padding(.vertical, 6)
            HStack(alignment: .center) {
                Text("Whisper audio: \(Self.hours(l.whisperAudioSecondsPerHour)) an hour,\n\(Self.hours(l.whisperAudioSecondsPerDay)) a day")
                    .font(HubFont.subheadline).foregroundStyle(p.text3)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Edit limits") { editingLimits = true }.buttonStyle(.hub(.bordered, compact: true))
            }
            .padding(.bottom, 12)
        }
    }

    /// "2 hours", "90 minutes".
    static func hours(_ seconds: Int) -> String {
        seconds % 3_600 == 0 ? HubFormat.count(seconds / 3_600, "hour", "hours") : SettingsText.minutes(seconds)
    }

    private func limitRow(_ name: String, _ perMinute: String, _ perDay: String, header: Bool = false,
                          last: Bool = false) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(name).font(header ? HubFont.subheadlineSemibold : HubFont.callout).foregroundStyle(header ? p.text3 : p.text2)
                Spacer()
                Text(perMinute).font(header ? HubFont.subheadlineSemibold : HubFont.calloutMedium).monospacedDigit()
                    .foregroundStyle(header ? p.text3 : p.text).frame(width: 84, alignment: .trailing)
                Text(perDay).font(header ? HubFont.subheadlineSemibold : HubFont.calloutMedium).monospacedDigit()
                    .foregroundStyle(header ? p.text3 : p.text).frame(width: 64, alignment: .trailing)
            }
            .padding(.vertical, header ? 6 : 7)
            .accessibilityElement(children: .combine)
            if !last { Rectangle().fill(p.hairline).frame(height: 1) }
        }
    }
}

/// The Groq key: masked, its state, Test, and a field to paste a new one. The key never comes back from the
/// Keychain into the page; Test checks the saved key, or the typed one.
private struct GroqKeyCard: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubRenderMode) private var renderMode
    let state: GroqKeyState
    let actions: SettingsActions
    @State private var editing = false
    @State private var key = ""
    @State private var confirmRemove = false

    private var trimmed: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var showsField: Bool { editing || !state.hasKey || state.keychainDenied }
    /// Test, Replace, Remove or Import show in a row of their own; with none, the link sits beside the field.
    private var hasButtons: Bool { (state.hasKey && !showsField) || (state.hasKey && editing) || state.canImportFromEnv }

    private var link: some View {
        SettingsLink(state.hasKey ? "Groq console" : "Get a free key", action: actions.openKeyPage)
    }

    var body: some View {
        let status = SettingsText.keyStatus(state)
        SettingsFormCard("Groq API key") {
            SettingsRow("key.fill", tile: .amber, title: "Personal key",
                        detail: state.keychainDenied ? "The Keychain did not hand \(AppIdentity.name) the key. Paste it again."
                            : state.hasKey ? "In your Keychain, sent only to Groq" : "Free at console.groq.com, kept in your Keychain",
                        warning: state.keychainDenied) {
                HStack(spacing: 8) {
                    if state.hasKey && !state.keychainDenied {
                        Text("gsk_••••••••••").font(.system(size: 12, weight: .medium, design: .monospaced)).foregroundStyle(p.text2)
                            .fixedSize()
                            .padding(.horizontal, 10).frame(height: 26)
                            .background(WellBackground(radius: HubRadius.buttonCompact))
                            .accessibilityLabel("Saved key, hidden")
                    }
                    HubChip(status.text, symbol: status.symbol, tone: status.tone)
                }
            }
            if showsField {
                HStack(spacing: 8) {
                    keyField
                    Button("Save") { save() }.buttonStyle(.hub(.prominent, compact: true)).disabled(trimmed.isEmpty)
                    Button("Test") { actions.testKey(trimmed) }.buttonStyle(.hub(.bordered, compact: true))
                        .disabled(trimmed.isEmpty || state.status == .testing)
                    if editing {
                        Button("Cancel") { editing = false; key = "" }.buttonStyle(.hub(.bordered, compact: true))
                    }
                    if !hasButtons { link }
                }
                .padding(.vertical, 12)
            }
            if hasButtons {
                HStack(spacing: 8) {
                    if state.hasKey && !showsField {
                        Button { actions.testKey(nil) } label: { HubButtonLabel("Test key", symbol: "checkmark.seal") }
                            .buttonStyle(.hub(.bordered, compact: true))
                            .disabled(state.status == .testing)
                        Button("Replace") { editing = true }.buttonStyle(.hub(.bordered, compact: true))
                    }
                    if state.hasKey && editing {
                        Button("Remove key") { confirmRemove = true }
                            .buttonStyle(.hub(.danger, compact: true))
                            .accessibilityLabel("Remove the Groq key from the Keychain")
                    }
                    if state.canImportFromEnv {
                        Button("Import from .env", action: actions.importKeyFromEnv).buttonStyle(.hub(.bordered, compact: true))
                            .help("Development builds only: reads Groq_API_KEY from the repository .env")
                    }
                    Spacer(minLength: 8)
                    link
                }
                .padding(.bottom, 12)
                .padding(.top, showsField ? 0 : 2)
            }
        }
        .onChange(of: state.status) { _, status in
            if status == .saved || status == .imported { editing = false; key = "" }
        }
        .confirmationDialog("Remove the Groq key?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove key", role: .destructive) {
                actions.removeKey()
                editing = false
            }
        } message: {
            Text("The key leaves your Keychain and dictation stops until you add one again. Your history, dictionary and settings stay.")
        }
    }

    @ViewBuilder private var keyField: some View {
        let shape = RoundedRectangle(cornerRadius: HubRadius.buttonCompact, style: .continuous)
        Group {
            if renderMode {
                Text("Paste your Groq API key").font(HubFont.callout).foregroundStyle(p.text3)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                SecureField("Groq API key", text: $key, prompt: Text("Paste your Groq API key"))
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, design: .monospaced))
                    .onSubmit(save)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(ControlBackground(shape))
    }

    private func save() {
        guard !trimmed.isEmpty else { return }
        actions.saveKey(trimmed)
    }
}

/// A selectable speech model card: radio, name, one line on speed.
private struct ModelOption: View {
    @Environment(\.hubPalette) private var p
    let model: WhisperModel
    let selected: Bool
    let action: () -> Void

    var body: some View {
        let text = SettingsText.whisper(model)
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        Button(action: action) {
            HStack(alignment: .top, spacing: 10) {
                Circle().strokeBorder(selected ? p.accent : p.text3.opacity(0.5), lineWidth: selected ? 5 : 1.5)
                    .frame(width: 16, height: 16)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(text.title).font(HubFont.calloutSemibold).foregroundStyle(p.text)
                        if model == .turbo { HubTag("Default", tone: .accent) }
                    }
                    Text(text.detail).font(HubFont.subheadline).foregroundStyle(p.text3).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 66, alignment: .top)
            .background(shape.fill(selected ? p.accentWash : p.inset))
            .overlay(shape.strokeBorder(selected ? p.accent.opacity(0.45) : p.insetStroke, lineWidth: selected ? 1.5 : 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }
}

/// Groq's day (UTC): headroom, the three meters and the reset time, from the quota ledger.
private struct GroqUsage: View {
    @Environment(\.hubPalette) private var p
    let quota: HomeQuota

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 6) {
                Text(quota.headroomText)
                    .font(HubFont.display(28)).monospacedDigit().foregroundStyle(p.text)
                Text("headroom left").font(HubFont.calloutMedium).foregroundStyle(p.text2)
                Spacer(minLength: 4)
                QuotaHealthChip(health: quota.health)
            }
            .accessibilityElement(children: .combine)
            ForEach(quota.lines) { line in
                ModelBudgetRow(line: line)
            }
            HStack(spacing: 5) {
                Image(systemName: "arrow.clockwise").font(.system(size: 9.5, weight: .bold)).accessibilityHidden(true)
                Text("Local daily counts reset at \(HubFormat.time(quota.resetsAt))").font(HubFont.subheadlineMedium)
            }
            .foregroundStyle(p.text3)
        }
        .padding(.vertical, 14)
    }
}

/// Edit limits: every request, token and audio limit Yapnip keeps to, lean mode, and the free plan defaults.
private struct LimitsEditor: View {
    @Environment(\.hubPalette) private var p
    @Binding var limits: QuotaLimits
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Limits").font(HubFont.title3).foregroundStyle(p.text)
                Text("\(AppIdentity.name) stays under these. The defaults are Groq's free plan, per model.")
                    .font(HubFont.callout).foregroundStyle(p.text2)
            }
            VStack(spacing: 0) {
                field("Whisper requests a minute", $limits.whisperRequestsPerMinute)
                field("Whisper requests a day", $limits.whisperRequestsPerDay)
                field("Whisper audio seconds an hour", $limits.whisperAudioSecondsPerHour)
                field("Whisper audio seconds a day", $limits.whisperAudioSecondsPerDay)
                field("Chat requests a minute", $limits.chatRequestsPerMinute)
                field("Chat requests a day", $limits.chatRequestsPerDay)
                field("Chat tokens a minute", $limits.chatTokensPerMinute)
                field("Chat tokens a day", $limits.chatTokensPerDay)
                HStack {
                    Text("Lean mode from daily tokens used").font(HubFont.body).foregroundStyle(p.text)
                    Spacer()
                    Stepper(value: Binding(get: { Int((limits.leanAtTokenShare * 100).rounded()) },
                                           set: { limits.leanAtTokenShare = Double($0) / 100 }), in: 50...100, step: 5) {
                        Text(HubFormat.percent(limits.leanAtTokenShare)).font(HubFont.bodyMedium).monospacedDigit()
                    }
                    .fixedSize()
                }
                .padding(.vertical, 8)
                Rectangle().fill(p.hairline).frame(height: 1)
                field("Lean mode below requests left", $limits.leanBelowRequests, divider: false)
            }
            .padding(.horizontal, 14)
            .background(CardBackground(radius: HubRadius.card))
            HStack {
                Button("Reset to free plan") { limits = .freePlan }.buttonStyle(.hubBordered).disabled(limits == .freePlan)
                Spacer()
                Button("Done", action: done).buttonStyle(.hubProminent).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
        .background(HubCanvas())
    }

    private func field(_ title: String, _ value: Binding<Int>, divider: Bool = true) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).font(HubFont.body).foregroundStyle(p.text)
                Spacer()
                TextField(title, value: value, format: .number)
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(width: 110)
            }
            .padding(.vertical, 8)
            if divider { Rectangle().fill(p.hairline).frame(height: 1) }
        }
    }
}
