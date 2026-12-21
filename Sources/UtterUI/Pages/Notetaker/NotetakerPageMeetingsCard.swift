import SwiftUI
import UtterCore

/// The meetings card (NOTETAKER.md 7.1): meetings by local day under sticky day headers, newest first, each with
/// its app icon, start and length, status and action items. A click opens the meeting; hover shows Open, Copy as
/// Markdown and the overflow menu that holds Delete. A deep link scrolls to its meeting and flashes it once. In
/// the app the list scrolls inside the card; renders draw the rows that fit and fade the last one.
struct NotetakerPageMeetingsCard: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubRenderMode) private var renderMode
    let state: NotetakerPageState
    let actions: NotetakerActions

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: HubRadius.card, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            CardHeader("Meetings", symbol: "person.2.wave.2.fill", tile: .indigo) {
                if state.loaded, !state.meetings.isEmpty {
                    Text(HubFormat.count(state.meetings.count, "meeting", "meetings"))
                        .font(HubFont.subheadlineMedium).monospacedDigit().foregroundStyle(p.text3)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 2)
            switch NotetakerPageText.listBody(state) {
            case .loading:
                loading
            case .empty, .search:
                NotetakerPageEmptyState(setupComplete: !NotetakerPageText.showsSetup(state),
                                        canStart: NotetakerPageText.canStartNotes(state), actions: actions)
                    // A deep link to a meeting that is gone has nothing to reveal
                    .onAppear { if state.reveal != nil { actions.revealHandled() } }
                    .onChange(of: state.reveal) { _, reveal in if reveal != nil { actions.revealHandled() } }
            case .meetings:
                let days = NotetakerPageText.days(state.meetings, now: state.now)
                if renderMode {
                    OverflowFade {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(days) { day in
                                NotetakerPageDayHeader(day: day)
                                ForEach(day.rows) { row in NotetakerPageMeetingRow(row: row, flashing: false, actions: actions) }
                            }
                        }
                        .padding(.bottom, 8)
                    }
                } else {
                    ScrollingMeetings(days: days, reveal: state.reveal, actions: actions)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(CardBackground())
        .clipShape(shape)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Meetings")
    }

    private var loading: some View {
        VStack(spacing: 8) {
            if renderMode {
                Image(systemName: "ellipsis").font(.system(size: 14, weight: .bold)).foregroundStyle(p.text3)
            } else {
                ProgressView().controlSize(.small)
            }
            Text("Loading meetings").font(HubFont.callout).foregroundStyle(p.text3)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// The live list: lazy rows under pinned day headers, and the reveal with a flash.
private struct ScrollingMeetings: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let days: [NotetakerPageText.Day]
    let reveal: MeetingReveal?
    let actions: NotetakerActions
    @State private var flashing: MeetingID?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    ForEach(days) { day in
                        Section {
                            ForEach(day.rows) { row in
                                NotetakerPageMeetingRow(row: row, flashing: row.id == flashing, actions: actions)
                                    .id(row.id)
                            }
                        } header: {
                            NotetakerPageDayHeader(day: day).background(p.card)
                        }
                    }
                }
                .padding(.bottom, 10)
            }
            .scrollIndicators(.automatic)
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: reveal) { _, reveal in handle(reveal, proxy: proxy) }
            .onAppear { handle(reveal, proxy: proxy) }
        }
    }

    /// Scrolls to the meeting and flashes it for 1.2 s; a meeting that is no longer listed is only acknowledged.
    private func handle(_ reveal: MeetingReveal?, proxy: ScrollViewProxy) {
        guard let reveal else { return }
        let listed = days.contains { $0.rows.contains { $0.id == reveal.meetingID } }
        DispatchQueue.main.async {
            if listed {
                if reduceMotion {
                    proxy.scrollTo(reveal.meetingID, anchor: .center)
                } else {
                    withAnimation(.easeOut(duration: 0.3)) { proxy.scrollTo(reveal.meetingID, anchor: .center) }
                }
                flashing = reveal.meetingID
            }
            actions.revealHandled()
        }
        guard listed else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1200))
            if flashing == reveal.meetingID {
                withAnimation(.easeOut(duration: 0.4)) { flashing = nil }
            }
        }
    }
}

