import SwiftUI
import UtterCore

/// Settings > Notetaker (SPEC 14.16, NOTETAKER.md 7.4). Left: how notes start (the meeting chord, call offers,
/// the apps never offered), consent (the reminder, the message to copy, the footer on copies) and what happens
/// while notes run (transcript timing, the length cap, the silence stop). Right: System Audio Recording with Test
/// both sides and the meeting microphone, the Groq budget for meetings, and what Notetaker keeps with Delete all
/// meetings. Stored settings are `settings.notetaker` through the binding; the rest is `data.notetaker`. Every
/// row is a search entry (`SettingsText.NotetakerRow`).
struct SettingsNotetakerPane: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubViewport) private var viewport
    @Binding var settings: UtterCore.Settings
    let data: SettingsPageData
    let actions: SettingsActions
    @State private var confirmDelete = false
    @State private var editingMessage = false

    private var notetaker: NotetakerSettingsData { data.notetaker }

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(spacing: 18) {
                starting
                consent
                running
            }
            .frame(maxWidth: .infinity)

            VStack(spacing: 18) {
                recording
                groq
                keeps
            }
            .frame(width: viewport.isNarrow ? 340 : 400)
        }
        .confirmationDialog("Delete every meeting, with its notes, transcript and audio?", isPresented: $confirmDelete,
                            titleVisibility: .visible) {
            Button("Delete all meetings", role: .destructive) { actions.deleteAllMeetings() }
        } message: {
            Text("A meeting being recorded is kept. This cannot be undone.")
        }
        .sheet(isPresented: $editingMessage) {
            ConsentMessageSheet(message: settings.notetaker.consentMessage,
                                onSave: { settings.notetaker.consentMessage = $0; editingMessage = false },
                                onCancel: { editingMessage = false })
                .hubTheme()
        }
    }

    /// A form row with its search entry's symbol and tile.
    private func row<Control: View>(_ item: SettingsText.NotetakerRow, detail: String? = nil, warning: Bool = false,
                                    divider: Bool = true, @ViewBuilder control: () -> Control) -> some View {
        let entry = item.entry
        return SettingsRow(entry.symbol, tile: entry.tile, title: entry.title, detail: detail, warning: warning, divider: divider,
                           control: control)
    }

    /// A row whose control is too wide to sit beside the title in the narrow right column: when `stacked`, the
    /// control goes under the row's text instead of squeezing it.
    @ViewBuilder
    private func row<Control: View>(_ item: SettingsText.NotetakerRow, detail: String? = nil, warning: Bool = false,
                                    divider: Bool = true, stacked: Bool, @ViewBuilder control: () -> Control) -> some View {
        if stacked {
            VStack(spacing: 0) {
                row(item, detail: detail, warning: warning, divider: false) { EmptyView() }
                control()
                    .padding(.leading, 38)
                    .padding(.bottom, 11)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if divider { SettingsRowDivider() }
            }
        } else {
            row(item, detail: detail, warning: warning, divider: divider, control: control)
        }
    }

    // MARK: Left

    private var starting: some View {
        let shortcut = data.shortcuts[.toggleMeeting]
        let apps = notetaker.neverOfferApps
        return SettingsFormCard("Starting notes") {
            row(.shortcut, detail: shortcut?.problem ?? "Starts and stops notes in any app", warning: shortcut?.problem != nil) {
                if let shortcut {
                    ShortcutControl(title: SettingsText.NotetakerRow.shortcut.rawValue, state: shortcut,
                                    onRecord: { actions.recordShortcut(.toggleMeeting) },
                                    onToggle: { actions.setShortcutEnabled(.toggleMeeting, $0) })
                } else {
                    HubSwitch(SettingsText.NotetakerRow.shortcut.rawValue,
                              isOn: Binding(get: { settings.notetaker.shortcutEnabled },
                                            set: { actions.setShortcutEnabled(.toggleMeeting, $0) }))
                }
            }
            row(.offer, detail: notetaker.setup.isComplete ? "A card offers notes when a call app starts using your mic"
                    : "Offers start once setup on the Notetaker page is complete") {
                HubSwitch(SettingsText.NotetakerRow.offer.rawValue, isOn: $settings.notetaker.offerWhenCallStarts)
            }
            row(.neverOffer, detail: apps.isEmpty ? "None yet. Pick Never offer for an app on its offer card"
                    : "\(AppIdentity.name) never offers notes when these apps start a call", divider: !apps.isEmpty) {
                EmptyView()
            }
            ForEach(Array(apps.enumerated()), id: \.element.id) { index, app in
                appRow(app, divider: index < apps.count - 1)
            }
        }
    }

    private func appRow(_ app: DenylistApp, divider: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                AppIconView(bundleID: app.bundleID, size: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(app.name).font(HubFont.bodyMedium).foregroundStyle(p.text).lineLimit(1)
                    if !app.isInstalled {
                        Text(app.bundleID).font(HubFont.subheadline).foregroundStyle(p.text3).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                Button {
                    settings.notetaker.neverOfferBundleIDs.removeAll { $0 == app.bundleID }
                } label: {
                    Image(systemName: "minus.circle").font(.system(size: 12, weight: .semibold)).foregroundStyle(p.text3)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Offer notes again when \(app.name) starts a call")
                .accessibilityLabel("Remove \(app.name)")
            }
            .padding(.leading, 38)
            .padding(.vertical, 7)
            .accessibilityElement(children: .contain)
            if divider { SettingsRowDivider() }
        }
    }

    private var consent: some View {
        SettingsFormCard("Consent", footer: NotetakerPageText.consentLaw) {
            row(.remind, detail: settings.notetaker.remindEveryTime ? "Shows the message to copy each time notes start"
                    : "A short reminder shows in the meeting window instead") {
                HubSwitch(SettingsText.NotetakerRow.remind.rawValue, isOn: $settings.notetaker.remindEveryTime)
            }
            row(.consentMessage, detail: "\u{201C}\(settings.notetaker.consentMessage)\u{201D}") {
                Button("Edit\u{2026}") { editingMessage = true }
                    .buttonStyle(.hub(.bordered, compact: true))
                    .accessibilityLabel("Edit the consent message")
            }
            row(.footer, detail: "Ends them with \u{201C}Notes taken with \(AppIdentity.name)\u{201D}", divider: false) {
                HubSwitch(SettingsText.NotetakerRow.footer.rawValue, isOn: $settings.notetaker.exportFooter)
            }
        }
    }

    private var speechDetail: String {
        guard settings.notetaker.preferOnDevice else { return "Groq transcribes both sides of the meeting." }
        switch notetaker.speechStatus {
        case .checking: return "Checking for Apple’s English speech model…"
        case .unsupported: return "Apple Speech is unavailable on this Mac. Groq transcribes both sides."
        case .needsDownload: return "Download Apple’s English speech model to save Groq requests. Until then, audio goes to Groq."
        case .downloading: return "Downloading the English speech model. Groq handles audio until it’s ready."
        case .downloadFailed: return "Download failed. Groq handles audio until the model is ready."
        case .installed: return "Apple Speech transcribes English on this Mac. Groq handles audio if it fails, and uses text for notes and summaries."
        }
    }

    private var running: some View {
        SettingsFormCard("While notes run") {
            let status = notetaker.speechStatus
            row(.speech, detail: speechDetail, warning: settings.notetaker.preferOnDevice && status == .downloadFailed) {
                VStack(alignment: .trailing, spacing: 8) {
                    HubSwitch(SettingsText.NotetakerRow.speech.rawValue, isOn: $settings.notetaker.preferOnDevice)
                    if settings.notetaker.preferOnDevice {
                        if status == .needsDownload || status == .downloadFailed {
                            Button(status == .downloadFailed ? "Try again" : "Download", action: actions.installSpeechModel)
                                .buttonStyle(.hub(.bordered, compact: true))
                                .accessibilityLabel("Download English speech model")
                        } else if status == .downloading {
                            ProgressView().controlSize(.small)
                        }
                    }
                }
            }
            row(.transcriptTiming, detail: settings.notetaker.transcriptMode == .live
                    ? "Transcribes as you talk, so notes are ready soon after Stop"
                    : "Transcribes after Stop, so notes take longer to arrive") {
                HubPopUp(SettingsText.NotetakerRow.transcriptTiming.rawValue, selection: $settings.notetaker.transcriptMode,
                         options: MeetingTranscriptMode.allCases.map { ($0, SettingsText.transcriptMode($0)) }, width: 150)
            }
            row(.lengthCap, detail: "Asks first. Keep going adds an hour") {
                HubPopUp(SettingsText.NotetakerRow.lengthCap.rawValue, selection: $settings.notetaker.lengthCapMinutes,
                         options: SettingsText.lengthCapOptions(current: settings.notetaker.lengthCapMinutes), width: 124)
            }
            row(.silence, detail: "Asks first when nobody has spoken for this long", divider: false) {
                HubPopUp(SettingsText.NotetakerRow.silence.rawValue, selection: $settings.notetaker.stopAfterSilenceMinutes,
                         options: SettingsText.silenceOptions(current: settings.notetaker.stopAfterSilenceMinutes), width: 124)
            }
        }
    }

    // MARK: Right

    private var recording: some View {
        SettingsFormCard("Recording") {
            // "Open System Settings" is too wide to sit beside the title in a narrow window
            row(.systemAudio, detail: systemAudioDetail, warning: notetaker.systemAudio == .needed,
                stacked: viewport.isNarrow && notetaker.systemAudio == .needed && notetaker.setup.systemAudio != .checking) {
                systemAudioControl
            }
            row(.test, detail: testDetail, warning: testBlocked, divider: notetaker.microphone != nil) {
                testControl
            }
            if let choices = notetaker.microphone {
                // The compact pop-up beside the title (this column is narrower than General's); in a narrow window
                // the full pop-up goes under the text
                row(.microphone, detail: choices.detail, warning: choices.isWarning, divider: false, stacked: viewport.isNarrow) {
                    MicrophonePopUp(choices: choices,
                                    selection: Binding(get: { settings.notetaker.microphoneUID }, set: actions.selectMeetingMicrophone),
                                    compact: !viewport.isNarrow)
                }
            }
        }
    }

    private var systemAudioDetail: String {
        switch notetaker.systemAudio {
        case .allowed: "Hears the other side of the call"
        case .askable: "Off. Notes hear only your mic until you turn it on"
        case .needed: "Turned off. Turn on \(AppIdentity.name) under System Audio Recording Only"
        case .notNeeded: "Not needed"
        }
    }

    @ViewBuilder private var systemAudioControl: some View {
        if notetaker.setup.systemAudio == .checking {
            checking("Checking")
        } else {
            switch notetaker.systemAudio {
            case .allowed:
                HubChip("Allowed", symbol: "checkmark", tone: .good)
            case .askable:
                Button("Turn on") { actions.notetakerSetupAction(.systemAudio) }
                    .buttonStyle(.hub(.bordered, compact: true))
                    .accessibilityLabel("Turn on System Audio Recording")
            case .needed:
                SettingsLink("Open System Settings") { actions.notetakerSetupAction(.systemAudio) }
            case .notNeeded:
                EmptyView()
            }
        }
    }

    private var testBlocked: Bool {
        if case .blocked = notetaker.setup.test.you { return true }
        if case .blocked = notetaker.setup.test.them { return true }
        return false
    }

    private var testDetail: String {
        let setup = notetaker.setup
        if setup.testing { return "Playing a short sound. Say hi so \(AppIdentity.name) hears you too" }
        let lines = [NotetakerPageText.testLine(.me, setup.test.you), NotetakerPageText.testLine(.them, setup.test.them)]
            .compactMap { $0 }
        if !lines.isEmpty { return lines.joined(separator: ". ") }
        if let verified = settings.notetaker.bothSidesVerifiedAt { return "Both sides heard on \(HubFormat.shortDay(verified))" }
        return NotetakerPageText.stepDetail(.test)
    }

    @ViewBuilder private var testControl: some View {
        let setup = notetaker.setup
        if setup.testing {
            checking("Testing")
        } else {
            let tested = setup.test.you != .untested || setup.test.them != .untested || settings.notetaker.bothSidesVerifiedAt != nil
            Button(tested ? "Test again" : "Run test") { actions.notetakerSetupAction(.test) }
                .buttonStyle(.hub(.bordered, compact: true))
                .disabled(!NotetakerPageText.canRunTest(setup))
                .help(NotetakerPageText.canRunTest(setup) ? "Plays a short sound and listens for your voice"
                      : "Turn on system audio and the microphone first")
        }
    }

    private func checking(_ title: String) -> some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.small)
            Text(title).font(HubFont.subheadlineMedium).foregroundStyle(p.text3)
        }
    }

    private var groq: some View {
        let budget = notetaker.budget
        let waiting = NotetakerPageText.isWaiting(budget, now: data.now)
        return SettingsFormCard("Groq", trailing: {
            SettingsLink("Groq's data controls", action: actions.openGroqDataControls)
        }) {
            row(.budget, detail: NotetakerPageText.budgetFooter(budget, now: data.now), warning: waiting,
                divider: false) {
                EmptyView()
            }
            if budget.lines.isEmpty {
                Text("Nothing used yet. Meetings share your Groq free plan with dictation.")
                    .font(HubFont.subheadline)
                    .foregroundStyle(p.text3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 38)
                    .padding(.bottom, 12)
            } else {
                VStack(spacing: 10) {
                    ForEach(budget.lines) { line in
                        ModelBudgetRow(line: line)
                    }
                }
                .padding(.leading, 38)
                .padding(.bottom, 14)
            }
        }
    }

    /// The line after Delete, then the rule every retention choice keeps.
    private var keepsFooter: String {
        var rule = "Audio awaiting transcription is kept."
        if let days = settings.notetaker.audioRetention.days, days < MeetingRetention.gapAudioDays {
            rule += " Audio for failed parts is kept for retries for \(MeetingRetention.gapAudioDays) days after the meeting."
        }
        guard let message = notetaker.deleteMessage?.trimmingCharacters(in: .whitespaces), !message.isEmpty else { return rule }
        return message.hasSuffix(".") ? "\(message) \(rule)" : "\(message). \(rule)"
    }

    private var keeps: some View {
        let count = notetaker.meetingCount
        let meetings = HubFormat.count(count, "meeting", "meetings")
        return SettingsFormCard("What Notetaker keeps", footer: keepsFooter) {
            row(.audio, detail: notetaker.audioBytes > 0
                    ? "\(notetaker.audioBytes.formatted(.byteCount(style: .file))) on this Mac, for replay and retries"
                    : "No meeting audio saved") {
                HubPopUp(SettingsText.NotetakerRow.audio.rawValue, selection: $settings.notetaker.audioRetention,
                         options: MeetingAudioRetention.allCases.map { ($0, SettingsText.meetingAudioRetention($0)) }, width: 136)
            }
            row(.notes, detail: count == 0 ? "No meetings saved" : "\(meetings) on this Mac") {
                HubPopUp(SettingsText.NotetakerRow.notes.rawValue, selection: $settings.notetaker.notesRetention,
                         options: MeetingNotesRetention.allCases.map { ($0, SettingsText.meetingNotesRetention($0)) }, width: 112)
            }
            row(.deleteAll, detail: count == 0 ? "No meetings saved" : "\(meetings), their notes, transcripts and audio",
                divider: false) {
                Button("Delete\u{2026}") { confirmDelete = true }
                    .buttonStyle(.hub(.danger, compact: true))
                    .disabled(count == 0)
                    .accessibilityLabel("Delete all meetings, \(meetings)")
            }
        }
    }
}

