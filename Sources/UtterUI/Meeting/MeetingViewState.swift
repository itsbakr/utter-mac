import Foundation
import Observation
import UtterCore

// What the Notetaker's views show and what they can ask for (SPEC 14.16): the Notetaker page, Settings >
// Notetaker, the meeting window, the meeting pill and the cards. Values only, like every Hub page: the app builds
// them from the store and the recorder, the render tool from fixtures. Actions default to doing nothing.

// MARK: - Shared

/// A meeting's state as a chip in the Notetaker list and the meeting header.
public enum MeetingStatusChip: Sendable, Equatable {
    case recording
    case paused
    /// The transcript is still coming; minutes of audio left when known.
    case transcribing(minutesLeft: Int?)
    case summarizing
    case summaryReady
    /// Waiting for Groq's limits.
    case transcriptPaused(resumesAt: Date?)
    /// The call's audio was not recorded.
    case micOnly
    /// Yapnip quit or the Mac slept while recording; what was saved is kept.
    case interrupted
    case failed

    public var label: String {
        switch self {
        case .recording: "Recording"
        case .paused: "Paused"
        case .transcribing(let minutes?) where minutes > 0: "Transcribing, \(minutes) min left"
        case .transcribing: "Transcribing"
        case .summarizing: "Writing summary"
        case .summaryReady: "Summary ready"
        case .transcriptPaused(let at?): "Transcript paused until \(HubFormat.time(at))"
        case .transcriptPaused: "Transcript paused"
        case .micOnly: "Mic only"
        case .interrupted: "Interrupted"
        case .failed: "Couldn't finish"
        }
    }

    /// Recording shows the system red dot.
    public var isRecording: Bool { self == .recording }
}

/// Live meter levels and the recorded time, updated about 15 times a second while recording. An observable object
/// rather than a value, so only the meters and the timer redraw; renders pass fixed values.
@MainActor
@Observable
public final class MeetingLiveMeter {
    public var levels: TrackLevels
    /// Recorded seconds, pauses excluded.
    public var elapsed: TimeInterval

    public init(levels: TrackLevels = .silent, elapsed: TimeInterval = 0) {
        self.levels = levels
        self.elapsed = elapsed
    }
}

// MARK: - Notetaker page

/// The four rows of the setup card (SPEC 14.6), in order.
public enum NotetakerSetupStep: String, CaseIterable, Sendable {
    /// System Audio Recording: hears the other side.
    case systemAudio
    /// Microphone: hears you.
    case microphone
    /// "I'll tell people when I take notes".
    case consent
    /// Test both sides: play a sound and say a few words.
    case test
}

public enum SetupRowState: Sendable, Equatable {
    case done
    /// A button turns it on.
    case needsAction
    /// Refused before: only System Settings can change it.
    case denied
    case checking
}

/// "Test both sides": whether each track heard something.
public struct NotetakerTestResult: Sendable, Equatable {
    public enum Side: Sendable, Equatable {
        case untested, testing, working
        /// Heard nothing: the reason in one sentence.
        case blocked(String)
    }

    public var you: Side
    public var them: Side

    public init(you: Side = .untested, them: Side = .untested) {
        self.you = you
        self.them = them
    }

    public var passed: Bool { you == .working && them == .working }
}

/// The setup card that replaces the hero until both sides were heard once.
public struct NotetakerSetupState: Sendable, Equatable {
    public var systemAudio: SetupRowState
    public var microphone: SetupRowState
    public var consentAcknowledged: Bool
    public var test: NotetakerTestResult
    /// The test is running: the rows show live meters from `MeetingLiveMeter`.
    public var testing: Bool

    public init(systemAudio: SetupRowState, microphone: SetupRowState, consentAcknowledged: Bool,
                test: NotetakerTestResult = NotetakerTestResult(), testing: Bool = false) {
        self.systemAudio = systemAudio
        self.microphone = microphone
        self.consentAcknowledged = consentAcknowledged
        self.test = test
        self.testing = testing
    }

    public func state(of step: NotetakerSetupStep) -> SetupRowState {
        switch step {
        case .systemAudio: systemAudio
        case .microphone: microphone
        case .consent: consentAcknowledged ? .done : .needsAction
        case .test: test.passed ? .done : testing ? .checking : .needsAction
        }
    }

    public var isComplete: Bool { NotetakerSetupStep.allCases.allSatisfy { state(of: $0) == .done } }
}

/// The meeting being recorded, as the hero shows it.
public struct NotetakerLiveMeeting: Sendable, Equatable {
    public var id: MeetingID
    public var title: String
    public var startedAt: Date
    public var app: CallApp?
    public var paused: Bool

    public init(id: MeetingID, title: String, startedAt: Date, app: CallApp? = nil, paused: Bool = false) {
        self.id = id
        self.title = title
        self.startedAt = startedAt
        self.app = app
        self.paused = paused
    }
}

