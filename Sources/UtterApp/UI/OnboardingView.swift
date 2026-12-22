import AVFoundation
import SwiftUI
import UtterCore
import UtterUI

/// First launch: microphone, Accessibility, the Groq key and a practice field (SPEC 10.3).
struct OnboardingView: View {
    enum Step: Int, CaseIterable {
        case welcome, microphone, accessibility, key, practice, done
    }

    let model: AppModel
    let actions: AppActions
    @Bindable var settings: SettingsStore
    /// Opens a Hub page; onboarding stays open behind it.
    let open: (HubRoute) -> Void
    let onFinish: () -> Void

    @State private var step: Step = .welcome
    @State private var probe = PermissionProbe()
    @State private var practiceText = ""

    var body: some View {
        VStack(spacing: 0) {
            ProgressDots(count: Step.allCases.count, current: step.rawValue)
                .padding(.top, 18)
            Group {
                switch step {
                case .welcome: welcome
                case .microphone: microphone
                case .accessibility: accessibility
                case .key: key
                case .practice: practice
                case .done: done
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, 36)
            .padding(.top, 20)
            Divider()
            footer.padding(16)
        }
        .frame(width: 600, height: 520)
        .task { await probe.poll() }
    }

    private var triggerName: String { settings.settings.triggerSide.keyName }

    private var welcome: some View {
        StepPage(symbol: "waveform", title: "Welcome to \(AppIdentity.name)",
                 text: "Hold \(triggerName), talk, and let go: your words land wherever the cursor is, "
                    + "cleaned up lightly and with your technical terms intact.") {
            VStack(alignment: .leading, spacing: 10) {
                Tip(symbol: "hand.tap", text: "Hold \(triggerName) to talk, release to insert.")
                Tip(symbol: "lock", text: "Double-tap \(triggerName) for hands-free, press it again to stop.")
                Tip(symbol: "escape", text: "Esc cancels. Option still works for typing and shortcuts.")
                Tip(symbol: "cloud", text: "Dictation and cleanup use your own Groq API key.")
            }
        }
    }

    private var microphone: some View {
        StepPage(symbol: "mic", title: "Microphone",
                 text: "\(AppIdentity.name) uses your microphone for dictation and meeting notes. "
                    + "Dictation audio goes to Groq. Meetings can use Apple Speech or send audio to Groq.") {
            PermissionRow(title: "Microphone", detail: microphoneDetail, granted: probe.microphone == .authorized,
                          actionTitle: probe.microphone == .notDetermined ? "Allow" : nil,
                          pane: .microphone) {
                Task {
                    _ = await Permissions.requestMicrophone()
                    probe.refresh()
                }
            }
        }
    }

    private var microphoneDetail: String {
        switch probe.microphone {
        case .authorized: "Allowed"
        case .denied, .restricted: "Denied: turn \(AppIdentity.name) on in System Settings"
        default: "Not asked yet"
        }
    }

    private var accessibility: some View {
        StepPage(symbol: "accessibility", title: "Accessibility",
                 text: "Needed to see the \(triggerName) key, to paste with Cmd+V and to read the text around "
                    + "the cursor for spacing. Nothing you type is recorded.") {
            VStack(alignment: .leading, spacing: 12) {
                PermissionRow(title: "Accessibility", detail: probe.accessibility ? "Allowed" : "Waiting for permission",
                              granted: probe.accessibility, actionTitle: "Grant", pane: .accessibility) {
                    _ = Permissions.accessibilityTrusted(prompt: true)
                }
                if model.hotkeyStatus == .needsInputMonitoring || (probe.accessibility && !probe.inputMonitoring
                    && model.hotkeyStatus != .running) {
                    PermissionRow(title: "Input Monitoring", detail: "Only needed when the hotkey still does not start",
                                  granted: probe.inputMonitoring, actionTitle: "Grant", pane: .inputMonitoring) {
                        _ = Permissions.requestInputMonitoring()
                    }
                }
                Text("After you switch \(AppIdentity.name) on in System Settings, this page updates by itself.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var key: some View {
        StepPage(symbol: "key", title: "Groq API key",
                 text: "Get a key at console.groq.com. Click Save to store it in Keychain, then Test key.") {
            GroqKeyField(model: model, actions: actions)
        }
    }

    private var practice: some View {
        StepPage(symbol: "text.cursor", title: "Try it",
                 text: "Click in the box, hold \(triggerName), say a sentence, release.") {
            VStack(alignment: .leading, spacing: 8) {
                TextEditor(text: $practiceText)
                    .font(.body)
                    .frame(height: 140)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary))
                Text(practiceHint)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var practiceHint: String {
        switch model.phase {
        case .listening, .locked: "Listening…"
        case .transcribing, .cleaning, .inserting: "Working on it…"
        default: "Try a long sentence with a technical term or two."
        }
    }

    private var done: some View {
        StepPage(symbol: "checkmark.circle", title: "You are set",
                 text: "\(AppIdentity.name) lives in the menu bar and starts at login. Choose Open \(AppIdentity.name) "
                    + "there for your takes, stats, notes and settings.") {
            VStack(alignment: .leading, spacing: 10) {
                Tip(symbol: "doc.on.clipboard", text: "Missed the field? \(settings.settings.pasteLastChord.displayString) pastes the last take.")
                Tip(symbol: "book", text: "Add your jargon in Dictionary, so Whisper and the cleanup spell it right.",
                    link: "Open Dictionary") { open(.dictionary) }
                Tip(symbol: "clock.arrow.circlepath", text: "Every take is in History, with its audio for a retry.",
                    link: "Open History") { open(.history(nil)) }
                Tip(symbol: "note.text", text: "Scratchpad keeps quick notes you dictate and polish before sending.",
                    link: "Open Scratchpad") { open(.scratchpad) }
            }
        }
    }

    private var footer: some View {
        HStack {
            if step != .welcome && step != .done {
                Button("Back") { move(-1) }
            }
            Spacer()
            if step == .done {
                Button("Start using \(AppIdentity.name)") { finish() }
                    .keyboardShortcut(.defaultAction)
            } else {
                if step != .welcome { Button("Skip setup") { finish() } }
                Button(step == .practice ? "Finish" : "Continue") { move(1) }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func move(_ delta: Int) {
        guard let next = Step(rawValue: step.rawValue + delta) else { return }
        step = next
    }

    private func finish() {
        settings.settings.onboardingCompleted = true
        settings.settings.launchAtLogin = true
        LaunchAtLogin.setEnabled(true)
        onFinish()
    }
}

/// Live permission state for onboarding and the Permissions pane, refreshed every second while shown.
@MainActor
@Observable
final class PermissionProbe {
    var microphone: AVAuthorizationStatus = Permissions.microphoneStatus
    var accessibility = Permissions.accessibilityTrusted(prompt: false)
    var inputMonitoring = Permissions.inputMonitoringGranted()

    func refresh() {
        microphone = Permissions.microphoneStatus
        accessibility = Permissions.accessibilityTrusted(prompt: false)
        inputMonitoring = Permissions.inputMonitoringGranted()
    }

    /// Runs until the calling task is cancelled (the view's `.task` ends when it disappears).
    func poll() async {
        while !Task.isCancelled {
            refresh()
            try? await Task.sleep(for: .seconds(1))
        }
    }
}

struct PermissionRow: View {
    let title: String
    let detail: String
    let granted: Bool
    /// nil hides the request button (for example when the system will not prompt again).
    let actionTitle: String?
    let pane: Permissions.Pane
    let action: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.title2)
                .foregroundStyle(granted ? .green : .orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !granted {
                if let actionTitle { Button(actionTitle, action: action) }
                Button("Open System Settings") { Permissions.openSettings(pane) }
            }
        }
        .padding(.vertical, 4)
    }
}

/// The Groq key field of onboarding (the Hub's Settings > Models has its own). The typed key is cleared once saved.
struct GroqKeyField: View {
    enum Status: Equatable {
        case none, testing, valid, invalid, saved, saveFailed, imported, importFailed, removed

        var text: String {
            switch self {
            case .none: ""
            case .testing: "Testing…"
            case .valid: "valid"
            case .invalid: "invalid"
            case .saved: "Saved to the Keychain"
            case .saveFailed: "Could not save to the Keychain"
            case .imported: "Imported from .env"
            case .importFailed: "No Groq_API_KEY found in .env"
            case .removed: "Key removed from the Keychain"
            }
        }

        var color: Color {
            switch self {
            case .valid, .saved, .imported: .green
            case .invalid, .saveFailed, .importFailed: .red
            default: .secondary
            }
        }
    }

    let model: AppModel
    let actions: AppActions
    @State private var key = ""
    @State private var status: Status = .none

    private var trimmed: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SecureField("Groq API key", text: $key, prompt: Text("Paste your Groq API key"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(save)
                Button("Save", action: save).disabled(trimmed.isEmpty)
                Button("Test key", action: test).disabled(status == .testing || (trimmed.isEmpty && !model.hasGroqKey))
            }
            HStack(spacing: 8) {
                Label(model.hasGroqKey ? "A key is saved in the Keychain" : "No key saved yet",
                      systemImage: model.hasGroqKey ? "checkmark.seal.fill" : "key")
                    .foregroundStyle(model.hasGroqKey ? .green : .secondary)
                if status != .none {
                    Text(status.text).foregroundStyle(status.color).fontWeight(.medium)
                }
                Spacer()
                if model.hasGroqKey {
                    Button("Remove key") {
                        actions.deleteGroqKey()
                        status = .removed
                    }
                }
                #if DEBUG
                Button("Import from .env") { status = actions.importDevKeyFromEnv() ? .imported : .importFailed }
                    .help("Development builds only: reads Groq_API_KEY from the repository .env")
                #endif
            }
            .font(.callout)
            Link("Get a free key at console.groq.com", destination: URL(string: "https://console.groq.com/keys")!)
                .font(.callout)
        }
    }

    private func save() {
        guard !trimmed.isEmpty else { return }
        if actions.saveGroqKey(trimmed) {
            key = ""
            status = .saved
        } else {
            status = .saveFailed
        }
    }

    /// Tests the typed key, or the saved one when the field is empty.
    private func test() {
        let candidate = trimmed.isEmpty ? nil : trimmed
        status = .testing
        Task {
            status = await actions.testGroqKey(candidate) ? .valid : .invalid
        }
    }
}

private struct StepPage<Content: View>: View {
    let symbol: String
    let title: String
    let text: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(Color.accentColor)
            Text(title).font(.title.weight(.semibold))
            Text(text)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            content.padding(.top, 6)
        }
    }
}

private struct Tip: View {
    let symbol: String
    let text: String
    /// A link to the Hub page the tip is about.
    var link: String?
    var action: () -> Void = {}

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(text).fixedSize(horizontal: false, vertical: true)
                if let link {
                    Button(link, action: action)
                        .buttonStyle(.link)
                        .font(.callout)
                }
            }
        } icon: {
            Image(systemName: symbol).foregroundStyle(Color.accentColor).frame(width: 20)
        }
    }
}

private struct ProgressDots: View {
    let count: Int
    let current: Int

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<count, id: \.self) { index in
                Capsule()
                    .fill(index <= current ? Color.accentColor : Color.secondary.opacity(0.3))
                    .frame(width: index == current ? 18 : 6, height: 6)
            }
        }
        .animation(.easeOut(duration: 0.2), value: current)
    }
}
