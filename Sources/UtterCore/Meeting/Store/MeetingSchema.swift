import Foundation

/// The Notetaker database (SPEC 14.15): `Meetings/meetings.sqlite` with the tables of NOTETAKER.md 5.2, in WAL mode
/// with `secure_delete`, `synchronous=FULL` and foreign keys on, `user_version` 2. Each searchable text has two FTS5
/// indexes with prefix indexes for 2 and 3 characters: one with the porter stemmer over unicode61, for whole words
/// ("prices" finds "pricing"), and one over unicode61 alone, for the word still being typed ("meeti" finds
/// "meeting", which the stemmer keeps as "meet"). `segments_fts` and `segments_words` index transcript lines (external
/// content indexes that triggers keep in step with `segments`, cascaded deletes included); `docs_fts` and
/// `docs_words` hold each meeting's title, My thoughts and summary as plain text (written by `MeetingStore` under one
/// row ID in both, emptied by a trigger when the meeting goes).
///
/// Beyond NOTETAKER.md 5.2: `marks.track` (dictated and mic_muted belong to You, system_silent to Them, paused to
/// both); `marks` and `asks` reference `meetings` so a delete removes them too; `asks.enough` and
/// `asks.sources_checked`, which `AskRecord` carries; `llm_jobs.meeting_id` may be NULL, as
/// `LLMJobRecord.meetingID` may, and has no foreign key, so the scheduler's bookkeeping never fails on a meeting
/// deleted mid-call; `action_items.position` keeps the order the summary gave; `notes.next_line_number`
/// (`MeetingNotes.nextLineNumber`), so a deleted line's ID is never given again; an index on every child table's
/// `meeting_id`, so a cascade never scans.
///
/// Version 2 replaced version 1's search tables (porter only, no prefix indexes) and erased the text of lines
/// deleted before Delete line erased it; a version 1 file is moved on when it opens (`prepare`).
///
/// The row codecs below are the only code that knows a column's position.
enum MeetingStoreSchema {
    static let version = 2

    /// The FTS5 tables, each with FTS5's own secure delete on (SQLite 3.42 and later): a deleted line's terms leave
    /// the index at once rather than at the next merge. An older library keeps the default.
    static let searchTables = ["segments_fts", "segments_words", "docs_fts", "docs_words"]

