import SwiftUI
import UtterCore
import UtterUI

/// The meeting window and the meeting pill from the fixture: a synthetic call about planning a photo show between
/// you and two volunteers, in each tab and state. Names, lines, times and answers are made up; nothing
/// comes from a real meeting.
///
/// `meetingJobs` returns the window at its default and minimum sizes (recording with the consent banner, the
/// live transcript with a silent call, Groq's limits, the summary being written and ready, an edited summary with
/// its checklist, an answer, enhanced notes) and the pill sheet.
extension RenderFixture {
    func meetingJobs(sidebar: HubSidebarData) -> [RenderJob] {
        let size = MeetingWindowLayout.defaultSize
        return [
            RenderJob(name: "meeting-recording", size: size, section: nil, sidebar: sidebar, view: meetingRecording()),
            RenderJob(name: "meeting-transcript", size: size, section: nil, sidebar: sidebar, view: meetingTranscript()),
            RenderJob(name: "meeting-summary", size: size, section: nil, sidebar: sidebar, view: meetingSummary()),
            RenderJob(name: "meeting-generating", size: size, section: nil, sidebar: sidebar, view: meetingGenerating()),
            RenderJob(name: "meeting-quota", size: size, section: nil, sidebar: sidebar, view: meetingQuota()),
            RenderJob(name: "meeting-ask", size: size, section: nil, sidebar: sidebar, view: meetingAsk()),
            RenderJob(name: "meeting-enhanced", size: size, section: nil, sidebar: sidebar, view: meetingEnhanced()),
            RenderJob(name: "meeting-stopped-min", size: MeetingWindowLayout.minimumSize, section: nil, sidebar: sidebar,
                      view: meetingStoppedMinimum()),
            RenderJob(name: "pill-meeting", size: MeetingPillSheet.size, section: nil, sidebar: sidebar,
                      view: AnyView(MeetingPillSheet())),
        ]
    }

    // MARK: Jobs

    /// 48 seconds in: the consent reminder, two rough notes, the transcript catching up.
    private func meetingRecording() -> AnyView {
        let elapsed = 48.0
        let header = liveHeader(elapsed: elapsed, behind: 20)
        let state = MeetingWindowState(
            id: WindowFixtureSamples.meetingID, now: now, header: header,
            banners: MeetingWindowText.ordered([.speakers, .consent(message: WindowFixtureSamples.consentMessage)]),
            tab: MeetingWindowText.defaultTab(header.phase),
            transcript: MeetingTranscriptState(items: [], live: true, pending: true),
            ask: MeetingAskState(skills: WindowFixtureSamples.skills),
            footer: MeetingFooterState(audioRetention: .days7))
        return window(state, meter: MeetingLiveMeter(levels: TrackLevels(me: 0.58, them: 0.82), elapsed: elapsed),
                      notes: WindowFixtureSamples.earlyNotes)
    }

    /// 12:31 in, on the Transcript tab: the call's audio went silent, so the banner asks to fix it; a dictated span,
    /// a gap line with Retry, and one echo line hidden.
    private func meetingTranscript() -> AnyView {
        let elapsed = 751.0
        let state = MeetingWindowState(
            id: WindowFixtureSamples.meetingID, now: now, header: liveHeader(elapsed: elapsed, behind: 30),
            banners: [.systemAudioSilent], tab: .transcript,
            transcript: MeetingTranscriptState(items: WindowFixtureSamples.transcript(them: "Them", through: .max),
                                               hiddenCount: 1, live: true, pending: true),
            ask: MeetingAskState(skills: WindowFixtureSamples.skills),
            footer: MeetingFooterState(audioRetention: .days7))
        return window(state, meter: MeetingLiveMeter(levels: TrackLevels(me: 0.46, them: 0), elapsed: elapsed),
                      notes: WindowFixtureSamples.notes)
    }

