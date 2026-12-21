import Foundation
import UtterCore

/// The Notetaker's view state as the app builds it from the stores, the recorder and the engines (SPEC 14.16):
/// pure functions, so the app's glue stays thin and MeetingAppViewStateTests checks the decisions. Each enum builds
/// one part: the setup rows, the status chips, the window's banners, header, My thoughts and Summary tab, the pill,
/// the menu lines, the Groq budget and the skills menu.

// MARK: - Setup

/// The setup rows of the Notetaker page and Settings > Notetaker (SPEC 14.3, 14.6).
public enum MeetingAppSetup {
    /// A permission's row: done when granted, denied after a refusal, checking while its request runs. System Audio
    /// Recording that TCC cannot report counts as done once both sides were heard.
    public static func row(_ permission: MeetingAppPermission, verified: Bool, asking: Bool) -> SetupRowState {
        if asking { return .checking }
        switch permission {
        case .granted: return .done
        case .denied: return .denied
        case .notAsked: return .needsAction
        case .unknown: return verified ? .done : .needsAction
        }
    }

    /// The test row: a test that ran this session, else "working" on both sides once a test ever passed.
    public static func test(ran: NotetakerTestResult?, verified: Bool) -> NotetakerTestResult {
        if let ran, ran.you != .untested || ran.them != .untested { return ran }
        return verified ? NotetakerTestResult(you: .working, them: .working) : NotetakerTestResult()
    }

    public static func state(settings: NotetakerSettings, microphone: MeetingAppPermission,
                             systemAudio: MeetingAppPermission, askingMicrophone: Bool = false,
                             askingSystemAudio: Bool = false, test ran: NotetakerTestResult? = nil,
                             testing: Bool = false) -> NotetakerSetupState {
        let verified = settings.bothSidesVerifiedAt != nil
        var result = test(ran: ran, verified: verified)
        if testing { result = NotetakerTestResult(you: .testing, them: .testing) }
        return NotetakerSetupState(systemAudio: row(systemAudio, verified: verified, asking: askingSystemAudio),
                                   microphone: row(microphone, verified: verified, asking: askingMicrophone),
                                   consentAcknowledged: settings.consentAcknowledged, test: result, testing: testing)
    }

    /// System Audio Recording for its Settings row: askable until refused, then only System Settings can change it.
    public static func permissionState(_ permission: MeetingAppPermission, verified: Bool) -> PermissionState {
        switch permission {
        case .granted: .allowed
        case .notAsked: .askable
        case .denied: .needed
        case .unknown: verified ? .allowed : .askable
        }
    }
}

// MARK: - Status chips

/// A meeting's chip in the Notetaker list and the window header (SPEC 14.16).
public enum MeetingAppStatus {
    /// `waitingUntil` is when Groq's limits let the transcript go on, while they hold it.
    public static func chip(_ meeting: MeetingRecord, waitingUntil: Date? = nil, now: Date) -> MeetingStatusChip? {
        switch meeting.state {
        case .recording: return .recording
        case .paused: return .paused
        case .transcribing:
            if let until = waitingUntil, until > now { return .transcriptPaused(resumesAt: until) }
            return .transcribing(minutesLeft: minutesLeft(pendingSeconds: meeting.pendingSeconds))
        case .summarizing: return .summarizing
        case .ready: return isMicOnly(meeting) ? .micOnly : .summaryReady
        case .interrupted: return .interrupted
        case .failed: return .failed
        }
    }

    /// Minutes of audio still to transcribe, rounded up; nil when unknown or none.
    public static func minutesLeft(pendingSeconds: Double) -> Int? {
        guard pendingSeconds.isFinite, pendingSeconds > 0 else { return nil }
        return Int((pendingSeconds / 60).rounded(.up))
    }

    /// The call's audio was not recorded.
    public static func isMicOnly(_ meeting: MeetingRecord) -> Bool {
        meeting.systemAudio == .denied || meeting.systemAudio == .off
    }

