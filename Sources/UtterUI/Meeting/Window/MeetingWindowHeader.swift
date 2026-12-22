import SwiftUI
import UtterCore

// The meeting window's header (NOTETAKER.md 7.2): the toolbar row with the live status and the recording controls,
// or after Stop the length, the status chip, Copy, Export and the overflow menu; then the editable title and the
// meta line in the content.

/// The toolbar's leading item: while recording the red dot, the timer and the You and Them meters; after Stop the
/// length and the meeting's status chip.
struct MeetingWindowToolbarLeading: View {
    @Environment(\.hubPalette) private var p
    let header: MeetingHeaderState
    let meter: MeetingLiveMeter

    var body: some View {
        switch header.phase {
        case let .recording(paused, micMuted):
            MeetingWindowLiveStatus(paused: paused, micMuted: micMuted, meter: meter)
        case .stopped:
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: "clock").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(p.text3)
                        .accessibilityHidden(true)
                    Text(HubFormat.span(seconds: header.lengthSeconds))
                        .font(HubFont.calloutSemibold).monospacedDigit().foregroundStyle(p.text2)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Length \(MeetingWindowText.spoken(seconds: header.lengthSeconds))")
                if let status = header.status {
                    let style = MeetingWindowText.statusStyle(status)
                    HubChip(status.label, symbol: style.symbol, tone: style.tone)
                }
            }
            .fixedSize()
        }
    }
}

/// The live status capsule: the system red dot (a pause glyph while paused), the recorded time in monospaced
/// digits, then You and Them with six-bar meters in their hues. It alone reads `MeetingLiveMeter`, so the 15 Hz
/// updates redraw nothing else.
struct MeetingWindowLiveStatus: View {
    @Environment(\.hubPalette) private var p
    let paused: Bool
    let micMuted: Bool
    let meter: MeetingLiveMeter

    var body: some View {
        HStack(spacing: 8) {
            if paused {
                Image(systemName: "pause.fill").font(.system(size: 9, weight: .bold)).foregroundStyle(p.warn)
                Text("Paused").font(HubFont.calloutSemibold).foregroundStyle(p.warnText)
            } else {
                Circle().fill(Color.red).frame(width: 8, height: 8)
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.35), lineWidth: 0.75))
            }
            Text(MeetingWindowText.timer(seconds: meter.elapsed))
                .font(.system(size: 12, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(paused ? p.text2 : p.text)
            Rectangle().fill(p.hairline).frame(width: 1, height: 14)
            trackMeter(.me, muted: micMuted)
            trackMeter(.them, muted: false)
        }
        .padding(.horizontal, 11)
        .frame(height: 28)
        .background(ControlBackground(Capsule()))
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(MeetingWindowText.liveStatusLabel(paused: paused, micMuted: micMuted, elapsed: meter.elapsed))
    }

    private func trackMeter(_ track: Track, muted: Bool) -> some View {
        HStack(spacing: 5) {
            Text(track.label)
                .font(HubFont.subheadlineSemibold)
                .foregroundStyle(track == .me ? p.accentStrong : p.peachText)
            if muted {
                Image(systemName: "mic.slash.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(p.text3)
                    .frame(height: 12)
                    .help("Your mic is muted: you're left out of the notes until you unmute")
            } else {
                MeetingWindowLevelBars(level: paused ? 0 : meter.levels[track], count: 6,
                                       color: track == .me ? p.accent : p.peachMark)
            }
        }
    }
}

/// The toolbar's trailing items: mic mute, Pause and Stop while recording; Copy, Export and the overflow menu
/// (Regenerate summary, Improve transcript, Show audio in Finder, Delete) after Stop. Delete asks first.
struct MeetingWindowToolbarTrailing: View {
    @Environment(\.hubRenderMode) private var renderMode
    let header: MeetingHeaderState
    let actions: MeetingWindowActions
    @State private var confirmDelete = false

