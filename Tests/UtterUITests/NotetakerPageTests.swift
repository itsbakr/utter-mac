import Foundation
import Testing
import UtterCore
@testable import UtterUI

/// The Notetaker page's logic (NOTETAKER.md 7.1, 2.3): meetings by local day, the lines of a row, the Groq budget
/// lines, which card replaces the hero, search results by meeting and the empty state. Meetings, people and apps
/// are made up. Dates use fixed calendars, so the results do not depend on the Mac running the tests.
@Suite struct NotetakerPageTests {
    // MARK: Fixtures

    /// A Gregorian calendar in `zone` with British English formats ("30 Nov").
    static func calendar(_ zone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone) ?? .gmt
        calendar.locale = Locale(identifier: "en_GB")
        return calendar
    }

    static let losAngeles = calendar("America/Los_Angeles")
    static let tokyo = calendar("Asia/Tokyo")

    static func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int,
                     in calendar: Calendar = losAngeles) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)) ?? .distantPast
    }

    /// Monday 30 November 2026, 3:52 PM in Los Angeles.
    static let now = date(2026, 11, 30, 15, 52)

    static let zoom = CallApp(bundleID: "us.zoom.xos", name: "Zoom")

    static func id(_ number: Int) -> MeetingID {
        UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", number)) ?? UUID()
    }

    static func row(_ number: Int, _ title: String, _ startedAt: Date, length: Double = 1_800, status: MeetingStatusChip? = nil,
                    items: Int = 0, app: CallApp? = zoom) -> MeetingListRow {
        MeetingListRow(id: id(number), title: title, app: app, startedAt: startedAt, lengthSeconds: length, status: status,
                       actionItems: items)
    }

    static func state(setup: NotetakerSetupState? = nil, meetings: [MeetingListRow] = [], live: NotetakerLiveMeeting? = nil,
                      search: NotetakerSearchState? = nil, loaded: Bool = true) -> NotetakerPageState {
        NotetakerPageState(now: now, setup: setup,
                           hero: NotetakerHeroState(shortcutKeys: ["⌃", "⌥", "M"], offerWhenCallStarts: true, live: live),
                           meetings: meetings, search: search, loaded: loaded)
    }

    static let complete = NotetakerSetupState(systemAudio: .done, microphone: .done, consentAcknowledged: true,
                                              test: NotetakerTestResult(you: .working, them: .working))

    // MARK: Meetings by day

    @Test func meetingsGroupByTheLocalDayTheyStartedOn() {
        let rows = [
            Self.row(1, "Standup", Self.date(2026, 11, 30, 0, 10)),
            // Runs past midnight and stays on the day it started
            Self.row(2, "Late call with Ben", Self.date(2026, 11, 29, 23, 50), length: 2_400),
            Self.row(3, "Design sync", Self.date(2026, 11, 27, 10, 0)),
            Self.row(4, "Planning", Self.date(2026, 11, 30, 14, 0)),
            Self.row(5, "Year review", Self.date(2025, 12, 30, 9, 0)),
        ]
        let days = NotetakerPageText.days(rows, now: Self.now, calendar: Self.losAngeles)
        #expect(days.map(\.title) == ["Today", "Yesterday", "Friday", "Tuesday"])
        #expect(days.map { $0.rows.map(\.title) } == [["Planning", "Standup"], ["Late call with Ben"], ["Design sync"],
                                                      ["Year review"]])
        #expect(days[0].subtitle == "30 Nov")
        #expect(days[2].subtitle == "27 Nov")
        // Last year's days carry the year
        #expect(days[3].subtitle.contains("2025"))
        #expect(!days[0].subtitle.contains("2026"))
        #expect(days[0].summary == "2 meetings · 1 h")
        #expect(days[1].summary == "1 meeting · 40 min")
    }

    @Test func daysFollowTheCalendarsTimeZone() {
        // 30 Nov 12:10 AM and 29 Nov 11:50 PM in Los Angeles are both the afternoon of 30 Nov in Tokyo, where it is
        // already Tuesday 1 December
        let rows = [Self.row(1, "Standup", Self.date(2026, 11, 30, 0, 10)),
                    Self.row(2, "Late call with Ben", Self.date(2026, 11, 29, 23, 50))]
        let la = NotetakerPageText.days(rows, now: Self.now, calendar: Self.losAngeles)
        #expect(la.map(\.title) == ["Today", "Yesterday"])
        let tokyo = NotetakerPageText.days(rows, now: Self.now, calendar: Self.tokyo)
        #expect(tokyo.map(\.title) == ["Yesterday"])
        #expect(tokyo.first?.subtitle == "30 Nov")
        #expect(tokyo.first?.rows.map(\.title) == ["Standup", "Late call with Ben"])
        #expect(NotetakerPageText.days([], now: Self.now).isEmpty)
    }

    // MARK: A meeting row

    @Test func lengthsReadAsMinutesAndHours() {
        #expect(NotetakerPageText.length(0) == "Under 1 min")
        #expect(NotetakerPageText.length(29) == "Under 1 min")
        #expect(NotetakerPageText.length(.nan) == "Under 1 min")
        #expect(NotetakerPageText.length(30) == "1 min")
        #expect(NotetakerPageText.length(3_120) == "52 min")
        #expect(NotetakerPageText.length(3_590) == "1 h")
        #expect(NotetakerPageText.length(4_920) == "1 h 22 min")
        #expect(NotetakerPageText.spokenLength(4_920) == "1 hour 22 minutes")
        #expect(NotetakerPageText.spokenLength(7_200) == "2 hours")
        #expect(NotetakerPageText.spokenLength(10) == "under a minute")
        #expect(NotetakerPageText.clock(5) == "0:05")
        #expect(NotetakerPageText.clock(751) == "12:31")
        #expect(NotetakerPageText.clock(3_723) == "1:02:03")
        #expect(NotetakerPageText.clock(-4) == "0:00")
        #expect(NotetakerPageText.spokenClock(751) == "12 minutes 31 seconds")
    }

    @Test func rowLinesSayStatusAndActionItems() {
        let start = Self.date(2026, 11, 30, 14, 0)
        let time = NotetakerPageText.time(start, calendar: Self.losAngeles)
        let ready = Self.row(1, "Pricing review", start, length: 3_120, status: .summaryReady, items: 4)
        #expect(NotetakerPageText.rowDetail(ready) == "Summary ready · 4 action items")
        #expect(NotetakerPageText.rowTime(ready, calendar: Self.losAngeles) == "\(time) · 52 min")
        #expect(NotetakerPageText.rowLabel(ready, calendar: Self.losAngeles)
            == "Pricing review, Zoom, \(time), 52 minutes, Summary ready, 4 action items")

        let transcribing = Self.row(2, "Hiring loop", start, status: .transcribing(minutesLeft: 12))
        #expect(NotetakerPageText.rowDetail(transcribing) == "Transcribing, 12 min left")
        #expect(NotetakerPageText.rowDetail(Self.row(3, "Sync", start, status: .transcribing(minutesLeft: nil))) == "Transcribing")
        #expect(NotetakerPageText.rowDetail(Self.row(4, "Sync", start, status: .micOnly, items: 1)) == "Mic only · 1 action item")
        #expect(NotetakerPageText.rowDetail(Self.row(5, "Sync", start)) == nil)
        #expect(NotetakerPageText.actionItems(0) == nil)

        // A meeting being recorded shows its start only, since its length grows
        let recording = Self.row(6, "Team standup", start, length: 1_320, status: .recording, app: nil)
        #expect(NotetakerPageText.rowTime(recording, calendar: Self.losAngeles) == time)
        #expect(NotetakerPageText.rowLabel(recording, calendar: Self.losAngeles) == "Team standup, \(time), Recording")
    }

    @Test func statusChipsUseTheRecordingDotAndNeverDanger() {
        #expect(NotetakerPageText.statusStyle(.recording) == .recording)
        #expect(NotetakerPageText.statusStyle(.summaryReady) == .tag(symbol: "checkmark", tone: .good))
        #expect(NotetakerPageText.statusStyle(.transcribing(minutesLeft: 3)) == .tag(symbol: "waveform", tone: .accent))
        let all: [MeetingStatusChip] = [.paused, .transcribing(minutesLeft: nil), .summarizing, .summaryReady,
                                        .transcriptPaused(resumesAt: nil), .micOnly, .interrupted, .failed]
        for status in all {
            guard case .tag(_, let tone) = NotetakerPageText.statusStyle(status) else {
                Issue.record("\(status.label) is drawn as recording")
                continue
            }
            #expect(tone != .danger, "\(status.label)")
        }
        // Problems are honey
        #expect(NotetakerPageText.statusStyle(.transcriptPaused(resumesAt: nil)) == .tag(symbol: "hourglass", tone: .warn))
        #expect(NotetakerPageText.statusStyle(.micOnly) == .tag(symbol: "mic.fill", tone: .warn))
        #expect(NotetakerPageText.statusStyle(.interrupted) == .tag(symbol: "exclamationmark.triangle.fill", tone: .warn))
        #expect(NotetakerPageText.statusStyle(.failed) == .tag(symbol: "exclamationmark.triangle.fill", tone: .warn))
    }

    // MARK: Groq budget

    @Test func budgetLinesReadInMinutesAndTokens() {
        let v3 = WhisperUsage(model: .v3, billedSecondsLastHour: 12, billedSecondsToday: 840, requestsToday: 99)
        let speech = ModelBudget(speech: v3, limits: .freePlan, now: Self.now)
        #expect(speech.usage == "<1/30 min this hour · 14/120 min today")
        #expect(speech.requestsLeft == "1 request left")
        #expect(speech.fraction == 0.99)
        let usage = ChatModelUsage(model: GroqEndpoint.meetingLargeModel, tokensToday: 21_400)
        let notes = ModelBudget(chat: usage, limits: .freePlan, now: Self.now)
        #expect(notes.usage == "\(HubFormat.compact(21_400, of: 200_000)) tokens today")
        #expect(notes.fraction == 0.107)
    }

    @Test func budgetShowsWaitUntilRetryTime() {
        let now = Self.now
        let waiting = MeetingBudgetState(lines: [], resetsAt: now.addingTimeInterval(3_600),
                                         waitingUntil: now.addingTimeInterval(480))
        #expect(NotetakerPageText.isWaiting(waiting, now: now))
        #expect(NotetakerPageText.budgetFooter(waiting, now: now).hasPrefix("A transcript is waiting for Groq's limits."))
        #expect(!NotetakerPageText.isWaiting(waiting, now: now.addingTimeInterval(600)))
        #expect(NotetakerPageText.budgetFooter(waiting, now: now.addingTimeInterval(600)).contains("Local daily counts"))
        #expect(!NotetakerPageText.isWaiting(.empty, now: now))
        #expect(NotetakerPageText.budgetFooter(.empty, now: now).contains("shared with dictation"))
    }

    // MARK: Hero or setup

    @Test func setupCardReplacesTheHeroUntilSetupIsComplete() {
        #expect(!NotetakerPageText.showsSetup(Self.state()))
        #expect(NotetakerPageText.canStartNotes(Self.state()))

        let fresh = NotetakerSetupState(systemAudio: .needsAction, microphone: .done, consentAcknowledged: false)
        #expect(NotetakerPageText.showsSetup(Self.state(setup: fresh)))
        #expect(!NotetakerPageText.canStartNotes(Self.state(setup: fresh)))

        #expect(!NotetakerPageText.showsSetup(Self.state(setup: Self.complete)))
        #expect(NotetakerPageText.canStartNotes(Self.state(setup: Self.complete)))

        // Notes being taken keep the hero and its Stop, whatever setup says
        let live = NotetakerLiveMeeting(id: Self.id(9), title: "Team standup", startedAt: Self.now, app: Self.zoom)
        #expect(!NotetakerPageText.showsSetup(Self.state(setup: fresh, live: live)))
        #expect(!NotetakerPageText.canStartNotes(Self.state(live: live)))
        #expect(NotetakerPageText.liveMessage(live, calendar: Self.losAngeles)
            == "Zoom · started \(NotetakerPageText.time(Self.now, calendar: Self.losAngeles))")

        // Nothing starts before the page has loaded
        #expect(!NotetakerPageText.canStartNotes(.loading(now: Self.now)))
    }

    @Test func setupRowsSayWhatIsNext() {
        let fresh = NotetakerSetupState(systemAudio: .needsAction, microphone: .done, consentAcknowledged: false)
        #expect(NotetakerPageText.setupProgress(fresh) == "1 of 4 done")
        #expect(NotetakerPageText.nextStep(fresh) == .systemAudio)
        #expect(NotetakerPageText.setupButton(.systemAudio, in: fresh) == "Turn on")
        #expect(NotetakerPageText.setupButton(.microphone, in: fresh) == nil)
        #expect(NotetakerPageText.setupButton(.consent, in: fresh) == nil)
        #expect(NotetakerPageText.setupButton(.test, in: fresh) == "Run test")
        #expect(!NotetakerPageText.canRunTest(fresh))

        let denied = NotetakerSetupState(systemAudio: .denied, microphone: .done, consentAcknowledged: true)
        #expect(NotetakerPageText.setupButton(.systemAudio, in: denied) == "Open System Settings")
        #expect(NotetakerPageText.deniedHelp(.systemAudio)?.contains("System Audio Recording Only") == true)
        #expect(NotetakerPageText.nextStep(denied) == .systemAudio)

        let ready = NotetakerSetupState(systemAudio: .done, microphone: .done, consentAcknowledged: true)
        #expect(NotetakerPageText.nextStep(ready) == .test)
        #expect(NotetakerPageText.canRunTest(ready))

        var testing = ready
        testing.testing = true
        testing.test = NotetakerTestResult(you: .testing, them: .working)
        #expect(testing.state(of: .test) == .checking)
        #expect(NotetakerPageText.setupButton(.test, in: testing) == nil)
        #expect(!NotetakerPageText.canRunTest(testing))

        var blocked = ready
        blocked.test = NotetakerTestResult(you: .working, them: .blocked("Turn on Yapnip under System Audio Recording Only"))
        #expect(NotetakerPageText.setupButton(.test, in: blocked) == "Test again")
        #expect(NotetakerPageText.testLine(.them, blocked.test.them)
            == "Them: blocked. Turn on Yapnip under System Audio Recording Only")
        #expect(NotetakerPageText.testLine(.me, blocked.test.you) == "You: working")
        #expect(NotetakerPageText.testLine(.me, .untested) == nil)
        #expect(NotetakerPageText.setupProgress(Self.complete) == "4 of 4 done")
        #expect(NotetakerPageText.nextStep(Self.complete) == nil)
    }

    // MARK: Search

    static func hit(_ meeting: Int, _ title: String, _ source: MeetingSearchHit.Source, ms: Int? = nil,
                    _ snippet: String) -> NotetakerSearchHit {
        NotetakerSearchHit(hit: MeetingSearchHit(meetingID: id(meeting), source: source, ms: ms, snippet: snippet, matches: [],
                                                 rank: 0),
                           title: title, startedAt: now, app: zoom)
    }

    @Test func searchHitsGroupByMeetingInRankOrder() {
        let hits = [Self.hit(1, "Pricing review", .transcript, ms: 751_000, "the annual plan ships first"),
                    Self.hit(2, "Design sync", .notes, "annual plan toggle"),
                    Self.hit(1, "Pricing review", .summary, "Annual plan launches first"),
                    Self.hit(3, "Roadmap review", .title, "Annual plan roadmap")]
        let groups = NotetakerPageText.groups(hits)
        #expect(groups.map(\.meetingID) == [Self.id(1), Self.id(2), Self.id(3)])
        #expect(groups[0].hits.map(\.hit.source) == [.transcript, .summary])
        #expect(groups.map(\.title) == ["Pricing review", "Design sync", "Roadmap review"])
        #expect(NotetakerPageText.searchSummary(NotetakerSearchState(query: "annual plan", hits: hits))
            == "4 matches in 3 meetings")
        #expect(NotetakerPageText.searchSummary(NotetakerSearchState(query: "annual", searching: true)) == "Searching")
        #expect(NotetakerPageText.searchSummary(NotetakerSearchState(query: "annual")) == "No matches")
        #expect(NotetakerPageText.groups([]).isEmpty)

        #expect(NotetakerPageText.sourceLabel(hits[0].hit) == "Transcript · 12:31")
        #expect(NotetakerPageText.sourceLabel(hits[1].hit) == "My thoughts")
        #expect(NotetakerPageText.sourceLabel(hits[2].hit) == "Summary")
        #expect(NotetakerPageText.sourceLabel(hits[3].hit) == "Title")
        #expect(NotetakerPageText.sourceLabel(Self.hit(4, "Sync", .transcript, "no time").hit) == "Transcript")
    }

    @Test func searchReplacesTheHeroAndTheList() {
        let search = NotetakerSearchState(query: "annual plan")
        #expect(NotetakerPageText.listBody(Self.state(meetings: [Self.row(1, "Sync", Self.now)], search: search)) == .search)
        #expect(NotetakerPageText.listBody(Self.state(search: search, loaded: false)) == .search)
        let when = NotetakerPageText.when(Self.date(2026, 11, 29, 18, 10), now: Self.now, calendar: Self.losAngeles)
        #expect(when.hasPrefix("Yesterday, "))
        let older = NotetakerPageText.when(Self.date(2025, 11, 27, 10, 0), now: Self.now, calendar: Self.losAngeles)
        #expect(older.contains("2025"))
    }

    // MARK: Empty state

    @Test func emptyStateShowsOnceLoadedWithNoMeetings() {
        #expect(NotetakerPageText.listBody(.loading(now: Self.now)) == .loading)
        #expect(NotetakerPageText.listBody(Self.state()) == .empty)
        #expect(NotetakerPageText.listBody(Self.state(meetings: [Self.row(1, "Sync", Self.now)])) == .meetings)
        #expect(NotetakerPageText.emptyTitle == "Your meeting notes will show up here.")
        #expect(NotetakerPageText.emptyMessage(setupComplete: true).hasPrefix("Start notes"))
        #expect(NotetakerPageText.emptyMessage(setupComplete: false).hasPrefix("Finish setup"))
    }

    // MARK: Up next

    @Test func upNextListsWhatIsLeftToday() {
        let now = Self.now
        let past = NotetakerCalendarEvent(id: "a", title: "Ended", start: now.addingTimeInterval(-3_600),
                                          end: now.addingTimeInterval(-60))
        let current = NotetakerCalendarEvent(id: "b", title: "Team standup", start: now.addingTimeInterval(-600),
                                             end: now.addingTimeInterval(1_200), attendees: ["Ana", "Ben"])
        let soon = NotetakerCalendarEvent(id: "c", title: "Design review", start: now.addingTimeInterval(480),
                                          end: now.addingTimeInterval(2_280))
        let later = NotetakerCalendarEvent(id: "d", title: "Customer call", start: now.addingTimeInterval(5_400),
                                           end: now.addingTimeInterval(7_200))
        let upcoming = NotetakerPageText.upcoming([later, past, soon, current], now: now)
        #expect(upcoming.map(\.id) == ["b", "c", "d"])
        #expect(NotetakerPageText.upcoming([later, past, soon, current], now: now, limit: 1).map(\.id) == ["b"])
        #expect(NotetakerPageText.eventTime(current, now: now) == "Now")
        #expect(NotetakerPageText.eventTime(soon, now: now) == "In 8 min")
        #expect(NotetakerPageText.eventTime(later, now: now, calendar: Self.losAngeles)
            == NotetakerPageText.time(later.start, calendar: Self.losAngeles))
        #expect(NotetakerPageText.isStartable(current, now: now))
        #expect(NotetakerPageText.isStartable(soon, now: now))
        #expect(!NotetakerPageText.isStartable(later, now: now))
        #expect(!NotetakerPageText.isStartable(past, now: now))
        #expect(NotetakerPageText.eventDetail(current) == "Ana and Ben")
        #expect(NotetakerPageText.eventDetail(later, calendar: Self.losAngeles)
            == "Until \(NotetakerPageText.time(later.end, calendar: Self.losAngeles))")
    }
}