    /// The Notetaker list row.
    public static func row(_ meeting: MeetingRecord, actionItems: Int, waitingUntil: Date? = nil,
                           now: Date) -> MeetingListRow {
        MeetingListRow(id: meeting.id, title: meeting.title, app: meeting.app, startedAt: meeting.startedAt,
                       lengthSeconds: Double(meeting.recordedMs) / 1_000,
                       status: chip(meeting, waitingUntil: waitingUntil, now: now), actionItems: actionItems)
    }

    /// The sidebar's "2 transcribing": meetings with chunks still pending, the one being recorded left out.
    public static func transcribingCount(backlogs: [MeetingID: Int], recording: MeetingID?) -> Int {
        backlogs.filter { $0.key != recording && $0.value > 0 }.count
    }
}

// MARK: - Window

/// What the window's banners are built from (SPEC 14.16).
public struct MeetingAppBannerInput: Sendable, Equatable {
    public var live: Bool
    public var systemAudio: SystemAudioStatus
    /// The consent message while the first-minute banner shows (reminders off); nil otherwise.
    public var consentMessage: String?
    /// The Groq key is missing or refused.
    public var keyProblem: Bool
    /// Why the transcriber waits, and until when; only for a meeting whose transcript is still coming.
    public var wait: MeetingWaitReason?
    public var waitUntil: Date?
    public var capWarningMinutes: Int?
    public var recovered: Bool
    /// The output is the speakers (`headphones == false`) and the hint was not dismissed.
    public var speakers: Bool
    /// Banner IDs the user closed in this window.
    public var dismissed: Set<String>
    public var storage: MeetingStorageProblem?
    public var microphone: MeetingMicProblem?
    public var dropouts: Int
    public var restoredFiles: Int

    public init(live: Bool, systemAudio: SystemAudioStatus = .ok, consentMessage: String? = nil, keyProblem: Bool = false,
                wait: MeetingWaitReason? = nil, waitUntil: Date? = nil, capWarningMinutes: Int? = nil,
                recovered: Bool = false, speakers: Bool = false, dismissed: Set<String> = [],
                storage: MeetingStorageProblem? = nil, microphone: MeetingMicProblem? = nil,
                dropouts: Int = 0, restoredFiles: Int = 0) {
        self.live = live
        self.systemAudio = systemAudio
        self.consentMessage = consentMessage
        self.keyProblem = keyProblem
        self.wait = wait
        self.waitUntil = waitUntil
        self.capWarningMinutes = capWarningMinutes
        self.recovered = recovered
        self.speakers = speakers
        self.dismissed = dismissed
        self.storage = storage
        self.microphone = microphone
        self.dropouts = dropouts
        self.restoredFiles = restoredFiles
    }
}

public enum MeetingAppWindow {
    /// The banners, most urgent first (`MeetingWindowText.ordered`), without the ones closed.
    public static func banners(_ input: MeetingAppBannerInput, now: Date) -> [MeetingBanner] {
        var banners: [MeetingBanner] = []
        if let storage = input.storage { banners.append(.captureStorage(storage)) }
        if input.live {
            if let microphone = input.microphone { banners.append(.captureMicrophone(microphone)) }
            if input.dropouts > 0 { banners.append(.captureDropouts(count: input.dropouts)) }
            if input.restoredFiles > 0 { banners.append(.captureFilesRestored(count: input.restoredFiles)) }
        }
        if input.live, input.systemAudio == .silent { banners.append(.systemAudioSilent) }
        if let message = input.consentMessage { banners.append(.consent(message: message)) }
        if input.keyProblem || input.wait == .keyProblem { banners.append(.groqKeyProblem) }
        switch input.wait {
        case .hourlyLimit?, .dailyLimit?:
            if input.waitUntil.map({ $0 > now }) ?? true {
                banners.append(.quotaPaused(daily: input.wait == .dailyLimit, resumesAt: input.waitUntil))
            }
        case .offline?: banners.append(.offline)
        case .keyProblem?, nil: break
        }
        if let minutes = input.capWarningMinutes { banners.append(.capWarning(minutesLeft: minutes)) }
        if input.systemAudio == .denied || input.systemAudio == .off { banners.append(.micOnly) }
        if input.recovered { banners.append(.recovered) }
        if input.live, input.speakers { banners.append(.speakers) }
        return MeetingWindowText.ordered(banners.filter { !input.dismissed.contains($0.id) })
    }