    /// After the call: the summary with its action items, written before the last note changed.
    private func meetingSummary() -> AnyView {
        let state = MeetingWindowState(
            id: WindowFixtureSamples.meetingID, now: now, header: stoppedHeader(status: .summaryReady),
            tab: MeetingWindowText.defaultTab(.stopped),
            summary: MeetingSummaryState(phase: .ready, doc: WindowFixtureSamples.summary,
                                         actionItems: WindowFixtureSamples.actionItems, outdated: false),
            ask: MeetingAskState(skills: WindowFixtureSamples.skills, chips: []),
            footer: MeetingFooterState(audioRetention: .days7))
        return window(state, meter: MeetingLiveMeter(), notes: WindowFixtureSamples.notes)
    }

    /// Just after Stop: the summary's progress steps.
    private func meetingGenerating() -> AnyView {
        let steps = [
            SummaryProgressStep(id: "transcript", title: "Finishing the transcript", state: .done),
            SummaryProgressStep(id: "parts", title: "Reading 3 parts", state: .running),
            SummaryProgressStep(id: "summary", title: "Writing the summary", state: .waiting),
            SummaryProgressStep(id: "notes", title: "Filling in your notes", state: .waiting),
        ]
        let state = MeetingWindowState(
            id: WindowFixtureSamples.meetingID, now: now, header: stoppedHeader(status: .summarizing),
            tab: MeetingWindowText.defaultTab(.stopped),
            summary: MeetingSummaryState(phase: .generating(steps)),
            ask: MeetingAskState(skills: WindowFixtureSamples.skills, chips: []),
            footer: MeetingFooterState(audioRetention: .days7))
        return window(state, meter: MeetingLiveMeter(), notes: WindowFixtureSamples.notes)
    }

    /// Groq's hourly speech limit while recording: the transcript waits and the banner says until when. Them was
    /// renamed Studio, and the hidden echo line is shown.
    private func meetingQuota() -> AnyView {
        let elapsed = 751.0
        let resumes = now.addingTimeInterval(14 * 60)
        let state = MeetingWindowState(
            id: WindowFixtureSamples.meetingID, now: now, header: liveHeader(elapsed: elapsed, behind: 160),
            banners: [.quotaPaused(daily: false, resumesAt: resumes)], tab: .transcript,
            transcript: MeetingTranscriptState(items: WindowFixtureSamples.transcript(them: "Studio", through: 600_000,
                                                                                    showHidden: true),
                                               hiddenCount: 1, showHidden: true, live: true, pending: true),
            ask: MeetingAskState(skills: WindowFixtureSamples.skills),
            footer: MeetingFooterState(audioRetention: .days7))
        return window(state, meter: MeetingLiveMeter(levels: TrackLevels(me: 0.2, them: 0.74), elapsed: elapsed),
                      notes: WindowFixtureSamples.notes)
    }

    /// While recording: What did I miss? answered over My thoughts, with one earlier question.
    private func meetingAsk() -> AnyView {
        let elapsed = 751.0
        let state = MeetingWindowState(
            id: WindowFixtureSamples.meetingID, now: now, header: liveHeader(elapsed: elapsed, behind: 30),
            tab: .thoughts,
            transcript: MeetingTranscriptState(items: WindowFixtureSamples.transcript(them: "Them", through: .max),
                                               live: true),
            ask: MeetingAskState(cards: WindowFixtureSamples.answers(now: now), skills: WindowFixtureSamples.skills),
            footer: MeetingFooterState(audioRetention: .days7))
        return window(state, meter: MeetingLiveMeter(levels: TrackLevels(me: 0.05, them: 0.66), elapsed: elapsed),
                      notes: WindowFixtureSamples.notes)
    }

    /// After the call, My thoughts with Enhanced on: additions under each line, one gone stale, and a topic the
    /// notes never mention.
    private func meetingEnhanced() -> AnyView {
        let state = MeetingWindowState(
            id: WindowFixtureSamples.meetingID, now: now, header: stoppedHeader(status: .summaryReady),
            tab: .thoughts,
            thoughts: MeetingThoughtsState(lines: WindowFixtureSamples.enhancedLines, canShowEnhanced: true,
                                           showEnhanced: true),
            summary: MeetingSummaryState(phase: .ready, doc: WindowFixtureSamples.summary,
                                         actionItems: WindowFixtureSamples.actionItems),
            ask: MeetingAskState(skills: WindowFixtureSamples.skills, chips: []),
            footer: MeetingFooterState(audioRetention: .days7))
        return window(state, meter: MeetingLiveMeter(), notes: WindowFixtureSamples.notes)
    }

