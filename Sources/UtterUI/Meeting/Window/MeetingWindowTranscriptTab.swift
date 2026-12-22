import SwiftUI
import UtterCore

/// The Transcript tab (NOTETAKER.md 7.2, SPEC 14.9 and 14.8): a search field and the hidden-lines disclosure over
/// the turns, each opened by its speaker chip (You violet, Them peach, a rename for Them applies to every line) and
/// time, with "Dictated", "Paused" and other marks where they fall, and a Retry line for each gap. While recording
/// the list follows new lines until the user scrolls up, then "Jump to now" brings it back. A citation's jump
/// (`MeetingWindowState.jump`) scrolls to its line and flashes it, then calls `jumpHandled`. Each line's menu has
/// Copy, Play from here (while the audio is kept), Rename and Delete line.
struct MeetingWindowTranscriptTab: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubRenderMode) private var renderMode
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let transcript: MeetingTranscriptState
    let jump: Int?
    let audioKept: Bool
    let actions: MeetingWindowActions
    @State private var query = ""
    @State private var follow = MeetingWindowFollowState()
    @State private var flashID: String?
    @State private var pendingDelete: TranscriptLine?
    @State private var renaming: String?
    @State private var newName = ""

    private static let endID = "transcript-end"

    var body: some View {
        let rows = MeetingWindowText.transcriptRows(transcript.items, showHidden: transcript.showHidden, query: query)
        VStack(spacing: 0) {
            topBar
            HubDivider()
            if rows.isEmpty {
                empty
            } else if renderMode {
                renderedList(rows)
            } else {
                scrollingList(rows)
            }
        }
        .alert("Rename \(renaming ?? Track.them.label)", isPresented: Binding(get: { renaming != nil },
                                                                              set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") {
                let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty { actions.renameSpeaker(.them, name) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every line from the other side of the call gets this name, here and in what \(AppIdentity.name) writes.")
        }
        .confirmationDialog("Delete this line?", isPresented: Binding(get: { pendingDelete != nil },
                                                                      set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible, presenting: pendingDelete) { line in
            Button("Delete line", role: .destructive) { actions.deleteLine(line.segmentID) }
        } message: { _ in
            Text("This erases the saved transcript text. The recording and existing copies, summaries and answers can still contain it.")
        }
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: 10) {
            HubSearchField(text: $query, prompt: "Search the transcript", width: 220)
            Spacer(minLength: 8)
            if transcript.hiddenCount > 0 {
                HStack(spacing: 6) {
                    Image(systemName: "eye.slash").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(p.text3)
                        .accessibilityHidden(true)
                    Text(MeetingWindowText.hiddenText(count: transcript.hiddenCount, showing: transcript.showHidden))
                        .font(HubFont.subheadlineMedium)
                        .monospacedDigit()
                        .foregroundStyle(p.text3)
                        .lineLimit(1)
                    Button(transcript.showHidden ? "Hide" : "Show") { actions.setShowHidden(!transcript.showHidden) }
                        .buttonStyle(.hub(.bordered, compact: true))
                        .help("Lines that repeat the other side (echo through speakers) or that were heard in silence")
                }
                .fixedSize()
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 48)
    }

    // MARK: Lists

    private func rowsColumn(_ rows: [MeetingWindowTranscriptRow], flash: String?) -> some View {
        let names = speakerNames(rows)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(rows) { row in
                rowView(row, flashing: row.id == flash, names: names)
                    .id(row.id)
            }
            if transcript.pending { pendingRow }
        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
        .padding(.bottom, 14)
    }

    /// Renders draw the newest lines at the bottom while recording (the list follows), else the start.
    @ViewBuilder
    private func renderedList(_ rows: [MeetingWindowTranscriptRow]) -> some View {
        let flash = jump.flatMap { MeetingWindowText.jumpRowID($0, in: rows) }
        if transcript.live && jump == nil {
            Color.clear
                .overlay(alignment: .bottom) {
                    rowsColumn(rows, flash: nil).fixedSize(horizontal: false, vertical: true)
                }
                .clipped()
                .overlay(alignment: .top) {
                    LinearGradient(colors: [p.card, p.card.opacity(0)], startPoint: .top, endPoint: .bottom)
                        .frame(height: 36)
                        .allowsHitTesting(false)
                }
        } else {
            OverflowFade(fadeColor: p.card) { rowsColumn(rows, flash: flash) }
        }
    }

    private func scrollingList(_ rows: [MeetingWindowTranscriptRow]) -> some View {
        let names = speakerNames(rows)
        return ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { row in
                        rowView(row, flashing: row.id == flashID, names: names)
                            .id(row.id)
                    }
                    if transcript.pending { pendingRow }
                    Color.clear.frame(height: 1).id(Self.endID)
                }
                .padding(.horizontal, 14)
                .padding(.top, 6)
                .padding(.bottom, 14)
            }
            .scrollIndicators(.automatic)
            // A live meeting opens at the newest line.
            .defaultScrollAnchor(transcript.live && jump == nil ? .bottom : nil, for: .initialOffset)
            .onScrollGeometryChange(for: MeetingWindowScrollFacts.self) { geometry in
                MeetingWindowScrollFacts(offsetY: geometry.visibleRect.minY, contentHeight: geometry.contentSize.height,
                                         containerHeight: geometry.visibleRect.height)
            } action: { old, new in
                follow.scrolled(from: old, to: new)
            }
            .onChange(of: rows.last?.id) {
                guard query.isEmpty, follow.followsNewLines(live: transcript.live) else { return }
                scrollToEnd(proxy, animated: true)
            }
            .onChange(of: jump, initial: true) { _, ms in handle(jump: ms, proxy: proxy) }
            .overlay(alignment: .bottom) {
                if follow.showsJumpToNow(live: transcript.live) && query.isEmpty {
                    Button {
                        follow.jumpedToNow()
                        scrollToEnd(proxy, animated: true)
                    } label: {
                        HubButtonLabel("Jump to now", symbol: "arrow.down")
                    }
                    .buttonStyle(.hub(.prominent, compact: true))
                    .padding(.bottom, 12)
                    .transition(.opacity)
                    .help("Scrolls to the newest line and follows new lines again")
                }
            }
            .animation(.easeOut(duration: 0.2), value: follow.showsJumpToNow(live: transcript.live))
        }
    }

    private func scrollToEnd(_ proxy: ScrollViewProxy, animated: Bool) {
        if animated && !reduceMotion {
            withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(Self.endID, anchor: .bottom) }
        } else {
            proxy.scrollTo(Self.endID, anchor: .bottom)
        }
    }

    /// Scrolls to the cited line once the list has laid out, flashes it for 1.6 s and reports the jump handled. A
    /// search is cleared first so the line can show.
    private func handle(jump ms: Int?, proxy: ScrollViewProxy) {
        guard let ms else { return }
        query = ""
        let rows = MeetingWindowText.transcriptRows(transcript.items, showHidden: transcript.showHidden)
        guard let target = MeetingWindowText.jumpRowID(ms, in: rows) else {
            actions.jumpHandled()
            return
        }
        DispatchQueue.main.async {
            if reduceMotion {
                proxy.scrollTo(target, anchor: .center)
            } else {
                withAnimation(.easeOut(duration: 0.3)) { proxy.scrollTo(target, anchor: .center) }
            }
            flashID = target
            actions.jumpHandled()
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1_600))
            if flashID == target {
                withAnimation(.easeOut(duration: 0.4)) { flashID = nil }
            }
        }
    }

    /// The shown name per track, from its latest turn: a gap line names the speaker the way the turns do.
    private func speakerNames(_ rows: [MeetingWindowTranscriptRow]) -> [Track: String] {
        var names: [Track: String] = [:]
        for row in rows {
            if case let .line(_, track, speaker, _) = row.kind { names[track] = speaker }
        }
        return names
    }

    // MARK: Rows

    @ViewBuilder
    private func rowView(_ row: MeetingWindowTranscriptRow, flashing: Bool, names: [Track: String]) -> some View {
        switch row.kind {
        case let .line(line, track, speaker, opensTurn):
            lineRow(line, track: track, speaker: speaker, opensTurn: opensTurn, flashing: flashing)
        case .mark(let mark):
            markRow(mark)
        case let .gap(chunkID, track, start, end):
            gapRow(chunkID: chunkID, speaker: names[track] ?? track.label, track: track, startMs: start, endMs: end)
        }
    }

    private func lineRow(_ line: TranscriptLine, track: Track, speaker: String, opensTurn: Bool,
                         flashing: Bool) -> some View {
        let stamp = MeetingTimeline.stamp(ms: line.startMs)
        return VStack(alignment: .leading, spacing: 4) {
            if opensTurn {
                HStack(spacing: 8) {
                    speakerChip(track: track, speaker: speaker)
                    Text(stamp).font(HubFont.subheadlineMedium).monospacedDigit().foregroundStyle(p.text3)
                }
                .padding(.horizontal, 8)
                .padding(.top, 12)
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(line.text)
                    .font(HubFont.body)
                    .italic(line.hidden != nil)
                    .foregroundStyle(line.hidden == nil ? p.text : p.text3)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .modifier(MeetingWindowSelectable(enabled: !renderMode))
                    .layoutPriority(1)
                if let tag = MeetingWindowText.hiddenTag(line.hidden) {
                    HubTag(tag, symbol: "eye.slash", tone: .neutral)
                        .fixedSize()
                        .help(line.hidden == .echo ? "The other side's voice picked up by your mic"
                              : "Words heard where nobody was speaking")
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: HubRadius.buttonCompact, style: .continuous)
                .fill(flashing ? p.accentWash : Color.clear))
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button("Copy") { actions.copyLine(line.segmentID) }
            Button("Play from \(stamp)") { actions.playFrom(line.startMs) }
                .disabled(!audioKept)
            if track == .them {
                Button("Rename \(speaker)\u{2026}") { startRename(speaker) }
            }
            Divider()
            Button("Delete line\u{2026}", role: .destructive) { pendingDelete = line }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(speaker), \(stamp): \(line.text)")
        .accessibilityAction(named: "Copy") { actions.copyLine(line.segmentID) }
        .accessibilityAction(named: "Play from here") { if audioKept { actions.playFrom(line.startMs) } }
        .accessibilityAction(named: "Delete line") { pendingDelete = line }
    }

    /// The speaker's chip; Them's opens the rename prompt in the app.
    @ViewBuilder
    private func speakerChip(track: Track, speaker: String) -> some View {
        let chip = HubChip(speaker, tone: MeetingWindowText.speakerTone(track))
        if track == .them && !renderMode {
            Button { startRename(speaker) } label: { chip.frame(minHeight: 24).contentShape(Rectangle()) }
                .buttonStyle(.hubPlain)
                .help("Rename \(speaker): every line from the other side gets the name")
        } else {
            chip
        }
    }

    private func startRename(_ speaker: String) {
        newName = speaker == Track.them.label ? "" : speaker
        renaming = speaker
    }

    private func markRow(_ mark: MeetingMark) -> some View {
        let style = MeetingWindowText.markStyle(mark.kind)
        return HStack(spacing: 10) {
            HubDivider()
            HStack(spacing: 5) {
                Image(systemName: style.symbol).font(.system(size: 9, weight: .bold)).accessibilityHidden(true)
                Text(MeetingWindowText.markText(mark)).font(HubFont.subheadlineMedium).monospacedDigit()
            }
            .foregroundStyle(p.chipForeground(style.tone))
            .fixedSize()
            HubDivider()
        }
        .padding(.horizontal, 8)
        .padding(.top, 16)
        .padding(.bottom, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(MeetingWindowText.markText(mark))
    }

    private func gapRow(chunkID: ChunkID, speaker: String, track: Track, startMs: Int, endMs: Int) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10.5, weight: .bold))
                .foregroundStyle(p.warn)
                .accessibilityHidden(true)
            HubChip(speaker, tone: MeetingWindowText.speakerTone(track))
            Text(MeetingWindowText.gapText(startMs: startMs, endMs: endMs))
                .font(HubFont.callout)
                .monospacedDigit()
                .foregroundStyle(p.text2)
                .lineLimit(2)
            Spacer(minLength: 8)
            Button("Retry") { actions.retryGap(chunkID) }
                .buttonStyle(.hub(.bordered, compact: true))
                .help("Retries transcription of this part, using Groq if needed")
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .padding(.vertical, 7)
        .background(WellBackground(radius: HubRadius.row))
        .padding(.top, 12)
        .accessibilityElement(children: .contain)
    }

    private var pendingRow: some View {
        HStack(spacing: 8) {
            MeetingWindowSpinner(size: 11)
            Text(transcript.live ? "The next lines are on their way" : "Transcribing the rest of the meeting")
                .font(HubFont.subheadlineMedium)
                .foregroundStyle(p.text3)
        }
        .padding(.horizontal, 8)
        .padding(.top, 14)
        .accessibilityElement(children: .combine)
    }

    // MARK: Empty

    @ViewBuilder
    private var empty: some View {
        if !query.trimmingCharacters(in: .whitespaces).isEmpty {
            CardMessage("No lines match \u{201C}\(query)\u{201D}", symbol: "magnifyingglass",
                        detail: "Search looks through every visible line of this meeting.")
        } else if transcript.live {
            CardMessage("Listening", symbol: "waveform",
                        detail: "Lines show up here about half a minute after they're said.")
        } else if transcript.pending {
            CardMessage("Transcribing", symbol: "hourglass",
                        detail: "The transcript appears here as \(AppIdentity.name) processes the recording.")
        } else {
            CardMessage("No transcript", symbol: "text.bubble",
                        detail: "Nothing in this meeting was transcribed.")
        }
    }
}
