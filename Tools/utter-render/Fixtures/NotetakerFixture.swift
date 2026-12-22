import SwiftUI
import UtterCore
import UtterUI

/// Notetaker from the fixture: synthetic meetings (fictional photo club events),
/// call apps by their bundle IDs, Groq's budget lines and the setup states. Nothing comes from the running app or
/// a real meeting.
///
/// Hook: the page renders as "notetaker" with the other pages; `notetakerJobs` adds its proofs and
/// `notetakerSettingsData` feeds Settings > Notetaker.
extension RenderFixture {
    /// Setup done, a week of meetings, one still transcribing, and room in the Groq budget.
    func notetakerPage() async -> AnyView {
        AnyView(NotetakerPage(state: notetakerState(), search: notetakerSearchField()))
    }

    /// The Notetaker page's proofs: setup (fresh, refused, testing), empty, recording, waiting for quota, search,
    /// the minimum window with Undo; then Settings > Notetaker at the minimum window and with problems.
    func notetakerJobs(sidebar: HubSidebarData) async -> [RenderJob] {
        var transcribing = sidebar
        transcribing.meetingsTranscribing = 1
        var recording = transcribing
        recording.meetingRecording = true

        var jobs: [RenderJob] = []
        func page(_ name: String, _ state: NotetakerPageState, size: CGSize = HubLayout.defaultWindow,
                  bar: HubSidebarData = transcribing, meter: MeetingLiveMeter? = nil, query: String = "") {
            jobs.append(RenderJob(name: name, size: size, section: .notetaker, sidebar: bar,
                                  view: AnyView(NotetakerPage(state: state, search: notetakerSearchField(query), meter: meter))))
        }

        // Fresh setup: the microphone is already on from dictation, system audio is next
        var fresh = notetakerState(meetings: [])
        fresh.setup = NotetakerSetupState(systemAudio: .needsAction, microphone: .done, consentAcknowledged: false)
        fresh.speechStatus = .needsDownload
        fresh.budget = notetakerBudget(them: 0, you: 0, notes: 0)
        page("proof-notetaker-setup", fresh, bar: sidebar)

        // System audio was refused: only System Settings can change it
        var denied = fresh
        denied.setup = NotetakerSetupState(systemAudio: .denied, microphone: .done, consentAcknowledged: true)
        page("proof-notetaker-setup-denied", denied, bar: sidebar)

        // The longest setup card, at the minimum window: refused, then a test that heard only one side
        var refused = fresh
        refused.setup = NotetakerSetupState(systemAudio: .denied, microphone: .done, consentAcknowledged: false,
                                            test: NotetakerTestResult(you: .working,
                                                                      them: .blocked("Turn on \(AppIdentity.name) under System Audio Recording Only")))
        page("proof-notetaker-setup-min", refused, size: HubLayout.minimumWindow, bar: sidebar)

        // The test runs: the call's sound came through, the mic waits for a word
        var testing = fresh
        testing.setup = NotetakerSetupState(systemAudio: .done, microphone: .done, consentAcknowledged: true,
                                            test: NotetakerTestResult(you: .testing, them: .working), testing: true)
        page("proof-notetaker-setup-testing", testing, bar: sidebar,
             meter: MeetingLiveMeter(levels: TrackLevels(me: 0.62, them: 0.18), elapsed: 2))

        // Setup done, nothing recorded yet, a calendar to connect
        var empty = notetakerState(meetings: [])
        empty.budget = notetakerBudget(them: 0, you: 0, notes: 0)
        empty.calendar = .notConnected
        page("proof-notetaker-empty", empty, bar: sidebar)

        // Notes being taken in a call that is on the calendar
        let live = notetakerMeetingID(9)
        let startedAt = notetakerTime(day: 0, hour: 15, minute: 30)
        var taking = notetakerState()
        taking.hero.live = NotetakerLiveMeeting(id: live, title: "Volunteer check-in", startedAt: startedAt, app: Self.zoomApp)
        taking.meetings.insert(MeetingListRow(id: live, title: "Volunteer check-in", app: Self.zoomApp, startedAt: startedAt,
                                              lengthSeconds: 1_320, status: .recording), at: 0)
        taking.budget = notetakerBudget(them: 1_240, you: 610, notes: 21_400)
        taking.calendar = .events([
            NotetakerCalendarEvent(id: "standup", title: "Volunteer check-in", start: startedAt,
                                   end: notetakerTime(day: 0, hour: 16, minute: 15), attendees: ["Studio", "Gallery", "Library"]),
            NotetakerCalendarEvent(id: "design", title: "Poster review", start: notetakerTime(day: 0, hour: 16, minute: 30),
                                   end: notetakerTime(day: 0, hour: 17, minute: 0), attendees: ["Studio", "Library"]),
            NotetakerCalendarEvent(id: "customer", title: "Gallery tour", start: notetakerTime(day: 0, hour: 17, minute: 30),
                                   end: notetakerTime(day: 0, hour: 18, minute: 0)),
        ])
        page("proof-notetaker-recording", taking, bar: recording,
             meter: MeetingLiveMeter(levels: TrackLevels(me: 0.34, them: 0.82), elapsed: 1_334))

        // A transcript waits for Groq's hourly limit
        let resumes = now.addingTimeInterval(13 * 60)
        var quota = notetakerState()
        if let index = quota.meetings.firstIndex(where: { $0.id == notetakerMeetingID(2) }) {
            quota.meetings[index].status = .transcriptPaused(resumesAt: resumes)
        }
        quota.speechStatus = nil
        quota.budget = notetakerBudget(them: 1_740, you: 1_320, notes: 41_800, waitingUntil: resumes)
        page("proof-notetaker-quota", quota)

        // Toolbar search across titles, notes, summaries and transcripts
        var searching = notetakerState()
        searching.search = notetakerSearchResults("photo walk")
        page("proof-notetaker-search", searching, query: "photo walk")

        // The minimum window, just after a delete
        var small = notetakerState()
        let deleted = small.meetings.first { $0.id == notetakerMeetingID(7) }
        small.meetings.removeAll { $0.id == notetakerMeetingID(7) }
        small.deletedMeeting = deleted
        page("proof-notetaker-min", small, size: HubLayout.minimumWindow)

        // Settings > Notetaker at the minimum window, and with system audio refused and a failed test
        jobs.append(RenderJob(name: "proof-settings-notetaker-min", size: HubLayout.minimumWindow, section: .settings,
                              sidebar: sidebar, view: await settingsPage(.notetaker)))
        var problems = await settingsData()
        problems.notetaker.systemAudio = .needed
        problems.notetaker.setup = NotetakerSetupState(
            systemAudio: .denied, microphone: .done, consentAcknowledged: true,
            test: NotetakerTestResult(you: .working, them: .blocked("No sound came through")))
        problems.notetaker.neverOfferApps = []
        problems.notetaker.budget = notetakerBudget(them: 1_740, you: 1_320, notes: 41_800, waitingUntil: resumes)
        problems.notetaker.speechStatus = .needsDownload
        problems.notetaker.deleteMessage = "Meetings deleted"
        problems.notetaker.meetingCount = 0
        problems.notetaker.audioBytes = 0
        // The narrowest window, tall enough for the whole pane, which scrolls in the app
        jobs.append(RenderJob(name: "proof-settings-notetaker-problems",
                              size: CGSize(width: HubLayout.minimumWindow.width, height: 1_040), section: .settings,
                              sidebar: sidebar, view: await settingsPage(.notetaker, data: problems)))
        return jobs
    }