    /// The minimum window after the recording was cut short: the summary as the user edited it, with the action
    /// items as a checklist where that section was.
    private func meetingStoppedMinimum() -> AnyView {
        let state = MeetingWindowState(
            id: WindowFixtureSamples.meetingID, now: now, header: stoppedHeader(status: .interrupted),
            tab: .summary,
            summary: MeetingSummaryState(phase: .ready, doc: WindowFixtureSamples.summary,
                                         editedMarkdown: WindowFixtureSamples.editedSummary,
                                         actionItems: WindowFixtureSamples.actionItems),
            ask: MeetingAskState(skills: WindowFixtureSamples.skills, chips: []),
            footer: MeetingFooterState(audioRetention: .days30))
        return window(state, meter: MeetingLiveMeter(), notes: WindowFixtureSamples.notes)
    }

    // MARK: Pieces

    private func window(_ state: MeetingWindowState, meter: MeetingLiveMeter, notes: String) -> AnyView {
        AnyView(NoteEditorRenderWindow {
            MeetingWindowView(state: state, meter: meter) {
                MeetingThoughtsStandIn(text: notes)
            }
        })
    }

    private func liveHeader(elapsed: Double, behind: Int?) -> MeetingHeaderState {
        MeetingHeaderState(title: WindowFixtureSamples.title, titleSource: .auto, startedAt: now.addingTimeInterval(-elapsed),
                           app: WindowFixtureSamples.app, people: ["Studio"], phase: .recording(paused: false, micMuted: false),
                           lengthSeconds: elapsed, status: .recording, transcriptBehindSeconds: behind)
    }

    private func stoppedHeader(status: MeetingStatusChip) -> MeetingHeaderState {
        let start = calendar.date(bySettingHour: 14, minute: 0, second: 0, of: now) ?? now
        return MeetingHeaderState(title: WindowFixtureSamples.title, titleSource: .user, startedAt: start,
                                  app: WindowFixtureSamples.app, people: ["Studio", "Gallery"], phase: .stopped,
                                  lengthSeconds: 860, status: status)
    }
}

/// My thoughts as drawn in renders: the note text with the insertion point, or the placeholder when empty.
private struct MeetingThoughtsStandIn: View {
    @Environment(\.hubPalette) private var p
    let text: String

    var body: some View {
        if text.isEmpty {
            Text(MeetingWindowText.thoughtsPlaceholder).font(.system(size: 14)).foregroundStyle(p.text3)
        } else {
            NoteBodyStandIn(text: text)
        }
    }
}

/// The meeting pill in its four looks over a slice of desktop: taking notes, paused, mic muted and a silent call.
private struct MeetingPillSheet: View {
    @Environment(\.hubPalette) private var p

    static let size = CGSize(width: 760, height: 480)

