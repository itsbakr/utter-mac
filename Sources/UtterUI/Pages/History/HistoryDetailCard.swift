import SwiftUI
import UtterCore

/// The selected take (DESIGN 10.3): header with the status chip and Copy and Insert again; the facts well with
/// the player; the whole take as an inline diff; stage timings; action tiles.
struct HistoryDetailCard: View {
    @Environment(\.hubPalette) private var p
    let detail: HistoryDetailData
    let data: HistoryPageData
    let playback: HistoryPlaybackState
    let actions: HistoryActions
    @State private var confirmDelete = false
    @State private var teach: TeachDraft?
    @State private var showSent = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HistoryDetailHeader(detail: detail, actions: actions, confirmDelete: $confirmDelete, showSent: $showSent,
                                correct: { teach = TeachDraft(detail) })
            HistoryTakeFacts(detail: detail, playback: playback, actions: actions)
                .padding(.top, 12)
            HistoryDiffPane(detail: detail)
                .frame(maxHeight: .infinity)
                .padding(.top, 10)
            if !detail.stages.isEmpty {
                HistoryTimingSection(detail: detail)
                    .padding(.top, 10)
            }
            HistoryActionTiles(detail: detail, actions: actions, correct: { teach = TeachDraft(detail) })
                .padding(.top, 10)
        }
        .hubCard(padding: HubSpace.card)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Take from \(detail.appName)")
        .confirmationDialog("Delete this take?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete take", role: .destructive) { actions.delete(detail.id) }
        } message: {
            Text("Its text, audio and timings are deleted, and Insights stop counting it. This can\u{2019}t be undone.")
        }
        .sheet(isPresented: $showSent) { HistorySentSheet(detail: detail) }
        .sheet(item: $teach) { draft in
            let clean = actions.cleanAgain
            let id = detail.id
            let cleanAgain: (@MainActor () -> Void)? = detail.canCleanAgain ? { @MainActor in clean(id, nil) } : nil
            CorrectWordSheet(draft: draft, terms: data.dictionaryTerms, owners: data.heardAsOwners,
                             save: actions.teach, cleanAgain: cleanAgain)
        }
    }
}

// MARK: - Header

struct HistoryDetailHeader: View {
    @Environment(\.hubPalette) private var p
    let detail: HistoryDetailData
    let actions: HistoryActions
    @Binding var confirmDelete: Bool
    @Binding var showSent: Bool
    let correct: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            AppIconView(bundleID: detail.bundleID, size: 40)
            // The name and chip keep their width; the context line gives way to the buttons first
            VStack(alignment: .leading, spacing: 3) {
                // "Chrome", as the scope chips say it; the full name is the tooltip
                HStack(spacing: 8) {
                    Text(HistoryText.shortAppName(bundleID: detail.bundleID, name: detail.appName))
                        .font(HubFont.title2).foregroundStyle(p.text).lineLimit(1)
                        .help(detail.appName)
                    HubChip(detail.chip.text, symbol: detail.chip.symbol, tone: detail.chip.tone)
                }
                .fixedSize()
                Text(detail.contextLine).font(HubFont.subheadline).foregroundStyle(p.text3).lineLimit(1)
                    .help(detail.contextLine)
            }
            .accessibilityElement(children: .combine)
            // The two stack gaps around it keep 24 pt between the chip and the buttons
            Spacer(minLength: 0)
            // Copy gives up its shortcut hint first, then Insert again (the primary action) its hint, then Copy its label
            ViewThatFits(in: .horizontal) {
                buttons(compactCopy: false, copyHint: true, hint: true)
                buttons(compactCopy: false, copyHint: false, hint: true)
                buttons(compactCopy: false, copyHint: false, hint: false)
                buttons(compactCopy: true, copyHint: false, hint: false)
            }
            .layoutPriority(1)
        }
    }

    private func buttons(compactCopy: Bool, copyHint: Bool, hint: Bool) -> some View {
        HStack(spacing: 8) {
            HistoryOverflowMenu(detail: detail, actions: actions, confirmDelete: $confirmDelete, showSent: $showSent,
                                correct: correct)
            if compactCopy {
                Button { actions.copy(detail.id) } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.hubIcon(size: 26))
                    .disabled(!detail.hasText)
                    .help("Copy the text (Command-C)")
                    .accessibilityLabel("Copy")
            } else {
                Button { actions.copy(detail.id) } label: { HubButtonLabel("Copy", symbol: "doc.on.doc", shortcut: copyHint ? "⌘C" : nil) }
                    .buttonStyle(.hub(.bordered, compact: true))
                    .disabled(!detail.hasText)
                    .help("Copy the text. Command-C copies while the list has focus.")
            }
            Button { actions.insertAgain(detail.id) } label: {
                HubButtonLabel("Insert again", symbol: "arrow.uturn.left", shortcut: hint ? "⌘↩" : nil)
            }
            .buttonStyle(.hub(.prominent, compact: true))
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(!detail.canInsert)
            .help("Switch back to the app you were in and insert the text at its cursor")
        }
    }
}