/// The plate hero: Start notes, the shortcut and the offer switch; while recording, the live meeting with Stop.
public struct NotetakerHeroState: Sendable, Equatable {
    /// ["⌃", "⌥", "M"]; nil when the shortcut is off.
    public var shortcutKeys: [String]?
    public var offerWhenCallStarts: Bool
    public var live: NotetakerLiveMeeting?

    public init(shortcutKeys: [String]?, offerWhenCallStarts: Bool, live: NotetakerLiveMeeting? = nil) {
        self.shortcutKeys = shortcutKeys
        self.offerWhenCallStarts = offerWhenCallStarts
        self.live = live
    }
}

/// One meeting in the list, newest first; the page groups rows by local day.
public struct MeetingListRow: Sendable, Equatable, Identifiable {
    public var id: MeetingID
    public var title: String
    /// The call app, for its real icon; nil shows the waveform tile of manual notes.
    public var app: CallApp?
    public var startedAt: Date
    /// Recorded seconds, pauses excluded.
    public var lengthSeconds: Double
    public var status: MeetingStatusChip?
    public var actionItems: Int

    public var isLive: Bool { status == .recording || status == .paused }

    public init(id: MeetingID, title: String, app: CallApp? = nil, startedAt: Date, lengthSeconds: Double,
                status: MeetingStatusChip? = nil, actionItems: Int = 0) {
        self.id = id
        self.title = title
        self.app = app
        self.startedAt = startedAt
        self.lengthSeconds = lengthSeconds
        self.status = status
        self.actionItems = actionItems
    }
}

/// The Groq budget card: honey while a meeting waits for quota.
public struct MeetingBudgetState: Sendable, Equatable {
    public var lines: [ModelBudget]
    /// Groq's next midnight (UTC) for the daily lines.
    public var resetsAt: Date?
    /// A meeting's transcript waits for the limits until then.
    public var waitingUntil: Date?

    public init(lines: [ModelBudget], resetsAt: Date? = nil, waitingUntil: Date? = nil) {
        self.lines = lines
        self.resetsAt = resetsAt
        self.waitingUntil = waitingUntil
    }

    public static let empty = MeetingBudgetState(lines: [])
}

/// A search result with the meeting it belongs to.
public struct NotetakerSearchHit: Sendable, Equatable, Identifiable {
    public var hit: MeetingSearchHit
    public var title: String
    public var startedAt: Date
    public var app: CallApp?

    public init(hit: MeetingSearchHit, title: String, startedAt: Date, app: CallApp? = nil) {
        self.hit = hit
        self.title = title
        self.startedAt = startedAt
        self.app = app
    }

    public var id: String { hit.id }
}

/// Results for the toolbar search across meetings.
public struct NotetakerSearchState: Sendable, Equatable {
    public var query: String
    public var hits: [NotetakerSearchHit]
    public var searching: Bool

    public init(query: String, hits: [NotetakerSearchHit] = [], searching: Bool = false) {
        self.query = query
        self.hits = hits
        self.searching = searching
    }
}

/// A calendar event the Up next card shows (later; v1 shows `.unavailable`).
public struct NotetakerCalendarEvent: Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var start: Date
    public var end: Date
    public var attendees: [String]

    public init(id: String, title: String, start: Date, end: Date, attendees: [String] = []) {
        self.id = id
        self.title = title
        self.start = start
        self.end = end
        self.attendees = attendees
    }
}

/// The calendar seam (SPEC 14.17): EventKit comes later.
public enum NotetakerCalendarState: Sendable, Equatable {
    /// No card.
    case unavailable
    /// "Connect calendar".
    case notConnected
    case events([NotetakerCalendarEvent])
}

/// Everything the Notetaker page shows.
public struct NotetakerPageState: Sendable, Equatable {
    public var now: Date
    /// Shown instead of the hero until setup is complete.
    public var setup: NotetakerSetupState?
    public var hero: NotetakerHeroState
    /// Newest first.
    public var meetings: [MeetingListRow]
    public var budget: MeetingBudgetState
    /// Nil when on-device transcription is disabled.
    public var speechStatus: MeetingSpeechStatus?
    /// Non-nil while the toolbar search has text.
    public var search: NotetakerSearchState?
    public var calendar: NotetakerCalendarState
    /// False until the first load ends (the page shows its placeholder).
    public var loaded: Bool
    /// The meeting just deleted, for the Undo line.
    public var deletedMeeting: MeetingListRow?
    /// A meeting to scroll to and flash (`HubModel.meetingReveal`).
    public var reveal: MeetingReveal?

    public init(now: Date, setup: NotetakerSetupState? = nil, hero: NotetakerHeroState, meetings: [MeetingListRow] = [],
                budget: MeetingBudgetState = .empty, search: NotetakerSearchState? = nil,
                calendar: NotetakerCalendarState = .unavailable, loaded: Bool = true, deletedMeeting: MeetingListRow? = nil,
                reveal: MeetingReveal? = nil, speechStatus: MeetingSpeechStatus? = .checking) {
        self.now = now
        self.setup = setup
        self.hero = hero
        self.meetings = meetings
        self.budget = budget
        self.search = search
        self.calendar = calendar
        self.loaded = loaded
        self.deletedMeeting = deletedMeeting
        self.reveal = reveal
        self.speechStatus = speechStatus
    }