    var body: some View {
        HStack(spacing: 8) {
            switch header.phase {
            case let .recording(paused, micMuted):
                Button { actions.muteMicrophone(!micMuted) } label: {
                    Image(systemName: micMuted ? "mic.slash.fill" : "mic.fill")
                }
                .buttonStyle(.hubIcon)
                .help(micMuted ? "Unmute my mic: your voice is in the notes again"
                      : "Mute my mic: leaves your voice out of the notes until you unmute. The call still hears you")
                .accessibilityLabel(micMuted ? "Unmute my mic" : "Mute my mic")
                Button { actions.pause(!paused) } label: {
                    HubButtonLabel(paused ? "Resume" : "Pause", symbol: paused ? "play.fill" : "pause.fill")
                }
                .buttonStyle(.hubBordered)
                .help(paused ? "Records both sides again" : "Stops recording both sides until you resume; paused time is left out")
                Button(action: actions.stop) { HubButtonLabel("Stop", symbol: "stop.fill") }
                    .buttonStyle(.hubProminent)
                    .help("Stops the notes. The transcript finishes and the summary is written")
            case .stopped:
                copyMenu
                Button(action: actions.exportMeeting) { HubButtonLabel("Export\u{2026}", symbol: "square.and.arrow.up") }
                    .buttonStyle(.hubBordered)
                    .help("Saves the meeting as a Markdown file")
                overflowMenu
            }
        }
        .fixedSize()
        .confirmationDialog("Delete \u{201C}\(header.title)\u{201D}?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete meeting", role: .destructive) { actions.deleteMeeting() }
        } message: {
            Text("Its notes, transcript, summary, answers and audio are deleted from this Mac.")
        }
    }

    @ViewBuilder
    private var copyMenu: some View {
        if renderMode {
            Button {} label: { HubButtonLabel("Copy", symbol: "doc.on.doc", menu: true) }
                .buttonStyle(.hubBordered)
        } else {
            Menu {
                Button("Copy all") { actions.copyMeeting(false) }
                Button("Copy summary") { actions.copyMeeting(true) }
            } label: {
                HubButtonLabel("Copy", symbol: "doc.on.doc", menu: true)
            }
            .menuStyle(.button)
            .buttonStyle(.hubBordered)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Copies the meeting as Markdown: all of it, or the summary without My thoughts")
        }
    }

    @ViewBuilder
    private var overflowMenu: some View {
        if renderMode {
            Button {} label: { Image(systemName: "ellipsis") }
                .buttonStyle(.hubIcon)
        } else {
            Menu {
                Button("Regenerate summary") { actions.regenerateSummary() }
                Button("Improve transcript") { actions.improveTranscript() }
                Button("Show audio in Finder") { actions.showAudioInFinder() }
                    .disabled(!header.audioKept)
                Divider()
                Button("Delete meeting\u{2026}", role: .destructive) { confirmDelete = true }
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.button)
            .buttonStyle(.hubIcon)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More actions")
            .accessibilityLabel("More actions")
        }
    }
}

/// The editable title in Note title (a click renames it: Return or leaving the field saves, Escape puts it back)
/// over the meta line: start time, the call app with its icon, and the people.
struct MeetingWindowTitleBlock: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubRenderMode) private var renderMode
    let header: MeetingHeaderState
    let now: Date
    let rename: @MainActor (String) -> Void
    @State private var draft: String
    @FocusState private var focused: Bool

    init(header: MeetingHeaderState, now: Date, rename: @escaping @MainActor (String) -> Void) {
        self.header = header
        self.now = now
        self.rename = rename
        _draft = State(initialValue: header.title)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            title
            meta
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var title: some View {
        if renderMode {
            Text(header.title)
                .font(MeetingWindowLayout.titleFont)
                .foregroundStyle(p.text)
                .lineLimit(1)
        } else {
            TextField("Meeting title", text: $draft)
                .textFieldStyle(.plain)
                .font(MeetingWindowLayout.titleFont)
                .foregroundStyle(p.text)
                .focused($focused)
                .onSubmit(commit)
                .onExitCommand {
                    draft = header.title
                    focused = false
                }
                .onChange(of: focused) { _, isFocused in
                    if !isFocused { commit() }
                }
                .onChange(of: header.title) { _, title in
                    if !focused { draft = title }
                }
                .help(titleHelp)
                .accessibilityLabel("Meeting title")
        }
    }

    private var titleHelp: String {
        switch header.titleSource {
        case .auto: "\(AppIdentity.name) named this meeting from the transcript. Click to rename it"
        case .calendar: "From your calendar. Click to rename it"
        case .user: "Click to rename the meeting"
        }
    }

    private func commit() {
        let title = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            draft = header.title
            return
        }
        if title != header.title { rename(title) }
    }

    private var meta: some View {
        HStack(spacing: 6) {
            Text(ScratchpadText.editorTime(header.startedAt, now: now)).monospacedDigit()
            if let app = header.app {
                Text("·")
                HStack(spacing: 4) {
                    AppIconView(bundleID: app.bundleID, size: 14)
                    Text(app.name)
                }
            }
            if !header.people.isEmpty {
                Text("·")
                HStack(spacing: 4) {
                    Image(systemName: "person.2.fill").font(.system(size: 9, weight: .semibold)).accessibilityHidden(true)
                    Text(header.people.joined(separator: ", "))
                }
            }
        }
        .font(HubFont.subheadline)
        .foregroundStyle(p.text3)
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}
