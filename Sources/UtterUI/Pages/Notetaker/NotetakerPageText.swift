import Foundation
import UtterCore

/// The Notetaker page's words and groupings as pure functions of its state (NOTETAKER.md 7.1, 2.3): which card
/// shows, meetings by local day, the lines of a row, the setup steps, the Groq budget lines and search results
/// by meeting. The views and the tests read the same text. Dates are local to `calendar`.
enum NotetakerPageText {
    static let title = "Meeting notes"
    static let subtitle = "Notes from your calls, saved on this Mac."

    // MARK: What shows

    /// What the page shows below the hero, or instead of it while searching.
    enum ListBody: Equatable {
        case loading
        /// Search results across meetings replace the hero and the list.
        case search
        case empty
        case meetings
    }

    static func listBody(_ state: NotetakerPageState) -> ListBody {
        if state.search != nil { return .search }
        if !state.loaded { return .loading }
        return state.meetings.isEmpty ? .empty : .meetings
    }

    /// The setup card takes the hero's place until both sides were heard once. Notes being taken always show in
    /// the hero, so Stop stays in reach.
    static func showsSetup(_ state: NotetakerPageState) -> Bool {
        guard state.hero.live == nil, let setup = state.setup else { return false }
        return !setup.isComplete
    }

    /// Start notes works once the page has loaded and setup is complete.
    static func canStartNotes(_ state: NotetakerPageState) -> Bool {
        state.loaded && state.hero.live == nil && !showsSetup(state)
    }

    static let emptyTitle = "Your meeting notes will show up here."

    static func emptyMessage(setupComplete: Bool) -> String {
        setupComplete
            ? "Start notes in any call, or let \(AppIdentity.name) offer when a call starts."
            : "Finish setup above, then start notes in any call."
    }

    // MARK: Meetings by day

    /// One local day of meetings: "Today" with "30 Nov", and "2 meetings · 1 h 22 min".
    struct Day: Equatable, Identifiable {
        var day: LocalDay
        var title: String
        var subtitle: String
        var summary: String
        /// Newest first.
        var rows: [MeetingListRow]

        var id: LocalDay { day }
    }

    /// Meetings grouped by the local day they started on in `calendar`, latest day first, newest first within a
    /// day. A meeting that runs past midnight stays on the day it started.
    static func days(_ rows: [MeetingListRow], now: Date, calendar: Calendar = .current) -> [Day] {
        let today = LocalDay(now, calendar: calendar)
        var byDay: [LocalDay: [MeetingListRow]] = [:]
        for row in rows { byDay[LocalDay(row.startedAt, calendar: calendar), default: []].append(row) }
        return byDay.keys.sorted(by: >).map { day in
            let items = (byDay[day] ?? []).sorted { $0.startedAt > $1.startedAt }
            return Day(day: day, title: dayTitle(day, today: today, calendar: calendar),
                       subtitle: daySubtitle(day, today: today, calendar: calendar), summary: daySummary(items), rows: items)
        }
    }

    /// "Today", "Yesterday", then the weekday ("Friday").
    static func dayTitle(_ day: LocalDay, today: LocalDay, calendar: Calendar = .current) -> String {
        switch day.days(to: today) {
        case 0: return "Today"
        case 1: return "Yesterday"
        default: return day.start(in: calendar).formatted(dateStyle(calendar).weekday(.wide))
        }
    }

    /// "30 Nov" in the locale's order, with the year when it is not this year's.
    static func daySubtitle(_ day: LocalDay, today: LocalDay, calendar: Calendar = .current) -> String {
        let style = dateStyle(calendar).day().month(.abbreviated)
        return day.start(in: calendar).formatted(day.year == today.year ? style : style.year())
    }

    /// "2 meetings · 1 h 22 min".
    static func daySummary(_ rows: [MeetingListRow]) -> String {
        let seconds = rows.reduce(0) { $0 + max(0, $1.lengthSeconds) }
        return "\(HubFormat.count(rows.count, "meeting", "meetings")) · \(length(seconds))"
    }

    // MARK: A meeting row

    /// "Under 1 min", "52 min", "1 h", "1 h 22 min": recorded time, pauses excluded.
    static func length(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 30 else { return "Under 1 min" }
        let minutes = Int((seconds / 60).rounded())
        guard minutes >= 60 else { return "\(minutes) min" }
        let rest = minutes % 60
        return rest == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(rest) min"
    }

