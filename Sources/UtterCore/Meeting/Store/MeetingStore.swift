import Foundation
import SQLite3

/// Why a `MeetingStore` call failed. Errors carry SQLite result codes only, never meeting content (SPEC 13).
public enum MeetingStoreError: Error, Sendable, Equatable {
    /// The database could not be opened or prepared: SQLite's result code (`SQLITE_CANTOPEN` when the Meetings
    /// folder cannot be made, `SQLITE_NOTADB` for a damaged file).
    case open(Int32)
    /// A statement failed: SQLite's result code. `SQLITE_IOERR` also stands for a meeting folder that could not be
    /// removed.
    case sqlite(Int32)
    /// The meeting or line has no row: never saved, or deleted meanwhile.
    case notFound
}

extension MeetingStoreError: CustomStringConvertible {
    public var description: String {
        switch self {
        case .open(let code): "meetings database could not open (SQLite \(code))"
        case .sqlite(let code): "meetings database error (SQLite \(code))"
        case .notFound: "meeting not found"
        }
    }
}

/// Meetings, their transcripts, My thoughts, generated text, asks and LLM work keys on this Mac (SPEC 14.15,
/// NOTETAKER.md 5): `Meetings/meetings.sqlite` (NOTETAKER.md 5.2 plus `marks.track`, see `MeetingStoreSchema`) in
/// WAL mode with `secure_delete`, `synchronous=FULL`, two FTS5 indexes per text (porter unicode61 and unicode61
/// alone), `user_version` 2 and foreign keys on, and one folder per meeting (`MeetingFiles`). This actor owns the
/// connection every write and every other read goes through, so no query runs on the main thread; the Hub's search
/// reads through a second, read-only connection (`MeetingStoreReader`), so it never waits behind a live meeting's
/// writes. The folder is 0700 and the database and its WAL files 0600 (`AppPaths.protectFiles`).
///
/// The protocol methods behave as `InMemoryMeetingStore` implements them, so engines tested against the fake behave
/// the same here. Beyond that:
/// - Rows that belong to a meeting (chunks, lines, marks, notes, artifacts, action items, asks) are written only
///   while the meeting has a row; otherwise the call throws `notFound`, so nothing of a deleted meeting comes back.
///   Updates of a meeting that is gone (`setTitle`, `setState`, `setPendingSeconds`, `updateChunk`) do nothing.
/// - `revision` moves only here: renaming a speaker, deleting a line, a change to My thoughts' body, or
///   `bumpRevision`. Edits and state or title changes set `updatedAt` from `clock`.
/// - Deletes remove rows, search entries and the meeting's folder, then truncate the WAL, so deleted text does not
///   linger on disk (`secure_delete` zeroes the freed pages).
public actor MeetingStore: TranscriptStore, NotesStore, LLMJobStore {
    public nonisolated let files: MeetingFiles
    let db: SQLiteDB
    /// The read-only connection search runs on; nil when it could not open, and search runs on `db`.
    nonisolated let reader: MeetingStoreReader?
    let clock: any MeetingClock
    /// Meetings whose audio `archiveAudio` is converting; retention and a second archive leave them alone.
    private var archiving: Set<MeetingID> = []
    private var inTransaction = false
    /// Commits made with `fullfsync` so far (`transaction(durable:)`).
    private(set) var durableCommits = 0

    /// Opens (or creates) `files.database`, creating `files.base` with mode 0700 first. Construct it off the main
    /// thread: opening runs SQLite. `clock` dates edits (`updatedAt`, an edited summary).
    public init(files: MeetingFiles = MeetingFiles(), clock: any MeetingClock = SystemMeetingClock()) throws {
        self.files = files
        self.clock = clock
        let fm = FileManager.default
        do {
            try files.ensureBase()
        } catch {
            throw MeetingStoreError.open(SQLITE_CANTOPEN)
        }
        if !fm.fileExists(atPath: files.database.path) {
            // Created 0600 before SQLite opens it; SQLite gives its -wal and -shm files the same mode.
            fm.createFile(atPath: files.database.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        do {
            let db = try SQLiteDB(path: files.database.path)
            try MeetingStoreSchema.prepare(db)
            self.db = db
        } catch let error as SQLiteError {
            throw MeetingStoreError.open(error.code)
        } catch {
            throw MeetingStoreError.open(SQLITE_ERROR)
        }
        AppPaths.protectFiles(files.databaseFiles)
        reader = try? MeetingStoreReader(path: files.database.path)
    }

    // MARK: - Meetings

    /// Saves a new meeting. Throws `.sqlite(SQLITE_CONSTRAINT)` when the ID is taken.
    public func insertMeeting(_ meeting: MeetingRecord) throws {
        try transaction {
            let values = MeetingStoreSchema.meetingValues(meeting)
            try db.run("INSERT INTO meetings (\(MeetingStoreSchema.meetingColumns)) VALUES (\(MeetingStoreSchema.marks(values.count)))",
                       values)
            try writeDoc(meeting.id, .title, meeting.title)
        }
    }

    /// Saves every column of `meeting` except `revision`, which only the store moves. A title the user gave stays
    /// unless `meeting.titleSource` is `.user` too (the `setTitle` rule), so a stale copy never undoes a rename;
    /// other fields are written as given, so prefer `modifyMeeting` when other writers (the transcriber's pending
    /// seconds, the summary's state, the archive's audio state) may have changed the row since it was read.
    /// Throws `notFound` when the meeting has no row.
    public func updateMeeting(_ meeting: MeetingRecord) throws {
        try transaction { try write(meeting) }
    }

    /// Reads the meeting, applies `change` and saves it in one step, so what other writers saved meanwhile is kept
    /// unless `change` sets it. `updatedAt` becomes the clock's time; the rules of `updateMeeting` apply. Returns
    /// the saved row; throws `notFound` when there is none.
    @discardableResult
    public func modifyMeeting(_ id: MeetingID, _ change: @Sendable (inout MeetingRecord) -> Void) throws -> MeetingRecord {
        try transaction {
            var meeting = try requireMeeting(id)
            change(&meeting)
            meeting.id = id
            meeting.updatedAt = clock.now()
            try write(meeting)
            return try requireMeeting(id)
        }
    }

    /// Newest first; `before` pages back by start time.
    public func meetings(limit: Int = 200, before: Date? = nil) throws -> [MeetingRecord] {
        try checked {
            var filter = ""
            var values: [SQLValue] = []
            if let before {
                filter = " WHERE started_at < ?"
                values.append(MeetingStoreSchema.seconds(before))
            }
            return try rows("SELECT \(MeetingStoreSchema.meetingColumns) FROM meetings\(filter)"
                            + " ORDER BY started_at DESC, id DESC LIMIT ?", values + [.int(max(0, limit))],
                            MeetingStoreSchema.meeting)
        }
    }

    /// Meetings still `recording` or `paused`, oldest first: at launch these were cut short by a quit or a crash
    /// (NOTETAKER.md 2.5).
    public func liveMeetings() throws -> [MeetingRecord] {
        try checked {
            try rows("SELECT \(MeetingStoreSchema.meetingColumns) FROM meetings WHERE state IN ('recording', 'paused')"
                     + " ORDER BY started_at, id", [], MeetingStoreSchema.meeting)
        }
    }

    /// Adds one to the meeting's revision and returns the new value; throws `notFound` when there is no row.
    @discardableResult
    public func bumpRevision(_ meetingID: MeetingID) throws -> Int {
        try transaction { try bump(meetingID) }
    }

    public func meetingCount() throws -> Int {
        try checked { try count("SELECT COUNT(*) FROM meetings") }
    }

    /// Unfinished chunks (`pending` or `sending`) per meeting, for the Hub's "Transcribing" rows and retention.
    /// Meetings with none are left out.
    public func backlogs() throws -> [MeetingID: Int] {
        try checked { try backlogCounts() }
    }

    /// Gaps per meeting: chunks that failed and wait for Retry or Improve transcript, whose PCM retention keeps
    /// (`MeetingRetention.gapAudioDeadline`). Meetings with none are left out.
    public func gaps() throws -> [MeetingID: Int] {
        try checked { try gapCounts() }
    }

    /// Every stopped meeting with My thoughts, oldest first, with the line hashes its current enhancements extend
    /// and its stored enhancement work keys: `MeetingAppFinish.meetingsToEnhance` finds the passes left unfinished.
    public func enhanceStatuses() throws -> [MeetingEnhanceStatus] {
        try checked {
            var statuses = try rows(
                "SELECT m.state, \(Self.prefixed(MeetingStoreSchema.notesColumns, "n")) FROM notes n"
                + " JOIN meetings m ON m.id = n.meeting_id WHERE m.state NOT IN ('recording', 'paused')"
                + " ORDER BY m.started_at, m.id", []
            ) { s -> MeetingEnhanceStatus? in
                guard let state = s.text(0).flatMap(MeetingState.init(rawValue:)),
                      let notes = MeetingStoreSchema.notes(s, from: 1) else { return nil }
                return MeetingEnhanceStatus(meetingID: notes.meetingID, state: state, notes: notes)
            }
            guard !statuses.isEmpty else { return [] }
            var enhanced: [MeetingID: [String: String]] = [:]
            for (meetingID, json) in try rows("SELECT meeting_id, json FROM artifacts WHERE kind = 'enhancement'"
                                              + " AND superseded = 0 ORDER BY created_at, rowid", [], { s in
                MeetingStoreSchema.uuid(s, 0).map { ($0, s.text(1)) }
            }) {
                guard let json, let enhancement = MeetingStoreSchema.decode(NoteEnhancement.self, json) else { continue }
                enhanced[meetingID, default: [:]][enhancement.lineID] = enhancement.lineHash
            }
            var keys: [MeetingID: [String]] = [:]
            for (meetingID, key) in try rows("SELECT meeting_id, id FROM llm_jobs WHERE kind = 'enhance' ORDER BY created_at, id",
                                             [], { s in MeetingStoreSchema.uuid(s, 0).flatMap { id in s.text(1).map { (id, $0) } } }) {
                keys[meetingID, default: []].append(key)
            }
            for index in statuses.indices {
                statuses[index].enhanced = enhanced[statuses[index].meetingID] ?? [:]
                statuses[index].jobKeys = keys[statuses[index].meetingID] ?? []
            }
            return statuses
        }
    }

    /// Action items per meeting, stale ones left out, for the Hub's rows ("4 action items").
    public func actionItemCounts() throws -> [MeetingID: Int] {
        try checked {
            let pairs = try rows("SELECT meeting_id, COUNT(*) FROM action_items WHERE stale = 0 GROUP BY meeting_id") { s in
                MeetingStoreSchema.uuid(s, 0).map { ($0, s.int(1)) }
            }
            return Dictionary(pairs, uniquingKeysWith: +)
        }
    }

    // MARK: - Edits

    /// Renames every line of `track` ("Them" to "Ana"); nil, an empty name or the track's own label goes back to
    /// "You" or "Them". Lines saved later on that track take the name too. Bumps the revision when a line changed;
    /// throws `notFound` when the meeting has no row.
    public func renameSpeaker(_ name: String?, track: Track, meetingID: MeetingID) throws {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let speaker: String? = trimmed.isEmpty || trimmed == track.label ? nil : trimmed
        try transaction {
            try requireRow(meetingID)
            try db.run("UPDATE segments SET speaker = ? WHERE meeting_id = ? AND track = ? AND speaker IS NOT ?",
                       [.optional(speaker), .text(meetingID.uuidString), .text(track.rawValue), .optional(speaker)])
            if try changes() > 0 { try bump(meetingID) }
        }
    }

    /// Delete line (NOTETAKER.md 7.2): erases the line's words and bumps the revision when the line was showing.
    /// The text becomes empty, which takes it out of both search indexes, and the Whisper prompts of the track's
    /// later chunks, which may quote it, are cleared. The row stays, hidden as `deleted` with its times, track and
    /// speaker, so its ID is never given again and a rename carries on to later lines. The commit is durable and
    /// the WAL is truncated after it. Throws `notFound` when the meeting has no such line.
    public func deleteSegment(_ id: Int64, meetingID: MeetingID) throws {
        let erased = try transaction(durable: true) { () -> Bool in
            let found = try rows("SELECT COALESCE(hidden, ''), text, track, chunk_id FROM segments WHERE id = ? AND meeting_id = ?",
                                 [.int(Int(id)), .text(meetingID.uuidString)]) { s in
                (hidden: s.text(0) ?? "", text: s.text(1) ?? "", track: s.text(2) ?? "", chunk: s.text(3) ?? "")
            }
            guard let line = found.first else { throw MeetingStoreError.notFound }
            guard line.hidden != SegmentHidden.deleted.rawValue || !line.text.isEmpty else { return false }
            try db.run("UPDATE segments SET hidden = ?, text = '' WHERE id = ?",
                       [.text(SegmentHidden.deleted.rawValue), .int(Int(id))])
            try db.run("UPDATE chunks SET whisper_prompt = NULL WHERE meeting_id = ? AND track = ? AND whisper_prompt IS NOT NULL"
                       + " AND start_sample > COALESCE((SELECT start_sample FROM chunks WHERE id = ?), -1)",
                       [.text(meetingID.uuidString), .text(line.track), .text(line.chunk)])
            if line.hidden.isEmpty { try bump(meetingID) }
            return true
        }
        if erased { truncateWAL() }
    }

    /// Saves My thoughts (the user's text, never rewritten by Yapnip), their line stamps and the next line number.
    /// Bumps the revision and refreshes the search entry when the body changed. Throws `notFound` when the meeting
    /// has no row.
    public func saveNotes(_ notes: MeetingNotes) throws {
        try transaction {
            try requireRow(notes.meetingID)
            let previous = try rows("SELECT body FROM notes WHERE meeting_id = ?", [.text(notes.meetingID.uuidString)]) {
                $0.text(0)
            }.first ?? ""
            let values = MeetingStoreSchema.notesValues(notes)
            try db.run("INSERT INTO notes (\(MeetingStoreSchema.notesColumns)) VALUES (\(MeetingStoreSchema.marks(values.count)))"
                       + " ON CONFLICT(meeting_id) DO UPDATE SET body = excluded.body,"
                       + " line_stamps_json = excluded.line_stamps_json, updated_at = excluded.updated_at,"
                       + " next_line_number = excluded.next_line_number", values)
            if previous != notes.body {
                try bump(notes.meetingID)
                try writeDoc(notes.meetingID, .notes, MeetingSearch.plainText(markdown: notes.body))
            }
        }
    }

    /// The user's edit of the summary (NOTETAKER.md 4.3). The first edit saves an `edited` summary artifact with
    /// `markdown`, keeping the generated one's JSON, model, prompt version and input revision, so "Update summary"
    /// still compares revisions; later edits change that artifact in place. An unchanged text does nothing.
    /// Automatic summaries never replace it (`saveArtifact` callers check `edited`). Throws `notFound` when the
    /// meeting has no row.
    public func editSummary(_ markdown: String, meetingID: MeetingID) throws {
        try transaction {
            let meeting = try requireMeeting(meetingID)
            let current = try currentArtifacts(meetingID, kind: .summary).last
            if let current, current.markdown == markdown { return }
            if current == nil, markdown.allSatisfy(\.isWhitespace) { return }
            if let current, current.edited {
                try db.run("UPDATE artifacts SET markdown = ? WHERE id = ?", [.text(markdown), .text(current.id.uuidString)])
            } else {
                try insertArtifact(Artifact(
                    meetingID: meetingID, kind: .summary, json: current?.json, markdown: markdown,
                    inputRevision: current?.inputRevision ?? meeting.revision, inputThroughMs: current?.inputThroughMs,
                    model: current?.model ?? "", promptVersion: current?.promptVersion ?? "", tokens: current?.tokens,
                    edited: true, createdAt: clock.now()))
            }
            try writeDoc(meetingID, .summary, MeetingSearch.summaryText(markdown: markdown, json: current?.json))
        }
    }

    /// A checkmark or an edit of one action item, or a new one the user adds (at the end). New items and changes
    /// to the text, owner or due date are saved as `manual` ("added or edited by the user"), so a regeneration's
    /// merge keeps them; a checkmark alone leaves the flag as it was. A regeneration's merge goes through
    /// `replaceActionItems`. Throws `notFound` when the meeting has no row.
    public func setActionItem(_ item: ActionItem) throws {
        try transaction {
            try requireRow(item.meetingID)
            let key: [SQLValue] = [.text(item.id.uuidString), .text(item.meetingID.uuidString)]
            let stored = try rows("SELECT \(MeetingStoreSchema.actionItemColumns) FROM action_items WHERE id = ? AND meeting_id = ?",
                                  key, MeetingStoreSchema.actionItem).first
            var item = item
            if let stored {
                if stored.text != item.text || stored.owner != item.owner || stored.due != item.due { item.manual = true }
            } else {
                item.manual = true
            }
            let existing = try rows("SELECT position FROM action_items WHERE id = ? AND meeting_id = ?", key) { $0.int(0) }.first
            let position = try existing ?? count("SELECT COALESCE(MAX(position) + 1, 0) FROM action_items WHERE meeting_id = ?",
                                                 [.text(item.meetingID.uuidString)])
            try upsertActionItem(item, position: position)
        }
    }

    // MARK: - Delete and retention

    /// Delete meeting (NOTETAKER.md 5.4), once its Undo has passed: the folder with its audio, then the row and
    /// everything that hangs off it (chunks, lines and their search entries, marks, notes, artifacts, action items,
    /// asks, LLM work keys). A folder that cannot be removed throws `.sqlite(SQLITE_IOERR)` with the rows kept, so
    /// the meeting stays listed and the delete can be tried again. A meeting with no row only loses its folder.
    /// Stop a live meeting's recorder first.
    public func deleteMeeting(_ id: MeetingID) throws {
        do {
            try files.deleteFolder(id)
        } catch {
            throw MeetingStoreError.sqlite(SQLITE_IOERR)
        }
        try transaction(durable: true) { try deleteRows(id) }
        truncateWAL()
    }

    /// Delete all meetings (Settings > Notetaker): every row and every meeting folder on disk, then a VACUUM so
    /// nothing deleted stays in the file. Meetings in `keeping` (one being recorded) stay with their folders.
    /// Throws `.sqlite(SQLITE_IOERR)` when a folder could not be removed; calling again retries the folders.
    public func deleteAllMeetings(keeping: Set<MeetingID> = []) throws {
        let kept = keeping.map { SQLValue.text($0.uuidString) }
        let list = MeetingStoreSchema.marks(kept.count)
        try transaction(durable: true) {
            try db.run("DELETE FROM meetings" + (kept.isEmpty ? "" : " WHERE id NOT IN (\(list))"), kept)
            // Work keys and asks of no kept meeting, those across meetings included.
            let others = kept.isEmpty ? "" : " WHERE meeting_id IS NULL OR meeting_id NOT IN (\(list))"
            try db.run("DELETE FROM llm_jobs" + others, kept)
            try db.run("DELETE FROM asks" + others, kept)
        }
        try checked {
            // Rebuild the line indexes from the lines left and merge the others, so no deleted term remains.
            try db.exec("INSERT INTO segments_fts(segments_fts) VALUES('rebuild');"
                        + " INSERT INTO segments_words(segments_words) VALUES('rebuild');"
                        + " INSERT INTO docs_fts(docs_fts) VALUES('optimize');"
                        + " INSERT INTO docs_words(docs_words) VALUES('optimize');")
            try db.exec("PRAGMA wal_checkpoint(TRUNCATE); VACUUM; PRAGMA wal_checkpoint(TRUNCATE);")
        }
        var failed = false
        for id in files.folderIDs() where !keeping.contains(id) {
            if (try? files.deleteFolder(id)) == nil { failed = true }
        }
        if failed { throw MeetingStoreError.sqlite(SQLITE_IOERR) }
    }

    /// Applies retention (NOTETAKER.md 5.4, `MeetingRetention.plan`): deletes the audio and the meetings the plan
    /// names, never a live meeting, one with unfinished chunks or one being archived, and keeps the PCM a gap's
    /// Retry needs for up to `MeetingRetention.gapAudioDays`. Run it at launch after crash recovery has queued the
    /// interrupted meetings' chunks, hourly, and when a retention setting changes. Returns what was done; a meeting
    /// whose files could not be removed is left for the next run.
    public func purge(settings: NotetakerSettings, now: Date) throws -> MeetingRetention.Result {
        let (meetings, pending, failed) = try checked { (try allMeetings(), try backlogCounts(), try gapCounts()) }
        let plan = MeetingRetention.plan(meetings: meetings.filter { !archiving.contains($0.id) }, backlogs: pending,
                                         gaps: failed, settings: settings, now: now)
        var done = MeetingRetention.Result(keptPending: plan.keptPending)
        for id in plan.meetingsDeleted {
            guard (try? files.deleteFolder(id)) != nil, (try? transaction({ try deleteRows(id) })) != nil else { continue }
            done.meetingsDeleted.append(id)
        }
        for id in plan.audioDeleted where MeetingAudioArchive.deleteAudio(id, files: files) {
            try checked { try markAudioDeleted(id) }
            done.audioDeleted.append(id)
        }
        // Work keys of meetings deleted while a call was running.
        try checked {
            try db.run("DELETE FROM llm_jobs WHERE meeting_id IS NOT NULL AND meeting_id NOT IN (SELECT id FROM meetings)")
        }
        if !done.meetingsDeleted.isEmpty { truncateWAL() }
        return done
    }

    // MARK: - Audio

    /// Converts the meeting's tracks to m4a once its transcript is complete (`MeetingAudioArchive`) and saves the
    /// new audio state. Returns the stored state unchanged while the meeting is live, has unfinished chunks or
    /// retryable gaps, is not on PCM or is already being archived. Encoding runs off this actor at utility priority.
    /// If a chunk starts to need the PCM during encoding, the new m4a files go and the PCM stays. Throws
    /// `notFound` when the meeting has no row or was deleted during encoding, or
    /// `MeetingAudioArchive.ArchiveError` with the PCM kept.
    public func archiveAudio(_ meetingID: MeetingID) async throws -> MeetingAudioState {
        try await archiveAudio(meetingID) { try MeetingAudioArchive.encode($0, files: $1) }
    }

    /// Delete audio (the meeting window): both tracks' PCM and m4a go and the audio state becomes `deleted`, so a
    /// meeting whose gaps keep its audio (`MeetingRetention.gapAudioDeadline`) lets it go at once; its gap lines
    /// stay without Retry. Returns the stored state unchanged while the meeting is live, has unfinished chunks or is
    /// being archived. Throws `notFound` when the meeting has no row, `.sqlite(SQLITE_IOERR)` when a file stays.
    @discardableResult
    public func deleteAudio(_ meetingID: MeetingID) throws -> MeetingAudioState {
        let meeting = try checked { try requireMeeting(meetingID) }
        guard meeting.audioState != .deleted, !meeting.state.isLive, !archiving.contains(meetingID),
              try checked({ try unfinishedCount(meetingID) }) == 0 else { return meeting.audioState }
        guard MeetingAudioArchive.deleteAudio(meetingID, files: files) else { throw MeetingStoreError.sqlite(SQLITE_IOERR) }
        try checked { try markAudioDeleted(meetingID) }
        return .deleted
    }

    /// `archiveAudio` with its encoding step given, so tests can stand in for it.
    func archiveAudio(_ meetingID: MeetingID,
                      encode: @escaping @Sendable (MeetingID, MeetingFiles) throws -> MeetingAudioState) async throws
        -> MeetingAudioState {
        let meeting = try checked { try requireMeeting(meetingID) }
        guard meeting.audioState == .pcm, !meeting.state.isLive, !archiving.contains(meetingID),
              try checked({ try !needsPCM(meetingID) }) else { return meeting.audioState }
        archiving.insert(meetingID)
        defer { archiving.remove(meetingID) }
        let files = self.files
        let state: MeetingAudioState
        do {
            state = try await Task.detached(priority: .utility) { try encode(meetingID, files) }.value
        } catch {
            if try checked({ try fetchMeeting(meetingID) }) == nil { throw MeetingStoreError.notFound }
            throw error
        }
        guard let current = try checked({ try fetchMeeting(meetingID) }) else {
            MeetingAudioArchive.removeEncoded(meetingID, files: files)
            throw MeetingStoreError.notFound
        }
        guard !current.state.isLive, try checked({ try !needsPCM(meetingID) }) else {
            MeetingAudioArchive.removeEncoded(meetingID, files: files)
            return current.audioState
        }
        try checked {
            try db.run("UPDATE meetings SET audio_state = ? WHERE id = ?", [.text(state.rawValue), .text(meetingID.uuidString)])
        }
        MeetingAudioArchive.removePCM(meetingID, files: files)
        return state
    }

    // MARK: - Export

    /// What Copy and Export need (NOTETAKER.md 5.5): the meeting, My thoughts, the current summary's Markdown (the
    /// edited one when there is one), the action items and the visible lines. "Copy summary" passes
    /// `includeNotes: false, includeTranscript: false`; `footer` is `NotetakerSettings.exportFooter`.
    public func exportInput(_ meetingID: MeetingID, includeNotes: Bool = true, includeTranscript: Bool = true,
                            footer: Bool = false, frontMatter: Bool = true) throws -> MeetingExport.Input {
        try checked {
            let meeting = try requireMeeting(meetingID)
            let summary = try currentArtifacts(meetingID, kind: .summary).last
            return MeetingExport.Input(
                meeting: meeting, notes: try fetchNotes(meetingID), summaryMarkdown: summary?.markdown,
                actionItems: try fetchActionItems(meetingID),
                segments: includeTranscript ? try fetchSegments(meetingID, includeHidden: false) : [],
                includeNotes: includeNotes, footer: footer, frontMatter: frontMatter)
        }
    }

    // MARK: - TranscriptStore

    /// Queues a chunk. A chunk whose ID is already queued is left as it is, so a replay never undoes progress.
    /// Throws `notFound` when the meeting has no row.
    public func insertChunk(_ chunk: ChunkJob) throws {
        try checked {
            try requireRow(chunk.meetingID)
            let values = MeetingStoreSchema.chunkValues(chunk)
            try db.run("INSERT INTO chunks (\(MeetingStoreSchema.chunkColumns)) VALUES (\(MeetingStoreSchema.marks(values.count)))"
                       + " ON CONFLICT(id) DO NOTHING", values)
        }
    }

    public func updateChunk(_ chunk: ChunkJob) throws {
        try checked { try saveChunk(chunk) }
    }

    public func chunks(meetingID: MeetingID) throws -> [ChunkJob] {
        try checked {
            try rows("SELECT \(MeetingStoreSchema.chunkColumns) FROM chunks WHERE meeting_id = ? ORDER BY start_sample, track",
                     [.text(meetingID.uuidString)], MeetingStoreSchema.chunk)
        }
    }

    public func unfinishedChunks() throws -> [ChunkJob] {
        try checked {
            try rows("SELECT \(Self.prefixed(MeetingStoreSchema.chunkColumns, "c")) FROM chunks c"
                     + " JOIN meetings m ON m.id = c.meeting_id WHERE c.status IN ('pending', 'sending')"
                     + " ORDER BY m.started_at, c.meeting_id, c.start_sample, c.track", [], MeetingStoreSchema.chunk)
        }
    }

    /// Saves `chunk` and inserts its lines with their search entries in one transaction; returns the lines with
    /// their row IDs. A line without a speaker takes the name its track was renamed to. Throws `notFound`, saving
    /// nothing, when the meeting has no row.
    public func completeChunk(_ chunk: ChunkJob, segments: [TranscriptSegment]) throws -> [TranscriptSegment] {
        try transaction {
            try requireRow(chunk.meetingID)
            try saveChunk(chunk)
            var renamed: [String: String?] = [:]
            var saved: [TranscriptSegment] = []
            saved.reserveCapacity(segments.count)
            for var segment in segments {
                if segment.speaker == nil {
                    let key = segment.meetingID.uuidString + "/" + segment.track.rawValue
                    if let name = renamed[key] {
                        segment.speaker = name
                    } else {
                        let name = try speaker(of: segment.track, meetingID: segment.meetingID)
                        renamed[key] = .some(name)
                        segment.speaker = name
                    }
                }
                let values = MeetingStoreSchema.segmentInsertValues(segment)
                segment.id = try rows("INSERT INTO segments (\(MeetingStoreSchema.segmentInsertColumns))"
                                      + " VALUES (\(MeetingStoreSchema.marks(values.count))) RETURNING id", values) {
                    Int64($0.int(0))
                }.first
                saved.append(segment)
            }
            return saved
        }
    }

    public func segments(meetingID: MeetingID, includeHidden: Bool) throws -> [TranscriptSegment] {
        try checked { try fetchSegments(meetingID, includeHidden: includeHidden) }
    }

    public func recentSegments(meetingID: MeetingID, track: Track, beforeMs: Int, limit: Int) throws -> [TranscriptSegment] {
        try checked {
            try rows("SELECT \(MeetingStoreSchema.segmentColumns) FROM segments WHERE meeting_id = ? AND track = ?"
                     + " AND hidden IS NULL AND start_ms < ? ORDER BY start_ms DESC, id DESC LIMIT ?",
                     [.text(meetingID.uuidString), .text(track.rawValue), .int(beforeMs), .int(max(0, limit))],
                     MeetingStoreSchema.segment).reversed()
        }
    }

    /// Echo and hallucination checks: no revision bump. Unknown IDs are skipped.
    public func setHidden(_ hidden: SegmentHidden?, segmentIDs: [Int64]) throws {
        guard !segmentIDs.isEmpty else { return }
        try transaction {
            for start in stride(from: 0, to: segmentIDs.count, by: 500) {
                let batch = segmentIDs[start..<min(start + 500, segmentIDs.count)]
                try db.run("UPDATE segments SET hidden = ? WHERE id IN (\(MeetingStoreSchema.marks(batch.count)))",
                           [.optional(hidden?.rawValue)] + batch.map { .int(Int($0)) })
            }
        }
    }

    /// Adds a mark, or closes one: a mark with the same meeting, kind, track and start replaces the stored one's
    /// end and label, so a span can be saved open when it starts (`endMs` nil) and again when it ends. The commit is
    /// durable: a dictated or muted span must outlast a power cut as surely as the audio it keeps out of the
    /// transcript. Throws `notFound` when the meeting has no row.
    public func addMark(_ mark: MeetingMark) throws {
        try transaction(durable: true) {
            try requireRow(mark.meetingID)
            try db.run("UPDATE marks SET end_ms = ?, label = ? WHERE meeting_id = ? AND kind = ? AND track IS ? AND start_ms = ?",
                       [.optional(mark.endMs), .optional(mark.label), .text(mark.meetingID.uuidString),
                        .text(mark.kind.rawValue), .optional(mark.track?.rawValue), .int(mark.startMs)])
            guard try changes() == 0 else { return }
            try db.run("INSERT INTO marks (\(MeetingStoreSchema.markColumns)) VALUES (?, ?, ?, ?, ?, ?)",
                       [.text(mark.meetingID.uuidString), .text(mark.kind.rawValue), .optional(mark.track?.rawValue),
                        .int(mark.startMs), .optional(mark.endMs), .optional(mark.label)])
        }
    }

    public func marks(meetingID: MeetingID) throws -> [MeetingMark] {
        try checked {
            try rows("SELECT \(MeetingStoreSchema.markColumns) FROM marks WHERE meeting_id = ? ORDER BY start_ms, rowid",
                     [.text(meetingID.uuidString)], MeetingStoreSchema.mark)
        }
    }

    public func setPendingSeconds(_ seconds: Double, meetingID: MeetingID) throws {
        try checked {
            try db.run("UPDATE meetings SET pending_seconds = ? WHERE id = ?", [.double(seconds), .text(meetingID.uuidString)])
        }
    }

    // MARK: - NotesStore

    public func meeting(_ id: MeetingID) throws -> MeetingRecord? {
        try checked { try fetchMeeting(id) }
    }

    public func notes(meetingID: MeetingID) throws -> MeetingNotes? {
        try checked { try fetchNotes(meetingID) }
    }

    public func artifacts(meetingID: MeetingID, kind: ArtifactKind?) throws -> [Artifact] {
        try checked { try currentArtifacts(meetingID, kind: kind) }
    }

    /// Inserts `artifact` (replacing the row with its ID, if any) and marks the current artifact with the same
    /// kind, part index and line ID superseded. A current summary also becomes the meeting's searchable summary.
    /// Throws `notFound` when the meeting has no row.
    public func saveArtifact(_ artifact: Artifact) throws {
        try transaction {
            try requireRow(artifact.meetingID)
            try insertArtifact(artifact)
            if artifact.kind == .summary, !artifact.superseded {
                try writeDoc(artifact.meetingID, .summary,
                             MeetingSearch.summaryText(markdown: artifact.markdown, json: artifact.json))
            }
        }
    }

    public func actionItems(meetingID: MeetingID) throws -> [ActionItem] {
        try checked { try fetchActionItems(meetingID) }
    }

    /// Replaces the meeting's action items, keeping their order. Throws `notFound` when the meeting has no row.
    public func replaceActionItems(_ items: [ActionItem], meetingID: MeetingID) throws {
        try transaction {
            try requireRow(meetingID)
            try db.run("DELETE FROM action_items WHERE meeting_id = ?", [.text(meetingID.uuidString)])
            for (position, item) in items.enumerated() {
                var item = item
                item.meetingID = meetingID
                try upsertActionItem(item, position: position)
            }
        }
    }

    /// Sets the title unless the user named the meeting and `source` is not `.user`. A meeting with no row is
    /// skipped.
    public func setTitle(_ title: String, source: MeetingTitleSource, meetingID: MeetingID) throws {
        try transaction {
            try db.run("UPDATE meetings SET title = ?, title_source = ?, updated_at = ?"
                       + " WHERE id = ? AND (title_source != 'user' OR ? = 'user')",
                       [.text(title), .text(source.rawValue), MeetingStoreSchema.seconds(clock.now()),
                        .text(meetingID.uuidString), .text(source.rawValue)])
            if try changes() > 0 { try writeDoc(meetingID, .title, title) }
        }
    }

    public func setState(_ state: MeetingState, meetingID: MeetingID) throws {
        try checked {
            try db.run("UPDATE meetings SET state = ?, updated_at = ? WHERE id = ?",
                       [.text(state.rawValue), MeetingStoreSchema.seconds(clock.now()), .text(meetingID.uuidString)])
        }
    }

    /// Inserts or replaces the ask by ID. Throws `notFound` when it names a meeting that has no row.
    public func saveAsk(_ ask: AskRecord) throws {
        try checked {
            if let meetingID = ask.meetingID { try requireRow(meetingID) }
            let values = MeetingStoreSchema.askValues(ask)
            try db.run("INSERT INTO asks (\(MeetingStoreSchema.askColumns)) VALUES (\(MeetingStoreSchema.marks(values.count)))"
                       + " ON CONFLICT(id) DO UPDATE SET " + Self.updates(MeetingStoreSchema.askColumns), values)
        }
    }

    public func asks(meetingID: MeetingID) throws -> [AskRecord] {
        try checked {
            try rows("SELECT \(MeetingStoreSchema.askColumns) FROM asks WHERE meeting_id = ? ORDER BY created_at, rowid",
                     [.text(meetingID.uuidString)], MeetingStoreSchema.ask)
        }
    }

    // MARK: - LLMJobStore

    public func saveJob(_ job: LLMJobRecord) throws {
        try checked {
            let values = MeetingStoreSchema.jobValues(job)
            try db.run("INSERT INTO llm_jobs (\(MeetingStoreSchema.jobColumns)) VALUES (\(MeetingStoreSchema.marks(values.count)))"
                       + " ON CONFLICT(id) DO UPDATE SET " + Self.updates(MeetingStoreSchema.jobColumns), values)
        }
    }

    /// Updates an existing job. An in-flight request cannot restore a key that was deleted while it was running.
    public func updateJob(_ job: LLMJobRecord) throws {
        try checked {
            let values = MeetingStoreSchema.jobValues(job)
            try db.run("UPDATE llm_jobs SET meeting_id = ?, kind = ?, priority = ?, model = ?, status = ?,"
                       + " not_before = ?, attempts = ?, created_at = ? WHERE id = ?",
                       Array(values.dropFirst()) + [.text(job.key)])
        }
    }

    public func job(key: String) throws -> LLMJobRecord? {
        try checked {
            try rows("SELECT \(MeetingStoreSchema.jobColumns) FROM llm_jobs WHERE id = ?", [.text(key)], MeetingStoreSchema.job).first
        }
    }

    public func pendingJobs() throws -> [LLMJobRecord] {
        try checked {
            try rows("SELECT \(MeetingStoreSchema.jobColumns) FROM llm_jobs WHERE status IN ('pending', 'running')"
                     + " ORDER BY created_at, id", [], MeetingStoreSchema.job)
        }
    }

    public func deleteJob(key: String) throws {
        try checked { try db.run("DELETE FROM llm_jobs WHERE id = ?", [.text(key)]) }
    }

    // MARK: - Statements

    /// Runs `body`, turning a SQLite failure into `MeetingStoreError.sqlite` with its result code.
    func checked<T>(_ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch let error as MeetingStoreError {
            throw error
        } catch let error as SQLiteError {
            throw MeetingStoreError.sqlite(error.code)
        } catch {
            throw MeetingStoreError.sqlite(SQLITE_ERROR)
        }
    }

    /// `body` in one transaction: every write or none. A call inside an open transaction joins it. Every commit
    /// syncs the WAL (`synchronous=FULL`); a `durable` one also asks the drive to flush its cache (`fullfsync`,
    /// F_FULLFSYNC, about 20 ms), so marks and deletes survive a power cut, not only a crash.
    func transaction<T>(durable: Bool = false, _ body: () throws -> T) throws -> T {
        try checked {
            if inTransaction { return try body() }
            if durable { try db.exec("PRAGMA fullfsync=ON") }
            defer { if durable { try? db.exec("PRAGMA fullfsync=OFF") } }
            try db.exec("BEGIN IMMEDIATE")
            inTransaction = true
            defer { inTransaction = false }
            do {
                let value = try body()
                try db.exec("COMMIT")
                if durable { durableCommits += 1 }
                return value
            } catch {
                try? db.exec("ROLLBACK")
                throw error
            }
        }
    }

    /// The rows of `query` read by `read`; a row it cannot read is skipped.
    func rows<T>(_ query: String, _ values: [SQLValue] = [], _ read: (Statement) -> T?) throws -> [T] {
        let statement = try db.prepare(query)
        try statement.bind(values)
        var out: [T] = []
        while try statement.step() {
            if let row = read(statement) { out.append(row) }
        }
        return out
    }

    /// The first column of the first row as an integer, 0 when there is no row.
    func count(_ query: String, _ values: [SQLValue] = []) throws -> Int {
        try rows(query, values) { $0.int(0) }.first ?? 0
    }

    /// Rows the last INSERT, UPDATE or DELETE changed, trigger work not counted.
    private func changes() throws -> Int { try count("SELECT changes()") }

    /// The WAL keeps old page images until a checkpoint; truncating it drops deleted text from disk.
    private func truncateWAL() {
        try? db.exec("PRAGMA wal_checkpoint(TRUNCATE);")
    }

    /// "c.id, c.meeting_id, ..." for a query that names its table.
    private static func prefixed(_ columns: String, _ table: String) -> String {
        columns.split(separator: ",").map { "\(table)." + $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .joined(separator: ", ")
    }

    /// "b = excluded.b, c = excluded.c" for every column after the first (the key).
    private static func updates(_ columns: String) -> String {
        columns.split(separator: ",").dropFirst().map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .map { "\($0) = excluded.\($0)" }.joined(separator: ", ")
    }

    // MARK: - Rows

    func fetchMeeting(_ id: MeetingID) throws -> MeetingRecord? {
        try rows("SELECT \(MeetingStoreSchema.meetingColumns) FROM meetings WHERE id = ?", [.text(id.uuidString)],
                 MeetingStoreSchema.meeting).first
    }

    private func requireMeeting(_ id: MeetingID) throws -> MeetingRecord {
        guard let meeting = try fetchMeeting(id) else { throw MeetingStoreError.notFound }
        return meeting
    }

    /// Throws `notFound` unless the meeting has a row: nothing is written for a meeting that is gone.
    private func requireRow(_ id: MeetingID) throws {
        guard try count("SELECT COUNT(*) FROM meetings WHERE id = ?", [.text(id.uuidString)]) > 0 else {
            throw MeetingStoreError.notFound
        }
    }

    private func allMeetings() throws -> [MeetingRecord] {
        try rows("SELECT \(MeetingStoreSchema.meetingColumns) FROM meetings ORDER BY started_at, id", [],
                 MeetingStoreSchema.meeting)
    }

    private func write(_ meeting: MeetingRecord) throws {
        let stored = try requireMeeting(meeting.id)
        var row = meeting
        if stored.titleSource == .user, meeting.titleSource != .user {
            row.title = stored.title
            row.titleSource = .user
        }
        let pairs = zip(Self.meetingColumnList, MeetingStoreSchema.meetingValues(row))
            .filter { $0.0 != "id" && $0.0 != "revision" }
        try db.run("UPDATE meetings SET " + pairs.map { "\($0.0) = ?" }.joined(separator: ", ") + " WHERE id = ?",
                   pairs.map(\.1) + [.text(row.id.uuidString)])
        if row.title != stored.title { try writeDoc(row.id, .title, row.title) }
    }

    private static let meetingColumnList = MeetingStoreSchema.meetingColumns.split(separator: ",")
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

    private static let chunkColumnList = MeetingStoreSchema.chunkColumns.split(separator: ",")
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

    @discardableResult
    private func bump(_ meetingID: MeetingID) throws -> Int {
        let revisions = try rows("UPDATE meetings SET revision = revision + 1, updated_at = ? WHERE id = ? RETURNING revision",
                                 [MeetingStoreSchema.seconds(clock.now()), .text(meetingID.uuidString)]) { $0.int(0) }
        guard let revision = revisions.first else { throw MeetingStoreError.notFound }
        return revision
    }

    private func backlogCounts() throws -> [MeetingID: Int] {
        let pairs = try rows("SELECT meeting_id, COUNT(*) FROM chunks WHERE status IN ('pending', 'sending') GROUP BY meeting_id") { s in
            MeetingStoreSchema.uuid(s, 0).map { ($0, s.int(1)) }
        }
        return Dictionary(pairs, uniquingKeysWith: +)
    }

    private func gapCounts() throws -> [MeetingID: Int] {
        let pairs = try rows("SELECT meeting_id, COUNT(*) FROM chunks WHERE status = 'failed' GROUP BY meeting_id") { s in
            MeetingStoreSchema.uuid(s, 0).map { ($0, s.int(1)) }
        }
        return Dictionary(pairs, uniquingKeysWith: +)
    }

    private func markAudioDeleted(_ meetingID: MeetingID) throws {
        try db.run("UPDATE meetings SET audio_state = ? WHERE id = ?",
                   [.text(MeetingAudioState.deleted.rawValue), .text(meetingID.uuidString)])
    }

    private func unfinishedCount(_ meetingID: MeetingID) throws -> Int {
        try count("SELECT COUNT(*) FROM chunks WHERE meeting_id = ? AND status IN ('pending', 'sending')",
                  [.text(meetingID.uuidString)])
    }

    private func needsPCM(_ meetingID: MeetingID) throws -> Bool {
        try count("SELECT EXISTS (SELECT 1 FROM chunks WHERE meeting_id = ? AND status IN ('pending', 'sending', 'failed'))",
                  [.text(meetingID.uuidString)]) != 0
    }

    private func saveChunk(_ chunk: ChunkJob) throws {
        let pairs = zip(Self.chunkColumnList, MeetingStoreSchema.chunkValues(chunk)).filter { $0.0 != "id" }
        try db.run("UPDATE chunks SET " + pairs.map { "\($0.0) = ?" }.joined(separator: ", ") + " WHERE id = ?",
                   pairs.map(\.1) + [.text(chunk.id.uuidString)])
    }

    /// The name the track's lines carry after a rename (the newest line's); nil when it was never renamed.
    private func speaker(of track: Track, meetingID: MeetingID) throws -> String? {
        try rows("SELECT speaker FROM segments WHERE meeting_id = ? AND track = ? ORDER BY id DESC LIMIT 1",
                 [.text(meetingID.uuidString), .text(track.rawValue)]) { $0.text(0) }.first
    }

    private func fetchSegments(_ meetingID: MeetingID, includeHidden: Bool) throws -> [TranscriptSegment] {
        try rows("SELECT \(MeetingStoreSchema.segmentColumns) FROM segments WHERE meeting_id = ?"
                 + (includeHidden ? "" : " AND hidden IS NULL") + " ORDER BY start_ms, id",
                 [.text(meetingID.uuidString)], MeetingStoreSchema.segment)
    }

    private func fetchNotes(_ meetingID: MeetingID) throws -> MeetingNotes? {
        try rows("SELECT \(MeetingStoreSchema.notesColumns) FROM notes WHERE meeting_id = ?", [.text(meetingID.uuidString)],
                 MeetingStoreSchema.notes).first
    }

    private func fetchActionItems(_ meetingID: MeetingID) throws -> [ActionItem] {
        try rows("SELECT \(MeetingStoreSchema.actionItemColumns) FROM action_items WHERE meeting_id = ?"
                 + " ORDER BY position, rowid", [.text(meetingID.uuidString)], MeetingStoreSchema.actionItem)
    }

    private func upsertActionItem(_ item: ActionItem, position: Int) throws {
        let values = MeetingStoreSchema.actionItemValues(item, position: position)
        try db.run("INSERT INTO action_items (\(MeetingStoreSchema.actionItemColumns))"
                   + " VALUES (\(MeetingStoreSchema.marks(values.count)))"
                   + " ON CONFLICT(id) DO UPDATE SET " + Self.updates(MeetingStoreSchema.actionItemColumns), values)
    }

    private func currentArtifacts(_ meetingID: MeetingID, kind: ArtifactKind?) throws -> [Artifact] {
        var values: [SQLValue] = [.text(meetingID.uuidString)]
        if let kind { values.append(.text(kind.rawValue)) }
        return try rows("SELECT \(MeetingStoreSchema.artifactColumns) FROM artifacts WHERE meeting_id = ?"
                        + (kind == nil ? "" : " AND kind = ?") + " AND superseded = 0 ORDER BY created_at, rowid",
                        values, MeetingStoreSchema.artifact)
    }

    /// Supersedes the current artifact with the same kind, part index and line ID, then saves `artifact`.
    private func insertArtifact(_ artifact: Artifact) throws {
        try db.run("UPDATE artifacts SET superseded = 1 WHERE meeting_id = ? AND kind = ? AND part_index IS ?"
                   + " AND line_id IS ? AND superseded = 0",
                   [.text(artifact.meetingID.uuidString), .text(artifact.kind.rawValue), .optional(artifact.partIndex),
                    .optional(artifact.lineID)])
        let values = MeetingStoreSchema.artifactValues(artifact)
        try db.run("INSERT OR REPLACE INTO artifacts (\(MeetingStoreSchema.artifactColumns))"
                   + " VALUES (\(MeetingStoreSchema.marks(values.count)))", values)
    }

    /// Removes a meeting's rows; foreign keys and triggers take the rest, search entries included.
    private func deleteRows(_ id: MeetingID) throws {
        try db.run("DELETE FROM meetings WHERE id = ?", [.text(id.uuidString)])
        try db.run("DELETE FROM llm_jobs WHERE meeting_id = ?", [.text(id.uuidString)])
    }

    /// Replaces one of the meeting's searchable texts (`docs_fts` and `docs_words`); empty text removes it.
    private func writeDoc(_ meetingID: MeetingID, _ source: MeetingSearchHit.Source, _ body: String) throws {
        let key: [SQLValue] = [.text(meetingID.uuidString), .text(source.rawValue)]
        try db.run("DELETE FROM docs_fts WHERE meeting_id = ? AND kind = ?", key)
        try db.run("DELETE FROM docs_words WHERE meeting_id = ? AND kind = ?", key)
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        try MeetingStoreSchema.insertDoc(db, key + [.text(text)])
    }
}