    private static let tables = """
        CREATE TABLE IF NOT EXISTS meetings (
          id TEXT PRIMARY KEY,
          title TEXT NOT NULL,
          title_source TEXT NOT NULL,
          started_at REAL NOT NULL,
          ended_at REAL,
          recorded_ms INTEGER NOT NULL DEFAULT 0,
          state TEXT NOT NULL,
          source TEXT NOT NULL,
          app_bundle_id TEXT,
          app_name TEXT,
          calendar_event_id TEXT,
          attendees_json TEXT,
          system_audio TEXT NOT NULL,
          headphones INTEGER,
          revision INTEGER NOT NULL DEFAULT 0,
          pending_seconds REAL NOT NULL DEFAULT 0,
          audio_state TEXT NOT NULL,
          created_at REAL NOT NULL,
          updated_at REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS meetings_started ON meetings(started_at DESC);

        CREATE TABLE IF NOT EXISTS chunks (
          id TEXT PRIMARY KEY,
          meeting_id TEXT NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
          track TEXT NOT NULL,
          start_sample INTEGER NOT NULL,
          end_sample INTEGER NOT NULL,
          trim_map_json TEXT NOT NULL,
          voiced_ms INTEGER NOT NULL,
          status TEXT NOT NULL,
          engine TEXT,
          model TEXT,
          billed_seconds REAL,
          attempts INTEGER NOT NULL DEFAULT 0,
          retry_after REAL,
          failure TEXT,
          whisper_prompt TEXT
        );
        CREATE INDEX IF NOT EXISTS chunks_pending ON chunks(status, meeting_id);
        CREATE INDEX IF NOT EXISTS chunks_meeting ON chunks(meeting_id, start_sample);

        CREATE TABLE IF NOT EXISTS segments (
          id INTEGER PRIMARY KEY,
          meeting_id TEXT NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
          chunk_id TEXT NOT NULL,
          track TEXT NOT NULL,
          start_ms INTEGER NOT NULL,
          end_ms INTEGER NOT NULL,
          text TEXT NOT NULL,
          engine TEXT NOT NULL,
          speaker TEXT,
          hidden TEXT
        );
        CREATE INDEX IF NOT EXISTS segments_time ON segments(meeting_id, start_ms);
        CREATE VIRTUAL TABLE IF NOT EXISTS segments_fts USING fts5(text, content='segments', content_rowid='id',
                                                                    tokenize='porter unicode61', prefix='2 3');
        CREATE VIRTUAL TABLE IF NOT EXISTS segments_words USING fts5(text, content='segments', content_rowid='id',
                                                                      tokenize='unicode61', prefix='2 3');
        CREATE TRIGGER IF NOT EXISTS segments_fts_insert AFTER INSERT ON segments BEGIN
          INSERT INTO segments_fts(rowid, text) VALUES (new.id, new.text);
          INSERT INTO segments_words(rowid, text) VALUES (new.id, new.text);
        END;
        CREATE TRIGGER IF NOT EXISTS segments_fts_delete AFTER DELETE ON segments BEGIN
          INSERT INTO segments_fts(segments_fts, rowid, text) VALUES ('delete', old.id, old.text);
          INSERT INTO segments_words(segments_words, rowid, text) VALUES ('delete', old.id, old.text);
        END;
        CREATE TRIGGER IF NOT EXISTS segments_fts_update AFTER UPDATE OF text ON segments BEGIN
          INSERT INTO segments_fts(segments_fts, rowid, text) VALUES ('delete', old.id, old.text);
          INSERT INTO segments_words(segments_words, rowid, text) VALUES ('delete', old.id, old.text);
          INSERT INTO segments_fts(rowid, text) VALUES (new.id, new.text);
          INSERT INTO segments_words(rowid, text) VALUES (new.id, new.text);
        END;

        CREATE TABLE IF NOT EXISTS marks (
          meeting_id TEXT NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
          kind TEXT NOT NULL,
          track TEXT,
          start_ms INTEGER NOT NULL,
          end_ms INTEGER,
          label TEXT
        );
        CREATE INDEX IF NOT EXISTS marks_meeting ON marks(meeting_id, start_ms);

        CREATE TABLE IF NOT EXISTS notes (
          meeting_id TEXT PRIMARY KEY REFERENCES meetings(id) ON DELETE CASCADE,
          body TEXT NOT NULL,
          line_stamps_json TEXT NOT NULL,
          updated_at REAL NOT NULL,
          next_line_number INTEGER NOT NULL DEFAULT 1
        );

        CREATE TABLE IF NOT EXISTS artifacts (
          id TEXT PRIMARY KEY,
          meeting_id TEXT NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
          kind TEXT NOT NULL,
          part_index INTEGER,
          line_id TEXT,
          json TEXT,
          markdown TEXT,
          input_revision INTEGER NOT NULL,
          input_through_ms INTEGER,
          model TEXT NOT NULL,
          prompt_version TEXT NOT NULL,
          tokens INTEGER,
          edited INTEGER NOT NULL DEFAULT 0,
          superseded INTEGER NOT NULL DEFAULT 0,
          created_at REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS artifacts_meeting ON artifacts(meeting_id, kind, superseded);

        CREATE TABLE IF NOT EXISTS action_items (
          id TEXT PRIMARY KEY,
          meeting_id TEXT NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
          task_key TEXT NOT NULL,
          text TEXT NOT NULL,
          owner TEXT,
          due TEXT,
          done INTEGER NOT NULL DEFAULT 0,
          cite_ms INTEGER,
          quote TEXT,
          verified INTEGER NOT NULL,
          manual INTEGER NOT NULL DEFAULT 0,
          stale INTEGER NOT NULL DEFAULT 0,
          position INTEGER NOT NULL DEFAULT 0
        );
        CREATE INDEX IF NOT EXISTS action_items_meeting ON action_items(meeting_id, position);

        CREATE TABLE IF NOT EXISTS asks (
          id TEXT PRIMARY KEY,
          meeting_id TEXT REFERENCES meetings(id) ON DELETE CASCADE,
          question TEXT NOT NULL,
          answer TEXT,
          citations_json TEXT,
          skill TEXT,
          enough INTEGER NOT NULL DEFAULT 1,
          sources_checked INTEGER NOT NULL DEFAULT 1,
          model TEXT,
          tokens INTEGER,
          created_at REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS asks_meeting ON asks(meeting_id, created_at);

        CREATE TABLE IF NOT EXISTS llm_jobs (
          id TEXT PRIMARY KEY,
          meeting_id TEXT,
          kind TEXT NOT NULL,
          priority INTEGER NOT NULL,
          model TEXT NOT NULL,
          status TEXT NOT NULL,
          not_before REAL,
          attempts INTEGER NOT NULL DEFAULT 0,
          created_at REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS llm_jobs_status ON llm_jobs(status, created_at);
        CREATE INDEX IF NOT EXISTS llm_jobs_meeting ON llm_jobs(meeting_id);

        CREATE VIRTUAL TABLE IF NOT EXISTS docs_fts USING fts5(meeting_id UNINDEXED, kind UNINDEXED, body,
                                                                 tokenize='porter unicode61', prefix='2 3');
        CREATE VIRTUAL TABLE IF NOT EXISTS docs_words USING fts5(meeting_id UNINDEXED, kind UNINDEXED, body,
                                                                   tokenize='unicode61', prefix='2 3');
        CREATE TRIGGER IF NOT EXISTS meetings_docs_delete AFTER DELETE ON meetings BEGIN
          DELETE FROM docs_fts WHERE meeting_id = old.id;
          DELETE FROM docs_words WHERE meeting_id = old.id;
        END;
        """