    /// The page before anything loaded.
    public static func loading(now: Date) -> NotetakerPageState {
        NotetakerPageState(now: now, hero: NotetakerHeroState(shortcutKeys: nil, offerWhenCallStarts: false), loaded: false)
    }
}

/// What the Notetaker page can ask the app to do.
public struct NotetakerActions {
    /// Start notes from the Hub (the consent card still shows).
    public var startNotes: @MainActor () -> Void
    public var stopNotes: @MainActor () -> Void
    public var stopMeeting: @MainActor (MeetingID) -> Void
    public var openMeeting: @MainActor (MeetingID) -> Void
    /// Copy as Markdown.
    public var copyMeeting: @MainActor (MeetingID) -> Void
    public var deleteMeeting: @MainActor (MeetingID) -> Void
    public var undoDelete: @MainActor () -> Void
    public var setOfferWhenCallStarts: @MainActor (Bool) -> Void
    /// A setup row's button: turn on, open System Settings, acknowledge, run the test.
    public var setupAction: @MainActor (NotetakerSetupStep) -> Void
    /// Opens the meeting at the hit's time.
    public var openSearchHit: @MainActor (NotetakerSearchHit) -> Void
    public var connectCalendar: @MainActor () -> Void
    /// The reveal was scrolled to and flashed.
    public var revealHandled: @MainActor () -> Void
    public var open: @MainActor (HubRoute) -> Void
    /// The setup card's "What leaves your Mac": Groq's data controls page in the browser.
    public var openGroqDataControls: @MainActor () -> Void

    public init(startNotes: @escaping @MainActor () -> Void = {},
                stopNotes: @escaping @MainActor () -> Void = {},
                stopMeeting: @escaping @MainActor (MeetingID) -> Void = { _ in },
                openMeeting: @escaping @MainActor (MeetingID) -> Void = { _ in },
                copyMeeting: @escaping @MainActor (MeetingID) -> Void = { _ in },
                deleteMeeting: @escaping @MainActor (MeetingID) -> Void = { _ in },
                undoDelete: @escaping @MainActor () -> Void = {},
                setOfferWhenCallStarts: @escaping @MainActor (Bool) -> Void = { _ in },
                setupAction: @escaping @MainActor (NotetakerSetupStep) -> Void = { _ in },
                openSearchHit: @escaping @MainActor (NotetakerSearchHit) -> Void = { _ in },
                connectCalendar: @escaping @MainActor () -> Void = {},
                revealHandled: @escaping @MainActor () -> Void = {},
                open: @escaping @MainActor (HubRoute) -> Void = { _ in },
                openGroqDataControls: @escaping @MainActor () -> Void = {}) {
        self.startNotes = startNotes
        self.stopNotes = stopNotes
        self.stopMeeting = stopMeeting
        self.openMeeting = openMeeting
        self.copyMeeting = copyMeeting
        self.deleteMeeting = deleteMeeting
        self.undoDelete = undoDelete
        self.setOfferWhenCallStarts = setOfferWhenCallStarts
        self.setupAction = setupAction
        self.openSearchHit = openSearchHit
        self.connectCalendar = connectCalendar
        self.revealHandled = revealHandled
        self.open = open
        self.openGroqDataControls = openGroqDataControls
    }
}

// MARK: - Settings > Notetaker

/// Availability of the local English speech model for meetings.
public enum MeetingSpeechStatus: Sendable, Equatable {
    case checking, unsupported, needsDownload, downloading, downloadFailed, installed
}

public struct NotetakerSettingsData: Sendable, Equatable {
    public var speechStatus: MeetingSpeechStatus
    public var setup: NotetakerSetupState
    /// System Audio Recording, for its row and the Open System Settings button.
    public var systemAudio: PermissionState
    /// The meeting microphone pop-up, built with `Settings.notetaker.microphoneUID`; nil hides the row.
    public var microphone: MicrophoneChoices?
    /// The apps picked with "Never offer for {App}" on an offer card, with their names.
    public var neverOfferApps: [DenylistApp]
    public var budget: MeetingBudgetState
    public var meetingCount: Int
    /// Disk used by meeting audio, in bytes.
    public var audioBytes: Int64
    /// A line after Delete ("Meetings deleted").
    public var deleteMessage: String?

    public init(setup: NotetakerSetupState = NotetakerSetupState(systemAudio: .needsAction, microphone: .needsAction,
                                                                   consentAcknowledged: false),
                systemAudio: PermissionState = .askable, microphone: MicrophoneChoices? = nil,
                neverOfferApps: [DenylistApp] = [], budget: MeetingBudgetState = .empty, meetingCount: Int = 0,
                audioBytes: Int64 = 0, deleteMessage: String? = nil, speechStatus: MeetingSpeechStatus = .checking) {
        self.speechStatus = speechStatus
        self.setup = setup
        self.systemAudio = systemAudio
        self.microphone = microphone
        self.neverOfferApps = neverOfferApps
        self.budget = budget
        self.meetingCount = meetingCount
        self.audioBytes = audioBytes
        self.deleteMessage = deleteMessage
    }
}

