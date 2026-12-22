import Foundation
import Testing
import UtterCore
@testable import UtterUI

/// The meeting window's decisions (SPEC 14.16): the banner it shows, the tab it opens on, citation chips, answer
/// card states, the transcript rows with follow mode and jumps, the Ask line, the summary as Markdown, and what the
/// meeting pill reads aloud.
@Suite struct MeetingWindowTests {
    private let now = Date(timeIntervalSince1970: 1_796_000_000)
    private let meeting = MeetingID(uuidString: "11111111-2222-4333-8444-555555555555") ?? MeetingID()

    // MARK: Banners

    @Test func theShownBannerIsTheFirstOfTheList() {
        #expect(MeetingWindowText.shownBanner([.speakers, .systemAudioSilent]) == .speakers)
        #expect(MeetingWindowText.shownBanner([.consent(message: "Hi"), .offline]) == .consent(message: "Hi"))
        #expect(MeetingWindowText.shownBanner([]) == nil)
    }

    @Test func bannersAreOrderedMostUrgentFirst() {
        let resumes = now.addingTimeInterval(600)
        let shuffled: [MeetingBanner] = [
            .speakers, .onDeviceQuality, .recovered, .micOnly, .capWarning(minutesLeft: 5), .offline,
            .quotaPaused(daily: false, resumesAt: resumes), .groqKeyProblem, .consent(message: "Hi"), .systemAudioSilent,
        ]
        #expect(MeetingWindowText.ordered(shuffled) == [
            .systemAudioSilent, .consent(message: "Hi"), .groqKeyProblem, .quotaPaused(daily: false, resumesAt: resumes),
            .offline, .capWarning(minutesLeft: 5), .micOnly, .recovered, .onDeviceQuality, .speakers,
        ])
        // One of each kind, the first given winning; the window then shows the most urgent.
        let ordered = MeetingWindowText.ordered([.capWarning(minutesLeft: 9), .speakers, .capWarning(minutesLeft: 1)])
        #expect(ordered == [.capWarning(minutesLeft: 9), .speakers])
        #expect(MeetingWindowText.shownBanner(MeetingWindowText.ordered([.speakers, .micOnly])) == .micOnly)
    }

    @Test func bannerCopyNamesTheProblemAndTheWayOut() {
        let consent = MeetingWindowText.bannerCopy(.consent(message: "  I'm taking notes with Yapnip.  "))
        #expect(consent.title == "Let everyone know you're taking notes.")
        #expect(consent.detail == "\u{201C}I'm taking notes with Yapnip.\u{201D}")
        #expect(consent.choices.map(\.action) == [.copyMessage, .gotIt])
        #expect(!consent.dismissable && consent.tone == .peach)
        #expect(MeetingWindowText.bannerCopy(.consent(message: " ")).detail == nil)

        let silent = MeetingWindowText.bannerCopy(.systemAudioSilent)
        #expect(silent.title == "Yapnip can't hear the call")
        #expect(silent.choices.map(\.title) == ["Fix"] && silent.dismissable && silent.tone == .warn)

        let at = now.addingTimeInterval(840)
        let hourly = MeetingWindowText.bannerCopy(.quotaPaused(daily: false, resumesAt: at))
        #expect(hourly.title == "Transcript paused: Groq's hourly speech limit")
        #expect(hourly.detail == "Recording continues, and the rest will be transcribed by about \(HubFormat.time(at)).")
        #expect(hourly.choices.isEmpty && !hourly.dismissable)
        let daily = MeetingWindowText.bannerCopy(.quotaPaused(daily: true, resumesAt: at))
        #expect(daily.title == "Transcript paused: Groq's daily speech limit")
        #expect(daily.detail == "Recording continues, and the transcript resumes when the limit resets at \(HubFormat.time(at)).")
        #expect(MeetingWindowText.bannerCopy(.quotaPaused(daily: true, resumesAt: nil)).detail
            == "Recording continues, and the transcript catches up once the limit allows.")

        #expect(MeetingWindowText.bannerCopy(.capWarning(minutesLeft: 5)).title == "Notes stop in 5 min.")
        #expect(MeetingWindowText.bannerCopy(.capWarning(minutesLeft: 0)).title == "Notes stop in less than a minute.")
        #expect(MeetingWindowText.bannerCopy(.capWarning(minutesLeft: 5)).choices.map(\.action) == [.keepGoing])
        #expect(MeetingWindowText.bannerCopy(.offline).choices.map(\.action) == [.retryNow])
        #expect(!MeetingWindowText.bannerCopy(.offline).dismissable)
        #expect(MeetingWindowText.bannerCopy(.groqKeyProblem).choices.map(\.action) == [.openSettings])
        #expect(MeetingWindowText.bannerCopy(.micOnly).choices.map(\.title) == ["Turn on"])
        #expect(MeetingWindowText.bannerCopy(.onDeviceQuality).choices.map(\.action) == [.improveTranscript])
        #expect(MeetingWindowText.bannerCopy(.speakers).choices.isEmpty)
        #expect(MeetingWindowText.bannerCopy(.recovered).tone == .good)
    }

    @Test func liveStorageAndMicrophoneProblemsShowAheadOfConsent() {
        let input = MeetingAppBannerInput(live: true, consentMessage: "Taking notes", storage: .writeFailing(lostMs: 10_000),
                                          microphone: .notAllowed, dropouts: 1)
        let banners = MeetingAppWindow.banners(input, now: now)
        #expect(banners == [.captureStorage(.writeFailing(lostMs: 10_000)), .captureMicrophone(.notAllowed),
                            .consent(message: "Taking notes"), .captureDropouts(count: 1)])
        #expect(MeetingWindowText.bannerCopy(banners[0]).detail?.contains("10 seconds") == true)
        #expect(MeetingWindowText.bannerCopy(banners[1]).choices.map(\.action) == [.fixMicrophone])
    }

    // MARK: Tabs and header

    @Test func tabsDefaultToMyThoughtsWhileRecordingAndTheSummaryOnceStopped() {
        #expect(MeetingWindowText.defaultTab(.recording(paused: false, micMuted: false)) == .thoughts)
        #expect(MeetingWindowText.defaultTab(.recording(paused: true, micMuted: true)) == .thoughts)
        #expect(MeetingWindowText.defaultTab(.stopped) == .summary)
        let state = MeetingWindowState(
            id: meeting, now: now,
            header: MeetingHeaderState(title: "Launch plan", startedAt: now, phase: .stopped),
            tab: MeetingWindowText.defaultTab(.stopped), footer: MeetingFooterState(audioRetention: .days7))
        #expect(state.tab == .summary)
    }

    @Test func timersUseClockDigits() {
        #expect(MeetingWindowText.timer(seconds: 48) == "0:48")
        #expect(MeetingWindowText.timer(seconds: 751.9) == "12:31")
        #expect(MeetingWindowText.timer(seconds: 3_725) == "1:02:05")
        #expect(MeetingWindowText.timer(seconds: -3) == "0:00")
        #expect(MeetingWindowText.timer(seconds: .nan) == "0:00")
    }

    @Test func transcriptLagIsShownOnlyWhileBehind() {
        #expect(MeetingWindowText.behind(seconds: nil) == nil)
        #expect(MeetingWindowText.behind(seconds: 0) == nil)
        #expect(MeetingWindowText.behind(seconds: 20) == "Transcript 20 s behind")
        #expect(MeetingWindowText.behind(seconds: 89) == "Transcript 89 s behind")
        #expect(MeetingWindowText.behind(seconds: 160) == "Transcript 3 min behind")
        #expect(MeetingWindowText.behind(seconds: 160, short: true) == "3 min behind")
    }

    @Test func liveStatusAndMetersReadTheRecording() {
        #expect(MeetingWindowText.liveStatusLabel(paused: false, micMuted: false, elapsed: 48) == "Recording, 48 seconds")
        #expect(MeetingWindowText.liveStatusLabel(paused: true, micMuted: true, elapsed: 751)
            == "Paused, 12 minutes, 31 seconds, your mic is muted")
        #expect(MeetingWindowText.litBars(level: 0, count: 6) == 0)
        #expect(MeetingWindowText.litBars(level: 0.03, count: 6) == 0)
        #expect(MeetingWindowText.litBars(level: 0.04, count: 6) == 1)
        #expect(MeetingWindowText.litBars(level: 0.5, count: 6) == 3)
        #expect(MeetingWindowText.litBars(level: 1, count: 6) == 6)
        #expect(MeetingWindowText.litBars(level: 1.6, count: 3) == 3)
        #expect(MeetingWindowText.litBars(level: .nan, count: 3) == 0)
        #expect(MeetingWindowText.litBars(level: 0.8, count: 0) == 0)
    }

    @Test func statusChipsCarryASymbolAndATone() {
        #expect(MeetingWindowText.statusStyle(.recording).tone == .danger)
        #expect(MeetingWindowText.statusStyle(.summaryReady).symbol == "checkmark.circle.fill")
        #expect(MeetingWindowText.statusStyle(.summaryReady).tone == .good)
        #expect(MeetingWindowText.statusStyle(.interrupted).tone == .warn)
    }

    @Test func theFooterSaysWhereTheMeetingIsKept() {
        #expect(MeetingWindowText.footer(MeetingFooterState(audioRetention: .days7))
            == "Saved on this Mac · Audio kept 7 days · Yapnip can make mistakes.")
        #expect(MeetingWindowText.footer(MeetingFooterState(audioRetention: .afterTranscript))
            == "Saved on this Mac · Audio deleted once transcribed · Yapnip can make mistakes.")
        #expect(MeetingWindowText.footer(MeetingFooterState(audioRetention: .keep))
            == "Saved on this Mac · Audio kept until you delete it · Yapnip can make mistakes.")
        #expect(MeetingWindowText.footer(MeetingFooterState(audioRetention: .days30, audioDeleted: true))
            == "Saved on this Mac · Audio deleted · Yapnip can make mistakes.")
        #expect(MeetingWindowText.footer(MeetingFooterState(audioRetention: .days7, gapAudioDeadline: now))
            == "Saved on this Mac · Audio for transcript retries kept through \(HubFormat.shortDay(now)) · Yapnip can make mistakes.")
    }

    @Test func anExistingSummaryShowsItsCoverageAndUpdateFailure() {
        var state = MeetingSummaryState(phase: .ready, partial: true)
        #expect(MeetingWindowText.summaryUpdateMessage(state) == "This summary covers only part of the call.")
        state.updateFailure = "Groq is unreachable."
        #expect(MeetingWindowText.summaryUpdateMessage(state) == "This summary covers only part of the call. Couldn’t update the summary. Groq is unreachable.")
        state.partial = false
        #expect(MeetingWindowText.summaryUpdateMessage(state) == "Couldn’t update the summary. Groq is unreachable.")
        state.updateFailure = nil
        #expect(MeetingWindowText.summaryUpdateMessage(state) == nil)
    }

    // MARK: Citations

    @Test func citationChipsShowTheCitedTime() {
        #expect(MeetingWindowText.citationText(Citation(ms: 751_000)) == "12:31")
        #expect(MeetingWindowText.citationText(Citation(ms: 751_999, quote: "the paywall")) == "12:31")
        #expect(MeetingWindowText.citationText(Citation(ms: 48_000)) == "0:48")
        #expect(MeetingWindowText.citationText(Citation(ms: 3_725_000)) == "1:02:05")
        #expect(MeetingWindowText.citationLabel(Citation(ms: 751_000)) == "Transcript at 12:31")
    }

    // MARK: Answers

    @Test func answerCardsShowTheirState() {
        func card(markdown: String? = nil, notEnough: Bool = false, unchecked: Bool = false,
                  failure: String? = nil) -> MeetingAnswerCard {
            MeetingAnswerCard(question: "When is the launch?", markdown: markdown, notEnough: notEnough,
                              sourcesUnchecked: unchecked, failure: failure, createdAt: now)
        }
        #expect(MeetingWindowText.answerState(card()) == .pending)
        #expect(MeetingWindowText.answerState(card(failure: "Groq is busy right now.")) == .failed("Groq is busy right now."))
        #expect(MeetingWindowText.answerState(card(failure: "  "))
            == .failed("Couldn't get an answer. Try again in a moment."))
        #expect(MeetingWindowText.answerState(card(markdown: "On the 14th.", failure: "Timed out.")) == .failed("Timed out."))
        #expect(MeetingWindowText.answerState(card(markdown: "Not discussed.", notEnough: true)) == .notEnough)
        #expect(MeetingWindowText.answerState(card(markdown: "Not discussed.", notEnough: true, unchecked: true)) == .notEnough)
        #expect(MeetingWindowText.answerState(card(markdown: "On the 14th.", unchecked: true)) == .sourcesUnchecked)
        #expect(MeetingWindowText.answerState(card(markdown: "On the 14th.")) == .answered)
    }

    @Test func theAnswersSheetShowsWhatIsNewUntilClosed() {
        let pending = MeetingAnswerCard(question: "What did I miss?", createdAt: now.addingTimeInterval(-600))
        let recent = MeetingAnswerCard(question: "Who owns the paywall?", markdown: "Ben.", createdAt: now.addingTimeInterval(-60))
        let old = MeetingAnswerCard(question: "Who owns the paywall?", markdown: "Ben.", createdAt: now.addingTimeInterval(-300))
        func shows(_ newest: MeetingAnswerCard?, _ suggestions: [String] = [], opened: String? = nil,
                   closed: String? = nil) -> Bool {
            MeetingWindowText.showsAnswers(newest: newest, suggestions: suggestions, now: now, opened: opened, closed: closed)
        }
        #expect(shows(pending))
        #expect(shows(recent))
        #expect(!shows(old))
        #expect(!shows(nil))
        #expect(MeetingWindowText.answersKey(newest: nil, suggestions: []) == nil)
        // Reopened by the user, then closed again.
        let oldKey = MeetingWindowText.answersKey(newest: old, suggestions: [])
        #expect(shows(old, opened: oldKey))
        #expect(!shows(recent, closed: MeetingWindowText.answersKey(newest: recent, suggestions: [])))
        // Something new reopens it.
        #expect(shows(recent, closed: oldKey))
        #expect(shows(old, ["Is Thursday realistic?"], closed: oldKey))
        #expect(MeetingWindowText.earlierQuestions(1) == "1 earlier question")
        #expect(MeetingWindowText.earlierQuestions(3) == "3 earlier questions")
    }

    // MARK: The Ask line

    private var skills: [MeetingSkillItem] {
        [
            MeetingSkillItem(slash: "email", title: "Follow-up email", detail: "A short email", symbol: "envelope.fill"),
            MeetingSkillItem(slash: "decisions", title: "Decision log", detail: "What was settled", symbol: "checkmark.seal"),
        ]
    }

    @Test func theAskLineBecomesAQuestionOrASkill() {
        #expect(MeetingWindowText.askRequest("   ", skills: skills) == nil)
        #expect(MeetingWindowText.askRequest(" / ", skills: skills) == nil)
        #expect(MeetingWindowText.askRequest("/email  to Ana and Ben ", skills: skills)
            == MeetingWindowAskRequest(question: "to Ana and Ben", skill: "email"))
        #expect(MeetingWindowText.askRequest("/EMAIL", skills: skills) == MeetingWindowAskRequest(question: "", skill: "email"))
        #expect(MeetingWindowText.askRequest("/budget next steps", skills: skills)
            == MeetingWindowAskRequest(question: "/budget next steps", skill: nil))
        #expect(MeetingWindowText.askRequest(" What did Ben say? ", skills: skills)
            == MeetingWindowAskRequest(question: "What did Ben say?", skill: nil))
    }

    @Test func theSkillsMenuFiltersAsYouType() {
        #expect(MeetingWindowText.skillMatches("", skills: skills).isEmpty)
        #expect(MeetingWindowText.skillMatches("email", skills: skills).isEmpty)
        #expect(MeetingWindowText.skillMatches("/", skills: skills).map(\.slash) == ["email", "decisions"])
        #expect(MeetingWindowText.skillMatches("/DE", skills: skills).map(\.slash) == ["decisions"])
        #expect(MeetingWindowText.skillMatches("/follow", skills: skills).map(\.slash) == ["email"])
        #expect(MeetingWindowText.skillMatches("/email ", skills: skills).isEmpty)
        #expect(MeetingWindowText.skillMatches("/zz", skills: skills).isEmpty)
        #expect(MeetingWindowText.lineAfterPicking(skills[1]) == "/decisions ")
    }

    // MARK: Transcript

    private func line(_ id: Int64, _ ms: Int, _ text: String, hidden: SegmentHidden? = nil) -> TranscriptLine {
        TranscriptLine(segmentID: id, startMs: ms, endMs: ms + 4_000, text: text, hidden: hidden)
    }

    private var items: [TranscriptItem] {
        [
            .turn(TranscriptTurn(track: .me, speaker: "You", lines: [
                line(1, 10_000, "Can we ship the free tier first?"),
                line(2, 14_000, "Scratch that.", hidden: .deleted),
                line(3, 18_000, "And the paywall later."),
            ])),
            .mark(MeetingMark(meetingID: meeting, kind: .dictated, track: .me, startMs: 22_000, endMs: 31_000)),
            .gap(chunkID: meeting, track: .them, startMs: 32_000, endMs: 61_000),
            .turn(TranscriptTurn(track: .them, speaker: "Ana", lines: [
                line(4, 62_000, "and the paywall later", hidden: .echo),
                line(5, 64_000, "Yes, the Paywall waits two weeks."),
            ])),
        ]
    }

    @Test func transcriptRowsOpenEachTurnOnceAndSkipDeletedLines() {
        let rows = MeetingWindowText.transcriptRows(items, showHidden: true)
        #expect(rows.map(\.id) == ["line-1", "line-3", items[1].id, items[2].id, "line-4", "line-5"])
        let opens = rows.map { row -> Bool? in
            if case let .line(_, _, _, opensTurn) = row.kind { return opensTurn }
            return nil
        }
        #expect(opens == [true, false, nil, nil, true, false])
        #expect(rows.map(\.startMs) == [10_000, 18_000, 22_000, 32_000, 62_000, 64_000])
        // Without Show, the echo line stays out and the next line opens Ana's turn.
        let visible = MeetingWindowText.transcriptRows(items, showHidden: false)
        #expect(visible.map(\.id) == ["line-1", "line-3", items[1].id, items[2].id, "line-5"])
        if case let .line(_, _, speaker, opensTurn) = visible.last?.kind {
            #expect(speaker == "Ana" && opensTurn)
        } else {
            Issue.record("Expected a line row")
        }
        // A deleted first line hands the speaker chip to the next one.
        let deletedFirst: [TranscriptItem] = [.turn(TranscriptTurn(track: .them, speaker: "Them", lines: [
            line(7, 1_000, "Hello?", hidden: .deleted), line(8, 3_000, "Can you hear me?"),
        ]))]
        let first = MeetingWindowText.transcriptRows(deletedFirst, showHidden: true)
        #expect(first.map(\.id) == ["line-8"])
        if case let .line(_, track, speaker, opensTurn) = first.first?.kind {
            #expect(track == .them && speaker == "Them" && opensTurn)
        } else {
            Issue.record("Expected a line row")
        }
    }

    @Test func searchKeepsMatchingLinesUnderTheirSpeaker() {
        let rows = MeetingWindowText.transcriptRows(items, showHidden: true, query: "  PAYWALL ")
        #expect(rows.map(\.id) == ["line-3", "line-4", "line-5"])
        if case let .line(_, _, speaker, opensTurn) = rows[0].kind {
            #expect(speaker == "You" && opensTurn)
        } else {
            Issue.record("Expected a line row")
        }
        #expect(MeetingWindowText.transcriptRows(items, showHidden: true, query: "budget").isEmpty)
        #expect(MeetingWindowText.transcriptRows(items, showHidden: true, query: "   ").count == 6)
    }

    @Test func rowIDsStayUniqueWhenALineRepeats() {
        let repeated: [TranscriptItem] = [
            .turn(TranscriptTurn(track: .me, speaker: "You", lines: [line(9, 1_000, "One")])),
            .turn(TranscriptTurn(track: .them, speaker: "Them", lines: [line(9, 2_000, "Two"), line(9, 3_000, "Three")])),
        ]
        #expect(MeetingWindowText.transcriptRows(repeated, showHidden: false).map(\.id) == ["line-9", "line-9-2", "line-9-3"])
    }

    @Test func aJumpLandsOnTheCitedLine() {
        let rows = MeetingWindowText.transcriptRows(items, showHidden: true)
        // The first line spoken in the cited second.
        #expect(MeetingWindowText.jumpRowID(18_000, in: rows) == "line-3")
        #expect(MeetingWindowText.jumpRowID(17_400, in: rows) == "line-3")
        // Marks and gaps are never the target; the line that was going on is.
        #expect(MeetingWindowText.jumpRowID(22_000, in: rows) == "line-3")
        #expect(MeetingWindowText.jumpRowID(40_000, in: rows) == "line-3")
        #expect(MeetingWindowText.jumpRowID(63_000, in: rows) == "line-4")
        #expect(MeetingWindowText.jumpRowID(9_999_000, in: rows) == "line-5")
        // Before the first line: the first line.
        #expect(MeetingWindowText.jumpRowID(2_000, in: rows) == "line-1")
        let marksOnly = MeetingWindowText.transcriptRows([items[1]], showHidden: false)
        #expect(MeetingWindowText.jumpRowID(5_000, in: marksOnly) == items[1].id)
        #expect(MeetingWindowText.jumpRowID(5_000, in: []) == nil)
    }

    @Test func followModeStopsWhenTheUserScrollsUpAndResumesAtTheEnd() {
        func facts(_ offset: CGFloat, content: CGFloat = 2_000) -> MeetingWindowScrollFacts {
            MeetingWindowScrollFacts(offsetY: offset, contentHeight: content, containerHeight: 400)
        }
        var follow = MeetingWindowFollowState()
        #expect(follow.followsNewLines(live: true) && !follow.showsJumpToNow(live: true))

        // A new line grows the content under a still offset: still following.
        follow.scrolled(from: facts(1_600), to: facts(1_600, content: 2_080))
        #expect(follow.following)
        // The list's own animated scroll to the end passes offsets short of it: still following.
        follow.scrolled(from: facts(1_600, content: 2_080), to: facts(1_610, content: 2_080))
        #expect(follow.following)
        // A small bounce at the end keeps following.
        follow.scrolled(from: facts(1_680, content: 2_080), to: facts(1_660, content: 2_080))
        #expect(follow.following)
        // Jitter under half a point is not a scroll.
        follow.scrolled(from: facts(1_680, content: 2_080), to: facts(1_679.8, content: 2_080))
        #expect(follow.following)

        // The user scrolls up: Jump to now shows and new lines no longer scroll the list.
        follow.scrolled(from: facts(1_680, content: 2_080), to: facts(900, content: 2_080))
        #expect(!follow.following && follow.showsJumpToNow(live: true) && !follow.followsNewLines(live: true))
        // Partway back down: still not following.
        follow.scrolled(from: facts(900, content: 2_080), to: facts(1_200, content: 2_080))
        #expect(!follow.following)
        // Back at the end: following again.
        follow.scrolled(from: facts(1_200, content: 2_080), to: facts(1_650, content: 2_080))
        #expect(follow.following)

        // A citation jumps back; Jump to now returns.
        follow.scrolled(from: facts(1_680, content: 2_080), to: facts(300, content: 2_080))
        #expect(follow.showsJumpToNow(live: true))
        follow.jumpedToNow()
        #expect(follow.following)

        // After Stop nothing follows and Jump to now never shows.
        follow.following = false
        #expect(!follow.followsNewLines(live: false) && !follow.showsJumpToNow(live: false))
        // Content shorter than the list is always at the end.
        #expect(MeetingWindowScrollFacts(offsetY: 0, contentHeight: 120, containerHeight: 400).nearEnd)
        #expect(!facts(0).nearEnd)
        #expect(facts(1_560).nearEnd)
    }

    @Test func marksGapsAndHiddenLinesReadAsText() {
        let dictated = MeetingMark(meetingID: meeting, kind: .dictated, track: .me, startMs: 95_000, endMs: 104_000)
        #expect(MeetingWindowText.markText(dictated) == "Dictated · 1:35 to 1:44")
        let paused = MeetingMark(meetingID: meeting, kind: .paused, startMs: 751_000)
        #expect(MeetingWindowText.markText(paused) == "Paused · 12:31")
        let labelled = MeetingMark(meetingID: meeting, kind: .gap, startMs: 60_000, endMs: 60_400, label: "Mac slept")
        #expect(MeetingWindowText.markText(labelled) == "Not recorded · Mac slept · 1:00")
        #expect(MeetingWindowText.gapText(startMs: 62_000, endMs: 91_000) == "Couldn't transcribe 1:02 to 1:31.")
        #expect(MeetingWindowText.hiddenText(count: 1, showing: false) == "1 echo line hidden")
        #expect(MeetingWindowText.hiddenText(count: 2, showing: true) == "Showing 2 hidden lines")
        #expect(MeetingWindowText.hiddenTag(.echo) == "Echo")
        #expect(MeetingWindowText.hiddenTag(.hallucination) == "Not speech")
        #expect(MeetingWindowText.hiddenTag(.deleted) == nil && MeetingWindowText.hiddenTag(nil) == nil)
        #expect(MeetingWindowText.speakerTone(.me) == .accent && MeetingWindowText.speakerTone(.them) == .peach)
        #expect(MeetingWindowText.markStyle(.systemSilent).tone == .warn)
        let notSaved = MeetingMark(meetingID: meeting, kind: .notSaved, startMs: 62_000, endMs: 91_000)
        #expect(MeetingWindowText.markText(notSaved) == "Audio not saved · 1:02 to 1:31")
        let micSilent = MeetingMark(meetingID: meeting, kind: .micSilent, track: .me, startMs: 95_000, endMs: 215_000)
        #expect(MeetingWindowText.markText(micSilent) == "Mic silent · 1:35 to 3:35")
        #expect(MeetingWindowText.markStyle(.notSaved).tone == .warn && MeetingWindowText.markStyle(.micSilent).tone == .warn)
    }

    // MARK: My thoughts and the summary

    @Test func uncoveredTopicsAreBlankLinesWithAnAddition() {
        let addition = EnhancedNoteLine(addition: "Free accounts keep twenty recipes.", cites: [Citation(ms: 9_000)])
        #expect(MeetingWindowText.isUncoveredTopic(MeetingThoughtLine(id: "U1", text: " ", enhancement: addition)))
        #expect(!MeetingWindowText.isUncoveredTopic(MeetingThoughtLine(id: "L1", text: "- pricing", enhancement: addition)))
        #expect(!MeetingWindowText.isUncoveredTopic(MeetingThoughtLine(id: "L2", text: "")))
    }

    @Test func actionItemsCountTheCurrentSummary() {
        func item(_ text: String, owner: String? = nil, done: Bool = false, stale: Bool = false) -> ActionItem {
            ActionItem(meetingID: meeting, taskKey: text, text: text, owner: owner, done: done, verified: true, stale: stale)
        }
        let items = [item("Write the listing", owner: "Ana", done: true), item("Draft the email", owner: "You"),
                     item("Old task", done: true, stale: true)]
        #expect(MeetingWindowText.actionProgress(items) == "1 of 2 done")
        #expect(MeetingWindowText.actionProgress([]) == "0 of 0 done")
        #expect(MeetingWindowText.ownerTone("you") == .accent)
        #expect(MeetingWindowText.ownerTone("Ana") == .peach)
    }

    @Test func theSummaryEditsAsMarkdownWithoutTheChecklist() {
        let doc = MeetingSummaryDoc(
            tldr: " Launch on the 14th. ",
            topics: [SummaryTopic(title: "Dates", bullets: [CitedText("Free tier first", cites: [Citation(ms: 644_000)])])],
            decisions: [CitedText("Paid plan two weeks later", cites: [Citation(ms: 644_000), Citation(ms: 656_000)])],
            openQuestions: [CitedText("Who answers support?")])
        let markdown = MeetingWindowText.summaryMarkdown(doc)
        #expect(markdown == """
            ## TL;DR
            Launch on the 14th.

            ## Topics
            ### Dates
            - Free tier first (10:44)

            ## Decisions
            - Paid plan two weeks later (10:44, 10:56)

            ## Open questions
            - Who answers support?

            """)
        #expect(MeetingWindowText.summaryMarkdown(MeetingSummaryDoc(tldr: "")) == "")
        #expect(MeetingWindowText.editableSummary(MeetingSummaryState(phase: .ready, doc: doc)) == markdown)
        #expect(MeetingWindowText.editableSummary(MeetingSummaryState(phase: .ready, doc: doc, editedMarkdown: "Mine")) == "Mine")
        #expect(MeetingWindowText.editableSummary(MeetingSummaryState(phase: .ready)) == "")
    }

    @Test func markdownBlocksReadHeadingsListsAndParagraphs() {
        let blocks = MeetingWindowText.markdownBlocks("""
            # Plan
            - free tier
            * paywall
            + listing
            - [ ] email Ana
            - [x] tell support
            1. first
            12) second
            The launch moves
            to the 14th.

            #hashtag stays text
            1.5 million recipes
            """)
        #expect(blocks == [
            .heading(level: 1, text: "Plan"),
            .bullet(text: "free tier", checked: nil),
            .bullet(text: "paywall", checked: nil),
            .bullet(text: "listing", checked: nil),
            .bullet(text: "email Ana", checked: false),
            .bullet(text: "tell support", checked: true),
            .numbered(number: "1.", text: "first"),
            .numbered(number: "12.", text: "second"),
            .paragraph("The launch moves to the 14th."),
            .paragraph("#hashtag stays text 1.5 million recipes"),
        ])
    }

    @Test func theChecklistTakesThePlaceOfAnEditedSummarysActionItems() {
        let edited = """
            ## TL;DR
            Launch on the 14th.
            ## Action items
            - [ ] Ana: store listing
            ### Later
            - [ ] Ben: paywall
            ## Open questions
            - Who answers support?
            """
        let parts = MeetingWindowText.editedSummaryParts(edited)
        #expect(parts.before == [.heading(level: 2, text: "TL;DR"), .paragraph("Launch on the 14th.")])
        #expect(parts.after == [.heading(level: 2, text: "Open questions"), .bullet(text: "Who answers support?", checked: nil)])

        // Without its own section the checklist goes before Open questions, else at the end.
        let noItems = MeetingWindowText.editedSummaryParts("## Decisions\n- Free tier first\n## open questions\n- Dates?")
        #expect(noItems.before == [.heading(level: 2, text: "Decisions"), .bullet(text: "Free tier first", checked: nil)])
        #expect(noItems.after == [.heading(level: 2, text: "open questions"), .bullet(text: "Dates?", checked: nil)])
        let plain = MeetingWindowText.editedSummaryParts("We agreed on the 14th.")
        #expect(plain.before == [.paragraph("We agreed on the 14th.")] && plain.after.isEmpty)
        // An Action items section at the end leaves nothing after the checklist.
        let last = MeetingWindowText.editedSummaryParts("Launch soon.\n\n# Action items\n- [x] Book the room")
        #expect(last.before == [.paragraph("Launch soon.")] && last.after.isEmpty)
    }

    // MARK: The pill

    @Test func thePillReadsItsStateAloud() {
        #expect(MeetingPillView.accessibilityLabel(MeetingPillState(), elapsed: 751) == "Taking notes, 12 minutes, 31 seconds")
        #expect(MeetingPillView.accessibilityLabel(MeetingPillState(paused: true, micMuted: true, systemAudioSilent: true),
                                                   elapsed: 3_725)
            == "Notes paused, 1 hour, 2 minutes, 5 seconds, your mic is muted, the call's audio is silent")
        #expect(MeetingPillView.accessibilityLabel(MeetingPillState(systemAudioSilent: true), elapsed: 48)
            == "Taking notes, 48 seconds, the call's audio is silent")
    }
}