    /// Sets the connection's pragmas, then creates what is missing and moves a version 1 file on, all in one
    /// transaction. Safe on every open. A file a newer build wrote (`user_version` above 2) opens as it is: every
    /// statement names its columns.
    static func prepare(_ db: SQLiteDB) throws {
        // Per connection, outside any transaction. secure_delete zeroes deleted rows instead of leaving them in
        // free pages (NOTETAKER.md 5.3); FULL syncs the WAL at every commit (`MeetingStore.transaction`).
        try db.exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA secure_delete=ON; PRAGMA foreign_keys=ON;")
        var migrated = false
        try db.exec("BEGIN IMMEDIATE")
        do {
            let found = try userVersion(db)
            var docs: [[SQLValue]] = []
            if found < version, try exists(db, "segments_fts") {
                docs = try dropOldSearch(db)
                try addNextLineNumber(db)
                migrated = true
            }
            try db.exec(tables)
            if found < version {
                for table in searchTables {
                    try? db.exec("INSERT INTO \(table)(\(table), rank) VALUES('secure-delete', 1);")
                }
                try db.exec("INSERT INTO segments_fts(segments_fts) VALUES('rebuild');"
                            + " INSERT INTO segments_words(segments_words) VALUES('rebuild');")
                for doc in docs { try insertDoc(db, doc) }
                try db.exec("PRAGMA user_version=\(version)")
            }
            try db.exec("COMMIT")
        } catch {
            try? db.exec("ROLLBACK")
            throw error
        }
        // The old search tables' pages, zeroed, reach the file and leave the WAL.
        if migrated { try? db.exec("PRAGMA wal_checkpoint(TRUNCATE);") }
    }

    /// One searchable text in both docs indexes, under one row ID; `values` are meeting ID, kind and body.
    static func insertDoc(_ db: SQLiteDB, _ values: [SQLValue]) throws {
        try db.run("INSERT INTO docs_fts (meeting_id, kind, body) VALUES (?, ?, ?)", values)
        try db.run("INSERT INTO docs_words (rowid, meeting_id, kind, body) VALUES (last_insert_rowid(), ?, ?, ?)", values)
    }