// MARK: - Meeting window

public enum MeetingTab: String, CaseIterable, Sendable {
    case thoughts, transcript, summary

    public var title: String {
        switch self {
        case .thoughts: "My thoughts"
        case .transcript: "Transcript"
        case .summary: "Summary"
        }
    }
}

/// Recording controls while live; length, Copy and Export after Stop.
public enum MeetingPhase: Sendable, Equatable {
    case recording(paused: Bool, micMuted: Bool)
    case stopped

    public var isLive: Bool { self != .stopped }
}

public struct MeetingHeaderState: Sendable, Equatable {
    public var title: String
    public var titleSource: MeetingTitleSource
    public var startedAt: Date
    public var app: CallApp?
    public var people: [String]
    public var phase: MeetingPhase
    /// Recorded seconds; while recording the timer reads `MeetingLiveMeter.elapsed` instead.
    public var lengthSeconds: Double
    public var status: MeetingStatusChip?
    /// Seconds of speech not yet in the transcript ("Transcript 30 s behind"); nil when caught up.
    public var transcriptBehindSeconds: Int?
    /// The audio files still exist (Play from here, Show audio in Finder).
    public var audioKept: Bool

    public init(title: String, titleSource: MeetingTitleSource = .auto, startedAt: Date, app: CallApp? = nil,
                people: [String] = [], phase: MeetingPhase, lengthSeconds: Double = 0, status: MeetingStatusChip? = nil,
                transcriptBehindSeconds: Int? = nil, audioKept: Bool = true) {
        self.title = title
        self.titleSource = titleSource
        self.startedAt = startedAt
        self.app = app
        self.people = people
        self.phase = phase
        self.lengthSeconds = lengthSeconds
        self.status = status
        self.transcriptBehindSeconds = transcriptBehindSeconds
        self.audioKept = audioKept
    }
}

/// One banner under the header; the window shows the first of `MeetingWindowState.banners` (most urgent first).
public enum MeetingBanner: Sendable, Equatable, Identifiable {
    case captureStorage(MeetingStorageProblem)
    case captureMicrophone(MeetingMicProblem)
    case captureDropouts(count: Int)
    case captureFilesRestored(count: Int)
    /// "Let everyone know you're taking notes." with Copy message and Got it, for the first minute when the
    /// consent card is off.
    case consent(message: String)
    /// The tap delivers silence while other apps play sound: Fix.
    case systemAudioSilent
    /// System Audio Recording is off or refused: "You're recording your mic only".
    case micOnly
    /// Groq's limits: the transcript resumes then; `daily` when it is the day's limit.
    case quotaPaused(daily: Bool, resumesAt: Date?)
    case offline
    /// The Groq key is missing or refused.
    case groqKeyProblem
    /// "Using speakers? Headphones give a cleaner transcript."
    case speakers
    /// The length cap is near: Keep going adds an hour.
    case capWarning(minutesLeft: Int)
    /// Recovered after Yapnip quit or the Mac slept during the meeting.
    case recovered
    /// Parts were transcribed on this Mac (v1.1): Improve transcript.
    case onDeviceQuality

    public var id: String {
        switch self {
        case .captureStorage(let problem):
            switch problem {
            case .filesRemoved: "captureFilesRemoved"
            case .syncFailed: "captureSyncFailed"
            case .finalSizeFailed: "captureFinalSizeFailed"
            case .writeFailing: "captureWriteFailing"
            case .low: "captureLowSpace"
            }
        case .captureMicrophone(let problem):
            switch problem {
            case .notAllowed: "captureMicNotAllowed"
            case .notRunning: "captureMicNotRunning"
            case .silent: "captureMicSilent"
            }
        case .captureDropouts(let count): "captureDropouts-\(count)"
        case .captureFilesRestored(let count): "captureFilesRestored-\(count)"
        case .consent: "consent"
        case .systemAudioSilent: "systemAudioSilent"
        case .micOnly: "micOnly"
        case .quotaPaused: "quotaPaused"
        case .offline: "offline"
        case .groqKeyProblem: "groqKeyProblem"
        case .speakers: "speakers"
        case .capWarning: "capWarning"
        case .recovered: "recovered"
        case .onDeviceQuality: "onDeviceQuality"
        }
    }
}

public enum MeetingBannerAction: Sendable, Equatable {
    case copyMessage
    case gotIt
    case fix
    case fixMicrophone
    case openRecordingSettings
    case openSettings
    case retryNow
    case keepGoing
    case improveTranscript
    case dismiss
}

/// An enhancement shown under one of My thoughts' lines (SPEC 14.11).
public struct EnhancedNoteLine: Sendable, Equatable {
    public var addition: String
    public var cites: [Citation]
    /// The line changed after it was enhanced.
    public var stale: Bool

