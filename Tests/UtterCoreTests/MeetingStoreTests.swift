import Foundation
import SQLite3
import Testing
@testable import UtterCore

/// `MeetingStore` on a temporary `Meetings/` folder: the schema and its pragmas, file modes, the contract rules
/// shared with `InMemoryMeetingStore` (`Conformance`), revisions, the title rule, deletes and the edits only the
/// real store has. Synthetic meetings only.
@Suite struct MeetingStoreTests {
    // MARK: Schema and files

    @Test func schemaAndPragmas() async throws {
        let (store, files) = try makeStore()
        defer { remove(files) }
        #expect(try await store.pragmaValue("journal_mode") == "wal")
        #expect(try await store.pragmaValue("secure_delete") == "1")
        #expect(try await store.pragmaValue("foreign_keys") == "1")
        #expect(try await store.pragmaValue("synchronous") == "2")
        #expect(try await store.pragmaValue("user_version") == "2")
        let names = Set(try await store.strings("SELECT name FROM sqlite_master WHERE type IN ('table', 'trigger')"))
        for table in ["meetings", "chunks", "segments", "segments_fts", "segments_words", "marks", "notes", "artifacts",
                      "action_items", "asks", "llm_jobs", "docs_fts", "docs_words", "segments_fts_insert",
                      "segments_fts_delete", "segments_fts_update", "meetings_docs_delete"] {
            #expect(names.contains(table), "\(table)")
        }
        #expect(try await store.strings("SELECT name FROM pragma_table_info('marks')")
            == ["meeting_id", "kind", "track", "start_ms", "end_ms", "label"])
        let stemmed = try await store.strings("SELECT sql FROM sqlite_master WHERE name IN ('segments_fts', 'docs_fts')")
        #expect(stemmed.count == 2 && stemmed.allSatisfy { $0.contains("tokenize='porter unicode61', prefix='2 3'") })
        let plain = try await store.strings("SELECT sql FROM sqlite_master WHERE name IN ('segments_words', 'docs_words')")
        #expect(plain.count == 2 && plain.allSatisfy { $0.contains("tokenize='unicode61', prefix='2 3'") })
        for table in MeetingStoreSchema.searchTables {
            let option = try await store.strings("SELECT v FROM \(table)_config WHERE k = 'secure-delete'")
            #expect(option == ["1"], "\(table)")
        }

