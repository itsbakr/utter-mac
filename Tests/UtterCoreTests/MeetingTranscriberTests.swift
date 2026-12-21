import Foundation
import Synchronization
import Testing
@testable import UtterCore

@Suite struct MeetingTranscriberTests {
    /// 08:00 UTC, so a spent day waits 16 hours.
    private static let start = Date(timeIntervalSince1970: 1_796_025_600)
    private let meetingID = MeetingID()

    private func makeRig(_ whisper: StubTranscriber, clock: ManualMeetingClock,
                         options: MeetingTranscriberOptions = .init(), quota: QuotaTracker = QuotaTracker(),
                         local: (any LocalTranscriber)? = nil) -> Rig {
        let store = InMemoryMeetingStore(meetings: [MeetingSamples.meeting("Roadmap review", id: meetingID)])
        return Rig(meetingID: meetingID, files: MeetingSamples.temporaryFiles(), store: store, quota: quota, clock: clock,
                   whisper: whisper, options: options, local: local)
    }

    // MARK: - One chunk

    @Test func sendsTheTrimmedChunkAndMapsItsLinesBack() async throws {
        let clock = ManualMeetingClock(start: Self.start)
        let whisper = StubTranscriber { request, _ in
            answer(request, [(0.5, 2.5, "We should start with the roadmap."), (3.5, 5.8, "Ana has the numbers for Kestrel.")])
        }
        let options = MeetingTranscriberOptions(glossary: "Kestrel, Quillmark.",
                                                context: [meetingID: "Meeting: Roadmap review. With Ana and Ben."])
        let rig = makeRig(whisper, clock: clock, options: options)
        defer { rig.cleanUp() }
        let pcm = audio([(false, 1), (true, 3), (false, 6), (true, 3), (false, 7)])
        try write(pcm, rig, .them)
        let job = chunk(rig.meetingID, .them, from: 0, to: 20, pieces: [(1, 3), (10, 3)])
        try await rig.transcriber.enqueue([job])
        try await running(rig) {
            try await eventually("caught up") { await rig.events().contains(.caughtUp(rig.meetingID)) }
        }

        #expect(whisper.requests.count == 1)
        let request = try #require(whisper.requests.first)
        #expect(request.model == .v3 && request.responseFormat == .verboseJSON && request.audio.format == .flac)
        #expect(abs(request.audio.duration - 6.3) < 0.000_1)
        #expect(abs(request.timeout - (10 + 0.25 * 6.3)) < 0.000_1)
        #expect(request.prompt == "Kestrel, Quillmark. Meeting: Roadmap review. With Ana and Ben.")
        // The upload is the two islands with 300 ms of silence between them, the audio itself untouched.
        let upload = try decode(request.audio)
        #expect(upload.count == 100_800)
        #expect(Array(upload[0..<48_000]) == Array(pcm[16_000..<64_000]))
        #expect(upload[48_000..<52_800].allSatisfy { $0 == 0 })
        #expect(Array(upload[52_800...]) == Array(pcm[160_000..<208_000]))

        // Whisper's times come back across the removed 6 s.
        let lines = await rig.store.segments(meetingID: rig.meetingID, includeHidden: true)
        #expect(lines.map(\.startMs) == [1_500, 10_200] && lines.map(\.endMs) == [3_500, 12_500])
        #expect(lines.map(\.text) == ["We should start with the roadmap.", "Ana has the numbers for Kestrel."])
        #expect(lines.allSatisfy {
            $0.track == .them && $0.engine == .groq && $0.hidden == nil && $0.speaker == nil && $0.chunkID == job.id
        })
        #expect(await rig.events().contains(.saved(rig.meetingID, lines)))

        let row = try #require(await rig.chunk(job.id))
        #expect(row.status == .done && row.engine == .groq && row.model == .v3 && row.billedSeconds == 10)
        #expect(row.whisperPrompt == request.prompt && row.attempts == 0 && row.failure == nil)
        let usage = await rig.quota.whisperUsage(model: .v3, at: clock.now())
        #expect(usage.billedSecondsLastHour == 10 && usage.requestsLastHour == 1 && usage.requestsToday == 1)
        #expect(await rig.store.pendingSecondsByMeeting[rig.meetingID] == 0)
    }

    @Test func wordTimesSplitALineWhereTheTracksTurnsRanTogether() async throws {
        let clock = ManualMeetingClock(start: Self.start)
        // Two of Ana's turns with Ben's between them cut out: Whisper answers one segment over both, with word times.
        let whisper = StubTranscriber { request, _ in
            let text = " We should start with the roadmap. Ana has the numbers."
            let words = [("We", 0.2, 0.5), ("should", 0.5, 0.9), ("start", 0.9, 1.3), ("with", 1.3, 1.5),
                         ("the", 1.5, 1.7), ("roadmap.", 1.7, 2.4), ("Ana", 3.4, 3.8), ("has", 3.8, 4.1),
                         ("the", 4.1, 4.3), ("numbers.", 4.3, 5.0)]
            return TranscriptionResponse(text: text, model: request.model, latency: 0.2, rateLimit: nil,
                                         segments: [WhisperSegment(start: 0, end: 6.3, text: text)],
                                         words: words.map { WhisperWord(text: $0.0, start: $0.1, end: $0.2) })
        }
        let rig = makeRig(whisper, clock: clock)
        defer { rig.cleanUp() }
        try write(audio([(false, 1), (true, 3), (false, 6), (true, 3), (false, 7)]), rig, .me)
        let job = chunk(rig.meetingID, .me, from: 0, to: 20, pieces: [(1, 3), (10, 3)])
        try await rig.transcriber.enqueue([job])
        try await running(rig) {
            try await eventually("caught up") { await rig.events().contains(.caughtUp(rig.meetingID)) }
        }
        let request = try #require(whisper.requests.first)
        #expect(request.responseFormat == .verboseJSON && request.wordTimestamps)
        let lines = await rig.store.segments(meetingID: rig.meetingID, includeHidden: true)
        #expect(lines.map(\.text) == ["We should start with the roadmap.", "Ana has the numbers."])
        // Each line starts at its first word, in its own island: 1.2 s and 10.1 s.
        #expect(lines.map(\.startMs) == [1_200, 10_100] && lines.map(\.endMs) == [3_400, 11_700])
        #expect(lines.allSatisfy { $0.track == .me && $0.chunkID == job.id && $0.hidden == nil })
    }

    @Test func thePromptCarriesTheTracksPreviousChunkAndItsSpeaker() async throws {
        let clock = ManualMeetingClock(start: Self.start)
        let whisper = StubTranscriber { request, call in
            answer(request, [(0.2, 4, call == 0 ? "Let us move the launch review to Thursday so everyone can join."
                                                : "Thursday works for the whole team.")])
        }
        let rig = makeRig(whisper, clock: clock)
        defer { rig.cleanUp() }
        try write(audio([(true, 25)]), rig, .me)
        // A line from before, renamed to Ana in the transcript.
        var earlier = chunk(rig.meetingID, .me, from: 0, to: 5)
        earlier.status = .done
        try await rig.store.insertChunk(earlier)
        _ = try await rig.store.completeChunk(earlier, segments: [
            TranscriptSegment(meetingID: rig.meetingID, chunkID: earlier.id, track: .me, startMs: 500, endMs: 2_000,
                              text: "Morning everyone.", speaker: "Ana"),
        ])
        try await rig.transcriber.enqueue([chunk(rig.meetingID, .me, from: 5, to: 15),
                                           chunk(rig.meetingID, .me, from: 15, to: 25)])
        try await running(rig) {
            try await eventually("caught up") { await rig.events().contains(.caughtUp(rig.meetingID)) }
        }
        #expect(whisper.requests.map(\.model) == [.turbo, .turbo])
        #expect(whisper.requests.map(\.prompt)
            == ["Morning everyone.", "Let us move the launch review to Thursday so everyone can join."])
        let lines = await rig.store.segments(meetingID: rig.meetingID, includeHidden: false)
        #expect(lines.map(\.startMs) == [500, 5_200, 15_200])
        #expect(lines.map(\.speaker) == ["Ana", "Ana", "Ana"])
    }

    @Test func droppedLinesAreKeptHidden() async throws {
        let context = "Meeting: Roadmap review. With Ana and Ben."
        let texts = ["Thanks for watching.", context, "The budget is fine."]
            + Array(repeating: "Let's take a look.", count: 5) + ["Ben will send the notes."]
        let clock = ManualMeetingClock(start: Self.start)
        let whisper = StubTranscriber { request, _ in
            answer(request, [(0, 1.5, texts[0]), (1.5, 4, texts[1]), (4, 6, texts[2]), (6, 7, texts[3]), (7, 8, texts[4]),
                             (8, 9, texts[5]), (9, 10, texts[6]), (10, 11, texts[7]), (11, 13, texts[8])])
        }
        let rig = makeRig(whisper, clock: clock, options: MeetingTranscriberOptions(context: [meetingID: context]))
        defer { rig.cleanUp() }
        try write(audio([(true, 15)]), rig, .them)
        try await rig.transcriber.enqueue([chunk(rig.meetingID, .them, from: 0, to: 15)])
        try await running(rig) {
            try await eventually("caught up") { await rig.events().contains(.caughtUp(rig.meetingID)) }
        }
        // A credit, the meeting context read back and a line looping five times: kept, hidden, with their text.
        let all = await rig.store.segments(meetingID: rig.meetingID, includeHidden: true)
        #expect(all.map(\.text) == texts)
        #expect(all.map(\.hidden) == [.hallucination, .hallucination, nil, nil, .hallucination, .hallucination,
                                      .hallucination, .hallucination, nil])
        let visible = await rig.store.segments(meetingID: rig.meetingID, includeHidden: false)
        #expect(visible.map(\.text) == ["The budget is fine.", "Let's take a look.", "Ben will send the notes."])
    }

    @Test func onlyTheFirstLineIsCheckedForARepeatOfThePreviousChunk() async throws {
        let clock = ManualMeetingClock(start: Self.start)
        let whisper = StubTranscriber { request, _ in
            answer(request, [(0.2, 2, "Ship on Friday. Sounds good."), (2.5, 6, "We ship on Friday, once Ben signs off.")])
        }
        let rig = makeRig(whisper, clock: clock)
        defer { rig.cleanUp() }
        try write(audio([(true, 15)]), rig, .them)
        var earlier = chunk(rig.meetingID, .them, from: 0, to: 5)
        earlier.status = .done
        try await rig.store.insertChunk(earlier)
        _ = try await rig.store.completeChunk(earlier, segments: [
            TranscriptSegment(meetingID: rig.meetingID, chunkID: earlier.id, track: .them, startMs: 500, endMs: 3_000,
                              text: "The plan is that we ship on Friday."),
        ])
        try await rig.transcriber.enqueue([chunk(rig.meetingID, .them, from: 5, to: 15)])
        try await running(rig) {
            try await eventually("caught up") { await rig.events().contains(.caughtUp(rig.meetingID)) }
        }
        #expect(whisper.requests.map(\.prompt) == ["The plan is that we ship on Friday."])
        // Whisper reads the end of its prompt back at the start of the answer: those words go. Ana says the same
        // words later in the chunk, and her line keeps them.
        let lines = await rig.store.segments(meetingID: rig.meetingID, includeHidden: true)
        #expect(lines.map(\.text) == ["The plan is that we ship on Friday.", "Sounds good.",
                                      "We ship on Friday, once Ben signs off."])
        #expect(lines.allSatisfy { $0.hidden == nil })
    }

    @Test func dictatedSpansNeverReachTheUpload() async throws {
        let clock = ManualMeetingClock(start: Self.start)
        let whisper = StubTranscriber { request, _ in answer(request, [(0.2, 3.8, "Here is the plan for the launch.")]) }
        let rig = makeRig(whisper, clock: clock)
        defer { rig.cleanUp() }
        let pcm = audio([(true, 14)])
        try write(pcm, rig, .me)
        try await rig.store.addMark(MeetingMark(meetingID: rig.meetingID, kind: .dictated, track: .me, startMs: 4_000,
                                                endMs: 7_000))
        // Still dictating when the chunk closed.
        try await rig.store.addMark(MeetingMark(meetingID: rig.meetingID, kind: .dictated, track: .me, startMs: 10_000))
        // Another track's span leaves You alone.
        try await rig.store.addMark(MeetingMark(meetingID: rig.meetingID, kind: .dictated, track: .them, startMs: 0,
                                                endMs: 3_000))
        let spoken = chunk(rig.meetingID, .me, from: 0, to: 10)
        let dictated = chunk(rig.meetingID, .me, from: 10, to: 14)
        try await rig.transcriber.enqueue([spoken, dictated])
        try await running(rig) {
            try await eventually("caught up") { await rig.events().contains(.caughtUp(rig.meetingID)) }
        }
        #expect(whisper.requests.count == 1)
        let upload = try decode(try #require(whisper.requests.first).audio)
        #expect(upload.count == 160_000)
        #expect(Array(upload[0..<64_000]) == Array(pcm[0..<64_000]))
        #expect(upload[64_000..<112_000].allSatisfy { $0 == 0 })
        #expect(Array(upload[112_000...]) == Array(pcm[112_000..<160_000]))
        // Nothing left to send: no request, and the chunk is skipped.
        #expect(await rig.chunk(spoken.id)?.status == .done)
        #expect(await rig.chunk(dictated.id)?.status == .skipped)
    }

    @Test func aCrashInsideATakeNeverUploadsTheDictatedAudio() async throws {
        let clock = ManualMeetingClock(start: Self.start)
        let whisper = StubTranscriber { request, call in
            answer(request, [(0.2, 3.5, call == 0 ? "Here is the plan for the launch." : "Ben takes the onboarding copy.")])
        }
        let rig = makeRig(whisper, clock: clock)
        defer { rig.cleanUp() }
        // Six seconds of the meeting, then a take (twice as loud, to tell it apart) that the crash cut off at 12 s.
        let spoken = audio([(true, 6)])
        let take = audio([(true, 6)]).map { $0 * 2 }
        try write(spoken + take, rig, .me)
        // The take's mark went out open when the take started, and the crash came before it closed.
        try await rig.store.addMark(MeetingMark(meetingID: rig.meetingID, kind: .dictated, track: .me, startMs: 6_000))
        // A chunk queued before the crash runs into the take.
        let queued = chunk(rig.meetingID, .me, from: 0, to: 9)
        try await rig.transcriber.enqueue([queued])
        let reader = MeetingPCMReader(files: rig.files)
        let crashedLength = reader.sampleCount(rig.meetingID, .me)
        let resumed = audio([(true, 6)])
        try await running(rig) {
            try await eventually("the queued chunk") { await rig.chunk(queued.id)?.status == .done }

            // Planned from the file, the rest of the take would go out, but the open mark silences it to the end.
            let openMarks = await rig.store.marks(meetingID: rig.meetingID)
            #expect(try !MeetingChunker.plan(meetingID: rig.meetingID, track: .me, reader: reader,
                                             fromSample: queued.endSample).isEmpty)
            #expect(try MeetingChunker.plan(meetingID: rig.meetingID, track: .me, reader: reader,
                                            fromSample: queued.endSample,
                                            silenced: openMarks.map { $0.sampleRange(openEnd: crashedLength) }).isEmpty)

            // Recovery closes the open mark at the end of the track file, in place, then plans the rest of the file.
            try await rig.store.addMark(MeetingMark(meetingID: rig.meetingID, kind: .dictated, track: .me,
                                                    startMs: 6_000, endMs: (crashedLength + 15) / 16))
            let marks = await rig.store.marks(meetingID: rig.meetingID)
            #expect(marks == [MeetingMark(meetingID: rig.meetingID, kind: .dictated, track: .me, startMs: 6_000,
                                          endMs: 12_000)])
            let planned = try MeetingChunker.plan(meetingID: rig.meetingID, track: .me, reader: reader,
                                                  fromSample: queued.endSample,
                                                  silenced: marks.map { $0.sampleRange(openEnd: crashedLength) })
            // The rest of the file is the take: nothing to send.
            #expect(planned.isEmpty)

            // The meeting goes on after recovery: what is recorded next is uploaded whole, as the mark is closed.
            try write(spoken + take + resumed, rig, .me)
            let next = chunk(rig.meetingID, .me, from: 12, to: 18)
            try await rig.transcriber.enqueue([next])
            try await eventually("the next chunk") { await rig.chunk(next.id)?.status == .done }
        }
        #expect(whisper.requests.count == 2)
        let first = try decode(whisper.requests[0].audio)
        #expect(first.count == 144_000 && Array(first[..<96_000]) == spoken)
        #expect(first[96_000...].allSatisfy { $0 == 0 })
        #expect(try decode(whisper.requests[1].audio) == resumed)
        // No sample of the take went out.
        for request in whisper.requests { #expect(try decode(request.audio).allSatisfy { abs(Int($0)) <= 8_000 }) }
    }

    // MARK: - The queue

    @Test func oneRequestPerTrackAndEachTrackInOrder() async throws {
        let clock = ManualMeetingClock(start: Self.start)
        let whisper = StubTranscriber { request, _ in
            try await clock.sleep(until: clock.now().addingTimeInterval(5))
            let tenths = Int((request.audio.duration * 10).rounded())
            return answer(request, [(0.2, 2.8, request.model == .v3 ? "Next we review the budget for week \(tenths)."
                                                                    : "Sounds good, I can take item \(tenths).")])
        }
        let rig = makeRig(whisper, clock: clock)
        defer { rig.cleanUp() }
        try write(audio([(true, 15)]), rig, .them)
        try write(audio([(true, 7)]), rig, .me)
        try await rig.transcriber.enqueue([
            chunk(rig.meetingID, .them, from: 0, to: 4), chunk(rig.meetingID, .them, from: 4, to: 9),
            chunk(rig.meetingID, .them, from: 9, to: 15),
            chunk(rig.meetingID, .me, from: 0, to: 3), chunk(rig.meetingID, .me, from: 3, to: 6.5),
        ])
        try await running(rig) {
            try await eventually("one request per track") { clock.sleeperCount == 2 }
            #expect(uploads(whisper.requests, .v3) == [4] && uploads(whisper.requests, .turbo) == [3])
            try await eventually("the pending seconds") {
                await rig.store.pendingSecondsByMeeting[rig.meetingID] == 21.5
            }
            // Them's three requests take about 1.16 s, 1.2 s and 1.24 s.
            let backlog = try await rig.transcriber.backlog(meetingID: rig.meetingID)
            #expect(backlog.chunks == 5 && backlog.uploadSeconds == 21.5)
            #expect(abs((backlog.estimatedFinish ?? .distantPast).timeIntervalSince(Self.start) - 3.6) < 0.001)
            try await Task.sleep(for: .milliseconds(100))
            #expect(whisper.requests.count == 2)

            clock.advance(by: 5)
            try await eventually("the next two") { whisper.requests.count == 4 && clock.sleeperCount == 2 }
            #expect(uploads(whisper.requests, .v3) == [4, 5] && uploads(whisper.requests, .turbo) == [3, 3.5])
            clock.advance(by: 5)
            try await eventually("the last one") { whisper.requests.count == 5 && clock.sleeperCount == 1 }
            #expect(uploads(whisper.requests, .v3) == [4, 5, 6])
            clock.advance(by: 5)
            try await eventually("caught up") { await rig.events().contains(.caughtUp(rig.meetingID)) }
        }
        let them = await rig.store.segments(meetingID: rig.meetingID, includeHidden: false).filter { $0.track == .them }
        #expect(them.map(\.text) == ["Next we review the budget for week 40.", "Next we review the budget for week 50.",
                                     "Next we review the budget for week 60."])
        #expect(await rig.store.pendingSecondsByMeeting[rig.meetingID] == 0)
    }

    @Test func theRecordingMeetingGoesFirst() async throws {
        let clock = ManualMeetingClock(start: Self.start)
        let whisper = StubTranscriber { request, _ in
            try await clock.sleep(until: clock.now().addingTimeInterval(5))
            return answer(request, [(0.2, 2.5, "We covered item \(Int((request.audio.duration * 10).rounded())).")])
        }
        let rig = makeRig(whisper, clock: clock)
        defer { rig.cleanUp() }
        // A backlog from an earlier meeting, still in the store.
        let older = MeetingSamples.meeting("Planning", minutesAgo: 90)
        await rig.store.insertMeeting(older)
        try write(audio([(true, 9)]), rig, .them, meetingID: older.id)
        try await rig.store.insertChunk(chunk(older.id, .them, from: 0, to: 4))
        try await rig.store.insertChunk(chunk(older.id, .them, from: 4, to: 8.5))
        try write(audio([(true, 5)]), rig, .them)
        try await rig.transcriber.enqueue([chunk(rig.meetingID, .them, from: 0, to: 5)])
        try await running(rig) {
            for count in 1...3 {
                try await eventually("request \(count)") { whisper.requests.count == count && clock.sleeperCount == 1 }
                clock.advance(by: 5)
            }
            try await eventually("both meetings caught up") {
                let events = await rig.events()
                return events.contains(.caughtUp(rig.meetingID)) && events.contains(.caughtUp(older.id))
            }
        }
        #expect(uploads(whisper.requests, .v3) == [5, 4, 4.5])
    }

    @Test func aNewTranscriberResumesTheBacklog() async throws {
        let clock = ManualMeetingClock(start: Self.start)
        let slow = StubTranscriber { request, _ in
            try await clock.sleep(until: clock.now().addingTimeInterval(60))
            return answer(request, [(0.2, 2, "This answer never arrives.")])
        }
        let rig = makeRig(slow, clock: clock)
        defer { rig.cleanUp() }
        try write(audio([(true, 9)]), rig, .them)
        let first = chunk(rig.meetingID, .them, from: 0, to: 4)
        let second = chunk(rig.meetingID, .them, from: 4, to: 9)
        try await rig.transcriber.enqueue([first, second])
        try await running(rig) {
            try await eventually("the first request") { clock.sleeperCount == 1 }
            #expect(await rig.chunk(first.id)?.status == .sending)
        }
        // Stopping cancels the request in flight: its chunk is pending again, with no attempt counted.
        var stopped = try #require(await rig.chunk(first.id))
        #expect(stopped.status == .pending && stopped.attempts == 0)
        // A crash would have left it sending.
        stopped.status = .sending
        await rig.store.updateChunk(stopped)

        let whisper = StubTranscriber { request, _ in answer(request, [(0.2, 2.5, "Picking up where we left off.")]) }
        let next = Rig(meetingID: rig.meetingID, files: rig.files, store: rig.store, quota: rig.quota, clock: clock,
                       whisper: whisper, options: .init(), local: nil)
        try await running(next) {
            try await eventually("caught up") { await next.events().contains(.caughtUp(next.meetingID)) }
        }
        #expect(uploads(whisper.requests, .v3) == [4, 5])
        #expect(await rig.store.chunkRows.map(\.status) == [.done, .done])
    }

    @Test func heldMeetingsWaitUntilReleased() async throws {
        let clock = ManualMeetingClock(start: Self.start)
        let whisper = StubTranscriber { request, _ in answer(request, [(0.2, 2.5, "Sent after the meeting.")]) }
        let rig = makeRig(whisper, clock: clock, options: MeetingTranscriberOptions(held: [meetingID]))
        defer { rig.cleanUp() }
        try write(audio([(true, 5)]), rig, .them)
        let job = chunk(rig.meetingID, .them, from: 0, to: 5)
        try await rig.transcriber.enqueue([job])
        try await running(rig) {
            try await eventually("the pending seconds") { await rig.store.pendingSecondsByMeeting[rig.meetingID] == 5 }
            try await Task.sleep(for: .milliseconds(100))
            #expect(whisper.requests.isEmpty)
            #expect(try await rig.transcriber.backlog(meetingID: rig.meetingID) == MeetingBacklog(chunks: 1, uploadSeconds: 5))
            await rig.transcriber.update(options: MeetingTranscriberOptions())
            try await eventually("the released chunk") { await rig.chunk(job.id)?.status == .done }
        }
        #expect(whisper.requests.count == 1)
    }

    // MARK: - Waits and failures

    @Test func offlinePausesWithoutCountingAnAttempt() async throws {
        let clock = ManualMeetingClock(start: Self.start)
        let offline = Shared(true)
        let whisper = StubTranscriber { request, _ in
            if offline.value { throw GroqError.offline }
            return answer(request, [(0.2, 2.5, "We are back online now.")])
        }
        let rig = makeRig(whisper, clock: clock)
        defer { rig.cleanUp() }
        try write(audio([(true, 12)]), rig, .them)
        let first = chunk(rig.meetingID, .them, from: 0, to: 4)
        let second = chunk(rig.meetingID, .them, from: 4, to: 8)
        let third = chunk(rig.meetingID, .them, from: 8, to: 12)
        try await rig.transcriber.enqueue([first, second])
        try await running(rig) {
            try await eventually("the offline wait") {
                await rig.events().contains(.waiting(reason: .offline, until: nil)) && clock.sleeperCount == 1
            }
            #expect(whisper.requests.count == 1)
            let waiting = try #require(await rig.chunk(first.id))
            #expect(waiting.status == .pending && waiting.attempts == 0 && waiting.retryAfter == nil)
            // The network is back.
            offline.set(false)
            await rig.transcriber.wake()
            try await eventually("caught up") { await rig.events().contains(.caughtUp(rig.meetingID)) }
            #expect(await rig.events().contains(.resumed))

            // Offline again: it tries by itself after a minute.
            offline.set(true)
            try await rig.transcriber.enqueue([third])
            try await eventually("the second offline wait") {
                await rig.events().filter { $0 == .waiting(reason: .offline, until: nil) }.count == 2
                    && clock.sleeperCount == 1
            }
            offline.set(false)
            clock.advance(by: 60)
            try await eventually("the third chunk") { await rig.chunk(third.id)?.status == .done }
        }
        #expect(whisper.requests.count == 5)
        #expect(await rig.store.chunkRows.allSatisfy { $0.attempts == 0 })
    }

    @Test func aKeyProblemWaitsForWake() async throws {
        let clock = ManualMeetingClock(start: Self.start)
        let badKey = Shared(true)
        let whisper = StubTranscriber { request, _ in
            if badKey.value { throw GroqError.unauthorized }
            return answer(request, [(0.2, 2.5, "The key works again.")])
        }
        let rig = makeRig(whisper, clock: clock)
        defer { rig.cleanUp() }
        try write(audio([(true, 4)]), rig, .them)
        let job = chunk(rig.meetingID, .them, from: 0, to: 4)
        try await rig.transcriber.enqueue([job])
        try await running(rig) {
            try await eventually("the key wait") { await rig.events().contains(.waiting(reason: .keyProblem, until: nil)) }
            clock.advance(by: 3_600)
            try await Task.sleep(for: .milliseconds(100))
            #expect(whisper.requests.count == 1)
            let row = try #require(await rig.chunk(job.id))
            #expect(row.status == .pending && row.attempts == 0)
            badKey.set(false)
            await rig.transcriber.wake()
            try await eventually("the chunk") { await rig.chunk(job.id)?.status == .done }
            try await eventually("resumed") { await rig.events().contains(.resumed) }
        }
        #expect(whisper.requests.count == 2)
    }

    @Test func fiveFailuresMakeAGapUntilRetry() async throws {
        let clock = ManualMeetingClock(start: Self.start)
        let failing = Shared(true)
        let whisper = StubTranscriber { request, _ in
            if failing.value { throw GroqError.server(status: 503) }
            return answer(request, [(0.2, 2.5, "Second time lucky.")])
        }
        let rig = makeRig(whisper, clock: clock)
        defer { rig.cleanUp() }
        try write(audio([(true, 4)]), rig, .them)
        let job = chunk(rig.meetingID, .them, from: 0, to: 4)
        try await rig.transcriber.enqueue([job])
        try await running(rig) {
            for (attempts, backoff) in [(1, 10.0), (2, 30), (3, 90), (4, 270)] {
                try await eventually("attempt \(attempts)") {
                    await rig.chunk(job.id)?.attempts == attempts && clock.sleeperCount == 1
                }
                let row = try #require(await rig.chunk(job.id))
                #expect(row.status == .pending && row.failure == "HTTP 503")
                #expect(row.retryAfter == clock.now().addingTimeInterval(backoff))
                clock.advance(by: backoff)
            }
            try await eventually("the gap") { await rig.events().contains(.gap(rig.meetingID, job.id)) }
            let failed = try #require(await rig.chunk(job.id))
            #expect(failed.status == .failed && failed.attempts == 5 && failed.retryAfter == nil)
            #expect(whisper.requests.count == 5)

            // The gap line's Retry.
            failing.set(false)
            try await rig.transcriber.retry(job.id)
            try await eventually("the retried chunk") { await rig.chunk(job.id)?.status == .done }
        }
        let done = try #require(await rig.chunk(job.id))
        #expect(done.attempts == 0 && done.failure == nil && whisper.requests.count == 6)
        // Retry leaves a chunk that did not fail alone.
        try await rig.transcriber.retry(job.id)
        #expect(await rig.chunk(job.id)?.status == .done)
    }

    @Test func aMeetingDeletedWhileItsChunksAreOutIsDroppedQuietly() async throws {
        let clock = ManualMeetingClock(start: Self.start)
        let kept = MeetingSamples.meeting("Roadmap review")
        let failing = MeetingSamples.meeting("Pricing review", minutesAgo: 60)
        let answered = MeetingSamples.meeting("Hiring plan", minutesAgo: 30)
        let store = InMemoryMeetingStore(meetings: [kept, failing, answered])
        // Each meeting's chunk has its own length, so the stub knows whose upload it holds.
        let whisper = StubTranscriber { request, _ in
            switch request.audio.duration.rounded() {
            case 4:
                // Deleted while its chunk is out, one failure away from a gap.
                await store.deleteMeeting(failing.id)
                throw GroqError.server(status: 503)
            case 5:
                // Deleted while its chunk is out; the answer still comes back.
                await store.deleteMeeting(answered.id)
                return answer(request, [(0.2, 3, "Ana sends the offer letter on Friday.")])
            default:
                return answer(request, [(0.2, 3, "Ben owns the roadmap page.")])
            }
        }
        let rig = Rig(meetingID: kept.id, files: MeetingSamples.temporaryFiles(), store: store, quota: QuotaTracker(),
                      clock: clock, whisper: whisper, options: .init(), local: nil)
        defer { rig.cleanUp() }
        try write(audio([(true, 4)]), rig, .them, meetingID: failing.id)
        try write(audio([(true, 5)]), rig, .them, meetingID: answered.id)
        try write(audio([(true, 6)]), rig, .them)
        var nearlyFailed = chunk(failing.id, .them, from: 0, to: 4)
        nearlyFailed.attempts = 4
        let lost = chunk(answered.id, .them, from: 0, to: 5)
        let job = chunk(kept.id, .them, from: 0, to: 6)
        // The most recently enqueued meeting goes first, then the oldest. Both deleted meetings run before `kept`.
        try await rig.transcriber.enqueue([nearlyFailed, job, lost])
        try await running(rig) {
            try await eventually("all caught up") {
                await rig.events().contains(.caughtUp(kept.id))
            }
        }
        #expect(whisper.requests.count == 3)
        let events = await rig.events()
        #expect(!events.contains(.caughtUp(failing.id)))
        #expect(!events.contains(.caughtUp(answered.id)))
        #expect(!events.contains { if case .gap = $0 { true } else { false } })
        #expect(events.filter { if case .saved = $0 { true } else { false } }.count == 1)
        #expect(events.contains { if case .saved(kept.id, _) = $0 { true } else { false } })
        #expect(await rig.store.chunkRows.map(\.id) == [job.id])
        #expect(await rig.chunk(job.id)?.status == .done)
        #expect(await rig.store.segmentRows.allSatisfy { $0.meetingID == kept.id })
        #expect(await rig.store.pendingSecondsByMeeting.keys.sorted { $0.uuidString < $1.uuidString } == [kept.id])
        for id in [failing.id, answered.id] {
            #expect(try await rig.transcriber.backlog(meetingID: id) == MeetingBacklog())
        }

        // A gap's Retry for it finds nothing, and chunks still arriving for it are dropped.
        try await rig.transcriber.retry(nearlyFailed.id, meetingID: failing.id)
        try await rig.transcriber.retry(lost.id)
        let late = chunk(answered.id, .them, from: 5, to: 9)
        let next = chunk(kept.id, .them, from: 6, to: 10)
        try await rig.transcriber.enqueue([late, next])
        #expect(await rig.store.chunkRows.map(\.id) == [job.id, next.id])
    }

    @Test func aRateLimitTriesTheOtherModelThenWaits() async throws {
        let clock = ManualMeetingClock(start: Self.start)
        let limited = Shared<Set<WhisperModel>>([.v3])
        let whisper = StubTranscriber { request, _ in
            if limited.value.contains(request.model) { throw GroqError.rateLimited(retryAfter: 30) }
            return answer(request, [(0.2, 2.5, "The plan is on track.")])
        }
        let rig = makeRig(whisper, clock: clock)
        defer { rig.cleanUp() }
        try write(audio([(true, 12)]), rig, .them)
        let third = chunk(rig.meetingID, .them, from: 8, to: 12)
        try await rig.transcriber.enqueue([chunk(rig.meetingID, .them, from: 0, to: 4),
                                           chunk(rig.meetingID, .them, from: 4, to: 8)])
        try await running(rig) {
            try await eventually("caught up") { await rig.events().contains(.caughtUp(rig.meetingID)) }
            #expect(whisper.requests.map(\.model) == [.v3, .turbo, .turbo])
            let rows = await rig.store.chunkRows
            #expect(rows.map(\.model) == [.turbo, .turbo] && rows.allSatisfy { $0.attempts == 0 })
            let v3 = await rig.quota.whisperUsage(model: .v3, at: clock.now())
            #expect(v3.cooldownUntil == Self.start.addingTimeInterval(30))

            // Both models limited: the chunk waits for the sooner cooldown.
            limited.set([.v3, .turbo])
            try await rig.transcriber.enqueue([third])
            let until = Self.start.addingTimeInterval(30)
            try await eventually("the wait") {
                await rig.events().contains(.waiting(reason: .hourlyLimit, until: until)) && clock.sleeperCount == 1
            }
            limited.set([])
            clock.advance(by: 30)
            try await eventually("the third chunk") { await rig.chunk(third.id)?.status == .done }
            #expect(await rig.events().contains(.resumed))
        }
        #expect(whisper.requests.map(\.model) == [.v3, .turbo, .turbo, .turbo, .v3])
    }

    @Test func concurrentTracksCannotSpendTheSameRemainingRequest() async throws {
        let clock = ManualMeetingClock(start: Self.start)
        let quota = QuotaTracker()
        // Both tracks prefer v3. Each model has just one slot left above dictation's reserve.
        let snapshot = RateLimitSnapshot(limitRequests: 100, remainingRequests: 16, receivedAt: clock.now())
        for model in WhisperModel.allCases {
            await quota.recordWhisper(model: model, audioSeconds: 10, rateLimit: snapshot, at: clock.now())
        }
        let whisper = StubTranscriber { request, _ in answer(request, [(0.1, 2, "Another line.")]) }
        let rig = makeRig(whisper, clock: clock, options: .init(meModel: .v3), quota: quota)
        defer { rig.cleanUp() }
        try write(audio([(true, 4)]), rig, .them)
        try write(audio([(false, 5), (true, 4)]), rig, .me)
        try await rig.transcriber.enqueue([chunk(rig.meetingID, .them, from: 0, to: 4),
                                           chunk(rig.meetingID, .me, from: 5, to: 9)])
        try await running(rig) {
            try await eventually("one call on each model") { await rig.events().contains(.caughtUp(rig.meetingID)) }
        }
        #expect(whisper.requests.count == 2)
        #expect(Set(whisper.requests.map(\.model)) == [.v3, .turbo])
    }

    @Test func aFullHourWaitsUntilItFrees() async throws {
        let clock = ManualMeetingClock(start: Self.start)
        // Dictation and earlier meetings filled both models' rolling hours.
        let quota = QuotaTracker()
        await quota.recordWhisper(model: .v3, audioSeconds: 1_575, rateLimit: nil, at: Self.start.addingTimeInterval(-1_800))
        await quota.recordWhisper(model: .turbo, audioSeconds: 1_350, rateLimit: nil,
                                  at: Self.start.addingTimeInterval(-1_200))
        let whisper = StubTranscriber { request, _ in answer(request, [(0.2, 2.5, "Worth the wait.")]) }
        let rig = makeRig(whisper, clock: clock, quota: quota)
        defer { rig.cleanUp() }
        try write(audio([(true, 5)]), rig, .them)
        let job = chunk(rig.meetingID, .them, from: 0, to: 5)
        try await rig.transcriber.enqueue([job])
        try await running(rig) {
            // v3's hour frees first: its use leaves the window 30 minutes from now.
            let until = Self.start.addingTimeInterval(1_800)
            try await eventually("the hourly wait") {
                await rig.events().contains(.waiting(reason: .hourlyLimit, until: until)) && clock.sleeperCount == 1
            }
            #expect(whisper.requests.isEmpty)
            let backlog = try await rig.transcriber.backlog(meetingID: rig.meetingID)
            #expect(backlog.chunks == 1 && backlog.uploadSeconds == 5)
            #expect(abs((backlog.estimatedFinish ?? .distantPast).timeIntervalSince(until) - 1.2) < 0.001)
            clock.advance(by: 1_800)
            try await eventually("the chunk") { await rig.chunk(job.id)?.status == .done }
            #expect(await rig.events().contains(.resumed))
        }
        #expect(whisper.requests.map(\.model) == [.v3])
    }

    @Test func aNewHourLimitReleasesTheQueueWithoutWaitingForTheOldDeadline() async throws {
        let clock = ManualMeetingClock(start: Self.start)
        let quota = QuotaTracker()
        let usedAt = Self.start.addingTimeInterval(-1_800)
        await quota.recordWhisper(model: .v3, audioSeconds: 1_575, rateLimit: nil, at: usedAt)
        await quota.recordWhisper(model: .turbo, audioSeconds: 1_350, rateLimit: nil, at: usedAt)
        let whisper = StubTranscriber { request, _ in answer(request, [(0.2, 2.5, "Ready to go.")]) }
        let rig = makeRig(whisper, clock: clock, quota: quota)
        defer { rig.cleanUp() }
        try write(audio([(true, 5)]), rig, .them)
        let job = chunk(rig.meetingID, .them, from: 0, to: 5)
        try await rig.transcriber.enqueue([job])

        try await running(rig) {
            try await eventually("the hourly wait") { clock.sleeperCount == 1 }
            var limits = QuotaLimits.freePlan
            limits.whisperAudioSecondsPerHour = 14_400
            await rig.transcriber.update(limits: limits)
            try await eventually("the chunk") { await rig.chunk(job.id)?.status == .done }
        }
        #expect(clock.now() == Self.start)
        #expect(whisper.requests.map(\.model) == [.v3])
    }

    @Test func aShortReadRetriesBeforeUploadingARestoredChunk() async throws {
        let clock = ManualMeetingClock(start: Self.start)
        let whisper = StubTranscriber { request, _ in answer(request, [(0.2, 2.5, "Ready to go.")]) }
        let rig = makeRig(whisper, clock: clock)
        defer { rig.cleanUp() }
        try write(audio([(true, 2)]), rig, .them)
        let job = chunk(rig.meetingID, .them, from: 0, to: 5)
        try await rig.transcriber.enqueue([job])

        try await running(rig) {
            try await eventually("an audio retry") {
                let row = await rig.chunk(job.id)
                return row?.status == .pending && row?.attempts == 1 && clock.sleeperCount == 1
            }
            #expect(whisper.requests.isEmpty)
            try write(audio([(true, 5)]), rig, .them)
            clock.advance(by: 10)
            try await eventually("the restored chunk") { await rig.chunk(job.id)?.status == .done }
        }
        #expect(whisper.requests.map(\.audio.duration) == [5])
    }

    @Test func aSpentDayWaitsForMidnightUTC() async throws {
        let clock = ManualMeetingClock(start: Self.start)
        let quota = QuotaTracker()
        await quota.recordWhisper(model: .v3, audioSeconds: 7_200, rateLimit: nil, at: Self.start.addingTimeInterval(-7_200))
        await quota.recordWhisper(model: .turbo, audioSeconds: 5_760, rateLimit: nil,
                                  at: Self.start.addingTimeInterval(-7_200))
        let whisper = StubTranscriber { request, _ in answer(request, [(0.2, 2.5, "A new day on Groq.")]) }
        let rig = makeRig(whisper, clock: clock, quota: quota)
        defer { rig.cleanUp() }
        try write(audio([(true, 5)]), rig, .me)
        let job = chunk(rig.meetingID, .me, from: 0, to: 5)
        try await rig.transcriber.enqueue([job])
        try await running(rig) {
            let midnight = Self.start.addingTimeInterval(16 * 3_600)
            try await eventually("the daily wait") {
                await rig.events().contains(.waiting(reason: .dailyLimit, until: midnight)) && clock.sleeperCount == 1
            }
            clock.advance(by: 16 * 3_600)
            try await eventually("the chunk") { await rig.chunk(job.id)?.status == .done }
        }
        #expect(whisper.requests.map(\.model) == [.turbo])
    }

    @Test func localFirstCoversBothTracksWithoutSendingOrBillingAndMasksDictation() async throws {
        let clock = ManualMeetingClock(start: Self.start)
        let whisper = StubTranscriber { _, _ in throw GroqError.missingKey }
        let local = OnDevice()
        let rig = makeRig(whisper, clock: clock, options: .init(preferOnDevice: true), local: local)
        defer { rig.cleanUp() }
        try write(audio([(true, 4)]), rig, .them)
        try write(audio([(false, 5), (true, 7)]), rig, .me)
        try await rig.store.addMark(MeetingMark(meetingID: rig.meetingID, kind: .dictated, track: .me,
                                                startMs: 8_000, endMs: 12_000))
        let jobs = [chunk(rig.meetingID, .them, from: 0, to: 4), chunk(rig.meetingID, .me, from: 5, to: 10),
                    chunk(rig.meetingID, .me, from: 10, to: 12)]
        try await rig.transcriber.enqueue(jobs)
        try await running(rig) {
            try await eventually("caught up on this Mac") { await rig.events().contains(.caughtUp(rig.meetingID)) }
        }
        #expect(whisper.requests.isEmpty)
        let heard = await local.audio
        #expect(heard.count == 2)
        let mic = try #require(heard.first(where: { $0.duration == 5 }))
        #expect(mic.samples.suffix(32_000).allSatisfy { $0 == 0 })
        #expect(await rig.chunk(jobs[2].id)?.status == .skipped)
        for job in jobs.prefix(2) {
            let row = try #require(await rig.chunk(job.id))
            #expect(row.status == .local && row.engine == .apple && row.model == nil && row.billedSeconds == nil)
        }
        let lines = await rig.store.segments(meetingID: rig.meetingID, includeHidden: true)
        #expect(lines.map(\.track) == [.them, .me])
        for model in WhisperModel.allCases {
            #expect(await rig.quota.whisperUsage(model: model, at: clock.now()).requestsToday == 0)
        }
    }

    @Test(arguments: [OnDevice.Result.unavailable, .failed, .empty])
    private func localProblemsFallBackToWhisperWithoutPenalizingTheChunk(_ result: OnDevice.Result) async throws {
        let clock = ManualMeetingClock(start: Self.start)
        let whisper = StubTranscriber { request, _ in answer(request, [(0.1, 2, "The call is ready.")]) }
        let local = OnDevice(result)
        let rig = makeRig(whisper, clock: clock, options: .init(preferOnDevice: true), local: local)
        defer { rig.cleanUp() }
        try write(audio([(true, 4)]), rig, .me)
        let job = chunk(rig.meetingID, .me, from: 0, to: 4)
        try await rig.transcriber.enqueue([job])
        try await running(rig) {
            try await eventually("Whisper fallback") { await rig.chunk(job.id)?.status == .done }
        }
        #expect(whisper.requests.map(\.model) == [.turbo])
        #expect(await local.audio.count == (result == .unavailable ? 0 : 1))
        let row = try #require(await rig.chunk(job.id))
        #expect(row.attempts == 0 && row.engine == .groq && row.billedSeconds == 10)
        #expect(await rig.quota.whisperUsage(model: .turbo, at: clock.now()).requestsToday == 1)
    }

    @Test(arguments: [GroqError.offline, .missingKey])
    func aCloudHoldAllowsLocalWorkAndWakeRetriesLocalRecognition(_ error: GroqError) async throws {
        let clock = ManualMeetingClock(start: Self.start)
        let whisper = StubTranscriber { _, _ in throw error }
        let local = OnDevice(.failed)
        let rig = makeRig(whisper, clock: clock, options: .init(preferOnDevice: true), local: local)
        defer { rig.cleanUp() }
        try write(audio([(true, 4), (false, 6), (true, 4)]), rig, .them)
        try write(audio([(false, 5), (true, 4)]), rig, .me)
        let first = chunk(rig.meetingID, .them, from: 0, to: 4)
        let second = chunk(rig.meetingID, .me, from: 5, to: 9)
        let third = chunk(rig.meetingID, .them, from: 10, to: 14)
        try await rig.transcriber.enqueue([first])
        try await running(rig) {
            let reason: MeetingWaitReason = error == .offline ? .offline : .keyProblem
            try await eventually("cloud hold after a failed local attempt") {
                await rig.events().contains(.waiting(reason: reason, until: nil))
            }
            await local.setResult(.speech)
            try await rig.transcriber.enqueue([second, third])
            try await eventually("the mic proceeds despite the cloud hold") { await rig.chunk(second.id)?.status == .local }
            try await eventually("later audio on the same track proceeds") { await rig.chunk(third.id)?.status == .local }
            #expect(await rig.chunk(first.id)?.status == .pending)
            #expect(await !rig.events().contains(.resumed))
            // The install completes during the local retry delay. No clock advance is needed.
            await rig.transcriber.wake()
            try await eventually("caught up on this Mac") { await rig.events().contains(.caughtUp(rig.meetingID)) }
            try await eventually("resumed") { await rig.events().contains(.resumed) }
        }
        #expect(clock.now() == Self.start)
        #expect(whisper.requests.map(\.model) == [.v3])
        #expect(await local.audio.count == 4)
        #expect(await rig.store.chunkRows.allSatisfy { $0.status == .local && $0.attempts == 0 })
    }

    @Test func disablingLocalSpeechPreventsFirstChoiceAndFallback() async throws {
        let clock = ManualMeetingClock(start: Self.start)
        let whisper = StubTranscriber { _, _ in throw GroqError.missingKey }
        let local = OnDevice()
        let options = MeetingTranscriberOptions(allowOnDeviceForMe: true, preferOnDevice: true, onDeviceEnabled: false)
        let rig = makeRig(whisper, clock: clock, options: options, local: local)
        defer { rig.cleanUp() }
        try write(audio([(true, 5)]), rig, .them)
        try write(audio([(true, 5)]), rig, .me)
        for model in WhisperModel.allCases {
            await rig.quota.recordRateLimited(model: model.rawValue, retryAfter: 30, at: clock.now())
        }
        try await rig.transcriber.enqueue([chunk(rig.meetingID, .them, from: 0, to: 5),
                                           chunk(rig.meetingID, .me, from: 0, to: 5)])
        try await running(rig) {
            try await eventually("both models blocked") { clock.sleeperCount == 1 }
            #expect(whisper.requests.isEmpty)
            clock.advance(by: 30)
            try await eventually("waiting on the key") { await rig.events().contains(.waiting(reason: .keyProblem, until: nil)) }
            #expect(await local.availabilityChecks == 0)
            #expect(await local.audio.isEmpty)
            await rig.transcriber.update(options: .init(preferOnDevice: true))
            try await eventually("both tracks recognized after enabling") { await rig.events().contains(.caughtUp(rig.meetingID)) }
        }
        #expect(await rig.store.chunkRows.allSatisfy { $0.status == .local && $0.attempts == 0 })
    }

    @Test func onDeviceStandsInForThemWhenGroqIsFull() async throws {
        let clock = ManualMeetingClock(start: Self.start)
        let quota = QuotaTracker()
        await quota.recordWhisper(model: .v3, audioSeconds: 1_575, rateLimit: nil, at: Self.start.addingTimeInterval(-60))
        await quota.recordWhisper(model: .turbo, audioSeconds: 1_350, rateLimit: nil, at: Self.start.addingTimeInterval(-60))
        let whisper = StubTranscriber { request, _ in answer(request, [(0.2, 2, "Groq was full.")]) }
        let rig = makeRig(whisper, clock: clock, quota: quota, local: OnDevice())
        defer { rig.cleanUp() }
        try write(audio([(true, 5)]), rig, .them)
        try write(audio([(false, 10), (true, 5)]), rig, .me)
        let them = chunk(rig.meetingID, .them, from: 0, to: 5)
        let me = chunk(rig.meetingID, .me, from: 10, to: 15)
        try await rig.transcriber.enqueue([them, me])
        try await running(rig) {
            try await eventually("Them on this Mac") { await rig.chunk(them.id)?.status == .local }
            // You stays on Groq unless the setting allows this Mac.
            try await eventually("You waits") {
                await rig.events().contains { if case .waiting(.hourlyLimit, _) = $0 { true } else { false } }
            }
            #expect(await rig.chunk(me.id)?.status == .pending)
            await rig.transcriber.update(options: MeetingTranscriberOptions(allowOnDeviceForMe: true))
            try await eventually("You on this Mac") { await rig.chunk(me.id)?.status == .local }
        }
        #expect(whisper.requests.isEmpty)
        let lines = await rig.store.segments(meetingID: rig.meetingID, includeHidden: true)
        #expect(lines.map(\.startMs) == [300, 10_300])
        #expect(lines.allSatisfy { $0.engine == .apple && $0.text == "Heard on this Mac." && $0.hidden == nil })
        let row = try #require(await rig.chunk(them.id))
        #expect(row.engine == .apple && row.model == nil && row.billedSeconds == nil && row.whisperPrompt == nil)
    }

    // MARK: - Echo

    @Test func echoCopiesAreHiddenNotDeleted() async throws {
        let clock = ManualMeetingClock(start: Self.start)
        let whisper = StubTranscriber { request, _ in
            switch (request.model, Int((request.audio.duration * 10).rounded())) {
            case (.v3, 50): answer(request, [(1, 4.5, "We should move the launch review to Thursday afternoon so Ana can join.")])
            case (.turbo, 50): answer(request, [(1.1, 4, "Move the launch review to Thursday afternoon please.")])
            case (.turbo, 45): answer(request, [(0, 3, "Let's ship the beta build on Monday morning.")])
            default: answer(request, [(0.4, 3.5, "Let's ship the beta build on Monday morning.")])
            }
        }
        let rig = makeRig(whisper, clock: clock)
        defer { rig.cleanUp() }
        let speech: [(Bool, Double)] = [(true, 0.62), (false, 0.34), (true, 0.44), (false, 0.22), (true, 0.78)]
        let first: [(Bool, Double)] = [(true, 5), (false, 5)]
        try write(audio(first + [(false, 0.4)] + speech + [(false, 2.2)]), rig, .them)
        try write(audio(first + speech + [(false, 2.6)]), rig, .me)
        try await running(rig) {
            // Ben's line, then the mic's copy of it: the You line is hidden.
            try await rig.transcriber.enqueue([chunk(rig.meetingID, .them, from: 0, to: 5)])
            try await eventually("Ben's line") { await rig.store.segmentRows.count == 1 }
            try await rig.transcriber.enqueue([chunk(rig.meetingID, .me, from: 0, to: 5)])
            try await eventually("the echo") { await rig.events().contains(.hidden(rig.meetingID, [2], .echo)) }
            // The user's line, then Them repeating it 400 ms later: the Them line is hidden.
            try await rig.transcriber.enqueue([chunk(rig.meetingID, .me, from: 10, to: 14.5)])
            try await eventually("the user's line") { await rig.store.segmentRows.count == 3 }
            try await rig.transcriber.enqueue([chunk(rig.meetingID, .them, from: 10, to: 14)])
            try await eventually("the reverse echo") { await rig.events().contains(.hidden(rig.meetingID, [4], .echo)) }
        }
        let all = await rig.store.segments(meetingID: rig.meetingID, includeHidden: true)
        #expect(all.map(\.id) == [1, 2, 3, 4])
        #expect(all.map(\.startMs) == [1_000, 1_100, 10_000, 10_400])
        #expect(all.map(\.hidden) == [nil, .echo, nil, .echo])
        #expect(await rig.store.segments(meetingID: rig.meetingID, includeHidden: false).map(\.id) == [1, 3])
    }
}