    public init(addition: String, cites: [Citation], stale: Bool = false) {
        self.addition = addition
        self.cites = cites
        self.stale = stale
    }
}

/// One line of My thoughts as the Enhanced view shows it.
public struct MeetingThoughtLine: Sendable, Equatable, Identifiable {
    public var id: String
    public var text: String
    /// Meeting time the line was typed at.
    public var ms: Int?
    public var enhancement: EnhancedNoteLine?
    /// A topic the notes never mention ("Topics you didn't note"), listed after the user's lines; its text is not
    /// shown, only its addition.
    public var uncovered: Bool = false

    public init(id: String, text: String, ms: Int? = nil, enhancement: EnhancedNoteLine? = nil, uncovered: Bool = false) {
        self.id = id
        self.text = text
        self.ms = ms
        self.enhancement = enhancement
        self.uncovered = uncovered
    }
}

/// My thoughts: the editor (an app view in the window's `editor` slot) or, with Enhanced on, the lines with
/// their additions.
public struct MeetingThoughtsState: Sendable, Equatable {
    public var lines: [MeetingThoughtLine]
    /// Enhancements exist: the Enhanced toggle shows.
    public var canShowEnhanced: Bool
    public var showEnhanced: Bool
    public var enhancing: Bool
    public var saveFailed: Bool

    public init(lines: [MeetingThoughtLine] = [], canShowEnhanced: Bool = false, showEnhanced: Bool = false,
                enhancing: Bool = false, saveFailed: Bool = false) {
        self.lines = lines
        self.canShowEnhanced = canShowEnhanced
        self.showEnhanced = showEnhanced
        self.enhancing = enhancing
        self.saveFailed = saveFailed
    }
}

/// The Transcript tab.
public struct MeetingTranscriptState: Sendable, Equatable {
    /// Turns, marks and gaps in time order (`TranscriptAssembler`), visible lines only unless `showHidden`.
    public var items: [TranscriptItem]
    /// Echo and hallucination lines hidden ("2 echo lines hidden", Show).
    public var hiddenCount: Int
    public var showHidden: Bool
    /// Recording: the list follows new lines until the user scrolls up.
    public var live: Bool
    /// The meeting is being transcribed (chunks pending).
    public var pending: Bool

    public init(items: [TranscriptItem] = [], hiddenCount: Int = 0, showHidden: Bool = false, live: Bool = false,
                pending: Bool = false) {
        self.items = items
        self.hiddenCount = hiddenCount
        self.showHidden = showHidden
        self.live = live
        self.pending = pending
    }
}

/// One step of the summary's progress list.
public struct SummaryProgressStep: Sendable, Equatable, Identifiable {
    public enum State: Sendable, Equatable { case waiting, running, done }

    public var id: String
    public var title: String
    public var state: State

    public init(id: String, title: String, state: State) {
        self.id = id
        self.title = title
        self.state = state
    }
}

/// The Summary tab.
public struct MeetingSummaryState: Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        /// Recording, or too little transcript yet: Summarize now when possible.
        case notStarted(canSummarizeNow: Bool)
        /// Waiting for the transcript or for Groq's limits; one sentence why.
        case waiting(String)
        case generating([SummaryProgressStep])
        case ready
        /// One sentence; Regenerate tries again.
        case failed(String)
    }

    public var phase: Phase
    /// The summary, once written.
    public var doc: MeetingSummaryDoc?
    /// The summary as stored (the summary artifact's Markdown, without the action items), which Edit starts from.
    public var markdown: String?
    /// The user's edited Markdown, shown instead of `doc` once edited.
    public var editedMarkdown: String?
    public var actionItems: [ActionItem]
    /// The transcript or notes changed after the summary was written: "Update summary".
    public var outdated: Bool
    /// The summary was written from only part of the call.
    public var partial: Bool
    /// A failed update when a previous summary is still available.
    public var updateFailure: String?

    public init(phase: Phase, doc: MeetingSummaryDoc? = nil, markdown: String? = nil, editedMarkdown: String? = nil,
                actionItems: [ActionItem] = [], outdated: Bool = false, partial: Bool = false,
                updateFailure: String? = nil) {
        self.phase = phase
        self.doc = doc
        self.markdown = markdown
        self.editedMarkdown = editedMarkdown
        self.actionItems = actionItems
        self.outdated = outdated
        self.partial = partial
        self.updateFailure = updateFailure
    }
}

/// A skill in the "/" menu (SPEC 14.13).
public struct MeetingSkillItem: Sendable, Equatable, Identifiable {
    /// The slash name: "email" for /email.
    public var slash: String
    public var title: String
    public var detail: String
    public var symbol: String

    public init(slash: String, title: String, detail: String, symbol: String) {
        self.slash = slash
        self.title = title
        self.detail = detail
        self.symbol = symbol
    }

    public var id: String { slash }
}

/// The chips beside the Ask field.
public enum MeetingAskChip: String, CaseIterable, Sendable {
    case whatDidIMiss, suggestQuestions