    /// Version 1's search tables and triggers go (`tables` makes them again, to be filled from `segments` and the
    /// docs returned). Lines deleted under version 1 lose their text, along with later prompts that may quote it.
    private static func dropOldSearch(_ db: SQLiteDB) throws -> [[SQLValue]] {
        var docs: [[SQLValue]] = []
        if try exists(db, "docs_fts") {
            let rows = try db.prepare("SELECT meeting_id, kind, body FROM docs_fts"
                                      + " WHERE meeting_id IN (SELECT id FROM meetings) ORDER BY rowid")
            while try rows.step() {
                guard let meetingID = rows.text(0), let kind = rows.text(1), let body = rows.text(2) else { continue }
                docs.append([.text(meetingID), .text(kind), .text(body)])
            }
        }
        try db.exec("""
            DROP TRIGGER IF EXISTS segments_fts_insert; DROP TRIGGER IF EXISTS segments_fts_delete;
            DROP TRIGGER IF EXISTS segments_fts_update; DROP TRIGGER IF EXISTS meetings_docs_delete;
            DROP TABLE IF EXISTS segments_fts; DROP TABLE IF EXISTS segments_words;
            DROP TABLE IF EXISTS docs_fts; DROP TABLE IF EXISTS docs_words;
            UPDATE chunks AS later SET whisper_prompt = NULL
            WHERE whisper_prompt IS NOT NULL AND EXISTS (
              SELECT 1 FROM segments AS deleted LEFT JOIN chunks AS source ON source.id = deleted.chunk_id
              WHERE deleted.meeting_id = later.meeting_id AND deleted.track = later.track
                AND deleted.hidden = 'deleted' AND deleted.text != ''
                AND later.start_sample > COALESCE(source.start_sample, -1));
            UPDATE segments SET text = '' WHERE hidden = 'deleted' AND text != '';
            """)
        return docs
    }

    /// `notes.next_line_number` for a file made before it existed: it starts past every line number its stamps
    /// and its enhancements name, so no earlier line's ID, or its enhancement, comes back.
    private static func addNextLineNumber(_ db: SQLiteDB) throws {
        let columns = try db.prepare("SELECT COUNT(*) FROM pragma_table_info('notes') WHERE name = 'next_line_number'")
        guard try columns.step(), columns.int(0) == 0, try exists(db, "notes") else { return }
        try db.exec("""
            ALTER TABLE notes ADD COLUMN next_line_number INTEGER NOT NULL DEFAULT 1;
            UPDATE notes SET next_line_number = 1 + MAX(
              COALESCE((SELECT MAX(CAST(substr(j.value ->> '$.id', 2) AS INTEGER))
                        FROM json_each(CASE WHEN json_valid(notes.line_stamps_json) THEN notes.line_stamps_json ELSE '[]' END) j
                        WHERE CASE WHEN j.type = 'object' THEN j.value ->> '$.id' GLOB 'L[0-9]*' ELSE 0 END), 0),
              COALESCE((SELECT MAX(CAST(substr(a.line_id, 2) AS INTEGER)) FROM artifacts a
                        WHERE a.meeting_id = notes.meeting_id AND a.kind = 'enhancement' AND a.line_id GLOB 'L[0-9]*'), 0));
            """)
    }

    private static func exists(_ db: SQLiteDB, _ name: String) throws -> Bool {
        let statement = try db.prepare("SELECT COUNT(*) FROM sqlite_master WHERE name = ?")
        try statement.bind([.text(name)])
        return try statement.step() && statement.int(0) > 0
    }

    private static func userVersion(_ db: SQLiteDB) throws -> Int {
        let statement = try db.prepare("PRAGMA user_version")
        guard try statement.step() else { return 0 }
        return statement.int(0)
    }

    /// "?, ?, ?" for `count` values.
    static func marks(_ count: Int) -> String { Array(repeating: "?", count: count).joined(separator: ", ") }

    // MARK: - meetings

    static let meetingColumns = """
        id, title, title_source, started_at, ended_at, recorded_ms, state, source, app_bundle_id, app_name, \
        calendar_event_id, attendees_json, system_audio, headphones, revision, pending_seconds, audio_state, \
        created_at, updated_at
        """

    static func meetingValues(_ m: MeetingRecord) -> [SQLValue] {
        [.text(m.id.uuidString), .text(m.title), .text(m.titleSource.rawValue), seconds(m.startedAt),
         .optional(m.endedAt.map(\.timeIntervalSince1970)), .int(m.recordedMs), .text(m.state.rawValue),
         .text(m.source.rawValue), .optional(m.app?.bundleID), .optional(m.app?.name), .optional(m.calendarEventID),
         .optional(m.attendees.isEmpty ? nil : json(m.attendees)), .text(m.systemAudio.rawValue),
         .optional(m.headphones.map { $0 ? 1 : 0 }), .int(m.revision), .double(m.pendingSeconds),
         .text(m.audioState.rawValue), seconds(m.createdAt), seconds(m.updatedAt)]
    }