// MARK: - Helpers

/// One transcriber over an in-memory store, PCM files in a temporary folder and a manual clock.
private struct Rig {
    let meetingID: MeetingID
    let files: MeetingFiles
    let store: InMemoryMeetingStore
    let quota: QuotaTracker
    let clock: ManualMeetingClock
    let transcriber: MeetingTranscriber
    let log = EventLog()

    init(meetingID: MeetingID, files: MeetingFiles, store: InMemoryMeetingStore, quota: QuotaTracker,
         clock: ManualMeetingClock, whisper: StubTranscriber, options: MeetingTranscriberOptions,
         local: (any LocalTranscriber)?) {
        self.meetingID = meetingID
        self.files = files
        self.store = store
        self.quota = quota
        self.clock = clock
        transcriber = MeetingTranscriber(store: store, whisper: whisper, quota: quota, reader: MeetingPCMReader(files: files),
                                         clock: clock, local: local, options: options)
    }

    func chunk(_ id: ChunkID) async -> ChunkJob? { await store.chunkRows.first { $0.id == id } }

    func events() async -> [MeetingTranscriptEvent] { await log.events }

    func cleanUp() { try? FileManager.default.removeItem(at: files.base) }
}

private actor EventLog {
    private(set) var events: [MeetingTranscriptEvent] = []

    func append(_ event: MeetingTranscriptEvent) { events.append(event) }
}

