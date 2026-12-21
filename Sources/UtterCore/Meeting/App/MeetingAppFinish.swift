import Foundation

/// When a stopped meeting moves on (SPEC 14.9, 14.11, 14.12, 14.15): the summary once its transcript is complete,
/// the audio archive after that, launch recovery of unfinished summaries, enhanced notes left unfinished, and the
/// "Started by mistake?" check. Pure; the app's pipeline and coordinator act on the answers.
///
/// A transcript counts as complete when no chunk is pending or sending. `caughtUp` only prompts a look: a pass that
/// read the queue just before Stop queued the last chunks can send one early, and one can be missed. So the
/// summary waits for settled chunks itself, the archive and the words check read the backlog, and
/// `meetingsToResume` finishes a meeting whose `caughtUp` never came.
public enum MeetingAppFinish {
    /// What a meeting does right after Stop, once its last chunks are queued.
    public enum AtStop: Sendable, Equatable {
        /// Nothing waits for Whisper: summarize now. No `caughtUp` comes for a meeting with nothing pending.
        case finishNow
        /// Chunks are still pending: the meeting shows Transcribing and finishes at its `caughtUp`.
        case waitForTranscript
    }

    /// `backlog(meetingID:).chunks` after the final enqueue.
    public static func atStop(pendingChunks: Int) -> AtStop {
        pendingChunks > 0 ? .waitForTranscript : .finishNow
    }

    /// `caughtUp` comes each time a meeting's queue empties, while it records too, and for a meeting deleted
    /// meanwhile: it finishes a meeting only once that meeting exists, has stopped, still waits for its summary
    /// (transcribing, cut short, or summarizing after a call that failed) and is not finishing already. A meeting
    /// whose summary is written stays as it is when a retried gap comes back: its "Update summary" banner offers the
    /// new summary instead of spending Groq's budget unasked.
    public static func finishesOnCaughtUp(state: MeetingState?, finishing: Bool) -> Bool {
        guard let state, !finishing else { return false }
        return state == .transcribing || state == .interrupted || state == .summarizing
    }

    /// The audio is archived to AAC once the meeting is no longer live, no chunk is unfinished and it is still raw
    /// PCM; never when audio goes right after the transcript, which the purge deletes once the meeting settles,
    /// and never while a gap waits for its Retry, which reads the PCM.
    public static func shouldArchive(_ meeting: MeetingRecord, pendingChunks: Int?, gaps: Int = 0,
                                     retention: MeetingAudioRetention) -> Bool {
        guard retention != .afterTranscript, !meeting.state.isLive, meeting.audioState == .pcm, gaps == 0 else {
            return false
        }
        return (pendingChunks ?? 0) == 0
    }

    /// The LLM work kinds a summary resumes from: part and group maps, the summary and the title.
    public static let summaryJobKinds: Set<String> = ["part", "group", "summary", "title"]

    /// The meeting of a summary's work key ("<meeting>/part/3", "<meeting>/summary"); nil for any other key
    /// (asks, What did I miss?, enhancements).
    public static func summaryJobMeeting(_ key: String) -> MeetingID? {
        let parts = key.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count >= 2, summaryJobKinds.contains(String(parts[1])) else { return nil }
        return MeetingID(uuidString: String(parts[0]))
    }

    /// Launch recovery's summaries: meetings left transcribing, summarizing or cut short, then meetings with a
    /// pending summary job, each once and only when the meeting still exists. Meetings still live are recovered
    /// first and finish through their own path. The summary engine waits for unsettled chunks itself.
    public static func meetingsToFinish(meetings: [MeetingRecord], jobKeys: [String]) -> [MeetingID] {
        let known = Dictionary(meetings.map { ($0.id, $0.state) }, uniquingKeysWith: { first, _ in first })
        var order: [MeetingID] = []
        var seen: Set<MeetingID> = []
        func add(_ id: MeetingID) {
            guard let state = known[id], !state.isLive, seen.insert(id).inserted else { return }
            order.append(id)
        }
        for meeting in meetings
        where meeting.state == .transcribing || meeting.state == .summarizing || meeting.state == .interrupted {
            add(meeting.id)
        }
        for key in jobKeys {
            if let id = summaryJobMeeting(key) { add(id) }
        }
        return order
    }