        // Opening again keeps everything; a file from a newer build keeps its version.
        try await store.execute("PRAGMA user_version=3")
        let again = try MeetingStore(files: files)
        #expect(try await again.pragmaValue("user_version") == "3")
        #expect(try await again.pragmaValue("foreign_keys") == "1")
        #expect(try await again.pragmaValue("secure_delete") == "1")
    }

    @Test func aVersionOneFileMovesOnWhenItOpens() async throws {
        let files = MeetingSamples.temporaryFiles()
        defer { remove(files) }
        try files.ensureBase()
        let id = MeetingID()
        let chunkID = ChunkID()
        do {
            // A file as version 1 left it, from a build before `notes.next_line_number`.
            let db = try SQLiteDB(path: files.database.path)
            try db.exec(Self.versionOne)
            try db.run("INSERT INTO meetings (id, title, title_source, started_at, recorded_ms, state, source, system_audio,"
                       + " audio_state, created_at, updated_at) VALUES (?, 'Pricing review', 'auto', 1796000000, 60000,"
                       + " 'ready', 'menu', 'ok', 'pcm', 1796000000, 1796000000)", [.text(id.uuidString)])
            try db.run("INSERT INTO chunks (id, meeting_id, track, start_sample, end_sample, trim_map_json, voiced_ms, status)"
                       + " VALUES (?, ?, 'them', 0, 160000, 'null', 8000, 'done')", [.text(chunkID.uuidString), .text(id.uuidString)])
            for (start, text, hidden) in [(0, "The meeting moved to Friday", nil as String?),
                                          (2_000, "Zanzibarquokka figures leaked", "deleted")] {
                try db.run("INSERT INTO segments (meeting_id, chunk_id, track, start_ms, end_ms, text, engine, hidden)"
                           + " VALUES (?, ?, 'them', ?, ?, ?, 'groq', ?)",
                           [.text(id.uuidString), .text(chunkID.uuidString), .int(start), .int(start + 1_500), .text(text),
                            .optional(hidden)])
            }
            for (track, prompt) in [("them", "Zanzibarquokka figures leaked"), ("me", "Keep this prompt")] {
                try db.run("INSERT INTO chunks (id, meeting_id, track, start_sample, end_sample, trim_map_json,"
                           + " voiced_ms, status, whisper_prompt) VALUES (?, ?, ?, 160000, 320000, 'null', 8000, 'done', ?)",
                           [.text(ChunkID().uuidString), .text(id.uuidString), .text(track), .text(prompt)])
            }
            let stamps = #"[{"hash":"a","id":"L1","ms":0},"damaged stamp",{"hash":"b","id":"L3","ms":1000}]"#
            try db.run("INSERT INTO notes (meeting_id, body, line_stamps_json, updated_at) VALUES (?, ?, ?, 1796000000)",
                       [.text(id.uuidString), .text("- ship annual plan\n- ask Ben"), .text(stamps)])
            try db.run("INSERT INTO artifacts (id, meeting_id, kind, line_id, input_revision, model, prompt_version, created_at)"
                       + " VALUES (?, ?, 'enhancement', 'L5', 0, 'm', 'p', 1796000000)", [.text(UUID().uuidString), .text(id.uuidString)])
            for (kind, body) in [("title", "Pricing review"), ("notes", "ship annual plan\nask Ben")] {
                try db.run("INSERT INTO docs_fts (meeting_id, kind, body) VALUES (?, ?, ?)",
                           [.text(id.uuidString), .text(kind), .text(body)])
            }
            try db.exec("PRAGMA user_version=1")
        }

        let store = try MeetingStore(files: files, clock: ManualMeetingClock(start: MeetingSamples.start))
        #expect(try await store.pragmaValue("user_version") == "2")
        // The next line number starts past every number the stamps and the enhancements used.
        #expect(try await store.notes(meetingID: id)?.nextLineNumber == 6)
        // Both line indexes are filled from the lines; the docs come over into both docs indexes.
        #expect(try await store.search("meeti").map(\.source) == [.transcript])
        #expect(try await store.search("pric").map(\.source) == [.title])
        #expect(try await store.search("annual").map(\.source) == [.notes])
        // A line deleted under version 1 kept its words; they are gone now, from the file too.
        let lines = try await store.segments(meetingID: id, includeHidden: true)
        #expect(lines.map(\.text) == ["The meeting moved to Friday", ""] && lines.map(\.hidden) == [nil, .deleted])
        #expect(try await store.chunks(meetingID: id).compactMap(\.whisperPrompt) == ["Keep this prompt"])
        #expect(try await store.search("zanzibarquokka").isEmpty)
        #expect(!fileBytes(files, contain: "zanzibarquokka"))
        for table in MeetingStoreSchema.searchTables {
            try await store.execute("INSERT INTO \(table)(\(table)) VALUES('integrity-check')")
        }
        // Opening again moves nothing.
        let again = try MeetingStore(files: files)
        #expect(try await again.search("meeting").count == 1)
        #expect(try await again.notes(meetingID: id)?.nextLineNumber == 6)
    }

    @Test func folderIs0700AndDatabaseFilesAre0600() async throws {
        let files = MeetingSamples.temporaryFiles()
        defer { remove(files) }
        try FileManager.default.createDirectory(at: files.base, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o755])
        let store = try MeetingStore(files: files)
        try await store.insertMeeting(MeetingSamples.meeting())
        #expect(try mode(files.base) == 0o700)
        for url in files.databaseFiles {
            #expect(FileManager.default.fileExists(atPath: url.path), "\(url.lastPathComponent)")
            #expect(try mode(url) == 0o600, "\(url.lastPathComponent)")
        }
    }

    @Test func aDamagedFileFailsToOpenWithItsCode() throws {
        let files = MeetingSamples.temporaryFiles()
        defer { remove(files) }
        try files.ensureBase()
        try Data(repeating: 0x5A, count: 8_192).write(to: files.database)
        #expect(throws: MeetingStoreError.open(SQLITE_NOTADB)) { try MeetingStore(files: files) }
    }

    @Test func everyFieldReadsBack() async throws {
        let (store, files) = try makeStore()
        defer { remove(files) }
        let start = MeetingSamples.start
        let meeting = MeetingRecord(
            title: "Pricing review", titleSource: .calendar, startedAt: start, endedAt: start.addingTimeInterval(3_120),
            recordedMs: 3_100_000, state: .ready, source: .detected, app: CallApp(bundleID: "us.zoom.xos", name: "Zoom"),
            calendarEventID: "event-1", attendees: ["Ana", "Ben"], systemAudio: .silent, headphones: true,
            pendingSeconds: 12.5, audioState: .m4a, createdAt: start, updatedAt: start.addingTimeInterval(3_200))
        try await store.insertMeeting(meeting)
        #expect(try await store.meeting(meeting.id) == meeting)

        let chunk = ChunkJob(meetingID: meeting.id, track: .them, startSample: 16_000, endSample: 496_000,
                             trimMap: TrimMap(pieces: [.init(start: 16_000, count: 100_000), .init(start: 200_000, count: 50_000)],
                                              gapSamples: 4_800),
                             voicedMs: 9_375, status: .failed, engine: .groq, model: .v3, billedSeconds: 10, attempts: 5,
                             retryAfter: start.addingTimeInterval(90), failure: "HTTP 500", whisperPrompt: "Ana, Ben. Pricing.")
        try await store.insertChunk(chunk)
        #expect(try await store.chunks(meetingID: meeting.id) == [chunk])

        var notes = MeetingNotes(meetingID: meeting.id, body: "- ship annual plan first",
                                 lineStamps: [LineStamp(id: "L1", ms: 731_000, hash: "abc"), LineStamp(id: "L4", ms: nil, hash: "def")],
                                 updatedAt: start.addingTimeInterval(60), nextLineNumber: 6)
        try await store.saveNotes(notes)
        #expect(try await store.notes(meetingID: meeting.id) == notes)
        // Saved again, the line number moves with the rest.
        notes.nextLineNumber = 7
        try await store.saveNotes(notes)
        #expect(try await store.notes(meetingID: meeting.id)?.nextLineNumber == 7)

        let artifact = Artifact(meetingID: meeting.id, kind: .enhancement, lineID: "L1", json: #"{"addition":"x"}"#,
                                markdown: "x", inputRevision: 1, inputThroughMs: 600_000, model: "openai/gpt-oss-20b",
                                promptVersion: "0123456789abcdef", tokens: 321, edited: true, createdAt: start)
        try await store.saveArtifact(artifact)
        #expect(try await store.artifacts(meetingID: meeting.id, kind: .enhancement) == [artifact])

        let item = ActionItem(meetingID: meeting.id, taskKey: "send quote|you", text: "Send the revised quote", owner: "You",
                              due: "within a week", done: true, citeMs: 751_000, quote: "I'll send it", verified: true,
                              manual: true, stale: true)
        try await store.replaceActionItems([item], meetingID: meeting.id)
        #expect(try await store.actionItems(meetingID: meeting.id) == [item])

        let ask = AskRecord(meetingID: meeting.id, question: "What did Ana decide?", skill: "email", answer: "Annual first.",
                            citations: [Citation(ms: 751_000, quote: "annual first"), Citation(ms: 5_000)], enough: false,
                            sourcesChecked: false, model: "openai/gpt-oss-120b", tokens: 1_200, createdAt: start)
        try await store.saveAsk(ask)
        #expect(try await store.asks(meetingID: meeting.id) == [ask])

        let job = LLMJobRecord(key: "\(meeting.id.uuidString)/summary", meetingID: meeting.id, kind: "summary",
                               priority: .finalSummary, model: "openai/gpt-oss-120b", status: .running,
                               notBefore: start.addingTimeInterval(30), attempts: 2, createdAt: start)
        try await store.saveJob(job)
        #expect(try await store.job(key: job.key) == job)

        let mark = MeetingMark(meetingID: meeting.id, kind: .systemSilent, track: .them, startMs: 4_000, endMs: 9_000,
                               label: "No call audio")
        try await store.addMark(mark)
        #expect(try await store.marks(meetingID: meeting.id) == [mark])

        // A second connection reads what the first wrote; saving My thoughts moved the revision.
        var expected = meeting
        expected.revision = 1
        expected.updatedAt = MeetingSamples.start
        let reopened = try MeetingStore(files: files)
        #expect(try await reopened.meeting(meeting.id) == expected)
        #expect(try await reopened.chunks(meetingID: meeting.id) == [chunk])
        #expect(try await reopened.notes(meetingID: meeting.id) == notes)
    }

    @Test func replayedChunksKeepTheirProgressAndNewerValuesAreSkipped() async throws {
        let (store, files) = try makeStore()
        defer { remove(files) }
        let meeting = MeetingSamples.meeting()
        try await store.insertMeeting(meeting)
        let job = chunk(meeting.id, start: 0, status: .pending)
        try await store.insertChunk(job)
        var done = job
        done.status = .done
        _ = try await store.completeChunk(done, segments: [MeetingSamples.segment(meeting.id, .them, 0, 1_000, "Hello", chunk: job.id)])
        // Queuing the same chunk again never undoes its progress.
        try await store.insertChunk(job)
        #expect(try await store.chunks(meetingID: meeting.id) == [done])

        // Values a newer build may write: an unknown hidden reason still hides the line; an unknown chunk status or
        // meeting state leaves the row out of reads instead of failing them.
        try await store.execute("UPDATE segments SET hidden = 'redacted'")
        #expect(try await store.segments(meetingID: meeting.id, includeHidden: true).map(\.hidden) == [.deleted])
        #expect(try await store.segments(meetingID: meeting.id, includeHidden: false).isEmpty)
        try await store.execute("UPDATE chunks SET status = 'parked'")
        #expect(try await store.chunks(meetingID: meeting.id).isEmpty)
        try await store.execute("UPDATE meetings SET state = 'archived'")
        #expect(try await store.meeting(meeting.id) == nil)
        #expect(try await store.meetings().isEmpty)
        #expect(try await store.meetingCount() == 1)
    }

    // MARK: Meetings

    @Test func meetingsListNewestFirstWithLiveOnesForRecovery() async throws {
        let (store, files) = try makeStore()
        defer { remove(files) }
        var ready = MeetingSamples.meeting("Design sync", minutesAgo: 60)
        ready.state = .ready
        var recording = MeetingSamples.meeting("Pricing review", minutesAgo: 30)
        recording.state = .recording
        var paused = MeetingSamples.meeting("Standup", minutesAgo: 0)
        paused.state = .paused
        var interrupted = MeetingSamples.meeting("Hiring sync", minutesAgo: 120)
        interrupted.state = .interrupted
        for meeting in [ready, recording, paused, interrupted] { try await store.insertMeeting(meeting) }

        #expect(try await store.meetings().map(\.title) == ["Standup", "Pricing review", "Design sync", "Hiring sync"])
        #expect(try await store.meetings(limit: 2).map(\.title) == ["Standup", "Pricing review"])
        #expect(try await store.meetings(before: recording.startedAt).map(\.title) == ["Design sync", "Hiring sync"])
        #expect(try await store.liveMeetings().map(\.title) == ["Pricing review", "Standup"])
        #expect(try await store.meetingCount() == 4)

        for (index, status) in [ChunkStatus.pending, .sending, .done, .failed].enumerated() {
            try await store.insertChunk(chunk(ready.id, start: index * 160_000, status: status))
        }
        try await store.insertChunk(chunk(interrupted.id, start: 0, status: .pending))
        #expect(try await store.backlogs() == [ready.id: 2, interrupted.id: 1])
    }

    @Test func revisionMovesOnlyForTranscriptAndNotesEdits() async throws {
        let clock = ManualMeetingClock(start: MeetingSamples.start)
        let (store, files) = try makeStore(clock: clock)
        defer { remove(files) }
        let meeting = MeetingSamples.meeting()
        try await store.insertMeeting(meeting)
        let job = chunk(meeting.id, start: 0, status: .pending)
        try await store.insertChunk(job)
        var done = job
        done.status = .done
        let lines = try await store.completeChunk(done, segments: [
            MeetingSamples.segment(meeting.id, .them, 0, 2_000, "Thanks for joining", chunk: job.id),
            MeetingSamples.segment(meeting.id, .them, 2_000, 4_000, "Shall we start with pricing", chunk: job.id),
            MeetingSamples.segment(meeting.id, .me, 4_000, 6_000, "Sure", chunk: job.id),
        ])
        let ids = lines.compactMap(\.id)
        #expect(ids.count == 3)
        func revision() async throws -> Int { try await store.meeting(meeting.id)?.revision ?? -1 }

        try await store.setHidden(.echo, segmentIDs: [ids[2]])
        #expect(try await revision() == 0)

        clock.advance(by: 60)
        try await store.renameSpeaker(" Ana ", track: .them, meetingID: meeting.id)
        #expect(try await revision() == 1)
        #expect(try await store.meeting(meeting.id)?.updatedAt == MeetingSamples.start.addingTimeInterval(60))
        try await store.renameSpeaker("Ana", track: .them, meetingID: meeting.id)
        #expect(try await revision() == 1)
        #expect(try await store.segments(meetingID: meeting.id, includeHidden: true).map(\.label) == ["Ana", "Ana", "You"])

        try await store.deleteSegment(ids[1], meetingID: meeting.id)
        #expect(try await revision() == 2)
        try await store.deleteSegment(ids[1], meetingID: meeting.id)
        // A line hidden as echo was not showing: deleting it changes what it is hidden as, not the revision.
        try await store.deleteSegment(ids[2], meetingID: meeting.id)
        #expect(try await revision() == 2)
        #expect(try await store.segments(meetingID: meeting.id, includeHidden: true).map(\.hidden) == [nil, .deleted, .deleted])

        let notes = MeetingNotes(meetingID: meeting.id, body: "- ship annual plan first", lineStamps: [], updatedAt: MeetingSamples.start)
        try await store.saveNotes(notes)
        #expect(try await revision() == 3)
        var restamped = notes
        restamped.lineStamps = [LineStamp(id: "L1", ms: 4_000, hash: "abc")]
        try await store.saveNotes(restamped)
        #expect(try await revision() == 3)
        restamped.body += "\n- ask Ben about the quote"
        try await store.saveNotes(restamped)
        #expect(try await revision() == 4)

        #expect(try await store.bumpRevision(meeting.id) == 5)

        // Nothing else moves it.
        var stale = meeting
        stale.revision = 99
        try await store.updateMeeting(stale)
        try await store.setTitle("Pricing", source: .auto, meetingID: meeting.id)
        try await store.setState(.summarizing, meetingID: meeting.id)
        try await store.setPendingSeconds(30, meetingID: meeting.id)
        try await store.saveArtifact(Artifact(meetingID: meeting.id, kind: .summary, markdown: "Ok", inputRevision: 5,
                                              model: "m", promptVersion: "p", createdAt: MeetingSamples.start))
        try await store.addMark(MeetingMark(meetingID: meeting.id, kind: .paused, startMs: 6_000, endMs: 6_000))
        #expect(try await revision() == 5)

        // Renaming back shows the track labels again.
        try await store.renameSpeaker("Them", track: .them, meetingID: meeting.id)
        #expect(try await revision() == 6)
        #expect(try await store.segments(meetingID: meeting.id, includeHidden: true).map(\.speaker) == [nil, nil, nil])

        await #expect(throws: MeetingStoreError.notFound) { try await store.deleteSegment(9_999, meetingID: meeting.id) }
        await #expect(throws: MeetingStoreError.notFound) { try await store.deleteSegment(ids[0], meetingID: MeetingID()) }
        await #expect(throws: MeetingStoreError.notFound) { try await store.bumpRevision(MeetingID()) }
    }

    @Test func deleteLineErasesItsWordsFromTheIndexesPromptsAndFile() async throws {
        let (store, files) = try makeStore()
        defer { remove(files) }
        let meeting = MeetingSamples.meeting()
        try await store.insertMeeting(meeting)
        var first = chunk(meeting.id, start: 0, status: .done)
        first.whisperPrompt = "Ana, Ben."
        try await store.insertChunk(first)
        let lines = try await store.completeChunk(first, segments: [
            MeetingSamples.segment(meeting.id, .them, 0, 2_000, "Thanks for joining", chunk: first.id),
            MeetingSamples.segment(meeting.id, .them, 2_000, 4_000, "The Zanzibarquokka figures leaked", chunk: first.id),
        ])
        // The next chunk's prompt quotes the line; the other track's does not.
        var next = chunk(meeting.id, start: 160_000, status: .done)
        next.whisperPrompt = "Ana, Ben. Thanks for joining The Zanzibarquokka figures leaked"
        var mine = chunk(meeting.id, start: 160_000, status: .done, track: .me)
        mine.whisperPrompt = "Ana, Ben. Sounds good"
        for item in [next, mine] { try await store.insertChunk(item) }
        let deleted = try #require(lines.last?.id)
        let durable = await store.durableCommits

        try await store.deleteSegment(deleted, meetingID: meeting.id)
        let kept = try await store.segments(meetingID: meeting.id, includeHidden: true)
        #expect(kept.map(\.text) == ["Thanks for joining", ""] && kept.map(\.hidden) == [nil, .deleted])
        #expect(kept.last?.id == deleted && kept.last?.startMs == 2_000 && kept.last?.track == .them)
        #expect(try await store.ftsRowIDs("zanzibarquokka").isEmpty)
        #expect(try await store.strings("SELECT rowid FROM segments_words WHERE segments_words MATCH 'zanzibarquokka'").isEmpty)
        let prompts = try await store.chunks(meetingID: meeting.id).map(\.whisperPrompt)
        #expect(prompts == ["Ana, Ben.", "Ana, Ben. Sounds good", nil])
        #expect(!fileBytes(files, contain: "zanzibarquokka"))
        #expect(try await store.meeting(meeting.id)?.revision == 1)
        #expect(await store.durableCommits == durable + 1)
        for table in ["segments_fts", "segments_words"] {
            try await store.execute("INSERT INTO \(table)(\(table)) VALUES('integrity-check')")
        }

        // Once is enough: a second delete changes nothing.
        try await store.deleteSegment(deleted, meetingID: meeting.id)
        #expect(try await store.meeting(meeting.id)?.revision == 1)
    }

    @Test func marksAndDeletesCommitWithAFullSync() async throws {
        let (store, files) = try makeStore()
        defer { remove(files) }
        let meeting = MeetingSamples.meeting()
        try await store.insertMeeting(meeting)
        let job = chunk(meeting.id, start: 0, status: .done)
        let lines = try await store.completeChunk(job, segments: [
            MeetingSamples.segment(meeting.id, .me, 0, 2_000, "Thanks for joining", chunk: job.id),
        ])
        try await store.setPendingSeconds(12, meetingID: meeting.id)
        try await store.saveNotes(MeetingNotes(meetingID: meeting.id, body: "- budget", lineStamps: [], updatedAt: MeetingSamples.start))
        #expect(await store.durableCommits == 0)

        try await store.addMark(MeetingMark(meetingID: meeting.id, kind: .dictated, track: .me, startMs: 2_000))
        try await store.addMark(MeetingMark(meetingID: meeting.id, kind: .dictated, track: .me, startMs: 2_000, endMs: 9_000))
        #expect(await store.durableCommits == 2)
        // The full sync is for those commits only.
        #expect(try await store.pragmaValue("fullfsync") == "0")
        #expect(try await store.pragmaValue("synchronous") == "2")
        try await store.deleteSegment(try #require(lines.first?.id), meetingID: meeting.id)
        try await store.deleteMeeting(meeting.id)
        try await store.deleteAllMeetings()
        #expect(await store.durableCommits == 5)
        #expect(try await store.pragmaValue("fullfsync") == "0")
    }

    @Test func enhanceStatusesListStoppedMeetingsWithNotes() async throws {
        let (store, files) = try makeStore()
        defer { remove(files) }
        var ready = MeetingSamples.meeting("Pricing review", minutesAgo: 90)
        ready.state = .ready
        let live = MeetingSamples.meeting("Standup", minutesAgo: 10)
        var bare = MeetingSamples.meeting("Design sync", minutesAgo: 60)
        bare.state = .ready
        for meeting in [ready, live, bare] { try await store.insertMeeting(meeting) }
        let notes = NoteLineStamps.update(nil, body: "- ship annual plan\n- ask Ben", meetingID: ready.id, nowMs: 1_000,
                                          at: MeetingSamples.start)
        try await store.saveNotes(notes)
        try await store.saveNotes(NoteLineStamps.update(nil, body: "- agenda", meetingID: live.id, nowMs: 0, at: MeetingSamples.start))
        func enhancement(_ line: String, _ hash: String) throws -> Artifact {
            let json = String(decoding: try JSONEncoder().encode(NoteEnhancement(lineID: line, lineHash: hash, addition: "",
                                                                                cites: [])), as: UTF8.self)
            return Artifact(meetingID: ready.id, kind: .enhancement, lineID: line, json: json, inputRevision: 0,
                            model: "openai/gpt-oss-120b", promptVersion: "p", createdAt: MeetingSamples.start)
        }
        try await store.saveArtifact(try enhancement("L1", "old"))
        try await store.saveArtifact(try enhancement("L1", "new"))
        try await store.saveArtifact(try enhancement("U1", "topic"))
        for (key, kind) in [("\(ready.id.uuidString)/enhance/U2-0a1b2c3d", "enhance"), ("\(ready.id.uuidString)/summary", "summary")] {
            try await store.saveJob(LLMJobRecord(key: key, meetingID: ready.id, kind: kind, priority: .enhance,
                                                 model: "openai/gpt-oss-120b", status: .failed, createdAt: MeetingSamples.start))
        }

        let statuses = try await store.enhanceStatuses()
        #expect(statuses == [MeetingEnhanceStatus(meetingID: ready.id, state: .ready, notes: notes,
                                                  enhanced: ["L1": "new", "U1": "topic"],
                                                  jobKeys: ["\(ready.id.uuidString)/enhance/U2-0a1b2c3d"])])
    }

    @Test func oneMeetingsLineSearchReadsOnlyItsRowIDs() async throws {
        let (store, files) = try makeStore()
        defer { remove(files) }
        let plan = try await store.strings(rows: "EXPLAIN QUERY PLAN " + MeetingSearch.meetingLines, column: 3)
        let index = try #require(plan.first { $0.contains("segments_fts") })
        #expect(index.contains("<") && index.contains(">"), "\(plan)")

        // Lines of two meetings saved in turns still all come back for their own meeting.
        let first = MeetingSamples.meeting("Budget review")
        let second = MeetingSamples.meeting("Budget planning")
        for meeting in [first, second] { try await store.insertMeeting(meeting) }
        for (index, meeting) in [first, second, first].enumerated() {
            let job = chunk(meeting.id, start: index * 160_000, status: .done)
            _ = try await store.completeChunk(job, segments: [
                MeetingSamples.segment(meeting.id, .them, index * 10_000, index * 10_000 + 2_000, "The budget slipped \(index)",
                                       chunk: job.id),
            ])
        }
        #expect(try await store.searchSegments(meetingID: first.id, query: "budget", limit: 10).map(\.segment.text).sorted()
            == ["The budget slipped 0", "The budget slipped 2"])
        #expect(try await store.searchSegments(meetingID: second.id, query: "budget", limit: 10).count == 1)
        #expect(try await store.searchSegments(meetingID: MeetingID(), query: "budget", limit: 10).isEmpty)
    }

    @Test func linesSavedAfterARenameTakeTheName() async throws {
        let (store, files) = try makeStore()
        defer { remove(files) }
        let meeting = MeetingSamples.meeting()
        try await store.insertMeeting(meeting)
        let first = chunk(meeting.id, start: 0, status: .done)
        try await store.insertChunk(first)
        _ = try await store.completeChunk(first, segments: [MeetingSamples.segment(meeting.id, .them, 0, 1_000, "Hello", chunk: first.id)])
        try await store.renameSpeaker("Ana", track: .them, meetingID: meeting.id)
        let second = chunk(meeting.id, start: 160_000, status: .done)
        try await store.insertChunk(second)
        let saved = try await store.completeChunk(second, segments: [
            MeetingSamples.segment(meeting.id, .them, 10_000, 11_000, "Next point", chunk: second.id),
            MeetingSamples.segment(meeting.id, .me, 11_000, 12_000, "Go on", chunk: second.id),
        ])
        #expect(saved.map(\.label) == ["Ana", "You"])
        #expect(try await store.segments(meetingID: meeting.id, includeHidden: false).map(\.label) == ["Ana", "Ana", "You"])
    }

    @Test func aUserTitleSurvivesStaleCopiesAndOtherWritersAreKept() async throws {
        let clock = ManualMeetingClock(start: MeetingSamples.start)
        let (store, files) = try makeStore(clock: clock)
        defer { remove(files) }
        let copy = MeetingSamples.meeting("Notes 14:00")
        try await store.insertMeeting(copy)
        try await store.setTitle("Pricing review", source: .user, meetingID: copy.id)
        try await store.setPendingSeconds(42, meetingID: copy.id)

        // The coordinator's copy from the start still says "Notes 14:00" (auto).
        var stopped = copy
        stopped.state = .transcribing
        stopped.endedAt = MeetingSamples.start.addingTimeInterval(600)
        try await store.updateMeeting(stopped)
        var saved = try #require(try await store.meeting(copy.id))
        #expect(saved.title == "Pricing review" && saved.titleSource == .user)
        #expect(saved.state == .transcribing && saved.pendingSeconds == 0)

        // modifyMeeting changes only what it sets.
        try await store.setPendingSeconds(42, meetingID: copy.id)
        clock.advance(by: 30)
        saved = try await store.modifyMeeting(copy.id) { $0.state = .summarizing }
        #expect(saved.pendingSeconds == 42 && saved.state == .summarizing && saved.title == "Pricing review")
        #expect(saved.updatedAt == MeetingSamples.start.addingTimeInterval(30))

        // The search index follows the title.
        #expect(try await store.search("pricing").map(\.source) == [.title])
        #expect(try await store.search("notes").isEmpty)
        await #expect(throws: MeetingStoreError.notFound) { try await store.updateMeeting(MeetingSamples.meeting()) }
        await #expect(throws: MeetingStoreError.notFound) { try await store.modifyMeeting(MeetingID()) { $0.title = "x" } }
    }

    // MARK: Transactions and marks

    @Test func completeChunkSavesEverythingOrNothing() async throws {
        let (store, files) = try makeStore()
        defer { remove(files) }
        let meeting = MeetingSamples.meeting()
        try await store.insertMeeting(meeting)
        let job = chunk(meeting.id, start: 0, status: .sending)
        try await store.insertChunk(job)
        var done = job
        done.status = .done
        done.engine = .groq
        done.model = .v3
        done.billedSeconds = 10

        // The second line names a meeting with no row: its insert fails, so neither the lines nor the chunk change.
        let lines = [MeetingSamples.segment(meeting.id, .them, 0, 2_000, "Budget review first", chunk: job.id),
                     MeetingSamples.segment(MeetingID(), .them, 2_000, 4_000, "Orphan line", chunk: job.id)]
        await #expect(throws: MeetingStoreError.sqlite(SQLITE_CONSTRAINT)) { try await store.completeChunk(done, segments: lines) }
        #expect(try await store.chunks(meetingID: meeting.id) == [job])
        #expect(try await store.segments(meetingID: meeting.id, includeHidden: true).isEmpty)
        #expect(try await store.ftsRowIDs("budget").isEmpty)

        let saved = try await store.completeChunk(done, segments: [lines[0]])
        #expect(saved.count == 1 && saved[0].id != nil)
        #expect(try await store.chunks(meetingID: meeting.id) == [done])
        #expect(try await store.ftsRowIDs("budget") == saved.compactMap(\.id))

        // A meeting deleted meanwhile: nothing is written.
        try await store.deleteMeeting(meeting.id)
        await #expect(throws: MeetingStoreError.notFound) { try await store.completeChunk(done, segments: [lines[0]]) }
        #expect(try await store.ftsRowIDs("budget").isEmpty)
    }

    @Test func aSpanMarkIsSavedOpenAndClosedInPlace() async throws {
        let (store, files) = try makeStore()
        defer { remove(files) }
        let meeting = MeetingSamples.meeting()
        try await store.insertMeeting(meeting)
        try await store.addMark(MeetingMark(meetingID: meeting.id, kind: .dictated, track: .me, startMs: 5_000))
        #expect(try await store.marks(meetingID: meeting.id).map(\.endMs) == [nil])
        try await store.addMark(MeetingMark(meetingID: meeting.id, kind: .dictated, track: .me, startMs: 5_000, endMs: 9_000))
        try await store.addMark(MeetingMark(meetingID: meeting.id, kind: .micMuted, track: .me, startMs: 5_000, endMs: 7_000))
        try await store.addMark(MeetingMark(meetingID: meeting.id, kind: .paused, startMs: 12_000, endMs: 12_000))
        try await store.addMark(MeetingMark(meetingID: meeting.id, kind: .paused, startMs: 12_000, endMs: 12_000))
        try await store.addMark(MeetingMark(meetingID: meeting.id, kind: .gap, track: .them, startMs: 1_000, endMs: 3_000,
                                            label: "Couldn't transcribe"))
        let marks = try await store.marks(meetingID: meeting.id)
        #expect(marks.map(\.kind) == [.gap, .dictated, .micMuted, .paused])
        #expect(marks.map(\.endMs) == [3_000, 9_000, 7_000, 12_000])
        #expect(marks.map(\.track) == [.them, .me, .me, nil])
    }

    @Test func nothingIsWrittenForAMeetingThatIsGone() async throws {
        let (store, files) = try makeStore()
        defer { remove(files) }
        let ghost = MeetingID()
        let start = MeetingSamples.start
        let job = chunk(ghost, start: 0, status: .pending)
        await #expect(throws: MeetingStoreError.notFound) { try await store.insertChunk(job) }
        await #expect(throws: MeetingStoreError.notFound) { try await store.completeChunk(job, segments: []) }
        await #expect(throws: MeetingStoreError.notFound) {
            try await store.addMark(MeetingMark(meetingID: ghost, kind: .paused, startMs: 0, endMs: 0))
        }
        await #expect(throws: MeetingStoreError.notFound) {
            try await store.saveNotes(MeetingNotes(meetingID: ghost, body: "x", lineStamps: [], updatedAt: start))
        }
        await #expect(throws: MeetingStoreError.notFound) {
            try await store.saveArtifact(Artifact(meetingID: ghost, kind: .title, inputRevision: 0, model: "m",
                                                  promptVersion: "p", createdAt: start))
        }
        await #expect(throws: MeetingStoreError.notFound) { try await store.replaceActionItems([], meetingID: ghost) }
        await #expect(throws: MeetingStoreError.notFound) {
            try await store.setActionItem(ActionItem(meetingID: ghost, taskKey: "k", text: "t", verified: false))
        }
        await #expect(throws: MeetingStoreError.notFound) {
            try await store.saveAsk(AskRecord(meetingID: ghost, question: "Why?", createdAt: start))
        }
        await #expect(throws: MeetingStoreError.notFound) { try await store.editSummary("x", meetingID: ghost) }
        await #expect(throws: MeetingStoreError.notFound) { try await store.renameSpeaker("Ana", track: .them, meetingID: ghost) }
        await #expect(throws: MeetingStoreError.notFound) { try await store.archiveAudio(ghost) }
        // Updates of a meeting that is gone do nothing.
        try await store.setTitle("x", source: .user, meetingID: ghost)
        try await store.setState(.ready, meetingID: ghost)
        try await store.setPendingSeconds(5, meetingID: ghost)
        try await store.updateChunk(job)
        try await store.deleteMeeting(ghost)
        // An ask across meetings has no meeting.
        try await store.saveAsk(AskRecord(meetingID: nil, question: "What did we decide this week?", createdAt: start))
        #expect(try await store.meetingCount() == 0)
    }

    // MARK: Summary edits and action items

    @Test func editingTheSummaryKeepsWhatItWasBuiltFrom() async throws {
        let clock = ManualMeetingClock(start: MeetingSamples.start)
        let (store, files) = try makeStore(clock: clock)
        defer { remove(files) }
        let meeting = MeetingSamples.meeting("Pricing review")
        try await store.insertMeeting(meeting)
        let generated = Artifact(meetingID: meeting.id, kind: .summary, json: #"{"tldr":"Annual plan first."}"#,
                                 markdown: "**TL;DR** Annual plan first.", inputRevision: 3, inputThroughMs: 600_000,
                                 model: "openai/gpt-oss-120b", promptVersion: "0123456789abcdef", tokens: 900,
                                 createdAt: MeetingSamples.start)
        try await store.saveArtifact(generated)
        clock.advance(by: 120)
        try await store.editSummary("**TL;DR** Annual plan first, monthly in March.", meetingID: meeting.id)
        var current = try await store.artifacts(meetingID: meeting.id, kind: .summary)
        #expect(current.count == 1)
        let edited = try #require(current.first)
        #expect(edited.id != generated.id && edited.edited && edited.markdown == "**TL;DR** Annual plan first, monthly in March.")
        #expect(edited.json == generated.json && edited.inputRevision == 3 && edited.inputThroughMs == 600_000)
        #expect(edited.model == generated.model && edited.promptVersion == generated.promptVersion)
        #expect(edited.createdAt == MeetingSamples.start.addingTimeInterval(120))

        try await store.editSummary("**TL;DR** Monthly in March.", meetingID: meeting.id)
        try await store.editSummary("**TL;DR** Monthly in March.", meetingID: meeting.id)
        current = try await store.artifacts(meetingID: meeting.id, kind: .summary)
        #expect(current.map(\.id) == [edited.id] && current[0].markdown == "**TL;DR** Monthly in March.")
        #expect(try await store.search("march").map(\.source) == [.summary])
        #expect(try await store.search("annual").isEmpty)
        #expect(try await store.exportInput(meeting.id).summaryMarkdown == "**TL;DR** Monthly in March.")

        // A blank edit with no summary does nothing.
        let other = MeetingSamples.meeting("Standup")
        try await store.insertMeeting(other)
        try await store.editSummary("  ", meetingID: other.id)
        #expect(try await store.artifacts(meetingID: other.id, kind: nil).isEmpty)
    }

    @Test func actionItemsKeepTheirOrderThroughCheckmarksAndEdits() async throws {
        let (store, files) = try makeStore()
        defer { remove(files) }
        let meeting = MeetingSamples.meeting()
        try await store.insertMeeting(meeting)
        let a = ActionItem(meetingID: meeting.id, taskKey: "quote|you", text: "Send the revised quote", owner: "You", verified: true)
        let b = ActionItem(meetingID: meeting.id, taskKey: "page|ana", text: "Update the pricing page", owner: "Ana", verified: true)
        let c = ActionItem(meetingID: meeting.id, taskKey: "faq|", text: "Draft the FAQ", verified: false, stale: true)
        try await store.replaceActionItems([a, b, c], meetingID: meeting.id)

        // A checkmark keeps the item generated; an edit and an addition are the user's.
        var checked = b
        checked.done = true
        try await store.setActionItem(checked)
        var edited = a
        edited.due = "Friday"
        try await store.setActionItem(edited)
        let added = ActionItem(meetingID: meeting.id, taskKey: "deck|ben", text: "Share the deck", owner: "Ben", verified: false)
        try await store.setActionItem(added)
        let items = try await store.actionItems(meetingID: meeting.id)
        #expect(items.map(\.text) == ["Send the revised quote", "Update the pricing page", "Draft the FAQ", "Share the deck"])
        #expect(items.map(\.done) == [false, true, false, false])
        #expect(items.map(\.manual) == [true, false, false, true])
        #expect(items[0].due == "Friday")
        #expect(try await store.actionItemCounts() == [meeting.id: 3])

        try await store.replaceActionItems([c, a], meetingID: meeting.id)
        #expect(try await store.actionItems(meetingID: meeting.id).map(\.id) == [c.id, a.id])
    }

    // MARK: Deletes

    @Test func deleteMeetingRemovesRowsSearchEntriesAndFolder() async throws {
        let (store, files) = try makeStore()
        defer { remove(files) }
        let gone = MeetingSamples.meeting("Budget review", minutesAgo: 30)
        let kept = MeetingSamples.meeting("Budget planning", minutesAgo: 90)
        for meeting in [gone, kept] {
            try await store.insertMeeting(meeting)
            try await fill(store, files: files, meeting: meeting)
        }
        #expect(try await store.ftsRowIDs("budget").count == 4)

        try await store.deleteMeeting(gone.id)
        #expect(try await store.meeting(gone.id) == nil)
        #expect(try await store.chunks(meetingID: gone.id).isEmpty)
        #expect(try await store.segments(meetingID: gone.id, includeHidden: true).isEmpty)
        #expect(try await store.marks(meetingID: gone.id).isEmpty)
        #expect(try await store.notes(meetingID: gone.id) == nil)
        #expect(try await store.artifacts(meetingID: gone.id, kind: nil).isEmpty)
        #expect(try await store.actionItems(meetingID: gone.id).isEmpty)
        #expect(try await store.asks(meetingID: gone.id).isEmpty)
        #expect(try await store.job(key: "\(gone.id.uuidString)/summary") == nil)
        for table in ["chunks", "segments", "marks", "notes", "artifacts", "action_items", "asks", "llm_jobs"] {
            #expect(try await store.rowCount(table, meeting: gone.id) == 0, "\(table)")
            #expect(try await store.rowCount(table, meeting: kept.id) > 0, "\(table)")
        }
        #expect(try await store.rowCount("docs_fts", meeting: gone.id) == 0)
        #expect(try await store.ftsRowIDs("budget").count == 2)
        #expect(!FileManager.default.fileExists(atPath: files.folder(gone.id).path))
        #expect(FileManager.default.fileExists(atPath: files.pcm(kept.id, .me).path))
        #expect(try await store.search("budget").allSatisfy { $0.meetingID == kept.id })
        try await store.execute("INSERT INTO segments_fts(segments_fts) VALUES('integrity-check')")
        try await store.deleteMeeting(gone.id)
    }

    @Test func aFolderThatCannotGoKeepsTheMeeting() async throws {
        let (store, files) = try makeStore()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: files.base.path)
            remove(files)
        }
        let meeting = MeetingSamples.meeting()
        try await store.insertMeeting(meeting)
        try files.ensureFolder(meeting.id)
        try files.createProtectedFile(files.pcm(meeting.id, .me))
        // A base folder that cannot be written keeps the meeting folder in place.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: files.base.path)
        await #expect(throws: MeetingStoreError.sqlite(SQLITE_IOERR)) { try await store.deleteMeeting(meeting.id) }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: files.base.path)
        #expect(try await store.meeting(meeting.id) != nil)
        try await store.deleteMeeting(meeting.id)
        #expect(try await store.meeting(meeting.id) == nil)
        #expect(!FileManager.default.fileExists(atPath: files.folder(meeting.id).path))
    }

    @Test func deleteAllRemovesEverythingButAKeptMeeting() async throws {
        let (store, files) = try makeStore()
        defer { remove(files) }
        let old = MeetingSamples.meeting("Budget review", minutesAgo: 90)
        var live = MeetingSamples.meeting("Budget planning", minutesAgo: 5)
        live.state = .recording
        for meeting in [old, live] {
            try await store.insertMeeting(meeting)
            try await fill(store, files: files, meeting: meeting)
        }
        try await store.saveAsk(AskRecord(meetingID: nil, question: "What changed in the budget?", createdAt: MeetingSamples.start))
        try await store.saveJob(LLMJobRecord(key: "cross/ask", meetingID: nil, kind: "ask", priority: .foreground,
                                             model: "openai/gpt-oss-120b", createdAt: MeetingSamples.start))
        let stray = MeetingID()
        try files.ensureFolder(stray)

        try await store.deleteAllMeetings(keeping: [live.id])
        #expect(try await store.meetings().map(\.id) == [live.id])
        #expect(try await store.segments(meetingID: live.id, includeHidden: true).count == 2)
        #expect(try await store.segments(meetingID: old.id, includeHidden: true).isEmpty)
        #expect(try await store.job(key: "cross/ask") == nil)
        #expect(try await store.job(key: "\(live.id.uuidString)/summary") != nil)
        #expect(try await store.rowCount("asks") == 1)
        #expect(files.folderIDs() == [live.id])
        #expect(try await store.search("budget").allSatisfy { $0.meetingID == live.id })
        #expect(try await store.ftsRowIDs("budget").count == 2)

        try await store.deleteAllMeetings()
        #expect(try await store.meetingCount() == 0 && files.folderIDs().isEmpty)
        #expect(try await store.search("budget").isEmpty)
        #expect(try await store.ftsRowIDs("budget").isEmpty)
        #expect(try await store.rowCount("docs_fts") == 0)
        #expect(try await store.rowCount("llm_jobs") == 0)
        try await store.execute("INSERT INTO segments_fts(segments_fts) VALUES('integrity-check')")
        // Still usable afterwards.
        try await store.insertMeeting(MeetingSamples.meeting())
        #expect(try await store.meetingCount() == 1)
    }

    // MARK: Helpers

    private func makeStore(clock: any MeetingClock = ManualMeetingClock(start: MeetingSamples.start))
        throws -> (MeetingStore, MeetingFiles) {
        let files = MeetingSamples.temporaryFiles()
        return (try MeetingStore(files: files, clock: clock), files)
    }

    private func remove(_ files: MeetingFiles) {
        try? FileManager.default.removeItem(at: files.base)
    }

    /// Whether the database or its WAL holds `word`, in any case, as bytes.
    private func fileBytes(_ files: MeetingFiles, contain word: String) -> Bool {
        let needles = [word, word.capitalized, word.uppercased()].map { Data($0.utf8) }
        return files.databaseFiles.contains { url in
            guard let data = try? Data(contentsOf: url) else { return false }
            return needles.contains { data.range(of: $0) != nil }
        }
    }

    /// The tables version 1 of the schema made that its move touches, as it made them (no `next_line_number`).
    private static let versionOne = """
        CREATE TABLE meetings (id TEXT PRIMARY KEY, title TEXT NOT NULL, title_source TEXT NOT NULL,
          started_at REAL NOT NULL, ended_at REAL, recorded_ms INTEGER NOT NULL DEFAULT 0, state TEXT NOT NULL,
          source TEXT NOT NULL, app_bundle_id TEXT, app_name TEXT, calendar_event_id TEXT, attendees_json TEXT,
          system_audio TEXT NOT NULL, headphones INTEGER, revision INTEGER NOT NULL DEFAULT 0,
          pending_seconds REAL NOT NULL DEFAULT 0, audio_state TEXT NOT NULL, created_at REAL NOT NULL,
          updated_at REAL NOT NULL);
        CREATE TABLE chunks (id TEXT PRIMARY KEY, meeting_id TEXT NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
          track TEXT NOT NULL, start_sample INTEGER NOT NULL, end_sample INTEGER NOT NULL, trim_map_json TEXT NOT NULL,
          voiced_ms INTEGER NOT NULL, status TEXT NOT NULL, engine TEXT, model TEXT, billed_seconds REAL,
          attempts INTEGER NOT NULL DEFAULT 0, retry_after REAL, failure TEXT, whisper_prompt TEXT);
        CREATE TABLE segments (id INTEGER PRIMARY KEY, meeting_id TEXT NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
          chunk_id TEXT NOT NULL, track TEXT NOT NULL, start_ms INTEGER NOT NULL, end_ms INTEGER NOT NULL,
          text TEXT NOT NULL, engine TEXT NOT NULL, speaker TEXT, hidden TEXT);
        CREATE VIRTUAL TABLE segments_fts USING fts5(text, content='segments', content_rowid='id',
          tokenize='porter unicode61');
        CREATE TRIGGER segments_fts_insert AFTER INSERT ON segments BEGIN
          INSERT INTO segments_fts(rowid, text) VALUES (new.id, new.text);
        END;
        CREATE TRIGGER segments_fts_delete AFTER DELETE ON segments BEGIN
          INSERT INTO segments_fts(segments_fts, rowid, text) VALUES ('delete', old.id, old.text);
        END;
        CREATE TRIGGER segments_fts_update AFTER UPDATE OF text ON segments BEGIN
          INSERT INTO segments_fts(segments_fts, rowid, text) VALUES ('delete', old.id, old.text);
          INSERT INTO segments_fts(rowid, text) VALUES (new.id, new.text);
        END;
        CREATE TABLE notes (meeting_id TEXT PRIMARY KEY REFERENCES meetings(id) ON DELETE CASCADE, body TEXT NOT NULL,
          line_stamps_json TEXT NOT NULL, updated_at REAL NOT NULL);
        CREATE TABLE artifacts (id TEXT PRIMARY KEY, meeting_id TEXT NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
          kind TEXT NOT NULL, part_index INTEGER, line_id TEXT, json TEXT, markdown TEXT, input_revision INTEGER NOT NULL,
          input_through_ms INTEGER, model TEXT NOT NULL, prompt_version TEXT NOT NULL, tokens INTEGER,
          edited INTEGER NOT NULL DEFAULT 0, superseded INTEGER NOT NULL DEFAULT 0, created_at REAL NOT NULL);
        CREATE VIRTUAL TABLE docs_fts USING fts5(meeting_id UNINDEXED, kind UNINDEXED, body, tokenize='porter unicode61');
        CREATE TRIGGER meetings_docs_delete AFTER DELETE ON meetings BEGIN
          DELETE FROM docs_fts WHERE meeting_id = old.id;
        END;
        """

    private func mode(_ url: URL) throws -> Int {
        try #require(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
    }

    private func chunk(_ meetingID: MeetingID, start: Int, status: ChunkStatus, track: Track = .them) -> ChunkJob {
        ChunkJob(meetingID: meetingID, track: track, startSample: start, endSample: start + 160_000,
                 trimMap: .whole(start: start, count: 160_000), voicedMs: 8_000, status: status)
    }

    /// One of everything for `meeting`: a chunk with two lines that say "budget", a mark, notes, a summary, an
    /// action item, an ask, a work key and a folder with audio.
    private func fill(_ store: MeetingStore, files: MeetingFiles, meeting: MeetingRecord) async throws {
        let id = meeting.id
        let job = chunk(id, start: 0, status: .done)
        try await store.insertChunk(job)
        _ = try await store.completeChunk(job, segments: [
            MeetingSamples.segment(id, .them, 0, 2_000, "The budget slipped again", chunk: job.id),
            MeetingSamples.segment(id, .me, 2_000, 4_000, "Then the budget needs a review", chunk: job.id),
        ])
        try await store.addMark(MeetingMark(meetingID: id, kind: .paused, startMs: 4_000, endMs: 4_000))
        try await store.saveNotes(MeetingNotes(meetingID: id, body: "- budget first", lineStamps: [], updatedAt: MeetingSamples.start))
        try await store.saveArtifact(Artifact(meetingID: id, kind: .summary, markdown: "**TL;DR** The budget slipped.",
                                              inputRevision: 1, model: "m", promptVersion: "p", createdAt: MeetingSamples.start))
        try await store.replaceActionItems([ActionItem(meetingID: id, taskKey: "review|you", text: "Review the budget",
                                                       verified: true)], meetingID: id)
        try await store.saveAsk(AskRecord(meetingID: id, question: "What slipped?", createdAt: MeetingSamples.start))
        try await store.saveJob(LLMJobRecord(key: "\(id.uuidString)/summary", meetingID: id, kind: "summary",
                                             priority: .finalSummary, model: "openai/gpt-oss-120b", createdAt: MeetingSamples.start))
        try files.ensureFolder(id)
        try files.createProtectedFile(files.pcm(id, .me))
    }
}

