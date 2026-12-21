import Foundation
import Synchronization
import Testing
@testable import UtterCore

/// Enhanced notes (NOTETAKER.md 4.2) through a scripted scheduler: excerpt windows, batches, checks on the answers,
/// stale additions and the topics the notes do not mention. Synthetic meetings with made-up people.
@Suite struct NoteEnhancerTests {
    @Test func excerptsCoverTheStampWindowAndOneSearchMatch() async throws {
        let (store, meetingID) = try await pricing()
        try await store.saveNotes(typed(meetingID, [("Pricing tiers", 600_000)]))
        let addition = "Basic costs four dollars and pro nine; the tiers launch with the beta."
        let scheduler = ScriptedScheduler(text: #"{"items": [{"id": "l1", "addition": "\#(addition)", "cites": ["9:50", "[18:00]"]}]}"#)
        let enhancer = NoteEnhancer(store: store, scheduler: scheduler, clock: ManualMeetingClock())
        try await enhancer.finish(meetingID)
        let prompt = try MeetingPrompts.load(MeetingPrompts.enhanceNotes)

        let call = try #require(scheduler.calls.first)
        #expect(scheduler.calls.count == 1 && call.priority == .enhance && call.request.model == GroqEndpoint.meetingLargeModel)
        #expect(call.key.hasPrefix("\(meetingID.uuidString)/enhance/L1-") && call.request.responseFormat == .jsonObject)
        #expect(call.estimatedInputTokens <= NoteEnhancer.batchInputTokens)
        #expect(call.request.maxCompletionTokens == NoteEnhancer.completionTokens)
        #expect(call.request.system == prompt.text)
        let user = call.request.user
        #expect(user.contains("<items>\nL1 (typed at 10:00): Pricing tiers\n</items>"))
        // 180 s before the stamp to 30 s after it, then the best match elsewhere widened by 30 s.
        #expect(user.contains("For L1:\n[7:10] Ana: The pricing page needs three tiers."))
        for stamp in ["7:10", "9:50", "10:20", "18:00", "18:20"] { #expect(user.contains("[\(stamp)] "), "\(stamp)") }
        for stamp in ["6:00", "11:00", "19:30"] { #expect(!user.contains("[\(stamp)] "), "\(stamp)") }

        let enhancements = try await enhancer.enhancements(meetingID)
        #expect(enhancements.count == 1 && enhancements.first?.stale == false)
        #expect(enhancements.first?.0 == NoteEnhancement(lineID: "L1", lineHash: MeetingTextMatch.lineHash("Pricing tiers"),
                                                         addition: addition,
                                                         cites: [Citation(ms: 590_000), Citation(ms: 1_080_000)]))
        let artifacts = await store.artifacts(meetingID: meetingID, kind: .enhancement)
        #expect(artifacts.count == 1 && artifacts.first?.lineID == "L1" && artifacts.first?.markdown == addition)
        #expect(artifacts.first?.inputThroughMs == 1_108_000 && artifacts.first?.tokens != nil)
    }

    @Test func aLineTypedAfterStopUsesTheSearchMatchOnly() async throws {
        let (store, meetingID) = try await pricing()
        try await store.saveNotes(typed(meetingID, [("Comparison table for the tiers", nil)]))
        let scheduler = ScriptedScheduler { call, _ in answerEveryItem(call) }
        let enhancer = NoteEnhancer(store: store, scheduler: scheduler, clock: ManualMeetingClock())
        try await enhancer.finish(meetingID)
        let user = try #require(scheduler.calls.first).request.user
        #expect(user.contains("L1 (typed after the meeting): Comparison table for the tiers"))
        #expect(user.contains("[18:00] ") && user.contains("[18:20] "))
        for stamp in ["7:10", "9:50", "10:20", "19:30"] { #expect(!user.contains("[\(stamp)] "), "\(stamp)") }
        #expect(try await enhancer.enhancements(meetingID).first?.0.addition.isEmpty == false)
    }

    @Test func batchesHoldAtMostFourItemsAndTwoThousandTokens() async throws {
        let meeting = MeetingRecord(title: "Forecast review", startedAt: MeetingSamples.start, recordedMs: 3_000_000,
                                    state: .ready, source: .menu)
        let lines = (0..<150).map { number in
            (MeetingTimeline.stamp(ms: number * 20_000), ["Ana", "Ben", "You"][number % 3],
             "Row \(number) of the forecast sheet shows steady numbers for the northern stores this quarter.")
        }
        let store = try await seed(meeting, lines)
        // Nine lines five minutes apart, and a tenth typed ten seconds after the first: it shares its excerpts.
        var notes = (0..<9).map { ("Item \($0 + 1)", ($0 * 5 + 4) * 60_000) as (String, Int?) }
        notes.append(("Item ten", 250_000))
        try await store.saveNotes(typed(meeting.id, notes))
        let scheduler = ScriptedScheduler { call, _ in answerEveryItem(call) }
        let enhancer = NoteEnhancer(store: store, scheduler: scheduler, clock: ManualMeetingClock())
        try await enhancer.finish(meeting.id)

        let batches = scheduler.calls.map(itemIDs)
        #expect((3...4).contains(batches.count))
        #expect(batches.allSatisfy { (1...NoteEnhancer.batchItems).contains($0.count) })
        #expect(scheduler.calls.allSatisfy { $0.estimatedInputTokens <= NoteEnhancer.batchInputTokens })
        #expect(batches.flatMap { $0 }.sorted() == (1...10).map { "L\($0)" }.sorted())
        #expect(batches.contains { $0.contains("L1") && $0.contains("L10") })
        let enhanced = try await enhancer.enhancements(meeting.id)
        #expect(enhanced.count == 10 && enhanced.allSatisfy { !$0.0.addition.isEmpty && !$0.stale })
    }

    @Test func theNotesStayByteForByte() async throws {
        let (store, meetingID) = try await pricing()
        let body = "# Pricing  \r\nPricing tiers\r\n\r\n  - follow up with Ben about the hiring plan  \n"
        let notes = NoteLineStamps.update(nil, body: body, meetingID: meetingID, nowMs: 600_000, at: MeetingSamples.start)
        try await store.saveNotes(notes)
        let scheduler = ScriptedScheduler { call, _ in answerEveryItem(call) }
        let enhancer = NoteEnhancer(store: store, scheduler: scheduler, clock: ManualMeetingClock())
        try await enhancer.finish(meetingID)
        let after = await store.notes(meetingID: meetingID)
        #expect(after == notes && after?.body.utf8.elementsEqual(body.utf8) == true)
        // The heading is context, not an item.
        let items = scheduler.calls.flatMap(itemIDs)
        #expect(items.sorted() == ["L2", "L3"])
        #expect(scheduler.calls.allSatisfy { !$0.request.user.contains("# Pricing") })
    }

    @Test func anEditedLineShowsItsAdditionAsStaleUntilItIsEnhancedAgain() async throws {
        let (store, meetingID) = try await pricing()
        let notes = typed(meetingID, [("Pricing tiers", 600_000)])
        try await store.saveNotes(notes)
        let scheduler = ScriptedScheduler { call, number in
            let text = number == 0 ? "Basic costs four dollars." : "Discounts were not discussed; basic costs four dollars."
            return respond(#"{"items": [{"id": "L1", "addition": "\#(text)", "cites": ["9:50"]}]}"#, to: call)
        }
        let enhancer = NoteEnhancer(store: store, scheduler: scheduler, clock: ManualMeetingClock())
        try await enhancer.finish(meetingID)
        #expect(try await enhancer.enhancements(meetingID).map { $0.stale } == [false])

        let edited = NoteLineStamps.update(notes, body: "Pricing tiers and discounts", meetingID: meetingID, nowMs: nil,
                                           at: MeetingSamples.start)
        try await store.saveNotes(edited)
        let stale = try await enhancer.enhancements(meetingID)
        #expect(stale.map { $0.stale } == [true] && stale.first?.0.addition == "Basic costs four dollars.")

        try await enhancer.finish(meetingID)
        let fresh = try await enhancer.enhancements(meetingID)
        #expect(scheduler.calls.count == 2 && scheduler.calls[1].key != scheduler.calls[0].key)
        #expect(fresh.map { $0.stale } == [false] && fresh.first?.0.addition.hasPrefix("Discounts") == true)
        #expect(fresh.first?.0.lineHash == MeetingTextMatch.lineHash("Pricing tiers and discounts"))
        try await enhancer.finish(meetingID)
        #expect(scheduler.calls.count == 2)

        // A deleted line's addition is left out.
        try await store.saveNotes(NoteLineStamps.update(edited, body: "", meetingID: meetingID, nowMs: nil, at: MeetingSamples.start))
        #expect(try await enhancer.enhancements(meetingID).isEmpty)
    }

    @Test func atMostTwoTopicsTheNotesDoNotMention() async throws {
        let meeting = MeetingRecord(title: "Offsite planning", startedAt: MeetingSamples.start, recordedMs: 2_460_000,
                                    state: .ready, source: .menu)
        let store = try await seed(meeting, [
            ("1:50", "Ana", "Pricing tiers are basic and pro."),
            ("2:10", "Ben", "Basic stays at four dollars."),
            ("10:00", "Ana", "We decided to move the offsite to May."),
            ("20:00", "Ben", "The deadline for the grant report is June 2."),
            ("30:00", "Ana", "The budget for the offsite is twelve thousand."),
            ("30:10", "Ben", "And finance approved that budget yesterday."),
            ("40:00", "Ana", "Ben is assigned to the venue search."),
        ])
        try await store.saveNotes(typed(meeting.id, [("Pricing tiers", 120_000)]))
        let scheduler = ScriptedScheduler(text: #"""
        {"items": [{"id": "L1", "addition": "Basic stays at four dollars.", "cites": ["2:10"]}],
         "uncovered": [{"id": "U1", "addition": "The offsite moves to May.", "cites": ["10:00"]},
                       {"id": "U2", "addition": "Finance approved a twelve thousand budget for the offsite.", "cites": ["30:10"]},
                       {"id": "U3", "addition": "The grant report is due June 2.", "cites": ["20:00"]}]}
        """#)
        let enhancer = NoteEnhancer(store: store, scheduler: scheduler, clock: ManualMeetingClock())
        try await enhancer.finish(meeting.id)

        let user = try #require(scheduler.calls.first).request.user
        #expect(scheduler.calls.count == 1 && itemIDs(scheduler.calls[0]) == ["L1", "U1", "U2"])
        #expect(user.contains("U1 (a topic the notes do not mention)") && !user.contains("U3"))
        #expect(user.contains("[10:00] ") && user.contains("[30:00] ") && user.contains("[30:10] "))
        #expect(!user.contains("[20:00] ") && !user.contains("[40:00] "))
        let enhancements = try await enhancer.enhancements(meeting.id)
        #expect(enhancements.map { $0.0.lineID } == ["L1", "U1", "U2"] && enhancements.allSatisfy { !$0.stale })
        #expect(enhancements.filter { NoteEnhancer.isUncovered($0.0.lineID) }.map { $0.0.cites }
            == [[Citation(ms: 600_000)], [Citation(ms: 1_810_000)]])
        // Topics are looked for once.
        try await enhancer.finish(meeting.id)
        #expect(scheduler.calls.count == 1)
    }

    @Test func linesTheTranscriptDoesNotSupportGetNoAddition() async throws {
        let (store, meetingID) = try await pricing()
        let notes = typed(meetingID, [("Pricing tiers", 600_000), ("Hiring plan", 370_000), ("Parking", nil),
                                      ("Comparison table", 1_110_000)])
        try await store.saveNotes(notes)
        let scheduler = ScriptedScheduler(text: #"""
        {"items": [{"id": "L1", "addition": "", "cites": []},
                   {"id": "L2", "addition": "Hiring plan.", "cites": ["6:00"]},
                   {"id": "L4", "addition": "They agreed on a comparison table.", "cites": ["45:00"]}]}
        """#)
        let enhancer = NoteEnhancer(store: store, scheduler: scheduler, clock: ManualMeetingClock())
        try await enhancer.finish(meetingID)

        #expect(scheduler.calls.count == 1 && itemIDs(scheduler.calls[0]).sorted() == ["L1", "L2", "L4"])
        #expect(!scheduler.calls[0].request.user.contains("Parking"))
        let enhancements = try await enhancer.enhancements(meetingID)
        #expect(enhancements.map { $0.0.lineID } == ["L1", "L2", "L3", "L4"])
        #expect(enhancements.allSatisfy { $0.0.addition.isEmpty && $0.0.cites.isEmpty && !$0.stale })
        let saved = await store.notes(meetingID: meetingID)
        #expect(saved == notes)
    }

    @Test func duringTheMeetingOnlyLinesWithAFinalWindowGoOut() async throws {
        var meeting = MeetingRecord(title: "Survey sync", startedAt: MeetingSamples.start, recordedMs: 700_000,
                                    state: .recording, source: .menu)
        let store = try await seed(meeting, [
            ("0:50", "Ana", "Kickoff, the agenda has three points."),
            ("4:00", "Ben", "The survey results came in this morning."),
            ("10:40", "Ana", "Last point is the venue."),
        ])
        let open = chunk(meeting.id, .me, 200, 400, .pending)
        for job in [chunk(meeting.id, .me, 0, 200, .done), open, chunk(meeting.id, .them, 0, 650, .done)] {
            try await store.insertChunk(job)
        }
        try await store.saveNotes(typed(meeting.id, [("Agenda", 60_000), ("Survey", 250_000), ("Venue", 650_000),
                                                     ("Parking", 450_000)]))
        let scheduler = ScriptedScheduler { call, _ in answerEveryItem(call) }
        let enhancer = NoteEnhancer(store: store, scheduler: scheduler, clock: ManualMeetingClock())

        // L1 is final and old; L2 waits for an open chunk; L3 is under 2 minutes old.
        await enhancer.enhanceReady(meeting.id)
        #expect(scheduler.calls.map(itemIDs) == [["L1"]])

        var done = open
        done.status = .done
        await store.updateChunk(done)
        meeting.recordedMs = 1_000_000
        await store.insertMeeting(meeting)
        await enhancer.enhanceReady(meeting.id)
        #expect(scheduler.calls.map(itemIDs) == [["L1"], ["L2", "L3"]])
        // L4 has nothing near it yet: it waits, unsaved, for stop. Summarize now runs the same pass while recording.
        #expect(try await enhancer.enhancements(meeting.id).map { $0.0.lineID } == ["L1", "L2", "L3"])
        try await enhancer.finish(meeting.id)
        #expect(try await enhancer.enhancements(meeting.id).map { $0.0.lineID } == ["L1", "L2", "L3"])

        meeting.state = .transcribing
        await store.insertMeeting(meeting)
        try await enhancer.finish(meeting.id)
        #expect(scheduler.calls.count == 2)
        let after = try await enhancer.enhancements(meeting.id)
        #expect(after.map { $0.0.lineID } == ["L1", "L2", "L3", "L4"] && after.last?.0.addition.isEmpty == true)
    }

    /// Summarize now during the call calls `finish`: while the meeting records, only lines whose window is final go
    /// out, and no empty addition or topic is settled from the first part of the call.
    @Test func finishWhileTheMeetingRecordsSettlesNothing() async throws {
        var meeting = MeetingRecord(title: "Budget sync", startedAt: MeetingSamples.start, recordedMs: 300_000,
                                    state: .recording, source: .menu)
        let store = try await seed(meeting, [
            ("1:00", "Ana", "We agreed the budget for the fair is final."),
            ("3:00", "Ben", "The stalls go along the river path."),
            ("4:30", "You", "The raffle needs a few more prizes."),
        ])
        for track in Track.allCases { try await store.insertChunk(chunk(meeting.id, track, 0, 290, .done)) }
        // L1's window holds no line; L2's runs past what is transcribed.
        try await store.saveNotes(typed(meeting.id, [("Parking", 20_000), ("Raffle prizes", 280_000)]))
        let scheduler = ScriptedScheduler { call, _ in answerEveryItem(call) }
        let enhancer = NoteEnhancer(store: store, scheduler: scheduler, clock: ManualMeetingClock())

        try await enhancer.finish(meeting.id)
        try await enhancer.finish(meeting.id)
        #expect(scheduler.calls.isEmpty)
        #expect(await store.artifacts(meetingID: meeting.id, kind: .enhancement).isEmpty)

        // After stop, the last half minute is transcribed too: L2 reads it, L1 gets an empty addition, and the
        // agreed budget comes back as a topic the notes do not mention.
        try await store.insertChunk(chunk(meeting.id, .me, 290, 320, .done))
        let late = chunk(meeting.id, .them, 290, 320, .done)
        try await store.insertChunk(late)
        _ = try await store.completeChunk(late, segments: [
            TranscriptSegment(meetingID: meeting.id, chunkID: late.id, track: .them, startMs: 300_000, endMs: 308_000,
                              text: "Cleo can donate two raffle prizes from the bakery.", speaker: "Cleo"),
        ])
        meeting.state = .transcribing
        meeting.recordedMs = 320_000
        await store.insertMeeting(meeting)
        try await enhancer.finish(meeting.id)
        #expect(scheduler.calls.map(itemIDs) == [["L2", "U1"]])
        #expect(scheduler.calls.first?.request.user.contains("[5:00] Cleo: Cleo can donate two raffle prizes") == true)
        let saved = try await enhancer.enhancements(meeting.id)
        #expect(saved.map { $0.0.lineID } == ["L1", "L2", "U1"])
        #expect(saved.count == 3 && saved[0].0.addition.isEmpty && !saved[1].0.addition.isEmpty)
    }

    /// A line typed in the last seconds before stop is enhanced from what was recorded; when the meeting resumes
    /// and records past the line's window, the line is enhanced again. Lines whose window was complete stay.
    @Test func aLineTypedJustBeforeStopIsEnhancedAgainAfterAResume() async throws {
        var meeting = MeetingRecord(title: "Venue walk", startedAt: MeetingSamples.start, recordedMs: 300_000,
                                    state: .transcribing, source: .menu)
        let store = try await seed(meeting, [
            ("1:00", "Ana", "The agenda has the venue and the catering."),
            ("4:40", "Ben", "The venue has room for eighty people."),
        ])
        for track in Track.allCases { try await store.insertChunk(chunk(meeting.id, track, 0, 300, .done)) }
        try await store.saveNotes(typed(meeting.id, [("Agenda", 70_000), ("Venue size", 285_000)]))
        let scheduler = ScriptedScheduler { call, _ in answerEveryItem(call) }
        let enhancer = NoteEnhancer(store: store, scheduler: scheduler, clock: ManualMeetingClock())
        try await enhancer.finish(meeting.id)
        try await enhancer.finish(meeting.id)
        #expect(scheduler.calls.map(itemIDs) == [["L1", "L2"]])

        // Resumed after sleep: Ben goes on about the venue, then the meeting stops again.
        meeting.state = .recording
        await store.insertMeeting(meeting)
        let more = chunk(meeting.id, .them, 300, 340, .done)
        try await store.insertChunk(chunk(meeting.id, .me, 300, 340, .done))
        try await store.insertChunk(more)
        _ = try await store.completeChunk(more, segments: [
            TranscriptSegment(meetingID: meeting.id, chunkID: more.id, track: .them, startMs: 305_000, endMs: 312_000,
                              text: "It also has a stage for the band.", speaker: "Ben"),
        ])
        meeting.state = .transcribing
        meeting.recordedMs = 340_000
        await store.insertMeeting(meeting)
        try await enhancer.finish(meeting.id)
        try await enhancer.finish(meeting.id)
        #expect(scheduler.calls.map(itemIDs) == [["L1", "L2"], ["L2"]])
        #expect(scheduler.calls.last?.request.user.contains("[5:05] Ben: It also has a stage for the band.") == true)
        let artifacts = await store.artifacts(meetingID: meeting.id, kind: .enhancement)
        #expect(artifacts.compactMap(\.lineID).sorted() == ["L1", "L2"])
        #expect(artifacts.allSatisfy { $0.json?.contains(#""read":"#) == true })
    }

    /// A chunk that runs past the end of a line's window makes that track final there, as a chunk starting after it
    /// does (the summary's parts count the same way).
    @Test func aChunkRunningPastTheWindowMakesItFinal() async throws {
        let meeting = MeetingRecord(title: "Book swap", startedAt: MeetingSamples.start, recordedMs: 300_000,
                                    state: .recording, source: .menu)
        let store = try await seed(meeting, [
            ("0:40", "Ana", "Fiction goes on the left table and comics on the right."),
            ("1:00", "Ben", "The poster says the swap starts at ten."),
        ])
        for track in Track.allCases { try await store.insertChunk(chunk(meeting.id, track, 0, 120, .done)) }
        try await store.saveNotes(typed(meeting.id, [("Tables", 50_000), ("Poster", 55_000), ("Start time", 60_000),
                                                     ("Comics", 65_000)]))
        let scheduler = ScriptedScheduler { call, _ in answerEveryItem(call) }
        let enhancer = NoteEnhancer(store: store, scheduler: scheduler, clock: ManualMeetingClock())
        await enhancer.enhanceReady(meeting.id)
        #expect(scheduler.calls.map(itemIDs) == [["L1", "L2", "L3", "L4"]])
    }

    /// When time alone makes the next lines ready during the meeting: their age, a silent track's audio passing the
    /// longest a chunk stays open, a take that holds the mic back, or the oldest ready line's 10 minutes. A pass at
    /// that time sends them.
    @Test func nextWakeSaysWhenTimeAloneMakesLinesReady() async throws {
        let clock = ManualMeetingClock()
        let start = clock.now()
        let four: [(String, Int?)] = [("Rivers round", 60_000), ("Lakes", 70_000), ("Scores", 80_000), ("Prizes", 90_000)]
        /// A meeting recorded to `recorded` seconds, both tracks chunked to 2:10 unless given, with `notes`.
        func meeting(_ notes: [(String, Int?)], recorded: Int = 130, me: [(Int, Int, ChunkStatus)] = [(0, 130, .done)],
                     them: [(Int, Int, ChunkStatus)] = [(0, 130, .done)], takeFrom: Int? = nil,
                     state: MeetingState = .recording) async throws -> (NoteEnhancer, InMemoryMeetingStore, MeetingID) {
            let record = MeetingRecord(title: "Quiz night", startedAt: MeetingSamples.start, recordedMs: recorded * 1_000,
                                       state: state, source: .menu)
            let store = try await seed(record, [("0:30", "Ana", "Round three is about rivers and lakes.")])
            for (from, to, status) in me { try await store.insertChunk(chunk(record.id, .me, from, to, status)) }
            for (from, to, status) in them { try await store.insertChunk(chunk(record.id, .them, from, to, status)) }
            if let takeFrom {
                try await store.addMark(MeetingMark(meetingID: record.id, kind: .dictated, track: .me,
                                                    startMs: takeFrom * 1_000))
            }
            if !notes.isEmpty { try await store.saveNotes(typed(record.id, notes)) }
            let enhancer = NoteEnhancer(store: store, scheduler: ScriptedScheduler { call, _ in answerEveryItem(call) },
                                        clock: clock)
            return (enhancer, store, record.id)
        }
        func wake(_ made: (NoteEnhancer, InMemoryMeetingStore, MeetingID)) async -> Date? { await made.0.nextWake(made.2) }

        var made = try await meeting([])
        #expect(await wake(made) == nil)
        // One line, ready at 3:00, goes alone once it has waited 10 minutes: at 11:00.
        made = try await meeting([("Rivers round", 60_000)])
        #expect(await wake(made) == start.addingTimeInterval(660 - 130))
        // Four lines: the fourth is ready at 3:30.
        made = try await meeting(four)
        #expect(await wake(made) == start.addingTimeInterval(210 - 130))
        // A window holding a chunk being sent waits for the transcript, not for time.
        made = try await meeting(four, them: [(0, 60, .done), (60, 130, .sending)])
        #expect(await wake(made) == nil)
        // With Them silent after 0:50, wait for the longest possible open chunk plus the 5 s safety margin.
        made = try await meeting(four, them: [(0, 50, .done)])
        let finalDelay = Double(MeetingChunkerConfig().longestOpenMs) / 1_000 + 5
        #expect(await wake(made) == start.addingTimeInterval(120 + finalDelay - 130))
        // A dictation take with no end since 0:40 holds the mic until the recorder has closed it.
        made = try await meeting(four, me: [(0, 40, .done)], takeFrom: 40)
        #expect(await wake(made) == start.addingTimeInterval(40 + 21 * 60 + 5 - 130))
        // Never sooner than 5 s.
        made = try await meeting(four, recorded: 208)
        #expect(await wake(made) == start.addingTimeInterval(5))
        // Paused or stopped: no time runs for the pass during the meeting.
        made = try await meeting(four, state: .paused)
        #expect(await wake(made) == nil)
        made = try await meeting(four, state: .transcribing)
        #expect(await wake(made) == nil)

        // The pass at the wake sends the four lines; a second earlier it sends nothing.
        let (enhancer, store, id) = try await meeting(four, recorded: 209)
        let scheduler = ScriptedScheduler { call, _ in answerEveryItem(call) }
        let live = NoteEnhancer(store: store, scheduler: scheduler, clock: clock)
        await live.enhanceReady(id)
        #expect(scheduler.calls.isEmpty)
        var record = try #require(await store.meeting(id))
        record.recordedMs = 210_000
        await store.insertMeeting(record)
        await live.enhanceReady(id)
        #expect(scheduler.calls.map(itemIDs) == [["L1", "L2", "L3", "L4"]])
        #expect(await enhancer.nextWake(id) == nil)
    }

    @Test func finishWaitsForAudioStillBeingTranscribed() async throws {
        let (store, meetingID) = try await pricing()
        try await store.saveNotes(typed(meetingID, [("Pricing tiers", 600_000), ("Hiring plan", 370_000),
                                                    ("Comparison table for the tiers", nil)]))
        var open = chunk(meetingID, .me, 500, 700, .sending)
        try await store.insertChunk(open)
        let scheduler = ScriptedScheduler { call, _ in answerEveryItem(call) }
        let enhancer = NoteEnhancer(store: store, scheduler: scheduler, clock: ManualMeetingClock())
        // L1's window holds audio still being sent; L3 searches the whole meeting: both wait.
        try await enhancer.finish(meetingID)
        #expect(scheduler.calls.map(itemIDs) == [["L2"]])

        open.status = .done
        await store.updateChunk(open)
        try await enhancer.finish(meetingID)
        #expect(scheduler.calls.count == 2 && itemIDs(scheduler.calls[1]).sorted() == ["L1", "L3"])
        #expect(try await enhancer.enhancements(meetingID).map { $0.0.lineID } == ["L1", "L2", "L3"])
    }

    @Test func aMalformedAnswerIsTriedOnceMoreLater() async throws {
        let (store, meetingID) = try await pricing()
        try await store.saveNotes(typed(meetingID, [("Pricing tiers", 600_000)]))
        let scheduler = ScriptedScheduler(text: "Sorry, here are your notes: none.")
        let enhancer = NoteEnhancer(store: store, scheduler: scheduler, clock: ManualMeetingClock())
        try await enhancer.finish(meetingID)
        #expect(try await enhancer.enhancements(meetingID).isEmpty && scheduler.calls.count == 1)
        try await enhancer.finish(meetingID)
        try await enhancer.finish(meetingID)
        #expect(scheduler.calls.count == 2)
        let artifacts = await store.artifacts(meetingID: meetingID, kind: .enhancement)
        #expect(artifacts.isEmpty)
    }

    @Test func aMeetingDeletedDuringACallEndsItsPassQuietly() async throws {
        let (store, meetingID) = try await pricing()
        try await store.saveNotes(typed(meetingID, [("Pricing tiers", 600_000), ("Hiring plan", 400_000)]))
        let scheduler = ScriptedScheduler { call, _ in
            if call.meetingID == meetingID { await store.deleteMeeting(meetingID) }
            return answerEveryItem(call)
        }
        let enhancer = NoteEnhancer(store: store, scheduler: scheduler, clock: ManualMeetingClock())
        try await enhancer.finish(meetingID)
        #expect(scheduler.calls.count == 1)
        #expect(await store.artifactRows.isEmpty)
        #expect(try await enhancer.enhancements(meetingID).isEmpty)
        // Nothing more is sent for it.
        try await enhancer.finish(meetingID)
        await enhancer.enhanceReady(meetingID)
        #expect(scheduler.calls.count == 1)

        // Another meeting on the same enhancer is not held up.
        let other = MeetingRecord(title: "Hiring plan", startedAt: MeetingSamples.start, recordedMs: 600_000, state: .ready,
                                  source: .menu)
        await store.insertMeeting(other)
        let job = chunk(other.id, .them, 0, 1, .done)
        _ = try await store.completeChunk(job, segments: [
            TranscriptSegment(meetingID: other.id, chunkID: job.id, track: .them, startMs: 60_000, endMs: 68_000,
                              text: "Ana will post the hiring plan on Monday.", speaker: "Ana"),
        ])
        try await store.saveNotes(typed(other.id, [("Hiring plan", 90_000)]))
        try await enhancer.finish(other.id)
        #expect(scheduler.calls.count == 2)
        #expect(try await enhancer.enhancements(other.id).contains { $0.0.lineID == "L1" && !$0.0.addition.isEmpty })
    }

    @Test func thePromptLoads() throws {
        let prompt = try MeetingPrompts.load(MeetingPrompts.enhanceNotes)
        #expect(prompt.text.contains("JSON") && prompt.text.contains(#""uncovered""#))
        #expect(!prompt.text.contains("\u{2014}") && !prompt.text.contains("\u{2013}"))
        // About 450 tokens, as the batch budget assumes.
        #expect(PromptBuilder.estimateTokens(prompt.text) <= 480)
    }
}

// MARK: - Fixtures

/// Answers every call from a script and keeps the calls.
private final class ScriptedScheduler: LLMScheduling {
    typealias Reply = @Sendable (LLMCall, Int) async throws -> ChatResponse

    private let reply: Reply
    private let log = Mutex<[LLMCall]>([])

    init(_ reply: @escaping Reply) { self.reply = reply }

    /// Always answers `text`.
    convenience init(text: String) {
        self.init { call, _ in respond(text, to: call) }
    }

    var calls: [LLMCall] { log.withLock { $0 } }

    func perform(_ call: LLMCall) async throws -> ChatResponse {
        let number = log.withLock { log in
            log.append(call)
            return log.count - 1
        }
        return try await reply(call, number)
    }
}

private func respond(_ text: String, to call: LLMCall) -> ChatResponse {
    ChatResponse(text: text, finishReason: "stop",
                 usage: TokenUsage(promptTokens: call.estimatedInputTokens, completionTokens: 120), latency: 0.2,
                 model: call.request.model, rateLimit: nil)
}

/// The item IDs of a call, in the order of its items block.
private func itemIDs(_ call: LLMCall) -> [String] {
    let user = call.request.user
    guard let start = user.range(of: "<items>\n"), let end = user.range(of: "\n</items>") else { return [] }
    return user[start.upperBound..<end.lowerBound].split(separator: "\n").compactMap { row in
        row.split(separator: " ").first.map(String.init)
    }
}

/// An addition for every item of the call, citing the first line of the item's excerpts.
private func answerEveryItem(_ call: LLMCall) -> ChatResponse {
    let rows = call.request.user.components(separatedBy: "\n")
    let entries = itemIDs(call).map { id -> String in
        let header = rows.firstIndex { row in
            row.hasPrefix("For ") && row.dropFirst(4).dropLast().components(separatedBy: ", ").contains(id)
        }
        let first = header.flatMap { rows.indices.contains($0 + 1) ? rows[$0 + 1] : nil } ?? ""
        let stamp = first.hasPrefix("[") ? String(first.dropFirst().prefix { $0 != "]" }) : "0:00"
        return #"{"id": "\#(id)", "addition": "Ana said the numbers held steady through this stretch.", "cites": ["\#(stamp)"]}"#
    }
    return respond(#"{"items": [\#(entries.joined(separator: ", "))]}"#, to: call)
}

/// Notes typed one line at a time, each at its own meeting time (nil: after stop).
private func typed(_ meetingID: MeetingID, _ lines: [(String, Int?)]) -> MeetingNotes {
    var notes: MeetingNotes?
    for count in 1...lines.count {
        notes = NoteLineStamps.update(notes, body: lines.prefix(count).map { $0.0 }.joined(separator: "\n"),
                                      meetingID: meetingID, nowMs: lines[count - 1].1, at: MeetingSamples.start)
    }
    return notes ?? NoteLineStamps.update(nil, body: "", meetingID: meetingID, nowMs: nil, at: MeetingSamples.start)
}

private func chunk(_ meetingID: MeetingID, _ track: Track, _ fromSeconds: Int, _ toSeconds: Int,
                   _ status: ChunkStatus) -> ChunkJob {
    let (start, end) = (fromSeconds * MeetingTimeline.sampleRate, toSeconds * MeetingTimeline.sampleRate)
    return ChunkJob(meetingID: meetingID, track: track, startSample: start, endSample: end,
                    trimMap: .whole(start: start, count: end - start), voicedMs: 1_000, status: status)
}

/// "You" lines on the Me track; anyone else on Them, renamed. Each line lasts 8 s.
private func seed(_ meeting: MeetingRecord, _ lines: [(String, String, String)]) async throws -> InMemoryMeetingStore {
    let store = InMemoryMeetingStore(meetings: [meeting])
    let job = chunk(meeting.id, .them, 0, 1, .done)
    let segments = lines.map { stamp, who, text in
        let start = MeetingTimeline.ms(fromStamp: stamp) ?? 0
        return TranscriptSegment(meetingID: meeting.id, chunkID: job.id, track: who == "You" ? .me : .them,
                                 startMs: start, endMs: start + 8_000, text: text, speaker: who == "You" ? nil : who)
    }
    _ = try await store.completeChunk(job, segments: segments)
    return store
}

/// A stopped meeting about pricing tiers, with a hiring plan on either side.
private func pricing() async throws -> (InMemoryMeetingStore, MeetingID) {
    let meeting = MeetingRecord(title: "Pricing review", startedAt: MeetingSamples.start, recordedMs: 1_200_000,
                                state: .ready, source: .menu)
    let store = try await seed(meeting, [
        ("6:00", "Ben", "We reviewed the hiring plan for the spring."),
        ("7:10", "Ana", "The pricing page needs three tiers."),
        ("9:50", "Ben", "Basic tier at four dollars, pro at nine."),
        ("10:20", "You", "Noted, thanks."),
        ("11:00", "Ana", "Next up is the hiring plan."),
        ("18:00", "Ana", "Pricing tiers launch together with the beta."),
        ("18:20", "Ben", "And the tiers get a comparison table."),
        ("19:30", "You", "Thanks all, see you Thursday."),
    ])
    return (store, meeting.id)
}