    /// Meetings the network coming back, a saved key and the hourly pass finish: those left summarizing after a
    /// call that failed, and stopped meetings still transcribing or cut short with no unfinished chunk left, whose
    /// `caughtUp` never came (a store write that failed, events dropped while the app was busy). Leaves out the
    /// meetings in `excluding`: finishing already, live, or slept with their card up.
    public static func meetingsToResume(meetings: [MeetingRecord], backlogs: [MeetingID: Int],
                                        excluding: Set<MeetingID> = []) -> [MeetingID] {
        meetings.filter { meeting in
            guard !excluding.contains(meeting.id) else { return false }
            switch meeting.state {
            case .summarizing: return true
            case .transcribing, .interrupted: return (backlogs[meeting.id] ?? 0) == 0
            default: return false
            }
        }.map(\.id)
    }

    // MARK: - Enhanced notes

    /// The meeting and first line ID of an enhancement work key ("<meeting>/enhance/L3-1f2e3d4c" gives "L3"); nil
    /// for any other key.
    public static func enhanceJob(_ key: String) -> (meetingID: MeetingID, lineID: String)? {
        let parts = key.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[1] == "enhance", let meetingID = MeetingID(uuidString: String(parts[0])),
              let lineID = parts[2].split(separator: "-").first, !lineID.isEmpty else { return nil }
        return (meetingID, String(lineID))
    }

    /// Whether a My thoughts line gets an enhancement, as `NoteEnhancer` picks its items: at least one word and
    /// fewer than 40, not a heading ("# Pricing") and not a short label ending in a colon ("Pricing:").
    public static func enhancesLine(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let words = MeetingTextMatch.words(trimmed).count
        return words > 0 && words < NoteEnhancer.maxItemWords && !heading.contains(trimmed)
            && !(trimmed.hasSuffix(":") && words <= 5)
    }

    private static let heading = TextPattern(#"^#{1,6}(?:\s|$)"#)

    /// Meetings whose enhanced notes were left unfinished, oldest first (SPEC 14.11): an enhancement pass that
    /// failed after the summary was written is never run again by the summary's own path. A meeting counts when it
    /// is ready or failed (transcribing, summarizing and cut-short meetings enhance at the end of their finish) and
    /// a line `enhancesLine` takes has no current enhancement for its text, or work for the topics the notes do not
    /// mention is stored while no topic has an enhancement. The app runs `NoteEnhancer.finish` for each at launch,
    /// when the network comes back, when a key is saved and every hour, leaving out the meetings in `excluding`
    /// (finishing already).
    public static func meetingsToEnhance(_ statuses: [MeetingEnhanceStatus],
                                         excluding: Set<MeetingID> = []) -> [MeetingID] {
        statuses.filter { status in
            guard status.state == .ready || status.state == .failed, !excluding.contains(status.meetingID) else {
                return false
            }
            let lineLeft = NoteLineStamps.stamped(status.notes).contains { line in
                enhancesLine(line.text) && status.enhanced[line.stamp.id] != MeetingTextMatch.lineHash(line.text)
            }
            let topicsLeft = status.jobKeys.contains { key in
                enhanceJob(key).map { NoteEnhancer.isUncovered($0.lineID) } == true
            } && !status.enhanced.keys.contains(where: NoteEnhancer.isUncovered)
            return lineLeft || topicsLeft
        }.map(\.meetingID)
    }

    // MARK: - Started by mistake?

    /// "Started by mistake?" looks at the words only when the transcript completed this soon after Stop.
    public static let mistakenStartWindow: TimeInterval = 120

    /// Whether a transcript that completed `now` still counts for the words check of a meeting stopped then.
    public static func checksWords(stoppedAt: Date, now: Date) -> Bool {
        now.timeIntervalSince(stoppedAt) <= mistakenStartWindow
    }

    /// What a `caughtUp` does about the words check of a meeting stopped at `stoppedAt`.
    public enum WordsCheck: Sendable, Equatable {
        /// The transcript is complete in time: count its words now.
        case now
        /// Chunks are still unfinished, so this `caughtUp` came from a pass that read the queue before Stop
        /// queued the last chunks: keep the stop for the next one.
        case later
        /// Too long after Stop: drop it.
        case never
    }

    /// The words check at a `caughtUp`, given the meeting's unfinished chunks (`MeetingStore.backlogs`) then.
    public static func wordsCheck(stoppedAt: Date, now: Date, pendingChunks: Int) -> WordsCheck {
        guard checksWords(stoppedAt: stoppedAt, now: now) else { return .never }
        return pendingChunks > 0 ? .later : .now
    }
}