    /// The header: live controls while recording, length and status after Stop.
    public static func header(_ meeting: MeetingRecord, live: (paused: Bool, micMuted: Bool)?, behindSeconds: Int?,
                              waitingUntil: Date? = nil, now: Date) -> MeetingHeaderState {
        let phase: MeetingPhase = live.map { .recording(paused: $0.paused, micMuted: $0.micMuted) } ?? .stopped
        var meeting = meeting
        if let live { meeting.state = live.paused ? .paused : .recording }
        return MeetingHeaderState(title: meeting.title, titleSource: meeting.titleSource, startedAt: meeting.startedAt,
                                  app: meeting.app, people: meeting.attendees, phase: phase,
                                  lengthSeconds: Double(meeting.recordedMs) / 1_000,
                                  status: MeetingAppStatus.chip(meeting, waitingUntil: waitingUntil, now: now),
                                  transcriptBehindSeconds: live == nil ? nil : behindSeconds.flatMap { $0 > 0 ? $0 : nil },
                                  audioKept: meeting.audioState != .deleted)
    }

    /// My thoughts with Enhanced: the user's lines in order, each with its addition, then the topics the notes do
    /// not mention, marked `uncovered` (SPEC 14.11). Empty additions mean the transcript adds nothing to a line.
    public static func thoughts(notes: MeetingNotes?, enhancements: [(NoteEnhancement, stale: Bool)],
                                showEnhanced: Bool, enhancing: Bool) -> MeetingThoughtsState {
        var byLine: [String: (NoteEnhancement, stale: Bool)] = [:]
        for item in enhancements { byLine[item.0.lineID] = item }
        func addition(_ item: (NoteEnhancement, stale: Bool)?) -> EnhancedNoteLine? {
            guard let item, !item.0.addition.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return EnhancedNoteLine(addition: item.0.addition, cites: item.0.cites, stale: item.stale)
        }
        var lines = (notes.map(NoteLineStamps.stamped) ?? []).map { line in
            MeetingThoughtLine(id: line.stamp.id, text: line.text, ms: line.stamp.ms,
                               enhancement: addition(byLine[line.stamp.id]))
        }
        for item in enhancements where NoteEnhancer.isUncovered(item.0.lineID) {
            guard let enhancement = addition(item) else { continue }
            lines.append(MeetingThoughtLine(id: item.0.lineID, text: "", ms: item.0.cites.first?.ms,
                                            enhancement: enhancement, uncovered: true))
        }
        let canShow = lines.contains { $0.enhancement != nil }
        return MeetingThoughtsState(lines: lines, canShowEnhanced: canShow, showEnhanced: showEnhanced && canShow,
                                    enhancing: enhancing)
    }

    /// The Summary tab's phase (SPEC 14.12). `stage` is the progress of a finish or regenerate still running;
    /// `failure` the sentence of the last one that failed. A summary already written stays on screen when a
    /// regenerate fails.
    public static func summaryPhase(state: MeetingState, stage: SummaryStage?, partsTotal: Int?, hasSummary: Bool,
                                    failure: String?, hasLines: Bool, notesStep: Bool,
                                    now: Date) -> MeetingSummaryState.Phase {
        if let stage {
            if case .waitingForGroq(let until) = stage, until > now {
                return .waiting("Groq's limits hold the next step until \(HubFormat.time(until)).")
            }
            return .generating(summarySteps(stage, partsTotal: partsTotal, notesStep: notesStep))
        }
        if hasSummary { return .ready }
        if let failure { return .failed(failure) }
        switch state {
        case .summarizing:
            return .generating(summarySteps(.finishingTranscript, partsTotal: partsTotal, notesStep: notesStep))
        case .failed:
            return .failed("No summary could be read from Groq's answers. Try again.")
        default:
            return .notStarted(canSummarizeNow: hasLines)
        }
    }