// MARK: - Contract rules shared with InMemoryMeetingStore

extension MeetingStoreTests {
    /// The store behaviour engines rely on (`TranscriptStore`, `NotesStore`, `LLMJobStore`), run against
    /// `MeetingStore` and `InMemoryMeetingStore` alike.
    @Suite struct Conformance {
        enum Kind: String, CaseIterable, Sendable { case sqlite, inMemory }

        @Test(arguments: Kind.allCases) func chunksOrderByStartThenTrack(_ kind: Kind) async throws {
            let subject = try Subject(kind)
            defer { subject.cleanup() }
            let meeting = MeetingSamples.meeting()
            try await subject.insertMeeting(meeting)
            let order = [(320_000, Track.them), (0, .them), (160_000, .me), (0, .me)]
            for (start, track) in order { try await subject.transcript.insertChunk(chunk(meeting.id, start, track: track)) }
            let chunks = try await subject.transcript.chunks(meetingID: meeting.id)
            #expect(chunks.map(\.startSample) == [0, 0, 160_000, 320_000])
            #expect(chunks.map(\.track) == [.me, .them, .me, .them])
        }

        @Test(arguments: Kind.allCases) func unfinishedChunksComeOldestMeetingFirstThenByStart(_ kind: Kind) async throws {
            let subject = try Subject(kind)
            defer { subject.cleanup() }
            let older = MeetingSamples.meeting("Design sync", minutesAgo: 60)
            let newer = MeetingSamples.meeting("Pricing review", minutesAgo: 10)
            for meeting in [newer, older] { try await subject.insertMeeting(meeting) }
            try await subject.transcript.insertChunk(chunk(newer.id, 0))
            try await subject.transcript.insertChunk(chunk(older.id, 320_000))
            try await subject.transcript.insertChunk(chunk(older.id, 160_000, status: .sending))
            try await subject.transcript.insertChunk(chunk(older.id, 0, status: .done))
            try await subject.transcript.insertChunk(chunk(older.id, 480_000, status: .failed))
            let unfinished = try await subject.transcript.unfinishedChunks()
            #expect(unfinished.map(\.meetingID) == [older.id, older.id, newer.id])
            #expect(unfinished.map(\.startSample) == [160_000, 320_000, 0])
            #expect(unfinished.map(\.status) == [.sending, .pending, .pending])
        }