/// "Today 30 Nov" with "2 meetings · 1 h 22 min" on the right.
struct NotetakerPageDayHeader: View {
    @Environment(\.hubPalette) private var p
    let day: NotetakerPageText.Day

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(day.title).font(HubFont.headline).foregroundStyle(p.text).fixedSize()
            Text(day.subtitle).font(HubFont.subheadline).foregroundStyle(p.text3).fixedSize()
            Spacer(minLength: 4)
            Text(day.summary).font(HubFont.subheadlineMedium).monospacedDigit().foregroundStyle(p.text3).lineLimit(1)
        }
        .padding(.horizontal, 18)
        .padding(.top, 12)
        .padding(.bottom, 4)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// A meeting: the call app's icon (the waveform tile for notes without one), the title with its start and length,
/// then its status tag and action items. Hover swaps the time for Open, Copy as Markdown and the overflow menu;
/// Delete lives in that menu, never beside Copy (DESIGN 8.4), and Undo brings it back.
struct NotetakerPageMeetingRow: View {
    @Environment(\.hubPalette) private var p
    let row: MeetingListRow
    let flashing: Bool
    let actions: NotetakerActions
    @State private var hovered = false

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            NotetakerPageAppIcon(app: row.app, size: 30)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(row.title).font(HubFont.headline).foregroundStyle(p.text).lineLimit(1)
                    Spacer(minLength: 8)
                    if !hovered {
                        Text(NotetakerPageText.rowTime(row))
                            .font(HubFont.subheadline).monospacedDigit().foregroundStyle(p.text3)
                            .lineLimit(1).fixedSize()
                    }
                }
                HStack(spacing: 6) {
                    if let status = row.status { NotetakerPageStatusTag(status: status) }
                    if let items = NotetakerPageText.actionItems(row.actionItems) {
                        Text(items).font(HubFont.subheadline).monospacedDigit().foregroundStyle(p.text2).lineLimit(1)
                    }
                    if row.status == nil, row.actionItems == 0 {
                        Text(row.app?.name ?? "Notes without a call app").font(HubFont.subheadline).foregroundStyle(p.text3)
                            .lineLimit(1)
                    }
                }
            }
            if hovered { hoverButtons }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(minHeight: 52)
        .background {
            let shape = RoundedRectangle(cornerRadius: HubRadius.row, style: .continuous)
            if flashing {
                shape.fill(p.accentWash)
            } else if hovered {
                shape.fill(p.neutralWash.opacity(0.6))
            }
        }
        .padding(.horizontal, 8)
        .contentShape(Rectangle())
        .onTapGesture { actions.openMeeting(row.id) }
        .onHover { hovered = $0 }
        .contextMenu {
            Button("Open") { actions.openMeeting(row.id) }
            Button("Copy as Markdown") { actions.copyMeeting(row.id) }
            Divider()
            stopOrDelete
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(NotetakerPageText.rowLabel(row))
        .accessibilityHint("Opens the meeting")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { actions.openMeeting(row.id) }
        .accessibilityAction(named: "Copy as Markdown") { actions.copyMeeting(row.id) }
        .accessibilityAction(named: Text(row.isLive ? "Stop notes" : "Delete")) {
            if row.isLive { actions.stopMeeting(row.id) } else { actions.deleteMeeting(row.id) }
        }
    }

    @ViewBuilder private var stopOrDelete: some View {
        if row.isLive {
            Button("Stop notes") { actions.stopMeeting(row.id) }
        } else {
            Button("Delete", role: .destructive) { actions.deleteMeeting(row.id) }
        }
    }

    private var hoverButtons: some View {
        HStack(spacing: 6) {
            Button("Open") { actions.openMeeting(row.id) }
                .buttonStyle(.hub(.bordered, compact: true))
            Button { actions.copyMeeting(row.id) } label: {
                Image(systemName: "doc.on.doc").accessibilityLabel("Copy as Markdown")
            }
            .buttonStyle(.hubIcon(size: 26))
            .help("Copy as Markdown")
            Menu {
                Button("Copy as Markdown") { actions.copyMeeting(row.id) }
                Divider()
                stopOrDelete
            } label: {
                Image(systemName: "ellipsis").accessibilityLabel("More")
            }
            .menuStyle(.button)
            .buttonStyle(.hubIcon(size: 26))
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More")
        }
    }
}