    /// The progress list: finishing the transcript, reading the parts (only for a meeting of several parts),
    /// writing the summary, and filling in My thoughts when there are notes.
    public static func summarySteps(_ stage: SummaryStage, partsTotal: Int?, notesStep: Bool) -> [SummaryProgressStep] {
        let order: Int = switch stage {
        case .finishingTranscript: 0
        case .readingParts: 1
        case .writingSummary, .title, .waitingForGroq: 2
        }
        func state(_ index: Int) -> SummaryProgressStep.State {
            index < order ? .done : index == order ? .running : .waiting
        }
        var steps = [SummaryProgressStep(id: "transcript", title: "Finishing the transcript", state: state(0))]
        var total = partsTotal
        if case .readingParts(_, let all) = stage { total = all }
        if let total, total > 1 {
            steps.append(SummaryProgressStep(id: "parts", title: "Reading \(total.formatted()) parts", state: state(1)))
        }
        steps.append(SummaryProgressStep(id: "summary", title: "Writing the summary", state: state(2)))
        if notesStep { steps.append(SummaryProgressStep(id: "notes", title: "Filling in your notes", state: .waiting)) }
        return steps
    }

    /// The "/" menu: every skill except the two the chips cover, which typing still reaches (SPEC 14.13).
    public static func skills(_ skills: [MeetingSkill]) -> [MeetingSkillItem] {
        skills.filter { $0.slash != MeetingSkills.whatDidIMissSlash && $0.slash != MeetingSkills.suggestQuestionsSlash }
            .map { MeetingSkillItem(slash: $0.slash, title: $0.name, detail: $0.detail, symbol: $0.symbol) }
    }

    /// An ask saved without an answer and with no call running failed before it was answered.
    public static func answerCard(_ ask: AskRecord, running: Bool) -> MeetingAnswerCard {
        if ask.answer == nil, !running {
            return MeetingAnswerCard(ask, failure: "This question wasn't answered. Ask again.")
        }
        return MeetingAnswerCard(ask)
    }
}

// MARK: - Pill and menu

public enum MeetingAppPill {
    /// Notice once per kind of problem, even if the estimated minutes or lost time change.
    public static func sameStorageProblem(_ lhs: MeetingStorageProblem?, _ rhs: MeetingStorageProblem?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil), (.low, .low), (.writeFailing, .writeFailing), (.filesRemoved, .filesRemoved),
             (.syncFailed, .syncFailed), (.finalSizeFailed, .finalSizeFailed): true
        default: false
        }
    }

    /// The meeting pill: Them's meter shows a slash while the call's audio is silent, refused or off.
    public static func state(paused: Bool, micMuted: Bool, systemAudio: SystemAudioStatus,
                             captureProblem: Bool = false) -> MeetingPillState {
        MeetingPillState(paused: paused, micMuted: micMuted, systemAudioSilent: systemAudio != .ok,
                         captureProblem: captureProblem)
    }
}

/// The menu bar menu's Notetaker lines (SPEC 14.16).
public enum MeetingAppMenu {
    public static let startTitle = "Start notes"
    public static let openTitle = "Open notes"

    /// "Stop notes (12:31)".
    public static func stopTitle(elapsed: TimeInterval) -> String {
        "Stop notes (\(MeetingWindowText.timer(seconds: elapsed)))"
    }