        @Test(arguments: Kind.allCases) func updateChunkSavesEveryField(_ kind: Kind) async throws {
            let subject = try Subject(kind)
            defer { subject.cleanup() }
            let meeting = MeetingSamples.meeting()
            try await subject.insertMeeting(meeting)
            var job = chunk(meeting.id, 0)
            try await subject.transcript.insertChunk(job)
            job.status = .pending
            job.attempts = 3
            job.retryAfter = MeetingSamples.start.addingTimeInterval(30)
            job.failure = "timeout"
            job.model = .turbo
            job.whisperPrompt = "Ana, Ben."
            try await subject.transcript.updateChunk(job)
            #expect(try await subject.transcript.chunks(meetingID: meeting.id) == [job])
        }

        @Test(arguments: Kind.allCases) func completeChunkReturnsLinesWithRowIDs(_ kind: Kind) async throws {
            let subject = try Subject(kind)
            defer { subject.cleanup() }
            let meeting = MeetingSamples.meeting()
            try await subject.insertMeeting(meeting)
            let job = chunk(meeting.id, 0)
            try await subject.transcript.insertChunk(job)
            var done = job
            done.status = .done
            done.engine = .groq
            done.billedSeconds = 10
            let saved = try await subject.transcript.completeChunk(done, segments: [
                MeetingSamples.segment(meeting.id, .them, 3_000, 5_000, "Second", chunk: job.id),
                MeetingSamples.segment(meeting.id, .them, 1_000, 3_000, "First", chunk: job.id),
            ])
            let ids = saved.compactMap(\.id)
            #expect(ids.count == 2 && Set(ids).count == 2)
            #expect(saved.map(\.text) == ["Second", "First"])
            #expect(try await subject.transcript.chunks(meetingID: meeting.id) == [done])
            let lines = try await subject.transcript.segments(meetingID: meeting.id, includeHidden: false)
            #expect(lines.map(\.text) == ["First", "Second"])
            #expect(lines.compactMap(\.id) == [ids[1], ids[0]])
        }