    /// What Settings > Notetaker shows besides the stored settings. `microphones` is the fixture's device list.
    func notetakerSettingsData(microphones: InputDeviceStatus) -> NotetakerSettingsData {
        NotetakerSettingsData(
            setup: NotetakerSetupState(systemAudio: .done, microphone: .done, consentAcknowledged: true,
                                       test: NotetakerTestResult(you: .working, them: .working)),
            systemAudio: .allowed,
            microphone: MicrophoneChoices(status: microphones, selectedUID: nil),
            neverOfferApps: [DenylistApp(bundleID: "com.hnc.Discord", name: "Discord", isInstalled: true, isBuiltIn: false)],
            budget: notetakerBudget(them: 840, you: 540, notes: 21_400),
            meetingCount: notetakerMeetings().count,
            audioBytes: 412_000_000, speechStatus: .installed)
    }

    // MARK: Fixture values

    private static let zoomApp = CallApp(bundleID: "us.zoom.xos", name: "Zoom")
    private static let meetApp = CallApp(bundleID: "com.google.Chrome", name: "Google Meet")
    private static let faceTimeApp = CallApp(bundleID: "com.apple.FaceTime", name: "FaceTime")
    private static let slackApp = CallApp(bundleID: "com.tinyspeck.slackmacgap", name: "Slack")

    private func notetakerSearchField(_ text: String = "") -> HubPageSearch {
        HubPageSearch(text: .constant(text), prompt: "Search meetings")
    }

    private func notetakerState(meetings: [MeetingListRow]? = nil) -> NotetakerPageState {
        NotetakerPageState(now: now, hero: NotetakerHeroState(shortcutKeys: ["⌃", "⌥", "M"], offerWhenCallStarts: true),
                           meetings: meetings ?? notetakerMeetings(),
                           budget: notetakerBudget(them: 840, you: 540, notes: 21_400), speechStatus: .installed)
    }

    /// A stable ID per fixture meeting.
    private func notetakerMeetingID(_ number: Int) -> MeetingID {
        UUID(uuidString: String(format: "6E07E7A0-0000-4000-8000-%012d", number)) ?? UUID()
    }