    public var title: String {
        switch self {
        case .whatDidIMiss: "What did I miss?"
        case .suggestQuestions: "Suggest questions"
        }
    }
}

/// An answer card above the Ask bar.
public struct MeetingAnswerCard: Sendable, Equatable, Identifiable {
    public var id: UUID
    public var question: String
    /// The skill's slash name, when the ask ran a skill.
    public var skill: String?
    /// Markdown; nil while the answer is pending.
    public var markdown: String?
    public var citations: [Citation]
    /// The meeting did not cover the question.
    public var notEnough: Bool
    /// Citations were given but none could be checked.
    public var sourcesUnchecked: Bool
    /// One sentence when the ask failed.
    public var failure: String?
    public var createdAt: Date

    public init(id: UUID = UUID(), question: String, skill: String? = nil, markdown: String? = nil,
                citations: [Citation] = [], notEnough: Bool = false, sourcesUnchecked: Bool = false,
                failure: String? = nil, createdAt: Date) {
        self.id = id
        self.question = question
        self.skill = skill
        self.markdown = markdown
        self.citations = citations
        self.notEnough = notEnough
        self.sourcesUnchecked = sourcesUnchecked
        self.failure = failure
        self.createdAt = createdAt
    }

    public var isPending: Bool { markdown == nil && failure == nil }

    /// A saved ask, as a card.
    public init(_ ask: AskRecord, failure: String? = nil) {
        self.init(id: ask.id, question: ask.question, skill: ask.skill, markdown: ask.answer, citations: ask.citations,
                  notEnough: !ask.enough, sourcesUnchecked: !ask.sourcesChecked, failure: failure,
                  createdAt: ask.createdAt)
    }
}

/// The Ask bar and its answers.
public struct MeetingAskState: Sendable, Equatable {
    /// Newest last; the newest shows open above the bar, older ones under a disclosure.
    public var cards: [MeetingAnswerCard]
    public var skills: [MeetingSkillItem]
    public var chips: [MeetingAskChip]
    /// Suggested questions, after Suggest questions.
    public var suggestions: [String]
    /// Asks are possible (a transcript exists and a Groq key is set).
    public var enabled: Bool

    public init(cards: [MeetingAnswerCard] = [], skills: [MeetingSkillItem] = [], chips: [MeetingAskChip] = MeetingAskChip.allCases,
                suggestions: [String] = [], enabled: Bool = true) {
        self.cards = cards
        self.skills = skills
        self.chips = chips
        self.suggestions = suggestions
        self.enabled = enabled
    }
}

/// "Saved on this Mac · Audio kept 7 days · Yapnip can make mistakes."
public struct MeetingFooterState: Sendable, Equatable {
    public var audioRetention: MeetingAudioRetention
    /// The audio was already deleted.
    public var audioDeleted: Bool
    public var gapAudioDeadline: Date?

    public init(audioRetention: MeetingAudioRetention, audioDeleted: Bool = false, gapAudioDeadline: Date? = nil) {
        self.audioRetention = audioRetention
        self.audioDeleted = audioDeleted
        self.gapAudioDeadline = gapAudioDeadline
    }
}

/// Everything the meeting window shows except My thoughts' editor (a slot the app fills) and the live meters.
public struct MeetingWindowState: Sendable, Equatable {
    public var id: MeetingID
    public var now: Date
    public var header: MeetingHeaderState
    /// Most urgent first; the window shows the first.
    public var banners: [MeetingBanner]
    public var tab: MeetingTab
    public var thoughts: MeetingThoughtsState
    public var transcript: MeetingTranscriptState
    public var summary: MeetingSummaryState
    public var ask: MeetingAskState
    public var footer: MeetingFooterState
    /// A transcript time to scroll to and flash (a citation chip was clicked).
    public var jump: Int?
    public var playingAudio: Bool

    public init(id: MeetingID, now: Date, header: MeetingHeaderState, banners: [MeetingBanner] = [],
                tab: MeetingTab = .thoughts, thoughts: MeetingThoughtsState = MeetingThoughtsState(),
                transcript: MeetingTranscriptState = MeetingTranscriptState(),
                summary: MeetingSummaryState = MeetingSummaryState(phase: .notStarted(canSummarizeNow: false)),
                ask: MeetingAskState = MeetingAskState(), footer: MeetingFooterState, jump: Int? = nil,
                playingAudio: Bool = false) {
        self.id = id
        self.now = now
        self.header = header
        self.banners = banners
        self.tab = tab
        self.thoughts = thoughts
        self.transcript = transcript
        self.summary = summary
        self.ask = ask
        self.footer = footer
        self.jump = jump
        self.playingAudio = playingAudio
    }
}