    /// The length for VoiceOver: "52 minutes", "1 hour 22 minutes".
    static func spokenLength(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 30 else { return "under a minute" }
        let minutes = Int((seconds / 60).rounded())
        let hours = minutes / 60
        let rest = minutes % 60
        let parts = [hours > 0 ? HubFormat.count(hours, "hour", "hours") : nil,
                     rest > 0 ? HubFormat.count(rest, "minute", "minutes") : nil]
        return parts.compactMap { $0 }.joined(separator: " ")
    }

    /// "2:00 PM" in the locale's style, in `calendar`'s time zone.
    static func time(_ date: Date, calendar: Calendar = .current) -> String {
        date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: calendar.locale ?? .autoupdatingCurrent,
                                        calendar: calendar, timeZone: calendar.timeZone))
    }

    /// The first line's trailing text: "2:00 PM · 52 min". A meeting still being recorded shows its start only,
    /// since its length grows.
    static func rowTime(_ row: MeetingListRow, calendar: Calendar = .current) -> String {
        if row.status == .recording || row.status == .paused { return time(row.startedAt, calendar: calendar) }
        return "\(time(row.startedAt, calendar: calendar)) · \(length(row.lengthSeconds))"
    }

    /// "1 action item", "4 action items"; nil for none.
    static func actionItems(_ count: Int) -> String? {
        count > 0 ? HubFormat.count(count, "action item", "action items") : nil
    }

    /// The second line as text: "Summary ready · 4 action items". Nil when there is nothing to say.
    static func rowDetail(_ row: MeetingListRow) -> String? {
        let parts = [row.status?.label, actionItems(row.actionItems)].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The row for VoiceOver: "Pricing review, Zoom, 2:00 PM, 52 minutes, Summary ready, 4 action items".
    static func rowLabel(_ row: MeetingListRow, calendar: Calendar = .current) -> String {
        var parts = [row.title]
        if let app = row.app { parts.append(app.name) }
        parts.append(time(row.startedAt, calendar: calendar))
        if row.status != .recording && row.status != .paused { parts.append(spokenLength(row.lengthSeconds)) }
        if let status = row.status { parts.append(status.label) }
        if let items = actionItems(row.actionItems) { parts.append(items) }
        return parts.joined(separator: ", ")
    }

    /// How a status chip is drawn in a row: Recording with the system red dot, the rest as a tag with a symbol
    /// and a tone. Problems are honey, never red: red is the recording dot.
    enum StatusStyle: Equatable {
        case recording
        case tag(symbol: String, tone: ChipTone)
    }

    static func statusStyle(_ status: MeetingStatusChip) -> StatusStyle {
        switch status {
        case .recording: .recording
        case .paused: .tag(symbol: "pause.fill", tone: .neutral)
        case .transcribing: .tag(symbol: "waveform", tone: .accent)
        case .summarizing: .tag(symbol: "sparkles", tone: .accent)
        case .summaryReady: .tag(symbol: "checkmark", tone: .good)
        case .transcriptPaused: .tag(symbol: "hourglass", tone: .warn)
        case .micOnly: .tag(symbol: "mic.fill", tone: .warn)
        case .interrupted, .failed: .tag(symbol: "exclamationmark.triangle.fill", tone: .warn)
        }
    }

    // MARK: Hero

    static let heroHeadline = "Take notes in any call"
    static let heroMessage = "Transcribe both sides of the call. Groq uses the text to write your summary."

    /// "Zoom · started 2:00 PM", or "Started 2:00 PM" for notes started without a call app.
    static func liveMessage(_ live: NotetakerLiveMeeting, calendar: Calendar = .current) -> String {
        let started = time(live.startedAt, calendar: calendar)
        return live.app.map { "\($0.name) · started \(started)" } ?? "Started \(started)"
    }

    /// "0:05", "12:31", "1:02:03".
    static func clock(_ seconds: Double) -> String {
        let whole = seconds.isFinite ? max(0, Int(seconds)) : 0
        let hours = whole / 3600
        let minutes = (whole % 3600) / 60
        let rest = whole % 60
        let mm = hours > 0 && minutes < 10 ? "0\(minutes)" : "\(minutes)"
        let ss = rest < 10 ? "0\(rest)" : "\(rest)"
        return hours > 0 ? "\(hours):\(mm):\(ss)" : "\(mm):\(ss)"
    }

    /// "12 minutes 31 seconds", for VoiceOver.
    static func spokenClock(_ seconds: Double) -> String {
        let whole = seconds.isFinite ? max(0, Int(seconds)) : 0
        let parts = [whole >= 3600 ? HubFormat.count(whole / 3600, "hour", "hours") : nil,
                     whole >= 60 ? HubFormat.count((whole % 3600) / 60, "minute", "minutes") : nil,
                     HubFormat.count(whole % 60, "second", "seconds")]
        return parts.compactMap { $0 }.joined(separator: " ")
    }

    // MARK: Setup

    static let setupTitle = "Complete setup to start notes"
    static let consentCheckbox = "I'll tell people when I take notes"
    static let consentLaw = "Recording laws differ by place. In many places everyone on the call has to agree."
    static let setupFooter = "When Apple Speech is off, unavailable or fails, meeting audio goes to Groq. "
        + "Groq uses text for notes and summaries. You can enable Zero Data Retention in the Groq console."

    static func stepTitle(_ step: NotetakerSetupStep) -> String {
        switch step {
        case .systemAudio: "System audio"
        case .microphone: "Microphone"
        case .consent: "Consent"
        case .test: "Test both sides"
        }
    }

    static func stepDetail(_ step: NotetakerSetupStep) -> String {
        switch step {
        case .systemAudio: "Capture what others say"
        case .microphone: "Capture what you say"
        case .consent: consentCheckbox
        case .test: "Plays a short sound and listens for your voice"
        }
    }

    /// What to do after a refusal, which only System Settings can change.
    static func deniedHelp(_ step: NotetakerSetupStep) -> String? {
        switch step {
        case .systemAudio:
            "In System Settings, open Privacy & Security > Screen & System Audio Recording, and under System Audio "
                + "Recording Only, turn on \(AppIdentity.name). The setting may mention your screen; \(AppIdentity.name) records only sound."
        case .microphone: "In System Settings, open Privacy & Security > Microphone and turn on \(AppIdentity.name)."
        case .consent, .test: nil
        }
    }

    /// "2 of 4 done".
    static func setupProgress(_ setup: NotetakerSetupState) -> String {
        let done = NotetakerSetupStep.allCases.filter { setup.state(of: $0) == .done }.count
        return "\(done) of \(NotetakerSetupStep.allCases.count) done"
    }

    /// The first step still to do; its button is the prominent one.
    static func nextStep(_ setup: NotetakerSetupState) -> NotetakerSetupStep? {
        NotetakerSetupStep.allCases.first { setup.state(of: $0) != .done }
    }

    /// The test needs both permissions, and runs once at a time.
    static func canRunTest(_ setup: NotetakerSetupState) -> Bool {
        setup.systemAudio == .done && setup.microphone == .done && !setup.testing
    }

    /// The row's button, nil when the row shows its state instead (done, checking, or the consent checkbox).
    static func setupButton(_ step: NotetakerSetupStep, in setup: NotetakerSetupState) -> String? {
        switch (step, setup.state(of: step)) {
        case (_, .done), (_, .checking), (.consent, _): nil
        case (.systemAudio, .denied), (.microphone, .denied): "Open System Settings"
        case (.test, _):
            setup.test.you == .untested && setup.test.them == .untested ? "Run test" : "Test again"
        default: "Turn on"
        }
    }

    /// One side's test result: "Them: working", "You: blocked. No voice came through". Nil before a test.
    static func testLine(_ track: Track, _ side: NotetakerTestResult.Side) -> String? {
        let name = track.label
        switch side {
        case .untested: return nil
        case .testing: return track == .me ? "\(name): say hi" : "\(name): listening for the test sound"
        case .working: return "\(name): working"
        case .blocked(let reason): return "\(name): blocked. \(reason)"
        }
    }

    // MARK: Groq budget

    static func speechLink(_ status: MeetingSpeechStatus?) -> String {
        switch status {
        case nil: "Groq transcription"
        case .checking: "Checking Apple Speech…"
        case .installed: "Apple Speech with Groq fallback"
        case .unsupported: "Apple Speech unavailable · Using Groq"
        case .needsDownload: "Using Groq · Set up Apple Speech"
        case .downloading: "Using Groq · Downloading Apple Speech"
        case .downloadFailed: "Using Groq · Retry speech setup"
        }
    }

    /// A meeting's transcript waits for Groq's limits: the whole card turns honey, with Waiting, until then.
    static func isWaiting(_ budget: MeetingBudgetState, now: Date) -> Bool {
        budget.waitingUntil.map { $0 > now } ?? false
    }

    static func budgetFooter(_ budget: MeetingBudgetState, now: Date) -> String {
        if isWaiting(budget, now: now), let until = budget.waitingUntil {
            return "A transcript is waiting for Groq's limits. \(AppIdentity.name) retries at \(HubFormat.time(until))."
        }
        if let resets = budget.resetsAt {
            return "Whisper is shared with dictation. Local daily counts reset at \(HubFormat.time(resets))."
        }
        return "Whisper is shared with dictation. Audio counts the past hour and today."
    }

    // MARK: Search

    /// One meeting's matches, in the order the search ranked them.
    struct HitGroup: Equatable, Identifiable {
        var meetingID: MeetingID
        var title: String
        var startedAt: Date
        var app: CallApp?
        var hits: [NotetakerSearchHit]

        var id: MeetingID { meetingID }
    }

    /// Hits grouped by meeting: meetings in the order of their best hit, hits in the order given (best first).
    static func groups(_ hits: [NotetakerSearchHit]) -> [HitGroup] {
        var order: [MeetingID] = []
        var byMeeting: [MeetingID: HitGroup] = [:]
        for hit in hits {
            let id = hit.hit.meetingID
            if byMeeting[id] == nil {
                order.append(id)
                byMeeting[id] = HitGroup(meetingID: id, title: hit.title, startedAt: hit.startedAt, app: hit.app, hits: [])
            }
            byMeeting[id]?.hits.append(hit)
        }
        return order.compactMap { byMeeting[$0] }
    }

    /// Where the words were found: "Title", "My thoughts", "Summary", "Transcript · 12:31".
    static func sourceLabel(_ hit: MeetingSearchHit) -> String {
        switch hit.source {
        case .title: "Title"
        case .notes: "My thoughts"
        case .summary: "Summary"
        case .transcript: hit.ms.map { "Transcript · \(clock(Double($0) / 1000))" } ?? "Transcript"
        }
    }

    static func sourceSymbol(_ source: MeetingSearchHit.Source) -> String {
        switch source {
        case .title: "textformat"
        case .notes: "square.and.pencil"
        case .summary: "sparkles"
        case .transcript: "text.alignleft"
        }
    }

    /// "5 matches in 2 meetings", or "Searching" before the first results.
    static func searchSummary(_ search: NotetakerSearchState) -> String {
        if search.hits.isEmpty { return search.searching ? "Searching" : "No matches" }
        let meetings = groups(search.hits).count
        return "\(HubFormat.count(search.hits.count, "match", "matches")) in \(HubFormat.count(meetings, "meeting", "meetings"))"
    }

    static func noMatchesTitle(_ query: String) -> String { "No meetings match \u{201C}\(query)\u{201D}" }
    static let noMatchesDetail = "Search looks at titles, My thoughts, summaries and transcripts."

    /// "Today, 2:00 PM", "Yesterday, 6:10 PM", "Fri 27 Nov, 10:00 AM", with the year when it is not this year's.
    static func when(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let day = LocalDay(date, calendar: calendar)
        let today = LocalDay(now, calendar: calendar)
        let dayText: String
        switch day.days(to: today) {
        case 0: dayText = "Today"
        case 1: dayText = "Yesterday"
        default:
            let style = dateStyle(calendar).weekday(.abbreviated).day().month(.abbreviated)
            dayText = date.formatted(day.year == today.year ? style : style.year())
        }
        return "\(dayText), \(time(date, calendar: calendar))"
    }

    // MARK: Calendar

    /// Events still to come or under way, soonest first, at most `limit`.
    static func upcoming(_ events: [NotetakerCalendarEvent], now: Date, limit: Int = 3) -> [NotetakerCalendarEvent] {
        Array(events.filter { $0.end > now }.sorted { $0.start < $1.start }.prefix(limit))
    }

    /// "Now", "In 8 min", or the start time.
    static func eventTime(_ event: NotetakerCalendarEvent, now: Date, calendar: Calendar = .current) -> String {
        if event.start <= now { return "Now" }
        let minutes = Int((event.start.timeIntervalSince(now) / 60).rounded(.up))
        return minutes <= 60 ? "In \(minutes) min" : time(event.start, calendar: calendar)
    }

    /// Start notes sits on the event under way or starting within 10 minutes.
    static func isStartable(_ event: NotetakerCalendarEvent, now: Date) -> Bool {
        event.start.timeIntervalSince(now) <= 600 && event.end > now
    }

    /// "Ana and Ben", "Ana, Ben and 2 more", or the end time when nobody else was invited.
    static func eventDetail(_ event: NotetakerCalendarEvent, calendar: Calendar = .current) -> String {
        event.attendees.isEmpty ? "Until \(time(event.end, calendar: calendar))" : StyleCatalog.list(event.attendees)
    }

    // MARK: Formatting

    /// A date style with no preset fields, in `calendar`'s locale, calendar and time zone.
    private static func dateStyle(_ calendar: Calendar) -> Date.FormatStyle {
        Date.FormatStyle(locale: calendar.locale ?? .autoupdatingCurrent, calendar: calendar, timeZone: calendar.timeZone)
    }
}
