import Foundation
import Testing
import UtterCore
@testable import UtterUI

/// The Notetaker view state the app builds (SPEC 14.16): setup rows, status chips, the window's banners, header,
/// My thoughts and Summary tab, the pill and menu lines, the Groq budget, the cards' bookkeeping and button effects,
/// and the contract additions the app step made (stored summary Markdown, uncovered topics, Groq's data controls,
/// one-line sidebar rows).
private let origin = Date(timeIntervalSinceReferenceDate: 800_000_000)
private func at(_ seconds: TimeInterval) -> Date { origin.addingTimeInterval(seconds) }
private let zoom = CallApp(bundleID: "us.zoom.xos", name: "Zoom")
private let meet = CallApp(bundleID: "com.google.Chrome", name: "Google Meet")

private func meeting(_ state: MeetingState, systemAudio: SystemAudioStatus = .ok, pending: Double = 0,
                     audio: MeetingAudioState = .pcm) -> MeetingRecord {
    MeetingRecord(title: "Pricing review", startedAt: origin, recordedMs: 1_320_000, state: state, source: .detected,
                  app: zoom, attendees: ["Ana", "Ben"], systemAudio: systemAudio, pendingSeconds: pending,
                  audioState: audio)
}

@Suite struct MeetingAppViewStateTests {
    // MARK: Contract additions