/// Less used actions and Delete, never beside Copy as a button of their own (DESIGN 8.4).
struct HistoryOverflowMenu: View {
    @Environment(\.hubRenderMode) private var renderMode
    let detail: HistoryDetailData
    let actions: HistoryActions
    @Binding var confirmDelete: Bool
    @Binding var showSent: Bool
    let correct: () -> Void

    var body: some View {
        if renderMode {
            Button {} label: { Image(systemName: "ellipsis") }.buttonStyle(.hubIcon(size: 26))
        } else {
            Menu {
                Button("Copy what you said") { actions.copySpoken(detail.id) }
                    .disabled(detail.spokenText == nil)
                Button("Correct a word\u{2026}", action: correct)
                    .disabled(!detail.hasText || detail.mode != .dictation)
                Menu("Clean again as") {
                    ForEach(AppStyle.allCases) { style in
                        Button(style == detail.style ? "\(style.historyName) (this take\u{2019}s style)" : style.historyName) {
                            actions.cleanAgain(detail.id, style)
                        }
                    }
                }
                .disabled(!detail.canCleanAgain)
                Menu("Retry from audio with") {
                    Button("Whisper Large v3 Turbo") { actions.retryFromAudio(detail.id, .turbo) }
                    Button("Whisper Large v3") { actions.retryFromAudio(detail.id, .v3) }
                }
                .disabled(!detail.hasAudio)
                Button("Show audio in Finder") { actions.showInFinder(detail.id) }
                    .disabled(!detail.hasAudio)
                Button("What was sent to Groq\u{2026}") { showSent = true }
                    .disabled(detail.sent.isEmpty)
                Divider()
                Button("Delete take\u{2026}", role: .destructive) { confirmDelete = true }
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.button)
            .buttonStyle(.hubIcon(size: 26))
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More actions")
            .accessibilityLabel("More actions")
        }
    }
}

// MARK: - Facts and player

/// Audio, words, pace and key up to text in a well, with the player under a hairline (DESIGN 8.9).
struct HistoryTakeFacts: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubViewport) private var viewport
    let detail: HistoryDetailData
    let playback: HistoryPlaybackState
    let actions: HistoryActions

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                cell("waveform", "Audio", nil, HistoryText.clock(detail.audioSeconds.rounded()), spoken: HubFormat.span(seconds: detail.audioSeconds))
                separator
                cell("text.alignleft", "Words", nil, detail.words.formatted(), spoken: HubFormat.words(detail.words))
                separator
                if let pace = detail.wordsPerMinute {
                    cell("speedometer", "Pace", nil, "\(Int(pace.rounded()).formatted()) wpm",
                         spoken: "\(Int(pace.rounded())) words per minute")
                } else if detail.mode == .command {
                    cell("speedometer", "Pace", nil, "None", muted: true, spoken: "none")
                } else {
                    cell("speedometer", "Pace", nil, "Too short", muted: true, spoken: "Too short to measure")
                }
                separator
                cell("bolt.fill", "Key up to text", "Key up", detail.totalMs.map { HubFormat.latency(ms: $0) } ?? "None",
                     muted: detail.totalMs == nil,
                     spoken: detail.totalMs.map { "\(($0 / 1000).formatted(.number.precision(.fractionLength(2)))) seconds" } ?? "none")
            }
            .padding(.vertical, 8)
            HubDivider()
            HistoryAudioStrip(playback: playback, detail: detail, actions: actions)
                .padding(.horizontal, 10)
                .frame(height: 40)
        }
        .background(WellBackground())
    }

    private var separator: some View { HubDivider(vertical: true).frame(height: 30) }

    private func cell(_ symbol: String, _ label: String, _ short: String?, _ value: String, muted: Bool = false,
                      spoken: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 9, weight: .bold))
                ViewThatFits(in: .horizontal) {
                    Text(label).fixedSize()
                    Text(short ?? label).fixedSize()
                }
                .font(HubFont.subheadlineMedium)
            }
            .foregroundStyle(p.text3)
            Text(value)
                .font(.system(size: muted ? 13 : 16, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(muted ? p.text3 : p.text)
                .lineLimit(1)
                .frame(height: 20, alignment: .leading)
        }
        .padding(.horizontal, viewport.isNarrow ? 10 : 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(spoken)
    }
}