    /// Local time on the fixture's day `day` days from today.
    private func notetakerTime(day: Int, hour: Int, minute: Int) -> Date {
        let date = calendar.date(byAdding: .day, value: day, to: now) ?? now
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: date) ?? date
    }

    /// A week of calls, newest first: Monday 30 November back to Tuesday 24 November.
    private func notetakerMeetings() -> [MeetingListRow] {
        [
            MeetingListRow(id: notetakerMeetingID(1), title: "Photo show planning", app: Self.faceTimeApp,
                           startedAt: notetakerTime(day: 0, hour: 14, minute: 0), lengthSeconds: 860,
                           status: .summaryReady, actionItems: 4),
            MeetingListRow(id: notetakerMeetingID(2), title: "Print workshop", app: Self.meetApp,
                           startedAt: notetakerTime(day: 0, hour: 11, minute: 30), lengthSeconds: 1_800,
                           status: .transcribing(minutesLeft: 12)),
            MeetingListRow(id: notetakerMeetingID(3), title: "Camera club check-in", app: Self.faceTimeApp,
                           startedAt: notetakerTime(day: -1, hour: 18, minute: 10), lengthSeconds: 1_080,
                           status: .summaryReady, actionItems: 2),
            MeetingListRow(id: notetakerMeetingID(5), title: "Ideas for the photo walk",
                           startedAt: notetakerTime(day: -3, hour: 16, minute: 15), lengthSeconds: 720,
                           status: .summaryReady, actionItems: 1),
            MeetingListRow(id: notetakerMeetingID(4), title: "Exhibit poster review", app: Self.slackApp,
                           startedAt: notetakerTime(day: -3, hour: 10, minute: 0), lengthSeconds: 2_460,
                           status: .summaryReady, actionItems: 3),
            MeetingListRow(id: notetakerMeetingID(6), title: "Volunteer schedule", app: Self.zoomApp,
                           startedAt: notetakerTime(day: -4, hour: 9, minute: 30), lengthSeconds: 3_840,
                           status: .micOnly, actionItems: 6),
            MeetingListRow(id: notetakerMeetingID(7), title: "Library lighting test", app: Self.meetApp,
                           startedAt: notetakerTime(day: -5, hour: 15, minute: 0), lengthSeconds: 1_560,
                           status: .interrupted),
            MeetingListRow(id: notetakerMeetingID(8), title: "Winter exhibits", app: Self.zoomApp,
                           startedAt: notetakerTime(day: -6, hour: 13, minute: 0), lengthSeconds: 4_920,
                           status: .summaryReady, actionItems: 5),
        ]
    }

    /// Billed speech seconds in the rolling hour against the 7,200 s hourly limit, notes tokens against the day.
    private func notetakerBudget(them: Int, you: Int, notes: Int, waitingUntil: Date? = nil) -> MeetingBudgetState {
        MeetingAppBudget.state(
            v3: WhisperUsage(model: .v3, billedSecondsLastHour: Double(them), billedSecondsToday: Double(them),
                             requestsToday: them / 30),
            turbo: WhisperUsage(model: .turbo, billedSecondsLastHour: Double(you), billedSecondsToday: Double(you),
                                requestsToday: you / 30),
            notes: [ChatModelUsage(model: GroqEndpoint.meetingSmallModel, requestsToday: notes / 4_000, tokensToday: notes / 4),
                    ChatModelUsage(model: GroqEndpoint.meetingLargeModel, requestsToday: notes / 2_000, tokensToday: notes)],
            limits: .freePlan, waitingUntil: waitingUntil, now: now)
    }

    /// Matches for `query` across the fixture meetings, best first, with the matched words marked.
    private func notetakerSearchResults(_ query: String) -> NotetakerSearchState {
        let meetings = notetakerMeetings()
        func hit(_ number: Int, _ source: MeetingSearchHit.Source, ms: Int? = nil, _ snippet: String, rank: Double) -> NotetakerSearchHit? {
            guard let meeting = meetings.first(where: { $0.id == notetakerMeetingID(number) }) else { return nil }
            var matches: [Range<String.Index>] = []
            var start = snippet.startIndex
            while let found = snippet.range(of: query, options: [.caseInsensitive], range: start..<snippet.endIndex) {
                matches.append(found)
                start = found.upperBound
            }
            return NotetakerSearchHit(hit: MeetingSearchHit(meetingID: meeting.id, source: source, ms: ms, snippet: snippet,
                                                            matches: matches, rank: rank),
                                      title: meeting.title, startedAt: meeting.startedAt, app: meeting.app)
        }
        let hits = [
            hit(1, .transcript, ms: 644_000, "Let's start the photo walk at ten and open the gallery at noon.", rank: -9.1),
            hit(4, .notes, "Add the photo walk to the poster before it goes to print.", rank: -7.4),
            hit(1, .summary, "The photo walk starts at the library at ten.", rank: -6.7),
            hit(8, .transcript, ms: 2_467_000, "Could we add a second photo walk for winter landscapes?", rank: -5.2),
        ]
        return NotetakerSearchState(query: query, hits: hits.compactMap { $0 })
    }
}
