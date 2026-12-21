import Foundation
@testable import UtterCore

/// An in-memory meeting store for engine and transcriber tests. It follows the documented behaviour of
/// `TranscriptStore`, `NotesStore` and `LLMJobStore` (orders, superseding, the title rule, chunks queued once, marks
/// saved open and closed in place, a renamed track's name on new lines, and nothing written for a meeting with no
/// row); its search ranks by how many query words start a word of the line, a stand-in for SQLite's BM25.
actor InMemoryMeetingStore: TranscriptStore, NotesStore, LLMJobStore {
    private(set) var meetings: [MeetingID: MeetingRecord] = [:]
    private(set) var chunkRows: [ChunkJob] = []
    private(set) var segmentRows: [TranscriptSegment] = []
    private(set) var markRows: [MeetingMark] = []
    private(set) var notesRows: [MeetingID: MeetingNotes] = [:]
    private(set) var artifactRows: [Artifact] = []
    private(set) var actionRows: [MeetingID: [ActionItem]] = [:]
    private(set) var askRows: [AskRecord] = []
    private(set) var jobRows: [String: LLMJobRecord] = [:]
    private(set) var pendingSecondsByMeeting: [MeetingID: Double] = [:]
    private var nextSegmentID: Int64 = 1

    init(meetings: [MeetingRecord] = []) {
        for meeting in meetings { self.meetings[meeting.id] = meeting }
    }

    // MARK: Test setup

    func insertMeeting(_ meeting: MeetingRecord) { meetings[meeting.id] = meeting }

    func renameSpeaker(_ name: String, track: Track, meetingID: MeetingID) {
        for index in segmentRows.indices
            where segmentRows[index].meetingID == meetingID && segmentRows[index].track == track {
            segmentRows[index].speaker = name
        }
        meetings[meetingID]?.revision += 1
    }

    /// `MeetingStore.saveNotes`: throws `notFound` when the meeting has no row.
    func saveNotes(_ notes: MeetingNotes) throws {
        try requireMeeting(notes.meetingID)
        notesRows[notes.meetingID] = notes
    }

    /// `MeetingStore.deleteMeeting`: the meeting and everything that hangs off it, its work keys included.
    func deleteMeeting(_ id: MeetingID) {
        meetings[id] = nil
        chunkRows.removeAll { $0.meetingID == id }
        segmentRows.removeAll { $0.meetingID == id }
        markRows.removeAll { $0.meetingID == id }
        notesRows[id] = nil
        artifactRows.removeAll { $0.meetingID == id }
        actionRows[id] = nil
        askRows.removeAll { $0.meetingID == id }
        jobRows = jobRows.filter { $0.value.meetingID != id }
        pendingSecondsByMeeting[id] = nil
    }

    // MARK: TranscriptStore

    func insertChunk(_ chunk: ChunkJob) throws {
        try requireMeeting(chunk.meetingID)
        guard !chunkRows.contains(where: { $0.id == chunk.id }) else { return }
        chunkRows.append(chunk)
    }

    func updateChunk(_ chunk: ChunkJob) {
        if let index = chunkRows.firstIndex(where: { $0.id == chunk.id }) { chunkRows[index] = chunk }
    }

    func chunks(meetingID: MeetingID) -> [ChunkJob] {
        chunkRows.filter { $0.meetingID == meetingID }
            .sorted { ($0.startSample, $0.track.rawValue) < ($1.startSample, $1.track.rawValue) }
    }

    func unfinishedChunks() -> [ChunkJob] {
        let order = Dictionary(uniqueKeysWithValues: meetings.values.map { ($0.id, $0.startedAt) })
        return chunkRows.filter { !$0.status.isSettled }.sorted { a, b in
            let (dayA, dayB) = (order[a.meetingID] ?? .distantPast, order[b.meetingID] ?? .distantPast)
            if dayA != dayB { return dayA < dayB }
            return (a.startSample, a.track.rawValue) < (b.startSample, b.track.rawValue)
        }
    }

    func completeChunk(_ chunk: ChunkJob, segments: [TranscriptSegment]) throws -> [TranscriptSegment] {
        try requireMeeting(chunk.meetingID)
        for segment in segments { try requireMeeting(segment.meetingID) }
        updateChunk(chunk)
        // A line without a speaker takes the name its track was renamed to, looked up once per track and call.
        var renamed: [String: String?] = [:]
        var saved: [TranscriptSegment] = []
        for var segment in segments {
            if segment.speaker == nil {
                let key = segment.meetingID.uuidString + "/" + segment.track.rawValue
                let name = renamed[key] ?? speaker(of: segment.track, meetingID: segment.meetingID)
                renamed[key] = .some(name)
                segment.speaker = name
            }
            segment.id = nextSegmentID
            nextSegmentID += 1
            segmentRows.append(segment)
            saved.append(segment)
        }
        return saved
    }

    func segments(meetingID: MeetingID, includeHidden: Bool) -> [TranscriptSegment] {
        segmentRows.filter { $0.meetingID == meetingID && (includeHidden || $0.hidden == nil) }
            .sorted { ($0.startMs, $0.id ?? 0) < ($1.startMs, $1.id ?? 0) }
    }

    func recentSegments(meetingID: MeetingID, track: Track, beforeMs: Int, limit: Int) -> [TranscriptSegment] {
        Array(segments(meetingID: meetingID, includeHidden: false)
            .filter { $0.track == track && $0.startMs < beforeMs }
            .suffix(limit))
    }

    func setHidden(_ hidden: SegmentHidden?, segmentIDs: [Int64]) {
        let ids = Set(segmentIDs)
        for index in segmentRows.indices where ids.contains(segmentRows[index].id ?? -1) {
            segmentRows[index].hidden = hidden
        }
    }

    func addMark(_ mark: MeetingMark) throws {
        try requireMeeting(mark.meetingID)
        if let index = markRows.firstIndex(where: {
            $0.meetingID == mark.meetingID && $0.kind == mark.kind && $0.track == mark.track && $0.startMs == mark.startMs
        }) {
            markRows[index].endMs = mark.endMs
            markRows[index].label = mark.label
        } else {
            markRows.append(mark)
        }
    }

    func marks(meetingID: MeetingID) -> [MeetingMark] {
        markRows.filter { $0.meetingID == meetingID }.sorted { $0.startMs < $1.startMs }
    }

    func setPendingSeconds(_ seconds: Double, meetingID: MeetingID) {
        guard meetings[meetingID] != nil else { return }
        pendingSecondsByMeeting[meetingID] = seconds
        meetings[meetingID]?.pendingSeconds = seconds
    }

    // MARK: NotesStore

    func meeting(_ id: MeetingID) -> MeetingRecord? { meetings[id] }
    func notes(meetingID: MeetingID) -> MeetingNotes? { notesRows[meetingID] }

    func artifacts(meetingID: MeetingID, kind: ArtifactKind?) -> [Artifact] {
        artifactRows.filter { $0.meetingID == meetingID && !$0.superseded && (kind == nil || $0.kind == kind) }
            .sorted { $0.createdAt < $1.createdAt }
    }

    func saveArtifact(_ artifact: Artifact) throws {
        try requireMeeting(artifact.meetingID)
        for index in artifactRows.indices {
            let old = artifactRows[index]
            if old.meetingID == artifact.meetingID, old.kind == artifact.kind, old.partIndex == artifact.partIndex,
               old.lineID == artifact.lineID, !old.superseded {
                artifactRows[index].superseded = true
            }
        }
        artifactRows.append(artifact)
    }

    func actionItems(meetingID: MeetingID) -> [ActionItem] { actionRows[meetingID] ?? [] }
    func replaceActionItems(_ items: [ActionItem], meetingID: MeetingID) throws {
        try requireMeeting(meetingID)
        actionRows[meetingID] = items
    }

    func setTitle(_ title: String, source: MeetingTitleSource, meetingID: MeetingID) {
        guard var meeting = meetings[meetingID] else { return }
        if meeting.titleSource == .user, source != .user { return }
        meeting.title = title
        meeting.titleSource = source
        meetings[meetingID] = meeting
    }

    func setState(_ state: MeetingState, meetingID: MeetingID) { meetings[meetingID]?.state = state }

    func searchSegments(meetingID: MeetingID, query: String, limit: Int) -> [SegmentHit] {
        let terms = Self.words(query)
        guard !terms.isEmpty else { return [] }
        let hits = segments(meetingID: meetingID, includeHidden: false).compactMap { segment -> SegmentHit? in
            let words = Self.words(segment.text)
            let score = terms.filter { term in words.contains { $0.hasPrefix(term) } }.count
            return score > 0 ? SegmentHit(segment: segment, rank: -Double(score)) : nil
        }
        return Array(hits.sorted { ($0.rank, $0.segment.startMs) < ($1.rank, $1.segment.startMs) }.prefix(limit))
    }

    func saveAsk(_ ask: AskRecord) throws {
        if let meetingID = ask.meetingID { try requireMeeting(meetingID) }
        if let index = askRows.firstIndex(where: { $0.id == ask.id }) { askRows[index] = ask } else { askRows.append(ask) }
    }

    func asks(meetingID: MeetingID) -> [AskRecord] {
        askRows.filter { $0.meetingID == meetingID }.sorted { $0.createdAt < $1.createdAt }
    }

    // MARK: LLMJobStore

    func saveJob(_ job: LLMJobRecord) { jobRows[job.key] = job }
    func updateJob(_ job: LLMJobRecord) {
        guard jobRows[job.key] != nil else { return }
        jobRows[job.key] = job
    }
    func job(key: String) -> LLMJobRecord? { jobRows[key] }

    func pendingJobs() -> [LLMJobRecord] {
        jobRows.values.filter { $0.status == .pending || $0.status == .running }
            .sorted { ($0.createdAt, $0.key) < ($1.createdAt, $1.key) }
    }

    func deleteJob(key: String) { jobRows[key] = nil }

    /// Throws `notFound` unless the meeting has a row, as `MeetingStore` does.
    private func requireMeeting(_ id: MeetingID) throws {
        guard meetings[id] != nil else { throw MeetingStoreError.notFound }
    }

    /// The name the track's lines carry after a rename: the newest line's (hidden ones count), as in `MeetingStore`.
    private func speaker(of track: Track, meetingID: MeetingID) -> String? {
        segmentRows.last { $0.meetingID == meetingID && $0.track == track }?.speaker
    }

    private static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
}

/// Synthetic meetings for tests: made-up titles and times, nothing from a real call.
enum MeetingSamples {
    static let start = Date(timeIntervalSince1970: 1_796_000_000)

    static func meeting(_ title: String = "Design sync", id: MeetingID = MeetingID(), minutesAgo: Double = 0,
                        source: MeetingStartSource = .menu) -> MeetingRecord {
        MeetingRecord(id: id, title: title, startedAt: start.addingTimeInterval(-minutesAgo * 60), source: source)
    }

    static func segment(_ meetingID: MeetingID, _ track: Track, _ startMs: Int, _ endMs: Int, _ text: String,
                        chunk: ChunkID = ChunkID()) -> TranscriptSegment {
        TranscriptSegment(meetingID: meetingID, chunkID: chunk, track: track, startMs: startMs, endMs: endMs, text: text)
    }

    /// A temporary folder laid out like `Meetings/`, deleted by the caller.
    static func temporaryFiles() -> MeetingFiles {
        MeetingFiles(base: FileManager.default.temporaryDirectory
            .appendingPathComponent("utter-meetings-\(UUID().uuidString)", isDirectory: true))
    }
}