    /// Nil for a row this build cannot read (a state a newer build added): it is left alone, never rewritten.
    static func meeting(_ s: Statement) -> MeetingRecord? {
        guard let id = uuid(s, 0), let title = s.text(1), let state = s.text(6).flatMap(MeetingState.init(rawValue:))
        else { return nil }
        let app = s.text(8).map { CallApp(bundleID: $0, name: s.text(9) ?? $0) }
        return MeetingRecord(
            id: id, title: title, titleSource: s.text(2).flatMap(MeetingTitleSource.init(rawValue:)) ?? .auto,
            startedAt: date(s, 3), endedAt: optionalDate(s, 4), recordedMs: s.int(5), state: state,
            source: s.text(7).flatMap(MeetingStartSource.init(rawValue:)) ?? .menu, app: app,
            calendarEventID: s.text(10), attendees: decode([String].self, s.text(11)) ?? [],
            systemAudio: s.text(12).flatMap(SystemAudioStatus.init(rawValue:)) ?? .ok,
            headphones: s.isNull(13) ? nil : s.int(13) != 0, revision: s.int(14), pendingSeconds: s.double(15),
            audioState: s.text(16).flatMap(MeetingAudioState.init(rawValue:)) ?? .pcm,
            createdAt: date(s, 17), updatedAt: date(s, 18))
    }

    // MARK: - chunks

    static let chunkColumns = """
        id, meeting_id, track, start_sample, end_sample, trim_map_json, voiced_ms, status, engine, model, \
        billed_seconds, attempts, retry_after, failure, whisper_prompt
        """

    static func chunkValues(_ c: ChunkJob) -> [SQLValue] {
        [.text(c.id.uuidString), .text(c.meetingID.uuidString), .text(c.track.rawValue), .int(c.startSample),
         .int(c.endSample), .text(json(c.trimMap)), .int(c.voicedMs), .text(c.status.rawValue),
         .optional(c.engine?.rawValue), .optional(c.model?.rawValue), .optional(c.billedSeconds), .int(c.attempts),
         .optional(c.retryAfter.map(\.timeIntervalSince1970)), .optional(c.failure), .optional(c.whisperPrompt)]
    }

    static func chunk(_ s: Statement) -> ChunkJob? {
        guard let id = uuid(s, 0), let meetingID = uuid(s, 1), let track = s.text(2).flatMap(Track.init(rawValue:)),
              let status = s.text(7).flatMap(ChunkStatus.init(rawValue:)) else { return nil }
        let start = s.int(3), end = s.int(4)
        // A map that no longer reads uploads the whole range: more silence, the same words.
        let map = decode(TrimMap.self, s.text(5)) ?? .whole(start: start, count: max(0, end - start))
        return ChunkJob(id: id, meetingID: meetingID, track: track, startSample: start, endSample: end, trimMap: map,
                        voicedMs: s.int(6), status: status, engine: s.text(8).flatMap(TranscriptEngine.init(rawValue:)),
                        model: s.text(9).flatMap(WhisperModel.init(rawValue:)), billedSeconds: s.optionalDouble(10),
                        attempts: s.int(11), retryAfter: optionalDate(s, 12), failure: s.text(13),
                        whisperPrompt: s.text(14))
    }

    // MARK: - segments

    /// Ten columns; queries that add a score put it at index 10.
    static let segmentColumns = "id, meeting_id, chunk_id, track, start_ms, end_ms, text, engine, speaker, hidden"

    /// The same columns from a query that joins `segments` as `s`.
    static let segmentColumnsAsS = segmentColumns.split(separator: ",")
        .map { "s." + $0.trimmingCharacters(in: .whitespaces) }.joined(separator: ", ")

    /// Every column but the row ID, which SQLite assigns.
    static let segmentInsertColumns = "meeting_id, chunk_id, track, start_ms, end_ms, text, engine, speaker, hidden"

    /// Values for `segmentInsertColumns`.
    static func segmentInsertValues(_ g: TranscriptSegment) -> [SQLValue] {
        [.text(g.meetingID.uuidString), .text(g.chunkID.uuidString), .text(g.track.rawValue), .int(g.startMs),
         .int(g.endMs), .text(g.text), .text(g.engine.rawValue), .optional(g.speaker), .optional(g.hidden?.rawValue)]
    }