/// A meeting's status as a row tag: Recording with the system red dot, the rest with their symbol and tone.
struct NotetakerPageStatusTag: View {
    @Environment(\.hubPalette) private var p
    let status: MeetingStatusChip

    var body: some View {
        switch NotetakerPageText.statusStyle(status) {
        case .recording:
            HStack(spacing: 4) {
                Circle().fill(Color.red).frame(width: 6, height: 6).accessibilityHidden(true)
                Text(status.label).font(HubFont.footnote)
            }
            .foregroundStyle(p.text)
            .padding(.horizontal, 6)
            .frame(height: 16)
            .background(RoundedRectangle(cornerRadius: HubRadius.keycap, style: .continuous).fill(p.neutralWash))
            .fixedSize()
        case .tag(let symbol, let tone):
            HubTag(status.label, symbol: symbol, tone: tone)
        }
    }
}

/// The call app's real icon, or the waveform plate tile for notes started without a call app.
struct NotetakerPageAppIcon: View {
    let app: CallApp?
    let size: CGFloat

    var body: some View {
        if let app {
            AppIconView(bundleID: app.bundleID, size: size)
        } else {
            // App icons carry their own margin; the tile matches their visible size
            IconTile("waveform", tile: .plate, size: size * 0.84)
                .frame(width: size, height: size)
        }
    }
}

/// "Your meeting notes will show up here." with Start notes, or, before setup is complete, a line that points at
/// the setup card. The chord is already in the hero above.
struct NotetakerPageEmptyState: View {
    @Environment(\.hubPalette) private var p
    let setupComplete: Bool
    let canStart: Bool
    let actions: NotetakerActions

    var body: some View {
        // A short card under the setup card drops the picture first
        ViewThatFits(in: .vertical) {
            content(picture: true)
            content(picture: false)
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
    }

    private func content(picture: Bool) -> some View {
        VStack(spacing: 10) {
            if picture {
                TranscriptGlyph()
                    .scaleEffect(1.3)
                    .frame(width: 76, height: 66)
                    .padding(18)
                    .background {
                        RadialGradient(colors: [HubBrand.lilac.opacity(p.isDark ? 0.20 : 0.30),
                                                HubBrand.peach.opacity(p.isDark ? 0.07 : 0.14), .clear],
                                       center: .center, startRadius: 0, endRadius: 80)
                            .frame(width: 200, height: 170)
                            .allowsHitTesting(false)
                    }
            }
            Text(NotetakerPageText.emptyTitle)
                .font(HubFont.title3)
                .foregroundStyle(p.text)
                .multilineTextAlignment(.center)
            Text(NotetakerPageText.emptyMessage(setupComplete: setupComplete))
                .font(HubFont.callout)
                .foregroundStyle(p.text2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
                .fixedSize(horizontal: false, vertical: true)
            if setupComplete {
                Button(action: actions.startNotes) { HubButtonLabel("Start notes", symbol: "record.circle") }
                    .buttonStyle(.hubBordered)
                    .disabled(!canStart)
                    .padding(.top, 6)
            }
        }
        .padding(.vertical, 12)
    }
}

/// A transcript page with lines from two speakers, You in the violet hue and Them in peach.
private struct TranscriptGlyph: View {
    @Environment(\.hubPalette) private var p

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        ZStack(alignment: .topLeading) {
            shape.fill(p.isDark ? Color(hex: 0x332D3C) : Color.white).shadow(color: p.shadowNear, radius: 1, y: 1)
            shape.strokeBorder(p.hairline, lineWidth: 1)
            VStack(alignment: .leading, spacing: 5) {
                line(HubBrand.lilac, 24)
                line(HubBrand.peach, 18)
                line(HubBrand.peach, 26)
                line(HubBrand.lilac, 14)
            }
            .padding(9)
        }
        .frame(width: 54, height: 46)
        .rotationEffect(.degrees(-3))
        .accessibilityHidden(true)
    }

    private func line(_ color: Color, _ width: CGFloat) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 5, height: 5)
            Capsule().fill(p.text3.opacity(0.28)).frame(width: width, height: 3)
        }
    }
}