/// What the meeting window can ask the app to do.
public struct MeetingWindowActions {
    public var rename: @MainActor (String) -> Void
    public var selectTab: @MainActor (MeetingTab) -> Void
    public var pause: @MainActor (Bool) -> Void
    public var muteMicrophone: @MainActor (Bool) -> Void
    public var stop: @MainActor () -> Void
    public var banner: @MainActor (MeetingBanner, MeetingBannerAction) -> Void
    public var setShowEnhanced: @MainActor (Bool) -> Void
    public var setShowHidden: @MainActor (Bool) -> Void
    /// Renames every line of a track ("Them" to "Ana").
    public var renameSpeaker: @MainActor (Track, String) -> Void
    public var copyLine: @MainActor (Int64) -> Void
    /// Plays the kept audio from a transcript time.
    public var playFrom: @MainActor (Int) -> Void
    public var stopPlaying: @MainActor () -> Void
    /// Erases a line's text and bumps the revision.
    public var deleteLine: @MainActor (Int64) -> Void
    public var retryGap: @MainActor (ChunkID) -> Void
    /// A citation chip: show the transcript at that time.
    public var jumpTo: @MainActor (Int) -> Void
    public var jumpHandled: @MainActor () -> Void
    public var setActionItemDone: @MainActor (UUID, Bool) -> Void
    public var editSummary: @MainActor (String) -> Void
    public var regenerateSummary: @MainActor () -> Void
    public var summarizeNow: @MainActor () -> Void
    /// A question, or a skill with its slash name and the rest of the line.
    public var ask: @MainActor (_ question: String, _ skill: String?) -> Void
    public var askChip: @MainActor (MeetingAskChip) -> Void
    public var copyAnswer: @MainActor (UUID) -> Void
    /// Insert at the cursor of My thoughts.
    public var insertAnswer: @MainActor (UUID) -> Void
    public var copyMeeting: @MainActor (_ summaryOnly: Bool) -> Void
    public var exportMeeting: @MainActor () -> Void
    public var deleteMeeting: @MainActor () -> Void
    public var showAudioInFinder: @MainActor () -> Void
    public var improveTranscript: @MainActor () -> Void

    public init(rename: @escaping @MainActor (String) -> Void = { _ in },
                selectTab: @escaping @MainActor (MeetingTab) -> Void = { _ in },
                pause: @escaping @MainActor (Bool) -> Void = { _ in },
                muteMicrophone: @escaping @MainActor (Bool) -> Void = { _ in },
                stop: @escaping @MainActor () -> Void = {},
                banner: @escaping @MainActor (MeetingBanner, MeetingBannerAction) -> Void = { _, _ in },
                setShowEnhanced: @escaping @MainActor (Bool) -> Void = { _ in },
                setShowHidden: @escaping @MainActor (Bool) -> Void = { _ in },
                renameSpeaker: @escaping @MainActor (Track, String) -> Void = { _, _ in },
                copyLine: @escaping @MainActor (Int64) -> Void = { _ in },
                playFrom: @escaping @MainActor (Int) -> Void = { _ in },
                stopPlaying: @escaping @MainActor () -> Void = {},
                deleteLine: @escaping @MainActor (Int64) -> Void = { _ in },
                retryGap: @escaping @MainActor (ChunkID) -> Void = { _ in },
                jumpTo: @escaping @MainActor (Int) -> Void = { _ in },
                jumpHandled: @escaping @MainActor () -> Void = {},
                setActionItemDone: @escaping @MainActor (UUID, Bool) -> Void = { _, _ in },
                editSummary: @escaping @MainActor (String) -> Void = { _ in },
                regenerateSummary: @escaping @MainActor () -> Void = {},
                summarizeNow: @escaping @MainActor () -> Void = {},
                ask: @escaping @MainActor (String, String?) -> Void = { _, _ in },
                askChip: @escaping @MainActor (MeetingAskChip) -> Void = { _ in },
                copyAnswer: @escaping @MainActor (UUID) -> Void = { _ in },
                insertAnswer: @escaping @MainActor (UUID) -> Void = { _ in },
                copyMeeting: @escaping @MainActor (Bool) -> Void = { _ in },
                exportMeeting: @escaping @MainActor () -> Void = {},
                deleteMeeting: @escaping @MainActor () -> Void = {},
                showAudioInFinder: @escaping @MainActor () -> Void = {},
                improveTranscript: @escaping @MainActor () -> Void = {}) {
        self.rename = rename
        self.selectTab = selectTab
        self.pause = pause
        self.muteMicrophone = muteMicrophone
        self.stop = stop
        self.banner = banner
        self.setShowEnhanced = setShowEnhanced
        self.setShowHidden = setShowHidden
        self.renameSpeaker = renameSpeaker
        self.copyLine = copyLine
        self.playFrom = playFrom
        self.stopPlaying = stopPlaying
        self.deleteLine = deleteLine
        self.retryGap = retryGap
        self.jumpTo = jumpTo
        self.jumpHandled = jumpHandled
        self.setActionItemDone = setActionItemDone
        self.editSummary = editSummary
        self.regenerateSummary = regenerateSummary
        self.summarizeNow = summarizeNow
        self.ask = ask
        self.askChip = askChip
        self.copyAnswer = copyAnswer
        self.insertAnswer = insertAnswer
        self.copyMeeting = copyMeeting
        self.exportMeeting = exportMeeting
        self.deleteMeeting = deleteMeeting
        self.showAudioInFinder = showAudioInFinder
        self.improveTranscript = improveTranscript
    }
}