    var body: some View {
        ZStack(alignment: .topLeading) {
            HubCanvas()
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Meeting pill").font(HubFont.title).foregroundStyle(p.text)
                    Text("While notes are taken · violet is you, peach is the call · the same ink in light and dark")
                        .font(HubFont.subheadlineMedium).foregroundStyle(p.text3)
                }
                .padding(.top, 20)
                Grid(horizontalSpacing: 16, verticalSpacing: 16) {
                    GridRow {
                        scene("Taking notes", "Click opens the notes; right-click to pause, mute or stop",
                              state: MeetingPillState(), levels: TrackLevels(me: 0.58, them: 0.86))
                        scene("Paused", "Nothing is recorded; the time stands still",
                              state: MeetingPillState(paused: true), levels: .silent)
                    }
                    GridRow {
                        scene("Mic muted", "You're left out of the notes until you unmute",
                              state: MeetingPillState(micMuted: true), levels: TrackLevels(me: 0, them: 0.7))
                        scene("Call audio silent", "Amber edge: \(AppIdentity.name) can't hear the call",
                              state: MeetingPillState(systemAudioSilent: true), levels: TrackLevels(me: 0.5, them: 0))
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 24)
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }

    private func scene(_ title: String, _ caption: String, state: MeetingPillState, levels: TrackLevels) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            desktop
                .overlay(alignment: .bottom) {
                    MeetingPillView(state: state, meter: MeetingLiveMeter(levels: levels, elapsed: 751))
                        .padding(.bottom, 14)
                }
                .frame(height: 118)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(HubFont.headline).foregroundStyle(p.text)
                Text(caption).font(HubFont.subheadline).foregroundStyle(p.text3).lineLimit(2)
            }
            .padding(.horizontal, 4)
            .padding(.top, 10)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(CardBackground(radius: HubRadius.card))
    }

    /// Wallpaper with a call window above the space where the pill floats.
    private var desktop: some View {
        let shape = RoundedRectangle(cornerRadius: HubRadius.well, style: .continuous)
        return ZStack(alignment: .top) {
            shape.fill(PillWallpaper.gradient(dark: p.isDark))
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(p.isDark ? Color(hex: 0x2E2A3A) : Color.white.opacity(0.92))
                .overlay(alignment: .topLeading) {
                    HStack(spacing: 6) {
                        ForEach([0xB9A8FF, 0xFFAE94] as [UInt32], id: \.self) { tint in
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(Color(hex: tint, alpha: p.isDark ? 0.35 : 0.45))
                                .frame(width: 54, height: 34)
                        }
                    }
                    .padding(9)
                }
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(p.isDark ? Color.white.opacity(0.08) : Color(hex: 0x6B4A2B, alpha: 0.08), lineWidth: 1))
                .padding(.horizontal, 18)
                .padding(.top, 12)
                .padding(.bottom, 58)
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(p.hairline, lineWidth: 1))
    }
}

/// The synthetic meeting: a studio and gallery plan a photo show. Every word is made up.
private enum WindowFixtureSamples {
    static let meetingID = MeetingID(uuidString: "6F1C2B9A-3D4E-4F50-8A61-7B8C9D0E1F20") ?? MeetingID()
    static let title = "Photo show planning"
    static let app = CallApp(bundleID: "com.apple.FaceTime", name: "FaceTime")
    static let consentMessage = "Is everyone comfortable with me using \(AppIdentity.name) to record and transcribe our call?"

    static let earlyNotes = "- Saturday schedule\n- map ready?"
    static let notes = """
        - Saturday schedule
        - map ready?
        - where to meet
        posters for the library
        """

    static let skills = [
        MeetingSkillItem(slash: "actions", title: "Action items", detail: "Every task with its owner and due date",
                         symbol: "checklist"),
        MeetingSkillItem(slash: "email", title: "Follow-up email", detail: "A short email to the people in this meeting",
                         symbol: "envelope.fill"),
        MeetingSkillItem(slash: "decisions", title: "Decision log", detail: "What was settled, and why",
                         symbol: "checkmark.seal.fill"),
        MeetingSkillItem(slash: "questions", title: "Open questions", detail: "What is still unanswered",
                         symbol: "questionmark.circle.fill"),
    ]

    private static func ms(_ minutes: Int, _ seconds: Int) -> Int { (minutes * 60 + seconds) * 1_000 }

    private struct Line {
        var track: Track
        var start: Int
        var text: String
        var hidden: SegmentHidden?
    }