        @Test(arguments: Kind.allCases) func hiddenLinesAndRecentLines(_ kind: Kind) async throws {
            let subject = try Subject(kind)
            defer { subject.cleanup() }
            let meeting = MeetingSamples.meeting()
            try await subject.insertMeeting(meeting)
            let saved = try await saveLines(subject, meeting.id, [
                (.them, 0, "Thanks for joining"), (.them, 1_000, "Shall we start"), (.me, 1_500, "Sure"),
                (.them, 2_000, "Pricing first"), (.them, 2_500, "Pricing first"), (.them, 3_000, "Then hiring"),
            ])
            let echo = try #require(saved[4].id)
            try await subject.transcript.setHidden(.echo, segmentIDs: [echo])
            #expect(try await subject.notes.meeting(meeting.id)?.revision == 0)
            #expect(try await subject.transcript.segments(meetingID: meeting.id, includeHidden: false).count == 5)
            let all = try await subject.transcript.segments(meetingID: meeting.id, includeHidden: true)
            #expect(all.count == 6 && all.first { $0.id == echo }?.hidden == .echo)

            let recent = try await subject.transcript.recentSegments(meetingID: meeting.id, track: .them, beforeMs: 3_000, limit: 2)
            #expect(recent.map(\.startMs) == [1_000, 2_000])
            #expect(try await subject.transcript.recentSegments(meetingID: meeting.id, track: .me, beforeMs: 1_500, limit: 5).isEmpty)

            try await subject.transcript.setHidden(nil, segmentIDs: [echo])
            #expect(try await subject.transcript.segments(meetingID: meeting.id, includeHidden: false).count == 6)
        }