// MARK: - Meeting pill

/// The pill while notes are being taken: red dot, timer and two mini meters (levels and time from
/// `MeetingLiveMeter`). A dictation take shows the normal pill meanwhile.
public struct MeetingPillState: Sendable, Equatable {
    public var paused: Bool
    public var micMuted: Bool
    /// The call's audio is silent or off: the Them meter shows a slash.
    public var systemAudioSilent: Bool
    public var captureProblem: Bool

    public init(paused: Bool = false, micMuted: Bool = false, systemAudioSilent: Bool = false,
                captureProblem: Bool = false) {
        self.paused = paused
        self.micMuted = micMuted
        self.systemAudioSilent = systemAudioSilent
        self.captureProblem = captureProblem
    }
}

public struct MeetingPillActions {
    /// A click: open the meeting window.
    public var open: @MainActor () -> Void
    public var pause: @MainActor (Bool) -> Void
    public var muteMicrophone: @MainActor (Bool) -> Void
    public var stop: @MainActor () -> Void

    public init(open: @escaping @MainActor () -> Void = {}, pause: @escaping @MainActor (Bool) -> Void = { _ in },
                muteMicrophone: @escaping @MainActor (Bool) -> Void = { _ in }, stop: @escaping @MainActor () -> Void = {}) {
        self.open = open
        self.pause = pause
        self.muteMicrophone = muteMicrophone
        self.stop = stop
    }
}

// MARK: - Cards

/// The cards in the top right corner (SPEC 14.2 to 14.5). One shows at a time, and none while a dictation take
/// listens: they wait with their countdowns paused.
public enum MeetingCardKind: Sendable, Equatable {
    /// "Take notes?" for a call that just started. `micOff` when the call was found by its sound and its page or
    /// meeting window, with nothing of the app on the mic (a webinar, or a call joined muted).
    case offer(CallApp, micOff: Bool = false)
    /// Once, before setup: "Yapnip can take notes in calls".
    case setupNudge(CallApp?)
    /// Every start: the consent message to copy. `canUndo` for shortcut and voice starts.
    case consent(message: String, canUndo: Bool, copied: Bool)
    /// The call seems over: its app left the mic or the output, or its meeting window closed (SPEC 14.4).
    case callEnded(CallApp, countsDown: Bool = true)
    /// "Back in {App}": the app came back while Call ended? showed, which may be the same call or the next one in
    /// the same app (SPEC 14.4).
    case callReturned(CallApp)
    /// No speech on either track for the silence setting.
    case stillTakingNotes(silentMinutes: Int)
    /// After Stop: too little was said to keep.
    case mistakenStart
    /// The Mac slept during notes: they stopped.
    case sleptStopped(meetingTitle: String, callEnded: Bool = false)

    /// Higher shows first; a lower card waits until the higher one closes. An offer waits only for the cards of a
    /// meeting being recorded, never for the slept card or Started by mistake?, so a new call is offered at once.
    public var priority: Int {
        switch self {
        case .callEnded, .callReturned, .stillTakingNotes: 6
        case .consent: 5
        case .offer: 4
        case .mistakenStart: 3
        case .sleptStopped: 2
        case .setupNudge: 1
        }
    }
}

/// A card's countdown bar; hover pauses it.
public struct MeetingCountdown: Sendable, Equatable {
    public var total: TimeInterval
    public var remaining: TimeInterval
    public var paused: Bool

    public init(total: TimeInterval, remaining: TimeInterval, paused: Bool = false) {
        self.total = total
        self.remaining = remaining
        self.paused = paused
    }

    public var fraction: Double { total > 0 ? max(0, min(1, remaining / total)) : 0 }
}

public struct MeetingCardState: Sendable, Equatable, Identifiable {
    public var id: UUID
    public var kind: MeetingCardKind
    public var countdown: MeetingCountdown?

    public init(id: UUID = UUID(), kind: MeetingCardKind, countdown: MeetingCountdown? = nil) {
        self.id = id
        self.kind = kind
        self.countdown = countdown
    }
}

/// A card's buttons, plus `expired` when its countdown ends and `hovering` while the pointer is over it.
public enum MeetingCardAction: Sendable, Equatable {
    case start
    case notThisCall
    case neverOffer(bundleID: String)
    case setUp
    case notNow
    case copyMessage
    case gotIt
    case undoStart
    case keepGoing
    case stopNow
    /// Back in {App}: the same call, so this note goes on.
    case sameCall
    /// Back in {App}: a new call, so this note stops and a new one starts.
    case newNote
    case keep
    case discard
    case resume
    case done
    case expired
    case hovering(Bool)
}

public struct MeetingCardActions {
    public var perform: @MainActor (_ card: UUID, _ action: MeetingCardAction) -> Void

    public init(perform: @escaping @MainActor (UUID, MeetingCardAction) -> Void = { _, _ in }) {
        self.perform = perform
    }
}