/// Play, time, the take's loudness as bars, length and speed. Takes without audio say so.
struct HistoryAudioStrip: View {
    @Environment(\.hubPalette) private var p
    let playback: HistoryPlaybackState
    let detail: HistoryDetailData
    let actions: HistoryActions

    var body: some View {
        let live = playback.takeID == detail.id && playback.isAvailable
        if live {
            player
        } else {
            HStack(spacing: 8) {
                Image(systemName: "waveform.slash").font(.system(size: 12, weight: .semibold)).foregroundStyle(p.text3)
                    .accessibilityHidden(true)
                Text(detail.hasAudio ? "Loading the audio" : "No audio kept for this take")
                    .font(HubFont.subheadlineMedium).foregroundStyle(p.text3)
                Spacer(minLength: 8)
                if !detail.hasAudio {
                    CardLink("Privacy settings") { actions.open(.settings(.privacy)) }
                }
            }
            .padding(.horizontal, 4)
        }
    }

    private var player: some View {
        let duration = max(playback.duration, 0.1)
        let progress = min(1, max(0, playback.position / duration))
        return HStack(spacing: 12) {
            Button { actions.togglePlay() } label: {
                Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
                    .offset(x: playback.isPlaying ? 0 : 1)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(LinearGradient(colors: [HubBrand.buttonTop, HubBrand.buttonBase],
                                                             startPoint: .top, endPoint: .bottom)))
                    .shadow(color: HubBrand.plateShadow.opacity(0.35), radius: 4, y: 2)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(playback.isPlaying ? "Pause" : "Play")
            .help(playback.isPlaying ? "Pause (Space)" : "Play the recording (Space)")
            Text(HistoryText.clock(playback.position))
                .font(HubFont.subheadlineMedium).monospacedDigit().foregroundStyle(p.text2)
                .frame(minWidth: 28, alignment: .leading)
            HistoryWaveform(levels: playback.waveform, progress: progress, seek: actions.seek)
                .frame(height: 24)
                .accessibilityElement()
                .accessibilityLabel("Position")
                .accessibilityValue("\(HistoryText.clock(playback.position)) of \(HistoryText.clock(duration.rounded()))")
                .accessibilityAdjustableAction { direction in
                    let step = 5 / duration
                    actions.seek(min(1, max(0, progress + (direction == .increment ? step : -step))))
                }
            Text(HistoryText.clock(duration.rounded()))
                .font(HubFont.subheadlineMedium).monospacedDigit().foregroundStyle(p.text3)
            Button {
                let rates = HistoryPlaybackState.rates
                let next = rates[((rates.firstIndex(of: playback.rate) ?? 0) + 1) % rates.count]
                actions.setRate(next)
            } label: {
                Text(rateLabel(playback.rate))
                    .font(HubFont.subheadlineSemibold).monospacedDigit().foregroundStyle(p.text2)
                    .padding(.horizontal, 7)
                    .frame(minWidth: 30)
                    .frame(height: 20)
                    .background(ControlBackground(RoundedRectangle(cornerRadius: 6, style: .continuous)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Playback speed")
            .accessibilityLabel("Playback speed")
            .accessibilityValue(rateLabel(playback.rate))
        }
    }

    private func rateLabel(_ rate: Double) -> String {
        "\(rate.formatted(.number.precision(.fractionLength(0...1))))\u{00D7}"
    }
}

/// The take's loudness as thin bars (2 to 3 pt on a 4.5 pt pitch), played part in the accent. A click or drag
/// seeks.
struct HistoryWaveform: View {
    @Environment(\.hubPalette) private var p
    let levels: [Double]
    let progress: Double
    let seek: @MainActor (Double) -> Void

    var body: some View {
        GeometryReader { geo in
            let count = max(24, Int((geo.size.width + 2) / 4.5))
            let width = (geo.size.width - CGFloat(count - 1) * 2) / CGFloat(count)
            let bars = Self.resample(levels, to: count)
            HStack(alignment: .center, spacing: 2) {
                ForEach(0..<count, id: \.self) { i in
                    Capsule()
                        .fill(Double(i) / Double(count) < progress ? p.accent : p.text3.opacity(0.32))
                        .frame(width: min(3, max(1.5, width)), height: max(4, geo.size.height * bars[i]))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                seek(min(1, max(0, value.location.x / max(1, geo.size.width))))
            })
        }
    }

    /// `count` levels from any number: the loudest slice of each part, so short clicks still show. A take
    /// whose levels have not loaded yet draws a flat line.
    nonisolated static func resample(_ levels: [Double], to count: Int) -> [Double] {
        guard !levels.isEmpty else { return Array(repeating: 0.12, count: count) }
        return (0..<count).map { i in
            let start = i * levels.count / count
            let end = max(start + 1, (i + 1) * levels.count / count)
            return levels[start..<min(end, levels.count)].max() ?? 0
        }
    }
}

// MARK: - Timings and actions

/// "Stage timings from key up", the total, and the waterfall (DESIGN 9.6).
struct HistoryTimingSection: View {
    @Environment(\.hubPalette) private var p
    let detail: HistoryDetailData

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("Stage timings").font(HubFont.headline).foregroundStyle(p.text)
                Text("from key up").font(HubFont.subheadline).foregroundStyle(p.text3)
                Spacer(minLength: 8)
                if let total = detail.totalMs {
                    Image(systemName: "bolt.fill").font(.system(size: 9, weight: .bold)).foregroundStyle(p.accentStrong)
                        .accessibilityHidden(true)
                    Text("\(HistoryText.milliseconds(total)) total").font(HubFont.subheadlineSemibold).monospacedDigit()
                        .foregroundStyle(p.text)
                }
            }
            .accessibilityElement(children: .combine)
            HistoryWaterfall(stages: detail.stages, scale: detail.stagesScaleMs)
        }
    }
}