        @Test(arguments: Kind.allCases) func marksAndPendingSeconds(_ kind: Kind) async throws {
            let subject = try Subject(kind)
            defer { subject.cleanup() }
            let meeting = MeetingSamples.meeting()
            try await subject.insertMeeting(meeting)
            try await subject.transcript.addMark(MeetingMark(meetingID: meeting.id, kind: .paused, startMs: 9_000, endMs: 9_000))
            try await subject.transcript.addMark(MeetingMark(meetingID: meeting.id, kind: .dictated, track: .me, startMs: 2_000,
                                                             endMs: 4_000))
            #expect(try await subject.transcript.marks(meetingID: meeting.id).map(\.startMs) == [2_000, 9_000])
            try await subject.transcript.setPendingSeconds(720, meetingID: meeting.id)
            #expect(try await subject.notes.meeting(meeting.id)?.pendingSeconds == 720)
        }

        @Test(arguments: Kind.allCases) func aSpanMarkIsSavedOpenThenClosedInPlace(_ kind: Kind) async throws {
            let subject = try Subject(kind)
            defer { subject.cleanup() }
            let meeting = MeetingSamples.meeting()
            try await subject.insertMeeting(meeting)
            let id = meeting.id
            let open = MeetingMark(meetingID: id, kind: .dictated, track: .me, startMs: 5_000)
            try await subject.transcript.addMark(open)
            #expect(try await subject.transcript.marks(meetingID: id) == [open])
            try await subject.transcript.addMark(MeetingMark(meetingID: id, kind: .dictated, track: .me, startMs: 5_000,
                                                             endMs: 9_000))
            // Another kind or start is another mark; the same key replaces the end and the label.
            try await subject.transcript.addMark(MeetingMark(meetingID: id, kind: .gap, track: .them, startMs: 5_000,
                                                             endMs: 6_000, label: "Couldn't transcribe"))
            try await subject.transcript.addMark(MeetingMark(meetingID: id, kind: .gap, track: .them, startMs: 5_000,
                                                             endMs: 7_000))
            try await subject.transcript.addMark(MeetingMark(meetingID: id, kind: .paused, startMs: 12_000, endMs: 12_000))
            try await subject.transcript.addMark(MeetingMark(meetingID: id, kind: .paused, startMs: 12_000, endMs: 12_000))
            let later = MeetingMark(meetingID: id, kind: .dictated, track: .me, startMs: 20_000)
            try await subject.transcript.addMark(later)
            let marks = try await subject.transcript.marks(meetingID: id)
            #expect(marks.count == 4 && marks.last == later)
            #expect(marks.first { $0.kind == .dictated }?.endMs == 9_000)
            let gap = try #require(marks.first { $0.kind == .gap })
            #expect(gap.endMs == 7_000 && gap.label == nil)
            // A mark a crash left open runs to the end of what is read.
            #expect(later.sampleRange(openEnd: 400_000) == 320_000..<400_000)
        }