    static func segment(_ s: Statement) -> TranscriptSegment? {
        guard let meetingID = uuid(s, 1), let chunkID = uuid(s, 2), let track = s.text(3).flatMap(Track.init(rawValue:)),
              let text = s.text(6) else { return nil }
        // A hidden reason a newer build added still keeps the line out of view.
        let hidden = s.text(9).map { SegmentHidden(rawValue: $0) ?? .deleted }
        return TranscriptSegment(id: Int64(s.int(0)), meetingID: meetingID, chunkID: chunkID, track: track,
                                 startMs: s.int(4), endMs: s.int(5), text: text,
                                 engine: s.text(7).flatMap(TranscriptEngine.init(rawValue:)) ?? .groq,
                                 speaker: s.text(8), hidden: hidden)
    }

    // MARK: - marks

    static let markColumns = "meeting_id, kind, track, start_ms, end_ms, label"

    static func mark(_ s: Statement) -> MeetingMark? {
        guard let meetingID = uuid(s, 0), let kind = s.text(1).flatMap(MeetingMarkKind.init(rawValue:)) else { return nil }
        return MeetingMark(meetingID: meetingID, kind: kind, track: s.text(2).flatMap(Track.init(rawValue:)),
                           startMs: s.int(3), endMs: s.isNull(4) ? nil : s.int(4), label: s.text(5))
    }

    // MARK: - notes

    static let notesColumns = "meeting_id, body, line_stamps_json, updated_at, next_line_number"

    static func notesValues(_ n: MeetingNotes) -> [SQLValue] {
        [.text(n.meetingID.uuidString), .text(n.body), .text(json(n.lineStamps)), seconds(n.updatedAt),
         .int(n.nextLineNumber)]
    }

    static func notes(_ s: Statement) -> MeetingNotes? { notes(s, from: 0) }

    /// The notes columns from column `first` on.
    static func notes(_ s: Statement, from first: Int32) -> MeetingNotes? {
        guard let meetingID = uuid(s, first) else { return nil }
        return MeetingNotes(meetingID: meetingID, body: s.text(first + 1) ?? "",
                            lineStamps: decode([LineStamp].self, s.text(first + 2)) ?? [], updatedAt: date(s, first + 3),
                            nextLineNumber: s.int(first + 4))
    }

    // MARK: - artifacts

    static let artifactColumns = """
        id, meeting_id, kind, part_index, line_id, json, markdown, input_revision, input_through_ms, model, \
        prompt_version, tokens, edited, superseded, created_at
        """

    static func artifactValues(_ a: Artifact) -> [SQLValue] {
        [.text(a.id.uuidString), .text(a.meetingID.uuidString), .text(a.kind.rawValue), .optional(a.partIndex),
         .optional(a.lineID), .optional(a.json), .optional(a.markdown), .int(a.inputRevision),
         .optional(a.inputThroughMs), .text(a.model), .text(a.promptVersion), .optional(a.tokens),
         .int(a.edited ? 1 : 0), .int(a.superseded ? 1 : 0), seconds(a.createdAt)]
    }

    static func artifact(_ s: Statement) -> Artifact? {
        guard let id = uuid(s, 0), let meetingID = uuid(s, 1), let kind = s.text(2).flatMap(ArtifactKind.init(rawValue:))
        else { return nil }
        return Artifact(id: id, meetingID: meetingID, kind: kind, partIndex: s.isNull(3) ? nil : s.int(3),
                        lineID: s.text(4), json: s.text(5), markdown: s.text(6), inputRevision: s.int(7),
                        inputThroughMs: s.isNull(8) ? nil : s.int(8), model: s.text(9) ?? "",
                        promptVersion: s.text(10) ?? "", tokens: s.isNull(11) ? nil : s.int(11), edited: s.int(12) != 0,
                        superseded: s.int(13) != 0, createdAt: date(s, 14))
    }

    // MARK: - action items

    static let actionItemColumns = """
        id, meeting_id, task_key, text, owner, due, done, cite_ms, quote, verified, manual, stale, position
        """