    /// "Taking notes · 12:31", or "Notes paused · 12:31".
    public static func statusLine(elapsed: TimeInterval, paused: Bool) -> String {
        "\(paused ? "Notes paused" : "Taking notes") · \(MeetingWindowText.timer(seconds: elapsed))"
    }
}

// MARK: - Budget

/// The Groq budget lines of the Notetaker page and Settings (SPEC 14.10, 14.14).
public enum MeetingAppBudget {
    /// Both tracks can use either Whisper model. Each model has its own request and audio or token limits.
    public static func state(v3: WhisperUsage, turbo: WhisperUsage, notes: [ChatModelUsage], limits: QuotaLimits,
                             waitingUntil: Date?, now: Date) -> MeetingBudgetState {
        let lines = [turbo, v3].map { ModelBudget(speech: $0, limits: limits, now: now) }
            + notes.map { ModelBudget(chat: $0, limits: limits, now: now) }
        return MeetingBudgetState(lines: lines, resetsAt: HomeQuota.nextGroqMidnight(after: now),
                                  waitingUntil: waitingUntil.flatMap { $0 > now ? $0 : nil })
    }
}

// MARK: - Cards

/// The cards on screen or waiting, by ID, so the app can withdraw an app's offer and keep one Call ended? card.
public struct MeetingAppCardBook: Sendable, Equatable {
    public private(set) var cards: [UUID: MeetingCardKind] = [:]
    /// Offers set aside while Take notes on another offer starts notes (SPEC 14.5): they come back only if that
    /// start fails.
    public private(set) var parked: [MeetingAppParkedCard] = []
    /// A Take notes click is starting notes: offers that come meanwhile are parked too.
    public private(set) var parking = false

    public init() {}

    public mutating func add(_ id: UUID, _ kind: MeetingCardKind) { cards[id] = kind }

    /// Forgets a card, shown, waiting or parked.
    @discardableResult
    public mutating func remove(_ id: UUID) -> MeetingCardKind? {
        if let index = parked.firstIndex(where: { $0.id == id }) { return parked.remove(at: index).kind }
        return cards.removeValue(forKey: id)
    }

    public func kind(_ id: UUID) -> MeetingCardKind? { cards[id] }

    /// The offer and setup nudge cards of an app, parked ones included, for `withdraw`.
    public func offers(for bundleID: String) -> [UUID] {
        func matches(_ kind: MeetingCardKind) -> Bool {
            switch kind {
            case .offer(let app, _): app.bundleID == bundleID
            case .setupNudge(let app): app?.bundleID == bundleID
            default: false
            }
        }
        return (cards.filter { matches($0.value) }.map(\.key) + parked.filter { matches($0.kind) }.map(\.id))
            .sorted { $0.uuidString < $1.uuidString }
    }

    /// The cards of one sort, for dismissing them at Stop.
    public func ids(_ matches: (MeetingCardKind) -> Bool) -> [UUID] {
        cards.filter { matches($0.value) }.map(\.key).sorted { $0.uuidString < $1.uuidString }
    }

    /// A Call ended? card shows or waits.
    public var hasCallEnded: Bool {
        cards.values.contains { if case .callEnded = $0 { true } else { false } }
    }

    // MARK: Take notes on an offer

    /// Take notes on an offer: every other offer leaves the screen until the start ends, so a second Take notes
    /// never clicks into a start that is still running. Returns their IDs, to take off the screen.
    public mutating func parkOffers() -> [UUID] {
        parking = true
        let offers = ids { if case .offer = $0 { true } else { false } }
        for id in offers {
            if let kind = cards.removeValue(forKey: id) { parked.append(MeetingAppParkedCard(id: id, kind: kind)) }
        }
        return offers
    }