        @Test(arguments: Kind.allCases) func aChunkIsQueuedOncePerID(_ kind: Kind) async throws {
            let subject = try Subject(kind)
            defer { subject.cleanup() }
            let meeting = MeetingSamples.meeting()
            try await subject.insertMeeting(meeting)
            let job = chunk(meeting.id, 0)
            try await subject.transcript.insertChunk(job)
            var tried = job
            tried.attempts = 2
            tried.failure = "timeout"
            try await subject.transcript.updateChunk(tried)
            // A replay of the same chunk changes nothing.
            try await subject.transcript.insertChunk(job)
            #expect(try await subject.transcript.chunks(meetingID: meeting.id) == [tried])
        }

        @Test(arguments: Kind.allCases) func linesWithoutASpeakerTakeTheTracksName(_ kind: Kind) async throws {
            let subject = try Subject(kind)
            defer { subject.cleanup() }
            let meeting = MeetingSamples.meeting()
            try await subject.insertMeeting(meeting)
            let id = meeting.id
            // A track never renamed has no name.
            #expect(try await saveLines(subject, id, [(.them, 0, "Thanks for joining")]).map(\.speaker) == [nil])
            // The newest line of the track carries its name, as after a rename; a hidden line counts.
            let job = chunk(id, 0, status: .done)
            try await subject.transcript.insertChunk(job)
            var named = MeetingSamples.segment(id, .them, 1_000, 1_500, "Pricing first", chunk: job.id)
            named.speaker = "Ana"
            let saved = try await subject.transcript.completeChunk(job, segments: [named])
            try await subject.transcript.setHidden(.echo, segmentIDs: saved.compactMap(\.id))
            let later = try await saveLines(subject, id, [(.them, 2_000, "Then hiring"), (.me, 2_500, "Sure"),
                                                          (.them, 3_000, "And the budget")])
            #expect(later.map(\.speaker) == ["Ana", nil, "Ana"])
            let lines = try await subject.transcript.segments(meetingID: id, includeHidden: false)
            #expect(lines.map(\.speaker) == [nil, "Ana", nil, "Ana"])
        }

