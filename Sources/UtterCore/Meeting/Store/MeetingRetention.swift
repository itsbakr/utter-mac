import Foundation

/// Meeting retention (SPEC 14.15, NOTETAKER.md 5.4): which audio and which meetings a purge deletes now. Pure;
/// `MeetingStore.purge` applies the plan.
///
/// - Meeting audio: Delete once transcribed, 7 days, 30 days or Keep (`NotetakerSettings.audioRetention`, default
///   7 days), counted from the meeting's end. "Once transcribed" also waits `settleDelay` after the meeting's last
///   change and skips a meeting still `transcribing`, so the final chunks of a meeting that just stopped are cut
///   and queued before its audio can go.
/// - Meeting notes and transcripts: 30 days, 90 days, 1 year or Keep (`notesRetention`, default Keep: the notes are
///   the product). A meeting deleted whole takes its audio with it and is not listed under `audioDeleted`.
/// - Never a live meeting (recording or paused), and never the audio of a meeting with unfinished chunks: a meeting
///   that is due but still waiting for transcription is listed under `keptPending`. The app warns about those
///   older than `pendingWarningDays`.
/// - The PCM of a meeting with gaps (chunks that failed, which Retry and Improve transcript send again from it) is
///   kept past an earlier due date until `gapAudioDays` after the meeting ended, listed under `keptPending`
///   meanwhile; it goes at the next purge once the gaps are transcribed, or when the user deletes the audio.
public enum MeetingRetention {
    public struct Result: Sendable, Equatable {
        /// Meetings whose audio files go; the meetings stay.
        public var audioDeleted: [MeetingID]
        /// Meetings deleted whole: rows, search entries and folder.
        public var meetingsDeleted: [MeetingID]
        /// Meetings due for deletion (audio or whole) but kept because their transcript is not complete: chunks
        /// still waiting for Whisper, or gaps whose Retry needs the audio.
        public var keptPending: [MeetingID]

        public init(audioDeleted: [MeetingID] = [], meetingsDeleted: [MeetingID] = [], keptPending: [MeetingID] = []) {
            self.audioDeleted = audioDeleted
            self.meetingsDeleted = meetingsDeleted
            self.keptPending = keptPending
        }
    }

    /// "Delete once transcribed" leaves the audio this long after the meeting's last change (a stop, a state
    /// change, an edit), so a meeting whose last chunks are still being cut is never caught between two states.
    public static let settleDelay: TimeInterval = 10 * 60

    /// Audio kept for unfinished chunks this many days gets a warning (NOTETAKER.md 5.4).
    public static let pendingWarningDays = 30

    /// The PCM of a meeting with gaps is kept at most this many days after the meeting ended, whatever the audio
    /// setting says sooner: the same limit as the warning about audio kept for unfinished chunks.
    public static let gapAudioDays = pendingWarningDays

    private static let day: TimeInterval = 86_400

    /// What a purge at `now` deletes. `backlogs` are the unfinished chunks per meeting (`MeetingStore.backlogs`)
    /// and `gaps` the failed ones (`MeetingStore.gaps`); a meeting missing from either has none. Each list is ordered
    /// by start time, oldest first.
    public static func plan(meetings: [MeetingRecord], backlogs: [MeetingID: Int], gaps: [MeetingID: Int] = [:],
                            settings: NotetakerSettings, now: Date) -> Result {
        var result = Result()
        let ordered = meetings.sorted { ($0.startedAt, $0.id.uuidString) < ($1.startedAt, $1.id.uuidString) }
        for meeting in ordered where !meeting.state.isLive {
            let ended = endDate(meeting)
            let pending = (backlogs[meeting.id] ?? 0) > 0
            if let days = settings.notesRetention.days, now.timeIntervalSince(ended) >= Double(days) * day {
                if pending { result.keptPending.append(meeting.id) } else { result.meetingsDeleted.append(meeting.id) }
                continue
            }
            guard meeting.audioState != .deleted, let days = settings.audioRetention.days else { continue }
            if days == 0 {
                guard now.timeIntervalSince(max(ended, meeting.updatedAt)) >= settleDelay else { continue }
            } else {
                guard now.timeIntervalSince(ended) >= Double(days) * day else { continue }
            }
            let transcribing = days == 0 && meeting.state == .transcribing
            if pending || transcribing || keepsForRetry(meeting, gaps: gaps[meeting.id] ?? 0, now: now) {
                result.keptPending.append(meeting.id)
            } else {
                result.audioDeleted.append(meeting.id)
            }
        }
        return result
    }

    /// When the audio of a stopped meeting with `gaps` failed chunks goes because of them: `gapAudioDays` after it
    /// ended, when that is later than its setting would delete it. Nil when the gaps change nothing: none, audio
    /// that is not PCM (Retry cannot read it), Keep, or 30 days. The meeting window's footer says it.
    public static func gapAudioDeadline(_ meeting: MeetingRecord, gaps: Int, settings: NotetakerSettings) -> Date? {
        guard gaps > 0, meeting.audioState == .pcm, let days = settings.audioRetention.days, days < gapAudioDays
        else { return nil }
        return endDate(meeting).addingTimeInterval(Double(gapAudioDays) * day)
    }

    /// When the meeting ended: `endedAt`, or for a meeting cut short its start plus the recorded time.
    public static func endDate(_ meeting: MeetingRecord) -> Date {
        meeting.endedAt ?? meeting.startedAt.addingTimeInterval(Double(max(0, meeting.recordedMs)) / 1_000)
    }

    /// Gaps keep the PCM their Retry reads until `gapAudioDays` after the meeting ended.
    private static func keepsForRetry(_ meeting: MeetingRecord, gaps: Int, now: Date) -> Bool {
        gaps > 0 && meeting.audioState == .pcm && now.timeIntervalSince(endDate(meeting)) < Double(gapAudioDays) * day
    }
}