/// Clean again, Correct a word, Retry from audio: 44 high tiles (DESIGN 8.4). The row picks one form for all three,
/// so they always match: the shortcut hint drops first, then the subtitle, then the icon; narrow windows start at
/// icon and title (DESIGN 10.3). Titles keep their size and never truncate.
struct HistoryActionTiles: View {
    @Environment(\.hubViewport) private var viewport
    let detail: HistoryDetailData
    let actions: HistoryActions
    let correct: () -> Void

    var body: some View {
        let compact = viewport.isNarrow
        Group {
            if compact {
                ViewThatFits(in: .horizontal) {
                    row(.icon)
                    row(.title)
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    row(.full)
                    row(.subtitle)
                    row(.icon)
                    row(.title)
                }
            }
        }
        .buttonStyle(HistoryTileButtonStyle(compact: compact))
    }

    private func row(_ form: HistoryActionTile.Form) -> some View {
        HistoryTileRow(spacing: 8) {
            Button { actions.cleanAgain(detail.id, nil) } label: {
                HistoryActionTile(symbol: "wand.and.stars", tile: .violet, title: "Clean again",
                                  subtitle: "Cleanup only", shortcut: "⌘R", form: form)
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(!detail.canCleanAgain)
            .help("Clean what you said again, in this take\u{2019}s style. No new transcription.")
            Button(action: correct) {
                HistoryActionTile(symbol: "character.book.closed.fill", tile: .mint, title: "Correct a word",
                                  subtitle: "Teach \(AppIdentity.name)", form: form)
            }
            .disabled(!detail.hasText || detail.mode != .dictation)
            .help("Teach the dictionary the right spelling of a word in this take")
            Button { actions.retryFromAudio(detail.id, nil) } label: {
                HistoryActionTile(symbol: "waveform.badge.magnifyingglass", tile: .indigo, title: "Retry from audio",
                                  subtitle: detail.hasAudio ? "Transcribe again" : "No audio kept", form: form)
            }
            .disabled(!detail.hasAudio)
            .help(detail.hasAudio ? "Send the kept audio to Whisper again and clean the new text"
                  : "This take\u{2019}s audio was not kept, so it cannot be transcribed again")
        }
    }
}

/// The tiles side by side across the row: equal widths when each fits an equal share, otherwise a wider tile keeps
/// its own width and the rest share what is left. Its ideal width is the tiles' own widths, so the row's
/// ViewThatFits moves to a shorter form only when the tiles cannot fit at all.
struct HistoryTileRow: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let ideal = subviews.map { $0.sizeThatFits(.unspecified) }
        let width = ideal.reduce(0) { $0 + $1.width } + gaps(subviews.count)
        return CGSize(width: max(proposal.width ?? width, width), height: ideal.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let widths = Self.widths(ideal: subviews.map { $0.sizeThatFits(.unspecified).width },
                                 total: bounds.width - gaps(subviews.count))
        var x = bounds.minX
        for (subview, width) in zip(subviews, widths) {
            subview.place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: width, height: bounds.height))
            x += width + spacing
        }
    }

    private func gaps(_ count: Int) -> CGFloat { spacing * CGFloat(max(count - 1, 0)) }

    /// Widest first, a tile wider than an equal share of what is left keeps its width; the rest get that share.
    static func widths(ideal: [CGFloat], total: CGFloat) -> [CGFloat] {
        var remaining = total
        var count = ideal.count
        var share: CGFloat = 0
        for width in ideal.sorted(by: >) {
            share = remaining / CGFloat(count)
            if width <= share { break }
            remaining -= width
            count -= 1
            share = 0
        }
        return ideal.map { max($0, share) }
    }
}