    @Test func editStartsFromTheEditThenTheStoredMarkdownThenTheRebuiltText() {
        let doc = MeetingSummaryDoc(tldr: "Free tier first.")
        let rebuilt = MeetingWindowText.summaryMarkdown(doc)
        #expect(MeetingWindowText.editableSummary(MeetingSummaryState(phase: .ready, doc: doc)) == rebuilt)
        #expect(MeetingWindowText.editableSummary(MeetingSummaryState(phase: .ready, doc: doc, markdown: "## Stored\n"))
            == "## Stored\n")
        #expect(MeetingWindowText.editableSummary(MeetingSummaryState(phase: .ready, doc: doc, markdown: "## Stored\n",
                                                                      editedMarkdown: "Mine")) == "Mine")
    }

    @Test func uncoveredTopicsAreMarkedLines() {
        let addition = EnhancedNoteLine(addition: "Ben raised the launch date.", cites: [Citation(ms: 61_000)])
        #expect(MeetingWindowText.isUncoveredTopic(MeetingThoughtLine(id: "U1", text: "Launch date", enhancement: addition,
                                                                      uncovered: true)))
        #expect(!MeetingWindowText.isUncoveredTopic(MeetingThoughtLine(id: "U2", text: "", uncovered: true)))
        #expect(!MeetingWindowText.isUncoveredTopic(MeetingThoughtLine(id: "L1", text: "- pricing", enhancement: addition)))
    }

    @MainActor
    @Test func theSetupFooterOpensGroqsDataControls() {
        var opened = 0
        let actions = NotetakerActions(openGroqDataControls: { opened += 1 })
        actions.openGroqDataControls()
        NotetakerActions().openGroqDataControls()
        #expect(opened == 1)
    }

    @Test func compactBadgesKeepTheCountOnly() {
        let data = HubSidebarData(historyToday: 4, dictionaryWords: 147, dictionarySuggestions: 2, meetingRecording: true,
                                  meetingsTranscribing: 1)
        #expect(data.badge(for: .notetaker) == "1 transcribing")
        #expect(data.compactBadge(for: .notetaker) == "1")
        #expect(data.compactBadge(for: .history) == "4")
        #expect(data.compactBadge(for: .dictionary) == "2 new")
        #expect(HubSidebarData(dictionaryWords: 147).compactBadge(for: .dictionary) == "147")
        #expect(HubSidebarData().compactBadge(for: .notetaker) == nil)
    }

    // MARK: Setup

    @Test func setupRowsFollowThePermissions() {
        #expect(MeetingAppSetup.row(.granted, verified: false, asking: false) == .done)
        #expect(MeetingAppSetup.row(.denied, verified: true, asking: false) == .denied)
        #expect(MeetingAppSetup.row(.notAsked, verified: false, asking: false) == .needsAction)
        #expect(MeetingAppSetup.row(.notAsked, verified: false, asking: true) == .checking)
        #expect(MeetingAppSetup.row(.unknown, verified: true, asking: false) == .done)
        #expect(MeetingAppSetup.row(.unknown, verified: false, asking: false) == .needsAction)
    }

    @Test func aPassedTestStaysPassedAcrossLaunchesUntilAnotherTestRuns() {
        var settings = NotetakerSettings()
        settings.consentAcknowledged = true
        settings.bothSidesVerifiedAt = origin
        let complete = MeetingAppSetup.state(settings: settings, microphone: .granted, systemAudio: .granted)
        #expect(complete.isComplete)
        let blocked = NotetakerTestResult(you: .working, them: .blocked("No sound came through."))
        #expect(!MeetingAppSetup.state(settings: settings, microphone: .granted, systemAudio: .granted, test: blocked).isComplete)
        let testing = MeetingAppSetup.state(settings: settings, microphone: .granted, systemAudio: .granted, testing: true)
        #expect(testing.test == NotetakerTestResult(you: .testing, them: .testing))
        #expect(testing.state(of: .test) == .checking)
        settings.bothSidesVerifiedAt = nil
        #expect(MeetingAppSetup.state(settings: settings, microphone: .granted, systemAudio: .granted).test == .init())
    }

    @Test func systemAudioForSettings() {
        #expect(MeetingAppSetup.permissionState(.granted, verified: false) == .allowed)
        #expect(MeetingAppSetup.permissionState(.notAsked, verified: false) == .askable)
        #expect(MeetingAppSetup.permissionState(.denied, verified: true) == .needed)
        #expect(MeetingAppSetup.permissionState(.unknown, verified: true) == .allowed)
    }

    // MARK: Status

    @Test func chipsFollowTheMeetingState() {
        #expect(MeetingAppStatus.chip(meeting(.recording), now: origin) == .recording)
        #expect(MeetingAppStatus.chip(meeting(.paused), now: origin) == .paused)
        #expect(MeetingAppStatus.chip(meeting(.transcribing, pending: 690), now: origin) == .transcribing(minutesLeft: 12))
        #expect(MeetingAppStatus.chip(meeting(.transcribing), now: origin) == .transcribing(minutesLeft: nil))
        #expect(MeetingAppStatus.chip(meeting(.transcribing, pending: 60), waitingUntil: at(600), now: origin)
            == .transcriptPaused(resumesAt: at(600)))
        #expect(MeetingAppStatus.chip(meeting(.transcribing, pending: 60), waitingUntil: at(-1), now: origin)
            == .transcribing(minutesLeft: 1))
        #expect(MeetingAppStatus.chip(meeting(.summarizing), now: origin) == .summarizing)
        #expect(MeetingAppStatus.chip(meeting(.ready), now: origin) == .summaryReady)
        #expect(MeetingAppStatus.chip(meeting(.ready, systemAudio: .denied), now: origin) == .micOnly)
        #expect(MeetingAppStatus.chip(meeting(.interrupted), now: origin) == .interrupted)
        #expect(MeetingAppStatus.chip(meeting(.failed), now: origin) == .failed)
    }

    @Test func rowsAndTheSidebarCount() {
        let record = meeting(.ready)
        let row = MeetingAppStatus.row(record, actionItems: 4, now: origin)
        #expect(row == MeetingListRow(id: record.id, title: "Pricing review", app: zoom, startedAt: origin,
                                      lengthSeconds: 1_320, status: .summaryReady, actionItems: 4))
        let live = MeetingID()
        let other = MeetingID()
        #expect(MeetingAppStatus.transcribingCount(backlogs: [live: 2, other: 3, MeetingID(): 0], recording: live) == 1)
    }

    // MARK: Window

    @Test func bannersComeMostUrgentFirstWithoutClosedOnes() {
        let input = MeetingAppBannerInput(live: true, systemAudio: .silent, consentMessage: "Heads up", wait: .hourlyLimit,
                                          waitUntil: at(900), capWarningMinutes: 5, recovered: true, speakers: true)
        #expect(MeetingAppWindow.banners(input, now: origin) == [
            .systemAudioSilent, .consent(message: "Heads up"), .quotaPaused(daily: false, resumesAt: at(900)),
            .capWarning(minutesLeft: 5), .recovered, .speakers,
        ])
        var closed = input
        closed.dismissed = ["consent", "speakers"]
        #expect(!MeetingAppWindow.banners(closed, now: origin).contains(.speakers))
        #expect(MeetingAppWindow.banners(closed, now: origin).first == .systemAudioSilent)
    }

    @Test func waitsAndCaptureProblemsBecomeTheirBanners() {
        #expect(MeetingAppWindow.banners(.init(live: false, wait: .offline), now: origin) == [.offline])
        #expect(MeetingAppWindow.banners(.init(live: false, wait: .keyProblem), now: origin) == [.groqKeyProblem])
        #expect(MeetingAppWindow.banners(.init(live: false, wait: .dailyLimit, waitUntil: at(60)), now: origin)
            == [.quotaPaused(daily: true, resumesAt: at(60))])
        // A wait that already ended shows nothing
        #expect(MeetingAppWindow.banners(.init(live: false, wait: .hourlyLimit, waitUntil: at(-60)), now: origin) == [])
        #expect(MeetingAppWindow.banners(.init(live: true, systemAudio: .denied), now: origin) == [.micOnly])
        // The speakers hint and a silent tap belong to a meeting being recorded
        #expect(MeetingAppWindow.banners(.init(live: false, systemAudio: .silent, speakers: true), now: origin) == [])
    }

    @Test func finalStorageFailuresRemainVisibleAfterStop() {
        for problem: MeetingStorageProblem in [.syncFailed, .finalSizeFailed, .filesRemoved, .writeFailing(lostMs: 0)] {
            let input = MeetingAppBannerInput(live: false, storage: problem)
            #expect(MeetingAppWindow.banners(input, now: origin) == [.captureStorage(problem)])
        }
    }

    @Test func theHeaderIsLiveWhileRecording() {
        let record = meeting(.recording, audio: .pcm)
        let live = MeetingAppWindow.header(record, live: (paused: true, micMuted: false), behindSeconds: 30, now: origin)
        #expect(live.phase == .recording(paused: true, micMuted: false))
        #expect(live.status == .paused)
        #expect(live.transcriptBehindSeconds == 30)
        #expect(live.people == ["Ana", "Ben"])
        let stopped = MeetingAppWindow.header(meeting(.ready, audio: .deleted), live: nil, behindSeconds: 30, now: origin)
        #expect(stopped.phase == .stopped)
        #expect(stopped.transcriptBehindSeconds == nil)
        #expect(stopped.lengthSeconds == 1_320)
        #expect(!stopped.audioKept)
    }

    @Test func thoughtsPairLinesWithAdditionsThenUncoveredTopics() {
        let id = MeetingID()
        let notes = NoteLineStamps.update(nil, body: "- pricing\n\n- launch date\n", meetingID: id, nowMs: 60_000, at: origin)
        let stamps = notes.lineStamps
        let enhancements: [(NoteEnhancement, stale: Bool)] = [
            (NoteEnhancement(lineID: stamps[0].id, lineHash: stamps[0].hash, addition: "Free tier first.",
                             cites: [Citation(ms: 72_000)]), stale: false),
            (NoteEnhancement(lineID: stamps[1].id, lineHash: "old", addition: " ", cites: []), stale: true),
            (NoteEnhancement(lineID: "U1", lineHash: "", addition: "Ben asked about hiring.",
                             cites: [Citation(ms: 300_000)]), stale: false),
            (NoteEnhancement(lineID: "U2", lineHash: "", addition: "", cites: []), stale: false),
        ]
        let state = MeetingAppWindow.thoughts(notes: notes, enhancements: enhancements, showEnhanced: true, enhancing: false)
        #expect(state.lines.map(\.text) == ["- pricing", "- launch date", ""])
        #expect(state.lines[0].enhancement == EnhancedNoteLine(addition: "Free tier first.", cites: [Citation(ms: 72_000)]))
        #expect(state.lines[1].enhancement == nil)
        #expect(state.lines[2].uncovered)
        #expect(state.lines[2].ms == 300_000)
        #expect(state.canShowEnhanced && state.showEnhanced)
        let none = MeetingAppWindow.thoughts(notes: notes, enhancements: [], showEnhanced: true, enhancing: true)
        #expect(!none.canShowEnhanced && !none.showEnhanced && none.enhancing)
    }

    @Test func theSummaryPhaseFollowsTheWork() {
        func phase(_ state: MeetingState, stage: SummaryStage? = nil, summary: Bool = false, failure: String? = nil,
                   lines: Bool = true) -> MeetingSummaryState.Phase {
            MeetingAppWindow.summaryPhase(state: state, stage: stage, partsTotal: nil, hasSummary: summary,
                                          failure: failure, hasLines: lines, notesStep: false, now: origin)
        }
        #expect(phase(.recording) == .notStarted(canSummarizeNow: true))
        #expect(phase(.transcribing, lines: false) == .notStarted(canSummarizeNow: false))
        #expect(phase(.ready, summary: true) == .ready)
        #expect(phase(.ready, summary: true, failure: "Groq is unreachable.") == .ready)
        #expect(phase(.ready, failure: "Groq is unreachable.") == .failed("Groq is unreachable."))
        #expect(phase(.failed) == .failed("No summary could be read from Groq's answers. Try again."))
        if case .generating(let steps) = phase(.summarizing) {
            #expect(steps.map(\.state) == [.running, .waiting])
        } else {
            Issue.record("a meeting summarizing shows its steps")
        }
        if case .waiting(let reason) = phase(.summarizing, stage: .waitingForGroq(until: at(90))) {
            #expect(reason.hasPrefix("Groq's limits hold the next step until"))
        } else {
            Issue.record("a held call says so")
        }
    }

    @Test func summaryStepsShowPartsOnlyForSeveralParts() {
        let reading = MeetingAppWindow.summarySteps(.readingParts(done: 1, total: 3), partsTotal: nil, notesStep: true)
        #expect(reading.map(\.id) == ["transcript", "parts", "summary", "notes"])
        #expect(reading.map(\.state) == [.done, .running, .waiting, .waiting])
        #expect(reading[1].title == "Reading 3 parts")
        let writing = MeetingAppWindow.summarySteps(.writingSummary, partsTotal: 1, notesStep: false)
        #expect(writing.map(\.id) == ["transcript", "summary"])
        #expect(writing.map(\.state) == [.done, .running])
        let titled = MeetingAppWindow.summarySteps(.title, partsTotal: 4, notesStep: false)
        #expect(titled.map(\.state) == [.done, .done, .running])
    }

    @Test func theSkillsMenuLeavesTheChipsSkillsOut() {
        let items = MeetingAppWindow.skills(MeetingSkills.builtIns())
        #expect(!items.contains { $0.slash == MeetingSkills.whatDidIMissSlash })
        #expect(!items.contains { $0.slash == MeetingSkills.suggestQuestionsSlash })
        #expect(items.count == MeetingSkills.builtIns().count - 2)
    }

    @Test func anUnansweredAskWithNoCallRunningFailed() {
        let ask = AskRecord(meetingID: MeetingID(), question: "What did Ana decide?", createdAt: origin)
        #expect(MeetingAppWindow.answerCard(ask, running: true).isPending)
        #expect(MeetingAppWindow.answerCard(ask, running: false).failure != nil)
    }

    // MARK: Pill, menu and budget

    @Test func thePillSlashesThemWhileTheCallIsSilent() {
        #expect(MeetingAppPill.state(paused: false, micMuted: true, systemAudio: .ok)
            == MeetingPillState(paused: false, micMuted: true, systemAudioSilent: false))
        #expect(MeetingAppPill.state(paused: true, micMuted: false, systemAudio: .silent).systemAudioSilent)
        #expect(MeetingAppPill.state(paused: false, micMuted: false, systemAudio: .denied).systemAudioSilent)
    }

    @Test func menuLinesCarryTheTimer() {
        #expect(MeetingAppMenu.stopTitle(elapsed: 751) == "Stop notes (12:31)")
        #expect(MeetingAppMenu.statusLine(elapsed: 751, paused: false) == "Taking notes · 12:31")
        #expect(MeetingAppMenu.statusLine(elapsed: 3_725, paused: true) == "Notes paused · 1:02:05")
    }

    @Test func theBudgetReadsTheHourAndTheDay() {
        let v3 = WhisperUsage(model: .v3, billedSecondsLastHour: 900, requestsToday: 28)
        let turbo = WhisperUsage(model: .turbo, billedSecondsLastHour: 610, billedSecondsToday: 5_400)
        let notes = [ChatModelUsage(model: GroqEndpoint.meetingSmallModel, requestsToday: 99, tokensToday: 9_000),
                     ChatModelUsage(model: GroqEndpoint.meetingLargeModel, requestsToday: 12, tokensToday: 21_400)]
        let budget = MeetingAppBudget.state(v3: v3, turbo: turbo, notes: notes, limits: .freePlan,
                                            waitingUntil: at(300), now: origin)
        #expect(budget.lines.map(\.id) == [turbo.model.rawValue, v3.model.rawValue] + notes.map(\.model))
        #expect(budget.lines.map(\.requests.remaining) == [100, 72, 1, 88])
        #expect(budget.lines.map(\.fraction) == [0.75, 0.5, 0.99, 0.12])
        #expect(budget.waitingUntil == at(300))
        #expect(budget.resetsAt == HomeQuota.nextGroqMidnight(after: origin))
        let past = MeetingAppBudget.state(v3: v3, turbo: turbo, notes: [], limits: .freePlan,
                                          waitingUntil: at(-1), now: origin)
        #expect(past.waitingUntil == nil)
        #expect(past.lines.count == 2)
    }

    // MARK: Cards

    @Test func theCardBookFindsAnAppsOffersAndOneCallEnded() {
        var book = MeetingAppCardBook()
        let offer = UUID()
        let nudge = UUID()
        let ended = UUID()
        book.add(offer, .offer(zoom))
        book.add(nudge, .setupNudge(zoom))
        book.add(UUID(), .offer(meet))
        #expect(Set(book.offers(for: zoom.bundleID)) == [offer, nudge])
        #expect(!book.hasCallEnded)
        book.add(ended, .callEnded(zoom))
        #expect(book.hasCallEnded)
        #expect(book.ids { if case .callEnded = $0 { true } else { false } } == [ended])
        let removed = book.remove(ended)
        #expect(removed == .callEnded(zoom))
        #expect(book.kind(ended) == nil)
    }

    @Test func takeNotesSetsTheOtherOffersAsideUntilTheStartEnds() {
        var book = MeetingAppCardBook()
        let taken = UUID()
        let other = UUID()
        let nudge = UUID()
        let ended = UUID()
        book.add(taken, .offer(zoom))
        book.add(other, .offer(meet, micOff: true))
        book.add(nudge, .setupNudge(nil))
        book.add(ended, .callEnded(zoom))
        // The clicked card has closed and left the book by now.
        book.remove(taken)
        let setAside = book.parkOffers()
        #expect(setAside == [other])
        #expect(book.parking)
        #expect(book.kind(other) == nil)
        #expect(book.kind(nudge) != nil && book.kind(ended) != nil)
        // An offer that comes during the start waits with them; other cards show.
        let late = UUID()
        let lateParked = book.parkIfStarting(late, .offer(zoom))
        let nudgeParked = book.parkIfStarting(UUID(), .setupNudge(zoom))
        let consentParked = book.parkIfStarting(UUID(), .consent(message: "Hi", canUndo: false, copied: false))
        #expect(lateParked && !nudgeParked && !consentParked)
        // A withdrawn call takes its parked offer away.
        #expect(book.offers(for: meet.bundleID) == [other])
        #expect(Set(book.offers(for: zoom.bundleID)) == [late])
        let withdrawn = book.remove(late)
        #expect(withdrawn == .offer(zoom))
        // The start failed: the rest come back.
        let back = book.startEnded(started: false)
        #expect(back == [MeetingAppParkedCard(id: other, kind: .offer(meet, micOff: true))])
        #expect(!book.parking && book.parked.isEmpty)
        #expect(book.kind(other) == .offer(meet, micOff: true))
        // Without a start running, an offer shows.
        let afterwards = book.parkIfStarting(UUID(), .offer(zoom))
        #expect(!afterwards)
    }

    @Test func offersSetAsideGoWhenNotesStart() {
        var book = MeetingAppCardBook()
        let other = UUID()
        book.add(other, .offer(meet))
        let setAside = book.parkOffers()
        let lateParked = book.parkIfStarting(UUID(), .offer(zoom))
        #expect(setAside == [other] && lateParked)
        let back = book.startEnded(started: true)
        #expect(back.isEmpty)
        #expect(book.cards.isEmpty && book.parked.isEmpty && !book.parking)
        #expect(book.offers(for: meet.bundleID).isEmpty)
    }

    @Test func theBoundAppComingBackAsksAboutTheCallOnScreen() {
        var book = MeetingAppCardBook()
        let ended = UUID()
        let otherApp = UUID()
        book.add(ended, .callEnded(zoom))
        book.add(otherApp, .callEnded(meet))
        // On screen: it asks Same call, or a new one?
        #expect(book.callBack(zoom.bundleID, visible: ended) == [.ask(ended, zoom)])
        // Waiting unseen, behind another card or a take: it closes, as before.
        #expect(book.callBack(zoom.bundleID, visible: otherApp) == [.close(ended)])
        #expect(book.callBack(zoom.bundleID, visible: nil) == [.close(ended)])
        #expect(book.callBack("com.example.none", visible: ended).isEmpty)
        // Asked, it is Back in Zoom; leaving again turns it back into Call ended?.
        book.add(ended, .callReturned(zoom))
        #expect(book.returned(for: zoom.bundleID) == [ended])
        #expect(book.returned(for: meet.bundleID).isEmpty)
        #expect(book.callBack(zoom.bundleID, visible: ended).isEmpty)
        #expect(!book.ids { if case .callEnded(let app, _) = $0 { app == zoom } else { false } }.contains(ended))
    }

    @Test func cardButtonsAnswerTheDetectorFirst() {
        #expect(MeetingAppCardEffect.of(.start, on: .offer(zoom)) == .start(zoom))
        // Running out is no answer: the detector hears `expired`, never Not this call.
        #expect(MeetingAppCardEffect.of(.expired, on: .offer(zoom, micOff: true))
            == .answer(bundleID: zoom.bundleID, .expired))
        #expect(MeetingAppCardEffect.of(.notThisCall, on: .offer(zoom))
            == .answer(bundleID: zoom.bundleID, .notThisCall))
        #expect(MeetingAppCardEffect.of(.neverOffer(bundleID: zoom.bundleID), on: .offer(zoom))
            == .neverOffer(bundleID: zoom.bundleID))
        #expect(MeetingAppCardEffect.of(.setUp, on: .setupNudge(nil)) == .setUp(bundleID: nil))
        #expect(MeetingAppCardEffect.of(.expired, on: .setupNudge(zoom)) == .answer(bundleID: zoom.bundleID, .notNow))
        let consent = MeetingCardKind.consent(message: "Heads up", canUndo: true, copied: false)
        #expect(MeetingAppCardEffect.of(.copyMessage, on: consent) == .copyConsentMessage)
        #expect(MeetingAppCardEffect.of(.expired, on: consent) == .closeConsent)
        #expect(MeetingAppCardEffect.of(.undoStart, on: consent) == .undoStart)
        #expect(MeetingAppCardEffect.of(.keepGoing, on: .callEnded(zoom)) == .keepGoingAfterCallEnded)
        #expect(MeetingAppCardEffect.of(.expired, on: .callEnded(zoom)) == .stop)
        #expect(MeetingAppCardEffect.of(.sameCall, on: .callReturned(zoom)) == .sameCall)
        #expect(MeetingAppCardEffect.of(.expired, on: .callReturned(zoom)) == .sameCall)
        #expect(MeetingAppCardEffect.of(.newNote, on: .callReturned(meet)) == .newNote(meet))
        #expect(MeetingAppCardEffect.of(.keepGoing, on: .stillTakingNotes(silentMinutes: 15)) == .keepGoingAfterSilence)
        #expect(MeetingAppCardEffect.of(.expired, on: .mistakenStart) == .keep)
        #expect(MeetingAppCardEffect.of(.discard, on: .mistakenStart) == .discard)
        #expect(MeetingAppCardEffect.of(.resume, on: .sleptStopped(meetingTitle: "Standup")) == .resume)
        #expect(MeetingAppCardEffect.of(.expired, on: .sleptStopped(meetingTitle: "Standup")) == .nothing)
    }
}