/// A value the stub and the test both change.
private final class Shared<Value: Sendable>: Sendable {
    private let state: Mutex<Value>

    init(_ value: Value) { state = Mutex(value) }

    var value: Value { state.withLock { $0 } }

    func set(_ value: Value) { state.withLock { $0 = value } }
}

/// On-device speech can be installed or fail while a meeting is running.
private actor OnDevice: LocalTranscriber {
    enum Result: Sendable { case unavailable, failed, empty, speech }
    private var result: Result
    private(set) var availabilityChecks = 0
    private(set) var audio: [PCMAudio] = []

    init(_ result: Result = .speech) { self.result = result }
    func setResult(_ result: Result) { self.result = result }

    func isAvailable() async -> Bool {
        availabilityChecks += 1
        return result != .unavailable
    }

    func transcribe(_ audio: PCMAudio) async throws -> [WhisperSegment] {
        self.audio.append(audio)
        switch result {
        case .unavailable, .failed: throw Timeout()
        case .empty: return []
        case .speech: return [WhisperSegment(start: 0.3, end: 2, text: " Heard on this Mac.")]
        }
    }
}

private struct Timeout: Error {}

/// Runs the loop and collects its events around `body`, then cancels it and waits until it stopped.
private func running(_ rig: Rig, _ body: () async throws -> Void) async throws {
    let transcriber = rig.transcriber
    let log = rig.log
    let collector = Task { for await event in transcriber.events { await log.append(event) } }
    let loop = Task { await transcriber.run() }
    let outcome: Result<Void, any Error>
    do {
        try await body()
        outcome = .success(())
    } catch {
        outcome = .failure(error)
    }
    loop.cancel()
    await loop.value
    collector.cancel()
    try outcome.get()
}