private struct HistoryTileButtonStyle: ButtonStyle {
    let compact: Bool

    func makeBody(configuration: Configuration) -> some View {
        HistoryTileBody(configuration: configuration, compact: compact)
    }
}

private struct HistoryTileBody: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.isEnabled) private var isEnabled
    let configuration: ButtonStyleConfiguration
    let compact: Bool
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: HubRadius.well, style: .continuous)
        configuration.label
            .padding(.horizontal, compact ? 8 : 10)
            .frame(height: 44)
            .frame(maxWidth: .infinity)
            .background {
                shape.fill(p.control)
                    .shadow(color: p.shadowNear, radius: hovering ? 2 : 1, y: hovering ? 2 : 1)
                    .shadow(color: p.isDark || p.highContrast ? .clear : Color(hex: 0x2A1A8F, alpha: 0.05), radius: 6, y: 3)
            }
            .overlay(shape.strokeBorder(p.hairline, lineWidth: 1))
            .overlay { if configuration.isPressed { shape.fill(Color.black.opacity(p.isDark ? 0.18 : 0.06)) } }
            .offset(y: hovering && isEnabled ? -1 : 0)
            .opacity(isEnabled ? 1 : 0.55)
            .contentShape(shape)
            .onHover { inside in withAnimation(.easeOut(duration: 0.15)) { hovering = inside } }
    }
}

struct HistoryActionTile: View {
    /// How much of the tile shows; HistoryActionTiles picks one for the whole row.
    enum Form { case full, subtitle, icon, title }

    @Environment(\.hubPalette) private var p
    let symbol: String
    let tile: HubTile
    let title: String
    let subtitle: String
    var shortcut: String?
    var form: Form = .full

    var body: some View {
        HStack(spacing: form == .icon ? 7 : 10) {
            if form != .title { IconTile(symbol, tile: tile, size: form == .icon ? 22 : 26) }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(title).font(HubFont.calloutSemibold).foregroundStyle(p.text).fixedSize()
                    if form == .full, let shortcut { ShortcutHint(shortcut) }
                }
                if form == .full || form == .subtitle {
                    Text(subtitle).font(HubFont.subheadline).foregroundStyle(p.text3).fixedSize()
                }
            }
        }
        // A frame, not a Spacer, so the ideal width carries no extra stack gap
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityHint(subtitle)
    }
}
