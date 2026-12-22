import Foundation
import Observation
import UtterCore
import UtterUI

/// A Notetaker notice in the pill (SPEC 14.1, 14.4, 14.16): the answer to a voice command, the cap warning and the
/// one-time "Your dictation is heard in the call" hint. Dictation's own notices come first; these show while no
/// take runs and then give the pill back to the meeting pill.
struct MeetingPillNotice: Equatable, Identifiable {
    /// What a click on the notice does.
    enum Action: Equatable {
        case none
        /// The cap warning: the same as the window banner's Keep going.
        case keepGoing
        case openNotes
    }

    let id = UUID()
    var symbol: String
    var tone: PillNoticeTone
    var message: String
    var problem = false
    var action: Action = .none
    var duration: TimeInterval = 4

    static func info(_ message: String, symbol: String = "person.2.wave.2.fill") -> MeetingPillNotice {
        MeetingPillNotice(symbol: symbol, tone: .info, message: message)
    }
}

/// The Notetaker's observable state (SPEC 14.16): the meeting being recorded with its live meter, the transcript's
/// wait, the backlogs, the summaries in progress, the setup rows' permissions and test, and change tokens that tell
/// the Hub and the meeting windows to reload. `MeetingCoordinator` writes it; the pill, the menu, the sidebar, the
/// Notetaker page and the meeting windows read it. Main actor only.
@MainActor
@Observable
final class MeetingModel {
    /// The meeting being recorded, as the pill, the menu and the window header show it.
    struct Live: Equatable {
        var id: MeetingID
        var title: String
        var startedAt: Date
        var source: MeetingStartSource
        var app: CallApp?
        var paused = false
        var micMuted = false
        var systemAudio: SystemAudioStatus = .ok
        /// From the recorder's health: false means the speakers (the "Using speakers?" hint).
        var headphones: Bool?
        var captureHealth: MeetingCaptureHealth?
        /// "Notes stop in 5 min." until Keep going or the stop.
        var capWarningMinutes: Int?
        /// With "Remind me every time" off, the window's consent banner shows until then.
        var consentBannerUntil: Date?
    }

    /// Why the transcript waits, and until when (SPEC 14.10).
    struct TranscriptWait: Equatable {
        var reason: MeetingWaitReason
        var until: Date?
    }

    /// The store opened; nil until launch tried. When false the Notetaker's actions explain instead of acting.
    var available: Bool?
    var live: Live?
    var liveMinutes = 0
    /// A final audio write or sync failed. Retained for this session after the recorder stops.
    var captureProblems: [MeetingID: MeetingStorageProblem] = [:]
    /// Levels and the recorded time of the live meeting; only the meters and timers read it.
    let meter = MeetingLiveMeter()
    var transcriptWait: TranscriptWait?
    /// Unfinished chunks per meeting (`MeetingStore.backlogs()`), for the sidebar and the status chips.
    var backlogs: [MeetingID: Int] = [:]
    /// Summaries being written, with their step (SPEC 14.12).
    var stages: [MeetingID: SummaryStage] = [:]
    /// The parts a long meeting's summary reads, once known.
    var partsTotal: [MeetingID: Int] = [:]
    /// The sentence of a summary that could not be written, until the next try.
    var summaryFailures: [MeetingID: String] = [:]
    /// Meetings recovered after Yapnip quit unexpectedly, for this launch's "recovered" banner.
    var recovered: Set<MeetingID> = []
    var notice: MeetingPillNotice?
    /// The work keys of meeting calls being sent now (`LLMSchedulerState.running`), such as "<meeting>/enhance/...".
    var llmRunning: [String] = []
    /// Bumped whenever a meeting row changes (start, stop, state, title, delete): the Hub's list reloads.
    private(set) var listToken = 0
    /// Bumped when the store may have changed rows without naming them.
    private(set) var listResetToken = 0
    /// Bumped per meeting whenever its lines, notes, summary, items or asks change: its window reloads.
    private(set) var tokens: [MeetingID: Int] = [:]

    // MARK: Setup (SPEC 14.3, 14.6)

    var microphone: MeetingAppPermission = .unknown
    var systemAudio: MeetingAppPermission = .unknown
    var askingMicrophone = false
    var askingSystemAudio = false
    var speechStatus: MeetingSpeechStatus = .checking
    var testing = false
    /// The last "Test both sides" of this session.
    var testResult: NotetakerTestResult?
    /// Both meters while the test listens.
    let setupMeter = MeetingLiveMeter()

    /// A meeting's content changed: its window reloads, and the Hub's list with it.
    func touch(_ id: MeetingID) {
        tokens[id, default: 0] &+= 1
        listToken &+= 1
    }

    /// Only the list changed (a meeting was added or deleted).
    func touchList() {
        listToken &+= 1
        listResetToken &+= 1
    }

    func token(_ id: MeetingID) -> Int { tokens[id] ?? 0 }

    // MARK: Builders

    /// The sidebar's "2 transcribing", the meeting being recorded left out.
    var transcribingCount: Int {
        MeetingAppStatus.transcribingCount(backlogs: backlogs, recording: live?.id)
    }

    var pillState: MeetingPillState? {
        live.map {
            MeetingAppPill.state(paused: $0.paused, micMuted: $0.micMuted, systemAudio: $0.systemAudio,
                                 captureProblem: $0.captureHealth?.storage != nil || $0.captureHealth?.mic != nil)
        }
    }

    /// The hourly or daily wait's end, while the transcript waits for Groq's limits; nil for other waits.
    func limitWaitUntil(now: Date) -> Date? {
        guard let wait = transcriptWait, wait.reason == .hourlyLimit || wait.reason == .dailyLimit,
              let until = wait.until, until > now else { return nil }
        return until
    }

    /// The setup card's rows (SPEC 14.6).
    func setupState(_ settings: NotetakerSettings) -> NotetakerSetupState {
        MeetingAppSetup.state(settings: settings, microphone: microphone, systemAudio: systemAudio,
                              askingMicrophone: askingMicrophone, askingSystemAudio: askingSystemAudio,
                              test: testResult, testing: testing)
    }

    func setupComplete(_ settings: NotetakerSettings) -> Bool {
        MeetingAppStart.setupComplete(settings, microphone: microphone, systemAudio: systemAudio)
    }

    /// The Notetaker page's hero: the chord, the offer switch and the live meeting.
    func hero(_ settings: NotetakerSettings) -> NotetakerHeroState {
        let keys = settings.activeShortcut.map(SettingsScreenModel.keys)
        let live = live.map {
            NotetakerLiveMeeting(id: $0.id, title: $0.title, startedAt: $0.startedAt, app: $0.app, paused: $0.paused)
        }
        return NotetakerHeroState(shortcutKeys: keys, offerWhenCallStarts: settings.offerWhenCallStarts, live: live)
    }
}