/// Polls in real time until `condition` holds, for at most 30 s (the machine may be busy).
private func eventually(_ what: String, _ condition: () async -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(30))
    while ContinuousClock.now < deadline {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("Timed out waiting for \(what)")
    throw Timeout()
}

/// Whisper's verbose answer: segments in upload seconds, each with Whisper's leading space.
private func answer(_ request: TranscriptionRequest, _ lines: [(Double, Double, String)]) -> TranscriptionResponse {
    TranscriptionResponse(text: lines.map(\.2).joined(separator: " "), model: request.model, latency: 0.2, rateLimit: nil,
                          segments: lines.map { WhisperSegment(start: $0.0, end: $0.1, text: " " + $0.2) })
}

/// Speech (a 220 Hz tone) and silence, in seconds.
private func audio(_ spans: [(speech: Bool, seconds: Double)]) -> [Int16] {
    spans.flatMap { span in
        span.speech ? Fixtures.speech(seconds: span.seconds).samples
            : [Int16](repeating: 0, count: Int((span.seconds * 16_000).rounded()))
    }
}

/// Writes a track's raw PCM as the recorder does: Int16 little endian.
private func write(_ samples: [Int16], _ rig: Rig, _ track: Track, meetingID: MeetingID? = nil) throws {
    let id = meetingID ?? rig.meetingID
    try rig.files.ensureFolder(id)
    var data = Data(capacity: samples.count * 2)
    for sample in samples { withUnsafeBytes(of: sample.littleEndian) { data.append(contentsOf: $0) } }
    try data.write(to: rig.files.pcm(id, track))
}