    static func actionItemValues(_ i: ActionItem, position: Int) -> [SQLValue] {
        [.text(i.id.uuidString), .text(i.meetingID.uuidString), .text(i.taskKey), .text(i.text), .optional(i.owner),
         .optional(i.due), .int(i.done ? 1 : 0), .optional(i.citeMs), .optional(i.quote), .int(i.verified ? 1 : 0),
         .int(i.manual ? 1 : 0), .int(i.stale ? 1 : 0), .int(position)]
    }

    static func actionItem(_ s: Statement) -> ActionItem? {
        guard let id = uuid(s, 0), let meetingID = uuid(s, 1), let text = s.text(3) else { return nil }
        return ActionItem(id: id, meetingID: meetingID, taskKey: s.text(2) ?? "", text: text, owner: s.text(4),
                          due: s.text(5), done: s.int(6) != 0, citeMs: s.isNull(7) ? nil : s.int(7), quote: s.text(8),
                          verified: s.int(9) != 0, manual: s.int(10) != 0, stale: s.int(11) != 0)
    }

    // MARK: - asks

    static let askColumns = """
        id, meeting_id, question, answer, citations_json, skill, enough, sources_checked, model, tokens, created_at
        """

    static func askValues(_ a: AskRecord) -> [SQLValue] {
        [.text(a.id.uuidString), .optional(a.meetingID?.uuidString), .text(a.question), .optional(a.answer),
         .optional(a.citations.isEmpty ? nil : json(a.citations)), .optional(a.skill), .int(a.enough ? 1 : 0),
         .int(a.sourcesChecked ? 1 : 0), .optional(a.model), .optional(a.tokens), seconds(a.createdAt)]
    }

    static func ask(_ s: Statement) -> AskRecord? {
        guard let id = uuid(s, 0), let question = s.text(2) else { return nil }
        return AskRecord(id: id, meetingID: uuid(s, 1), question: question, skill: s.text(5), answer: s.text(3),
                         citations: decode([Citation].self, s.text(4)) ?? [], enough: s.int(6) != 0,
                         sourcesChecked: s.int(7) != 0, model: s.text(8), tokens: s.isNull(9) ? nil : s.int(9),
                         createdAt: date(s, 10))
    }

    // MARK: - llm_jobs

    static let jobColumns = "id, meeting_id, kind, priority, model, status, not_before, attempts, created_at"

    static func jobValues(_ j: LLMJobRecord) -> [SQLValue] {
        [.text(j.key), .optional(j.meetingID?.uuidString), .text(j.kind), .int(j.priority.rawValue), .text(j.model),
         .text(j.status.rawValue), .optional(j.notBefore.map(\.timeIntervalSince1970)), .int(j.attempts),
         seconds(j.createdAt)]
    }

    static func job(_ s: Statement) -> LLMJobRecord? {
        guard let key = s.text(0), let status = s.text(5).flatMap(LLMJobStatus.init(rawValue:)) else { return nil }
        // A priority this build does not know runs as background work, never ahead of Ask.
        let priority = LLMPriority(rawValue: s.int(3)) ?? .title
        return LLMJobRecord(key: key, meetingID: uuid(s, 1), kind: s.text(2) ?? "", priority: priority,
                            model: s.text(4) ?? "", status: status, notBefore: optionalDate(s, 6), attempts: s.int(7),
                            createdAt: date(s, 8))
    }

    // MARK: - Values

    /// Dates are Unix seconds (REAL), as in history.sqlite; they read back to within a microsecond.
    static func seconds(_ date: Date) -> SQLValue { .double(date.timeIntervalSince1970) }

    static func date(_ s: Statement, _ column: Int32) -> Date { Date(timeIntervalSince1970: s.double(column)) }

    static func optionalDate(_ s: Statement, _ column: Int32) -> Date? {
        s.optionalDouble(column).map(Date.init(timeIntervalSince1970:))
    }

    static func uuid(_ s: Statement, _ column: Int32) -> UUID? { s.text(column).flatMap(UUID.init(uuidString:)) }

    /// Compact JSON with sorted keys, so equal values store equal text.
    static func json<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value), let text = String(data: data, encoding: .utf8) else { return "null" }
        return text
    }

    static func decode<T: Decodable>(_ type: T.Type, _ text: String?) -> T? {
        guard let text, let data = text.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}