    /// An offer that arrives while a Take notes click starts notes waits with the parked ones. False when no such
    /// start runs: the offer shows.
    public mutating func parkIfStarting(_ id: UUID, _ kind: MeetingCardKind) -> Bool {
        guard parking, case .offer = kind else { return false }
        parked.append(MeetingAppParkedCard(id: id, kind: kind))
        return true
    }

    /// The start ended. When it failed, the parked offers come back, to show again; when notes started, they are
    /// gone for good, since the detector withdraws their calls.
    public mutating func startEnded(started: Bool) -> [MeetingAppParkedCard] {
        let back = started ? [] : parked
        for card in back { cards[card.id] = card.kind }
        parked = []
        parking = false
        return back
    }

    // MARK: The bound app comes back

    /// The bound app came back (`callBack`, SPEC 14.4): its Call ended? card on screen asks again as Back in {App},
    /// since the app may be back for the next call; one waiting unseen closes, and recording goes on.
    public func callBack(_ bundleID: String, visible: UUID?) -> [MeetingAppCallBack] {
        ids { if case .callEnded(let app, _) = $0 { app.bundleID == bundleID } else { false } }.compactMap { id in
            guard case .callEnded(let app, _)? = cards[id] else { return nil }
            return id == visible ? .ask(id, app) : .close(id)
        }
    }

    /// The Back in {App} cards of an app, which Call ended? replaces when the app leaves again.
    public func returned(for bundleID: String) -> [UUID] {
        ids { if case .callReturned(let app) = $0 { app.bundleID == bundleID } else { false } }
    }
}

/// An offer card set aside while Take notes on another offer starts notes.
public struct MeetingAppParkedCard: Sendable, Equatable {
    public var id: UUID
    public var kind: MeetingCardKind

    public init(id: UUID, kind: MeetingCardKind) {
        self.id = id
        self.kind = kind
    }
}

/// What a Call ended? card does when its app comes back (SPEC 14.4).
public enum MeetingAppCallBack: Sendable, Equatable {
    /// On screen: it becomes Back in {App}, with the same ID.
    case ask(UUID, CallApp)
    /// Waiting unseen: it closes.
    case close(UUID)
}

/// What a card's button means for the app (SPEC 14.5). Every answer to an offer or the nudge reaches the detector
/// first, even when the start path then refuses, so that app's call never stays open to be offered again.
public enum MeetingAppCardEffect: Sendable, Equatable {
    /// Tell the detector; nothing else.
    case answer(bundleID: String?, CallDetector.Answer)
    /// Tell the detector `took`, then start notes for the app.
    case start(CallApp)
    /// Tell the detector `never`, then add the app to Never offer.
    case neverOffer(bundleID: String)
    /// Tell the detector `setUp` (when the nudge named an app), then open the setup card.
    case setUp(bundleID: String?)
    case copyConsentMessage
    case closeConsent
    case undoStart
    /// Call ended?: Keep going goes to the detector.
    case keepGoingAfterCallEnded
    /// Still taking notes?: Keep going goes to the safety stops.
    case keepGoingAfterSilence
    case stop
    /// Back in {App}: the same call, so this note goes on and nothing else happens.
    case sameCall
    /// Back in {App}: stop this note, then start a new one bound to the app, with the consent card.
    case newNote(CallApp)
    case keep
    case discard
    case resume
    case nothing