    private static let lines: [Line] = [
        Line(track: .them, start: ms(8, 42), text: "I can print the posters tonight and drop them off at the library."),
        Line(track: .them, start: ms(8, 51), text: "Let's use the lighthouse photo for the cover."),
        Line(track: .me, start: ms(9, 3), text: "Can we keep the walk to an hour?"),
        Line(track: .them, start: ms(9, 10), text: "An hour works if we turn back at the old bridge."),
        Line(track: .me, start: ms(9, 41), text: "Is the route map ready?"),
        Line(track: .them, start: ms(9, 47), text: "The gallery team still needs to mark the rest stops."),
        Line(track: .me, start: ms(9, 52), text: "still needs to mark the rest stops", hidden: .echo),
        Line(track: .them, start: ms(9, 58), text: "They'll finish the map by Thursday."),
        Line(track: .me, start: ms(10, 44), text: "On Saturday let's start the photo walk at ten and open the gallery at noon."),
        Line(track: .them, start: ms(10, 56), text: "Sounds good. I'll email the schedule to the volunteers."),
        Line(track: .me, start: ms(11, 20), text: "I'll add the meeting point to the signup page. Where should we meet?"),
        Line(track: .them, start: ms(11, 31), text: "Let's meet outside the library by the blue doors."),
        Line(track: .me, start: ms(12, 5), text: "Can you hear me? The sound just cut out."),
    ]

    private enum Event {
        case line(Int, Line)
        case mark(MeetingMark)
        case gap(startMs: Int, endMs: Int)

        var ms: Int {
            switch self {
            case .line(_, let line): line.start
            case .mark(let mark): mark.startMs
            case .gap(let start, _): start
            }
        }
    }

    /// The transcript as the app assembles it: turns of one speaker, broken by marks and gaps; only lines that
    /// start before `through` (meeting ms), and hidden lines only with `showHidden`.
    static func transcript(them: String, through: Int, showHidden: Bool = false) -> [TranscriptItem] {
        let gapChunk = ChunkID(uuidString: "0A1B2C3D-4E5F-4061-8273-94A5B6C7D8E9") ?? ChunkID()
        var events: [Event] = []
        for (index, line) in lines.enumerated() where line.start < through && (line.hidden == nil || showHidden) {
            events.append(.line(index, line))
        }
        let marks = [
            MeetingMark(meetingID: meetingID, kind: .dictated, track: .me, startMs: ms(11, 24), endMs: ms(11, 30)),
            MeetingMark(meetingID: meetingID, kind: .systemSilent, track: .them, startMs: ms(11, 48), endMs: ms(12, 20)),
        ]
        events += marks.filter { $0.startMs < through }.map(Event.mark)
        if ms(11, 36) < through { events.append(.gap(startMs: ms(11, 36), endMs: ms(11, 46))) }
        events.sort { $0.ms < $1.ms }

        var items: [TranscriptItem] = []
        var turn: TranscriptTurn?
        func close() {
            if let open = turn { items.append(.turn(open)) }
            turn = nil
        }
        for event in events {
            switch event {
            case let .line(index, line):
                let entry = TranscriptLine(segmentID: Int64(101 + index), startMs: line.start,
                                           endMs: line.start + 6_000, text: line.text, hidden: line.hidden)
                if turn?.track == line.track {
                    turn?.lines.append(entry)
                } else {
                    close()
                    turn = TranscriptTurn(track: line.track, speaker: line.track == .me ? Track.me.label : them,
                                          lines: [entry])
                }
            case .mark(let mark):
                close()
                items.append(.mark(mark))
            case let .gap(start, end):
                close()
                items.append(.gap(chunkID: gapChunk, track: .them, startMs: start, endMs: end))
            }
        }
        close()
        return items
    }

    static let summary = MeetingSummaryDoc(
        tldr: "Saturday's photo walk starts at 10 AM outside the library. The gallery opens at noon.",
        topics: [
            SummaryTopic(title: "Photo walk", bullets: [
                CitedText("Allow an hour for the walk to the old bridge and back.", cites: [Citation(ms: ms(9, 10))]),
                CitedText("Meet by the blue doors at the library.", cites: [Citation(ms: ms(11, 31))]),
            ]),
            SummaryTopic(title: "Gallery opening", bullets: [
                CitedText("Doors open at noon on Saturday.", cites: [Citation(ms: ms(10, 44))]),
                CitedText("The studio will send the schedule to volunteers.", cites: [Citation(ms: ms(10, 56))]),
            ]),
        ],
        decisions: [
            CitedText("Use the lighthouse photo on the poster.", cites: [Citation(ms: ms(8, 51))]),
        ],
        openQuestions: [
            CitedText("Who will greet visitors at the gallery?"),
        ])