/// A chunk from `from` to `to` seconds uploading `pieces` (start and length in seconds), or all of it.
private func chunk(_ meetingID: MeetingID, _ track: Track, from: Double, to: Double,
                   pieces: [(Double, Double)]? = nil) -> ChunkJob {
    func sample(_ seconds: Double) -> Int { Int((seconds * 16_000).rounded()) }
    let map = pieces.map { list in
        TrimMap(pieces: list.map { TrimMap.Piece(start: sample($0.0), count: sample($0.1)) }, gapSamples: 4_800)
    } ?? TrimMap.whole(start: sample(from), count: sample(to) - sample(from))
    return ChunkJob(meetingID: meetingID, track: track, startSample: sample(from), endSample: sample(to), trimMap: map,
                    voicedMs: map.trimmedCount / 16)
}

/// Upload lengths of the requests sent to `model`, in seconds to a tenth.
private func uploads(_ requests: [TranscriptionRequest], _ model: WhisperModel) -> [Double] {
    requests.filter { $0.model == model }.map { ($0.audio.duration * 10).rounded() / 10 }
}

/// The upload as samples, through a temporary file.
private func decode(_ audio: EncodedAudio) throws -> [Int16] {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("utter-upload-\(UUID().uuidString).flac")
    defer { try? FileManager.default.removeItem(at: url) }
    try audio.data.write(to: url)
    return try AudioCodec.decode(contentsOf: url).samples
}