    /// The effect of `action` on a card of `kind`; an expiry means what `MeetingCardCopy.expiry(for:)` says. An
    /// offer that runs out answers `expired`, never Not this call.
    public static func of(_ action: MeetingCardAction, on kind: MeetingCardKind) -> MeetingAppCardEffect {
        let action = action == .expired ? MeetingCardCopy.expiry(for: kind) : action
        switch (kind, action) {
        case (.offer(let app, _), .start): return .start(app)
        case (.offer(let app, _), .neverOffer): return .neverOffer(bundleID: app.bundleID)
        case (.offer(let app, _), .expired): return .answer(bundleID: app.bundleID, .expired)
        case (.offer(let app, _), _): return .answer(bundleID: app.bundleID, .notThisCall)
        case (.setupNudge(let app), .setUp): return .setUp(bundleID: app?.bundleID)
        case (.setupNudge(let app), _): return .answer(bundleID: app?.bundleID, .notNow)
        case (.consent, .copyMessage): return .copyConsentMessage
        case (.consent, .undoStart): return .undoStart
        case (.consent, _): return .closeConsent
        case (.callEnded, .keepGoing): return .keepGoingAfterCallEnded
        case (.callEnded, _): return .stop
        case (.callReturned(let app), .newNote): return .newNote(app)
        case (.callReturned, _): return .sameCall
        case (.stillTakingNotes, .keepGoing): return .keepGoingAfterSilence
        case (.stillTakingNotes, _): return .stop
        case (.mistakenStart, .discard): return .discard
        case (.mistakenStart, _): return .keep
        case (.sleptStopped, .resume): return .resume
        case (.sleptStopped, _): return .nothing
        }
    }
}

// MARK: - Failures

/// One sentence for a summary or an ask that failed (SPEC 14.12, 14.13), and a code for the log that never holds a
/// message from Groq. Nil means nothing to show: the meeting is gone, the work was cancelled, or there was nothing
/// to summarize.
public enum MeetingAppFailure {
    public static func summary(_ error: Error) -> String? {
        switch error {
        case SummaryError.nothingToSummarize, is CancellationError, GroqError.cancelled, MeetingStoreError.notFound:
            return nil
        case SummaryError.malformed:
            return "No summary could be read from Groq's answers. Try again."
        case GroqError.offline, GroqError.transport:
            return "You're offline. The summary is written when the network is back."
        case GroqError.missingKey:
            return "Add your Groq key in Settings to write the summary."
        case GroqError.unauthorized:
            return "Groq refused the key. Check it in Settings, then try again."
        case GroqError.rateLimited, GroqError.timeout, GroqError.server:
            return "Groq is busy. The summary is tried again shortly."
        case LLMSchedulerError.dailyBudget:
            return "Today's Groq budget for notes is used up. The summary is written after it resets."
        default:
            return "The summary could not be written. Try again."
        }
    }

    public static func ask(_ error: Error) -> String? {
        switch error {
        case AskError.emptyQuestion, is CancellationError, GroqError.cancelled, MeetingStoreError.notFound:
            return nil
        case AskError.noTranscript:
            return "There's no transcript to ask about yet."
        case GroqError.offline, GroqError.transport:
            return "You're offline. Ask again when the network is back."
        case GroqError.missingKey:
            return "Add your Groq key in Settings to ask."
        case GroqError.unauthorized:
            return "Groq refused the key. Check it in Settings."
        case GroqError.rateLimited, GroqError.timeout, GroqError.server:
            return "Groq is busy. Ask again in a minute."
        case LLMSchedulerError.dailyBudget:
            return "Today's Groq budget for notes is used up. Ask again after it resets."
        default:
            return "This question wasn't answered. Ask again."
        }
    }

    /// The error's kind for the log, with HTTP statuses but no text.
    public static func code(_ error: Error) -> String {
        switch error {
        case GroqError.rateLimited: "rate limited"
        case GroqError.server(let status): "server \(status)"
        case GroqError.badRequest(let status, _): "bad request \(status)"
        case GroqError.transport: "transport"
        case let error as GroqError: String(describing: error)
        case let error as SummaryError: String(describing: error)
        case let error as AskError: String(describing: error)
        case LLMSchedulerError.dailyBudget: "daily budget"
        case LLMSchedulerError.tooLarge: "too large"
        case LLMSchedulerError.modelNotAllowed: "model not allowed"
        case MeetingStoreError.open(let code), MeetingStoreError.sqlite(let code): "sqlite \(code)"
        case MeetingStoreError.notFound: "not found"
        default: String(describing: type(of: error))
        }
    }
}