/// The consent message, edited in a sheet: what gets copied when notes start, with Restore default.
private struct ConsentMessageSheet: View {
    @Environment(\.hubPalette) private var p
    let onSave: (String) -> Void
    let onCancel: () -> Void
    @State private var text: String

    static let limit = 280

    init(message: String, onSave: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        self.onSave = onSave
        self.onCancel = onCancel
        _text = State(initialValue: message)
    }

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Consent message").font(HubFont.title3).foregroundStyle(p.text)
                Text("Copied when notes start, so you can paste it into the call's chat.")
                    .font(HubFont.callout).foregroundStyle(p.text2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            TextEditor(text: $text)
                .font(HubFont.body)
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(height: 96)
                .background(WellBackground())
                .onChange(of: text) { _, value in
                    if value.count > Self.limit { text = String(value.prefix(Self.limit)) }
                }
                .accessibilityLabel("Consent message")
            HStack {
                Button("Restore default") { text = NotetakerSettings.defaultConsentMessage }
                    .buttonStyle(.hubBordered)
                    .disabled(text == NotetakerSettings.defaultConsentMessage)
                Spacer()
                Button("Cancel", action: onCancel).buttonStyle(.hubBordered).keyboardShortcut(.cancelAction)
                Button("Save") { onSave(trimmed) }.buttonStyle(.hubProminent).keyboardShortcut(.defaultAction)
                    .disabled(trimmed.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
        .background(HubCanvas())
    }
}