    static let editedSummary = """
        ## TL;DR
        Photo walk at ten from the library. Gallery opens at noon.

        ## Action items
        - [ ] Print posters (Studio)
        - [ ] Finish map (Gallery)

        ## Open questions
        - Who will greet visitors at the gallery?
        """

    private static func uuid(_ n: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", n)) ?? UUID()
    }

    static let actionItems = [
        ActionItem(id: uuid(1), meetingID: meetingID, taskKey: "print posters|studio",
                   text: "Print the posters for the library", owner: "Studio", due: "tonight",
                   citeMs: ms(8, 42), quote: "I can print the posters tonight", verified: true),
        ActionItem(id: uuid(2), meetingID: meetingID, taskKey: "finish route map|gallery",
                   text: "Finish the route map", owner: "Gallery", due: "Thursday",
                   citeMs: ms(9, 58), quote: "They'll finish the map by Thursday", verified: true),
        ActionItem(id: uuid(3), meetingID: meetingID, taskKey: "email volunteers|studio",
                   text: "Email the schedule to volunteers", owner: "Studio", done: true, citeMs: ms(10, 56),
                   quote: "I'll email the schedule to the volunteers", verified: true),
        ActionItem(id: uuid(4), meetingID: meetingID, taskKey: "add meeting point|you",
                   text: "Add the meeting point to the signup page", owner: "You",
                   citeMs: ms(11, 20), quote: "I'll add the meeting point to the signup page", verified: true),
    ]

    static let enhancedLines = [
        MeetingThoughtLine(id: "L1", text: "- Saturday schedule", ms: ms(1, 12), enhancement: EnhancedNoteLine(
            addition: "The walk starts at ten and the gallery opens at noon.", cites: [Citation(ms: ms(10, 44))])),
        MeetingThoughtLine(id: "L2", text: "- map ready?", ms: ms(1, 30), enhancement: EnhancedNoteLine(
            addition: "The gallery team will mark the rest stops by Thursday.",
            cites: [Citation(ms: ms(9, 47)), Citation(ms: ms(9, 58))])),
        MeetingThoughtLine(id: "L3", text: "- where to meet", ms: ms(4, 2), enhancement: EnhancedNoteLine(
            addition: "Meet by the blue doors at the library.", cites: [Citation(ms: ms(11, 31))], stale: true)),
        MeetingThoughtLine(id: "L4", text: "posters for the library", ms: ms(8, 40), enhancement: EnhancedNoteLine(
            addition: "The studio will print the posters tonight, with the lighthouse on the cover.",
            cites: [Citation(ms: ms(8, 42)), Citation(ms: ms(8, 51))])),
        MeetingThoughtLine(id: "U1", text: "", ms: ms(9, 3), enhancement: EnhancedNoteLine(
            addition: "Turn back at the old bridge to keep the walk to one hour.",
            cites: [Citation(ms: ms(9, 3)), Citation(ms: ms(9, 10))])),
    ]

    static func answers(now: Date) -> [MeetingAnswerCard] {
        [
            MeetingAnswerCard(id: uuid(11), question: "When does the gallery open?",
                              markdown: "At noon on Saturday, two hours after the walk begins.",
                              citations: [Citation(ms: ms(10, 44))], createdAt: now.addingTimeInterval(-360)),
            MeetingAnswerCard(id: uuid(12), question: "What did I miss?", markdown: """
                - The studio will print the posters **tonight**.
                - The walk turns back at the old bridge.
                - The route map is due **Thursday**.
                """, citations: [Citation(ms: ms(8, 42)), Citation(ms: ms(9, 10)), Citation(ms: ms(9, 58))],
                              createdAt: now.addingTimeInterval(-20)),
        ]
    }
}