        @Test(arguments: Kind.allCases) func nothingIsWrittenForAMeetingWithNoRow(_ kind: Kind) async throws {
            let subject = try Subject(kind)
            defer { subject.cleanup() }
            let start = MeetingSamples.start
            let gone = MeetingSamples.meeting("Pricing review")
            let kept = MeetingSamples.meeting("Hiring plan", minutesAgo: 30)
            for meeting in [gone, kept] { try await subject.insertMeeting(meeting) }
            _ = try await saveLines(subject, gone.id, [(.them, 0, "Thanks for joining")])
            try await subject.deleteMeeting(gone.id)

            let job = chunk(gone.id, 160_000)
            await #expect(throws: MeetingStoreError.notFound) { try await subject.transcript.insertChunk(job) }
            await #expect(throws: MeetingStoreError.notFound) {
                try await subject.transcript.completeChunk(job, segments: [
                    MeetingSamples.segment(gone.id, .them, 10_000, 11_000, "Next point", chunk: job.id),
                ])
            }
            await #expect(throws: MeetingStoreError.notFound) {
                try await subject.transcript.addMark(MeetingMark(meetingID: gone.id, kind: .dictated, track: .me, startMs: 0))
            }
            await #expect(throws: MeetingStoreError.notFound) {
                try await subject.saveNotes(MeetingNotes(meetingID: gone.id, body: "Budget", lineStamps: [], updatedAt: start))
            }
            await #expect(throws: MeetingStoreError.notFound) {
                try await subject.notes.saveArtifact(Artifact(meetingID: gone.id, kind: .title, inputRevision: 0, model: "m",
                                                              promptVersion: "p", createdAt: start))
            }
            await #expect(throws: MeetingStoreError.notFound) {
                try await subject.notes.replaceActionItems([ActionItem(meetingID: gone.id, taskKey: "k", text: "Send the quote",
                                                                       verified: false)], meetingID: gone.id)
            }
            await #expect(throws: MeetingStoreError.notFound) {
                try await subject.notes.saveAsk(AskRecord(meetingID: gone.id, question: "Why?", createdAt: start))
            }
            // Updates of a meeting that is gone do nothing.
            try await subject.transcript.updateChunk(job)
            try await subject.transcript.setPendingSeconds(5, meetingID: gone.id)
            try await subject.notes.setTitle("Typed", source: .user, meetingID: gone.id)
            try await subject.notes.setState(.ready, meetingID: gone.id)
            #expect(try await subject.notes.meeting(gone.id) == nil)
            #expect(try await subject.transcript.chunks(meetingID: gone.id).isEmpty)
            #expect(try await subject.transcript.segments(meetingID: gone.id, includeHidden: true).isEmpty)
            #expect(try await subject.transcript.marks(meetingID: gone.id).isEmpty)
            #expect(try await subject.notes.notes(meetingID: gone.id) == nil)
            #expect(try await subject.notes.artifacts(meetingID: gone.id, kind: nil).isEmpty)
            #expect(try await subject.notes.actionItems(meetingID: gone.id).isEmpty)
            #expect(try await subject.notes.asks(meetingID: gone.id).isEmpty)

            // Other meetings, and an ask across meetings, are written as usual.
            try await subject.transcript.insertChunk(chunk(kept.id, 0))
            try await subject.notes.saveAsk(AskRecord(meetingID: nil, question: "What did we decide this week?", createdAt: start))
            #expect(try await subject.transcript.unfinishedChunks().map(\.meetingID) == [kept.id])
        }

        @Test(arguments: Kind.allCases) func artifactsSupersedeTheSameKindPartAndLine(_ kind: Kind) async throws {
            let subject = try Subject(kind)
            defer { subject.cleanup() }
            let meeting = MeetingSamples.meeting()
            try await subject.insertMeeting(meeting)
            func artifact(_ kind: ArtifactKind, part: Int? = nil, line: String? = nil, _ minute: Double) -> Artifact {
                Artifact(meetingID: meeting.id, kind: kind, partIndex: part, lineID: line, markdown: "\(kind) \(minute)",
                         inputRevision: 0, model: "openai/gpt-oss-20b", promptVersion: "p",
                         createdAt: MeetingSamples.start.addingTimeInterval(minute * 60))
            }
            let part0 = artifact(.part, part: 0, 1)
            let part1 = artifact(.part, part: 1, 2)
            let summary = artifact(.summary, 3)
            let line1 = artifact(.enhancement, line: "L1", 4)
            let line2 = artifact(.enhancement, line: "L2", 5)
            for item in [part0, part1, summary, line1, line2] { try await subject.notes.saveArtifact(item) }
            let newPart0 = artifact(.part, part: 0, 6)
            let newLine1 = artifact(.enhancement, line: "L1", 7)
            try await subject.notes.saveArtifact(newPart0)
            try await subject.notes.saveArtifact(newLine1)

            #expect(try await subject.notes.artifacts(meetingID: meeting.id, kind: .part).map(\.id) == [part1.id, newPart0.id])
            #expect(try await subject.notes.artifacts(meetingID: meeting.id, kind: .enhancement).map(\.id) == [line2.id, newLine1.id])
            #expect(try await subject.notes.artifacts(meetingID: meeting.id, kind: nil).map(\.id)
                == [part1.id, summary.id, line2.id, newPart0.id, newLine1.id])
            #expect(try await subject.notes.artifacts(meetingID: MeetingID(), kind: nil).isEmpty)
        }

        @Test(arguments: Kind.allCases) func aUserTitleIsReplacedOnlyByTheUser(_ kind: Kind) async throws {
            let subject = try Subject(kind)
            defer { subject.cleanup() }
            let meeting = MeetingSamples.meeting("Notes 14:00")
            try await subject.insertMeeting(meeting)
            func title() async throws -> (String?, MeetingTitleSource?) {
                let row = try await subject.notes.meeting(meeting.id)
                return (row?.title, row?.titleSource)
            }
            try await subject.notes.setTitle("Weekly sync", source: .calendar, meetingID: meeting.id)
            #expect(try await title() == ("Weekly sync", .calendar))
            try await subject.notes.setTitle("Pricing review", source: .auto, meetingID: meeting.id)
            #expect(try await title() == ("Pricing review", .auto))
            try await subject.notes.setTitle("Q3 pricing", source: .user, meetingID: meeting.id)
            try await subject.notes.setTitle("Pricing and hiring", source: .auto, meetingID: meeting.id)
            try await subject.notes.setTitle("Weekly sync", source: .calendar, meetingID: meeting.id)
            #expect(try await title() == ("Q3 pricing", .user))
            try await subject.notes.setTitle("Q3 pricing plan", source: .user, meetingID: meeting.id)
            #expect(try await title() == ("Q3 pricing plan", .user))
            try await subject.notes.setState(.ready, meetingID: meeting.id)
            #expect(try await subject.notes.meeting(meeting.id)?.state == .ready)
        }

        @Test(arguments: Kind.allCases) func searchSegmentsBestFirst(_ kind: Kind) async throws {
            let subject = try Subject(kind)
            defer { subject.cleanup() }
            let meeting = MeetingSamples.meeting()
            let other = MeetingSamples.meeting("Standup", minutesAgo: 60)
            for item in [meeting, other] { try await subject.insertMeeting(item) }
            let saved = try await saveLines(subject, meeting.id, [
                (.them, 0, "Hiring plan for the spring"), (.them, 1_000, "The budget slipped"),
                (.me, 2_000, "Budget review first"), (.me, 3_000, "Budget review again, hidden"),
                (.them, 4_000, "Lunch was good"), (.them, 5_000, "Travel is booked"),
                (.me, 6_000, "The office moves in May"), (.them, 7_000, "Ana joins the design team"),
                (.me, 8_000, "Ben sends the slides"), (.them, 9_000, "The launch date holds"),
                (.me, 10_000, "Support tickets are down"), (.them, 11_000, "See you next week"),
            ])
            _ = try await saveLines(subject, other.id, [(.them, 0, "Budget review in the other meeting")])
            try await subject.transcript.setHidden(.hallucination, segmentIDs: [try #require(saved[3].id)])

            let hits = try await subject.notes.searchSegments(meetingID: meeting.id, query: "budget review", limit: 10)
            #expect(hits.map(\.segment.text) == ["Budget review first", "The budget slipped"])
            #expect(hits[0].rank < hits[1].rank)
            #expect(try await subject.notes.searchSegments(meetingID: meeting.id, query: "budget review", limit: 1)
                .map(\.segment.text) == ["Budget review first"])
            #expect(try await subject.notes.searchSegments(meetingID: meeting.id, query: "", limit: 10).isEmpty)
            #expect(try await subject.notes.searchSegments(meetingID: meeting.id, query: "roadmap", limit: 10).isEmpty)
        }

        @Test(arguments: Kind.allCases) func asksAndActionItems(_ kind: Kind) async throws {
            let subject = try Subject(kind)
            defer { subject.cleanup() }
            let meeting = MeetingSamples.meeting()
            try await subject.insertMeeting(meeting)
            let start = MeetingSamples.start
            let later = AskRecord(meetingID: meeting.id, question: "Who owns the quote?", createdAt: start.addingTimeInterval(60))
            var pending = AskRecord(meetingID: meeting.id, question: "What did Ana decide?", createdAt: start)
            try await subject.notes.saveAsk(later)
            try await subject.notes.saveAsk(pending)
            pending.answer = "Annual plan first."
            pending.citations = [Citation(ms: 751_000, quote: "annual first")]
            try await subject.notes.saveAsk(pending)
            #expect(try await subject.notes.asks(meetingID: meeting.id) == [pending, later])

            let items = [ActionItem(meetingID: meeting.id, taskKey: "b", text: "Second", verified: true),
                         ActionItem(meetingID: meeting.id, taskKey: "a", text: "First", verified: false)]
            try await subject.notes.replaceActionItems(items, meetingID: meeting.id)
            #expect(try await subject.notes.actionItems(meetingID: meeting.id) == items)
            try await subject.notes.replaceActionItems([items[1]], meetingID: meeting.id)
            #expect(try await subject.notes.actionItems(meetingID: meeting.id) == [items[1]])
            #expect(try await subject.notes.notes(meetingID: meeting.id) == nil)
        }

        @Test(arguments: Kind.allCases) func jobsByKeyPendingOldestFirst(_ kind: Kind) async throws {
            let subject = try Subject(kind)
            defer { subject.cleanup() }
            let meeting = MeetingSamples.meeting()
            try await subject.insertMeeting(meeting)
            let start = MeetingSamples.start
            func job(_ key: String, _ status: LLMJobStatus, _ seconds: Double) -> LLMJobRecord {
                LLMJobRecord(key: key, meetingID: meeting.id, kind: "part", priority: .partMap, model: "openai/gpt-oss-20b",
                             status: status, createdAt: start.addingTimeInterval(seconds))
            }
            for item in [job("m/part/2", .pending, 20), job("m/part/1", .running, 10), job("m/part/0", .done, 0),
                         job("m/part/3", .failed, 5), job("m/part/4", .pending, 10)] {
                try await subject.jobs.saveJob(item)
            }
            #expect(try await subject.jobs.pendingJobs().map(\.key) == ["m/part/1", "m/part/4", "m/part/2"])
            var retried = job("m/part/1", .pending, 10)
            retried.attempts = 2
            retried.notBefore = start.addingTimeInterval(90)
            try await subject.jobs.updateJob(retried)
            #expect(try await subject.jobs.job(key: "m/part/1") == retried)
            try await subject.jobs.deleteJob(key: "m/part/1")
            try await subject.jobs.updateJob(retried)
            #expect(try await subject.jobs.job(key: "m/part/1") == nil)
            #expect(try await subject.jobs.pendingJobs().map(\.key) == ["m/part/4", "m/part/2"])
        }

        // MARK: Subjects

        /// A fresh store of one kind behind the three protocols, with the setup calls each kind has.
        private struct Subject {
            let store: any MeetingStoring
            let insertMeeting: @Sendable (MeetingRecord) async throws -> Void
            let deleteMeeting: @Sendable (MeetingID) async throws -> Void
            let saveNotes: @Sendable (MeetingNotes) async throws -> Void
            let cleanup: @Sendable () -> Void

            init(_ kind: Kind) throws {
                switch kind {
                case .sqlite:
                    let files = MeetingSamples.temporaryFiles()
                    let store = try MeetingStore(files: files, clock: ManualMeetingClock(start: MeetingSamples.start))
                    self.store = store
                    insertMeeting = { try await store.insertMeeting($0) }
                    deleteMeeting = { try await store.deleteMeeting($0) }
                    saveNotes = { try await store.saveNotes($0) }
                    cleanup = { try? FileManager.default.removeItem(at: files.base) }
                case .inMemory:
                    let store = InMemoryMeetingStore()
                    self.store = store
                    insertMeeting = { await store.insertMeeting($0) }
                    deleteMeeting = { await store.deleteMeeting($0) }
                    saveNotes = { try await store.saveNotes($0) }
                    cleanup = {}
                }
            }

            var transcript: any TranscriptStore { store }
            var notes: any NotesStore { store }
            var jobs: any LLMJobStore { store }
        }

        private func chunk(_ meetingID: MeetingID, _ start: Int, track: Track = .them,
                           status: ChunkStatus = .pending) -> ChunkJob {
            ChunkJob(meetingID: meetingID, track: track, startSample: start, endSample: start + 160_000,
                     trimMap: .whole(start: start, count: 160_000), voicedMs: 8_000, status: status)
        }

        /// Saves the lines through one chunk; returns them with their row IDs, in the given order.
        private func saveLines(_ subject: Subject, _ meetingID: MeetingID,
                               _ lines: [(Track, Int, String)]) async throws -> [TranscriptSegment] {
            let job = chunk(meetingID, 0, status: .done)
            try await subject.transcript.insertChunk(job)
            return try await subject.transcript.completeChunk(job, segments: lines.map { track, ms, text in
                MeetingSamples.segment(meetingID, track, ms, ms + 500, text, chunk: job.id)
            })
        }
    }
}

// MARK: - Reading the store's own connection

extension MeetingStore {
    /// A pragma as the store's connection sees it (per-connection pragmas included).
    fileprivate func pragmaValue(_ name: String) throws -> String? {
        try rows("PRAGMA \(name)") { $0.text(0) }.first
    }

    fileprivate func strings(_ query: String) throws -> [String] {
        try rows(query) { $0.text(0) }
    }

    /// One column of every row `query` returns, as text.
    fileprivate func strings(rows query: String, column: Int32) throws -> [String] {
        try rows(query) { $0.text(column) }
    }

    fileprivate func execute(_ sql: String) throws {
        try db.exec(sql)
    }

    /// Rows of `table`, of one meeting when given.
    fileprivate func rowCount(_ table: String, meeting: MeetingID? = nil) throws -> Int {
        guard let meeting else { return try count("SELECT COUNT(*) FROM \(table)") }
        return try count("SELECT COUNT(*) FROM \(table) WHERE meeting_id = ?", [.text(meeting.uuidString)])
    }

    /// Row IDs the line index returns for `word`, read from the index itself, so a stale entry would show.
    fileprivate func ftsRowIDs(_ word: String) throws -> [Int64] {
        try rows("SELECT rowid FROM segments_fts WHERE segments_fts MATCH ? ORDER BY rowid", [.text("\"\(word)\"")]) {
            Int64($0.int(0))
        }
    }
}
