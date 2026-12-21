import Foundation
import Testing
@testable import UtterCore

/// The Notetaker's packages together (capture's recorder path, transcript, store, summary, notes, ask): synthetic
/// meetings through the real pieces, the real `MeetingStore` in a temporary folder and a manual clock, with only
/// Groq stood in for (`MeetingIntegrationSupport`). The time limit only catches a hang; nothing waits on wall time.
/// One at a time: each runs minutes of audio through the track processor, and together they would crowd the suites
/// that time themselves against the clock.
@Suite(.serialized, .timeLimit(.minutes(3))) struct MeetingIntegrationTests {
    // MARK: - Audio to lines

    @Test func audioBecomesLinesInMeetingTimeOnTheRightTrack() async throws {
        var script = MeetingIntegrationScript()
        let opening = script.say(.them, 1_000, 4_000, "Ana here, the garden committee met on Monday.")
        let keys = script.say(.me, 2_000, 5_000, "Thanks Ana, I have the keys to the tool store.")
        let latch = script.say(.them, 6_000, 9_000, "Ben will fix the latch on the side door this weekend.")
        let bins = script.say(.me, 6_400, 9_400, "The new bins arrive on Thursday morning.")
        let meter = script.say(.them, 12_000, 15_000, "Cleo asked about the water meter reading.")
        let hedge = script.say(.them, 26_000, 28_000, "Ben thinks the hedge needs trimming in March.")
        let call = script.say(.me, 29_000, 32_000, "I can call the water company tomorrow.")
        let rota = script.say(.them, 36_000, 39_000, "Last item is the spring planting rota.")
        let draft = script.say(.me, 40_000, 43_000, "I will draft the rota tonight and share it.")
        // You dictate into another app between two of your lines: the mic hears it, the mark keeps it back.
        let take = MeetingIntegrationTake(startMs: 5_200, endMs: 6_200)

        try await MeetingIntegrationRig.run(script: script.whisperScript) { rig in
            let id = try await rig.newMeeting()
            let transcriber = rig.transcriber()
            rig.start(transcriber)
            rig.whisper.fail([hedge])
            var recorder = MeetingIntegrationRecorder(rig: rig, meetingID: id, transcriber: transcriber,
                                                      spans: script.spans, takes: [take])
            recorder.settleEachChunk = false
            try await recorder.record(until: 24_000)
            try await recorder.pause(forMs: 10_000)
            try await recorder.record(until: 34_000)
            try await recorder.pause(forMs: 5_000)
            try await recorder.record(until: 50_000)
            try await recorder.stop()

            // The chunk holding only Ben's hedge line fails five times, 10, 30, 90 and 270 s apart: a gap line.
            let failing = try #require(recorder.queued.first { $0.track == .them && $0.startMs < 26_000 && $0.endMs > 28_000 })
            for (attempts, backoff) in [(1, 10.0), (2, 30), (3, 90), (4, 270)] {
                try await rig.until {
                    let row = try await rig.store.chunks(meetingID: id).first { $0.id == failing.id }
                    return row?.attempts == attempts && row?.retryAfter != nil && rig.clock.sleeperCount > 0
                }
                rig.clock.advance(by: backoff)
            }
            await rig.events.wait { $0.contains(.gap(id, failing.id)) }
            try await rig.drain(id)

            // Every other line lands where it was said, in order, on its own track.
            let expected = [opening, keys, latch, bins, meter, call, rota, draft].compactMap(script.line)
            let lines = try await rig.lines(id)
            #expect(lines.map(\.text) == expected.map(\.text))
            for (line, said) in zip(lines, expected) {
                #expect(line.track == said.track && line.chunkID != failing.id)
                #expect(abs(line.startMs - said.startMs) <= 20 && abs(line.endMs - said.endMs) <= 20)
            }
            // The take sat inside an island of the You chunk, and only its zeros went to Groq.
            let mine = try #require(recorder.queued.first { $0.track == .me && $0.startMs < take.startMs })
            let takeSamples = MeetingTimeline.sample(fromMs: take.startMs)..<MeetingTimeline.sample(fromMs: take.endMs ?? 0)
            #expect(mine.trimMap.pieces.contains { $0.start <= takeSamples.lowerBound && $0.end >= takeSamples.upperBound })
            #expect(!rig.whisper.heard.contains(MeetingIntegrationScript.dictated))
            // Nothing was sent twice but the failing chunk.
            for amplitude in [opening, keys, latch, bins, meter, call, rota, draft] {
                #expect(rig.whisper.uploads(of: amplitude) == 1)
            }
            #expect(rig.whisper.uploads(of: hedge) == 5)

            let marks = try await rig.store.marks(meetingID: id)
            #expect(marks.filter { $0.kind == .dictated }.map(\.endMs) == [take.endMs])
            #expect(marks.filter { $0.kind == .paused }.map(\.startMs) == [24_000, 34_000])
            let items = TranscriptAssembler.items(segments: lines, marks: marks,
                                                  chunks: try await rig.store.chunks(meetingID: id), showHidden: false)
            #expect(Self.gap(in: items) == failing.id)
            #expect(items.compactMap(Self.lineTexts).flatMap { $0 } == expected.map(\.text))

            // Retry on the gap line: the chunk goes again and its line takes the gap's place.
            rig.whisper.fail([])
            try await transcriber.retry(failing.id)
            try await rig.until { try await rig.lines(id).count == expected.count + 1 }
            try await rig.drain(id)
            let healed = try await rig.lines(id)
            #expect(healed.first { $0.chunkID == failing.id }?.text == script.line(hedge)?.text)
            #expect(healed.map(\.startMs) == healed.map(\.startMs).sorted())
            let after = TranscriptAssembler.items(segments: healed, marks: marks,
                                                  chunks: try await rig.store.chunks(meetingID: id), showHidden: false)
            #expect(Self.gap(in: after) == nil)
        }
    }

    // MARK: - Lines to notes

    @Test func linesBecomeASummaryThatAnEditKeeps() async throws {
        let talk = GardenTalk()
        try await MeetingIntegrationRig.run(script: talk.script.whisperScript) { rig in
            let summary = SummaryEngine(store: rig.store, scheduler: rig.llm, clock: rig.clock)
            let id = try await talk.record(rig, summary: summary) { kinds in
                // While recording: the first part is final (both tracks chunked past it, every chunk settled) and
                // mapped once; the part still growing waits.
                #expect(kinds == ["part"])
            }
            let doc = try await summary.finish(id)
            #expect(rig.llm.kinds == ["part", "part", "summary", "title"])
            #expect(rig.llm.calls.map(\.key).prefix(2) == ["\(id.uuidString)/part/0", "\(id.uuidString)/part/1"])
            #expect(doc.tldr == SummaryEngineFakeModel.tldr)

            // What was written reads back from the store.
            let meeting = try #require(try await rig.store.meeting(id))
            #expect(meeting.state == .ready && meeting.titleSource == .auto && meeting.title.contains("Spring garden plans"))
            let parts = try await rig.store.artifacts(meetingID: id, kind: .part)
            #expect(parts.count == 2 && parts.allSatisfy { SummaryEngine.flag("final", in: $0) })
            let stored = try #require(try await rig.store.artifacts(meetingID: id, kind: .summary).last)
            #expect(!stored.edited && !SummaryEngine.flag("partial", in: stored))
            #expect(stored.markdown?.contains(SummaryEngineFakeModel.tldr) == true)
            #expect(doc.decisions.contains { $0.text.hasPrefix(GardenTalk.decision) })
            let items = try await rig.store.actionItems(meetingID: id)
            let hose = try #require(items.first { $0.text == GardenTalk.task })
            #expect(hose.owner == "You" && hose.verified && hose.citeMs == GardenTalk.actionMs)

            // Deleting a line changes what the summary read: it is outdated.
            #expect(try await !summary.outdated(id))
            let line = try #require(try await rig.lines(id).first { $0.track == .them })
            try await rig.store.deleteSegment(try #require(line.id), meetingID: id)
            #expect(try await summary.outdated(id))

            // An edited summary is never replaced on its own; Update summary replaces it.
            let edit = "Edited by hand: the open day moves to May."
            try await rig.store.editSummary(edit, meetingID: id)
            let calls = rig.llm.calls.count
            _ = try await summary.finish(id)
            await summary.transcriptAdvanced(id)
            #expect(rig.llm.calls.count == calls)
            let kept = try #require(try await rig.store.artifacts(meetingID: id, kind: .summary).last)
            #expect(kept.edited && kept.markdown == edit)
            _ = try await summary.regenerate(id)
            let replaced = try #require(try await rig.store.artifacts(meetingID: id, kind: .summary).last)
            #expect(!replaced.edited && replaced.markdown?.contains(SummaryEngineFakeModel.tldr) == true)
            #expect(try await !summary.outdated(id))
            // Naming a speaker is an edit too.
            try await rig.store.renameSpeaker("Ana", track: .them, meetingID: id)
            #expect(try await summary.outdated(id))
        }
    }

    // MARK: - Export

    @Test func aFinishedMeetingExportsWhatWasStored() async throws {
        let talk = GardenTalk()
        try await MeetingIntegrationRig.run(script: talk.script.whisperScript) { rig in
            let summary = SummaryEngine(store: rig.store, scheduler: rig.llm, clock: rig.clock)
            let id = try await talk.record(rig, summary: summary) { _ in }
            _ = try await summary.finish(id)
            let notes = NoteLineStamps.update(nil, body: "Hose fittings before the open day", meetingID: id,
                                              nowMs: 12_000, at: rig.clock.now())
            try await rig.store.saveNotes(notes)

            let markdown = MeetingExport.markdown(try await rig.store.exportInput(id))
            let title = try #require(try await rig.store.meeting(id)?.title)
            #expect(markdown.contains("# \(title)"))
            #expect(markdown.contains("## My thoughts\nHose fittings before the open day"))
            let stored = try #require(try await rig.store.artifacts(meetingID: id, kind: .summary).last?.markdown)
            #expect(markdown.contains("## Summary\n" + stored.trimmingCharacters(in: .whitespacesAndNewlines)))
            #expect(markdown.contains(SummaryEngineFakeModel.tldr))
            #expect(markdown.contains("## Action items") && markdown.contains(GardenTalk.task))
            let lines = try await rig.lines(id)
            #expect(lines.count == talk.script.lines.count)
            let transcript = try #require(markdown.range(of: "## Transcript\n"))
            var cursor = transcript.upperBound
            for line in lines {
                let found = try #require(markdown.range(of: line.text, range: cursor..<markdown.endIndex))
                cursor = found.upperBound
            }
        }
    }

    // MARK: - My thoughts

    @Test func aNoteWaitsForTheChunkThatHoldsItsWindow() async throws {
        var script = MeetingIntegrationScript()
        script.say(.me, 1_000, 3_000, "I am keeping the notes for the rota today.")
        let ben = script.say(.them, 28_000, 32_000, "Ben says the far bed needs a new water barrel by May.")
        // Hold music on Them from just before Ben's chunk is due: no pause to close it at, so it closes at about
        // 229 s, nearly 200 s after the notes' windows end (32 to 35 s).
        script.say(.them, 205_000, 229_000, nil)
        let cleo = script.say(.them, 268_000, 271_000, "Cleo brought forty seedlings for the raised beds.")
        let typed = [(2_000, "Watering rota for the dry weeks"), (3_000, "Water barrel numbers from Ben"),
                     (4_000, "Tap pressure in the evening"), (5_000, "Labels for the tool shelves")]
        let benText = try #require(script.line(ben)?.text)
        let cleoText = try #require(script.line(cleo)?.text)

        try await MeetingIntegrationRig.run(script: script.whisperScript) { rig in
            let id = try await rig.newMeeting()
            let transcriber = rig.transcriber()
            rig.start(transcriber)
            let enhancer = NoteEnhancer(store: rig.store, scheduler: rig.llm, clock: rig.clock)
            var recorder = MeetingIntegrationRecorder(rig: rig, meetingID: id, transcriber: transcriber, spans: script.spans)
            recorder.stepMs = 1_000
            var notes: MeetingNotes?
            var body: [String] = []
            var firstCall: Int?
            var benSaved: Int?
            // The app asks for ready lines as the meeting goes; the transcript keeps up like a fast network.
            while recorder.positionMs < 268_000 {
                let now = recorder.positionMs + recorder.stepMs
                try await recorder.record(until: now)
                for (ms, text) in typed where ms == now {
                    body.append(text)
                    notes = NoteLineStamps.update(notes, body: body.joined(separator: "\n"), meetingID: id, nowMs: ms,
                                                  at: rig.clock.now())
                    try await rig.store.saveNotes(try #require(notes))
                }
                if benSaved == nil, try await rig.lines(id).contains(where: { $0.text == benText }) { benSaved = now }
                await enhancer.enhanceReady(id)
                if firstCall == nil, !rig.llm.calls("enhance").isEmpty { firstCall = now }
            }
            // The four lines went out together, only once Ben's line (in all their windows) was in the transcript.
            let saved = try #require(benSaved)
            let sent = try #require(firstCall)
            #expect(saved <= sent)
            let first = try #require(rig.llm.calls("enhance").first)
            #expect(MeetingIntegrationLLM.itemIDs(first) == ["L1", "L2", "L3", "L4"])
            #expect(first.request.user.contains(benText))

            // A line typed near the end waits after stop until the last chunk is transcribed.
            body.append("Seedlings from Cleo")
            notes = NoteLineStamps.update(notes, body: body.joined(separator: "\n"), meetingID: id, nowMs: 268_000,
                                          at: rig.clock.now())
            try await rig.store.saveNotes(try #require(notes))
            rig.whisper.hold(cleo)
            recorder.settleEachChunk = false
            try await recorder.record(until: 274_000)
            try await recorder.stop()
            await rig.whisper.arrival(of: cleo)
            try await enhancer.finish(id)
            #expect(rig.llm.calls("enhance").count == 1)

            rig.whisper.release()
            try await rig.drain(id)
            try await enhancer.finish(id)
            let calls = rig.llm.calls("enhance")
            #expect(calls.count == 2)
            let last = try #require(calls.last)
            #expect(MeetingIntegrationLLM.itemIDs(last) == ["L5"] && last.request.user.contains(cleoText))
            let enhanced = try await enhancer.enhancements(id)
            #expect(enhanced.map(\.0.lineID) == ["L1", "L2", "L3", "L4", "L5"])
            #expect(enhanced.allSatisfy { !$0.stale && !$0.0.addition.isEmpty })
            let stamps = try #require(try await rig.store.notes(meetingID: id)?.lineStamps)
            #expect(stamps.map(\.ms) == [2_000, 3_000, 4_000, 5_000, 268_000])
        }
    }

    /// A part of the transcript is mapped once, when it is final: when every track is chunked past its end, or when
    /// the recording went on long enough that a silent track would have made a chunk by then.
    @Test func aSummaryPartWaitsForTheChunkThatHoldsItsEnd() async throws {
        var script = MeetingIntegrationScript()
        var filler = GardenFiller()
        // Six long lines of yours make most of a part; the seventh starts the next one.
        for (index, start) in [1_000, 4_000, 7_000, 10_000, 13_000, 16_000, 35_000].enumerated() {
            script.say(.me, start, start + 2_000, filler.line("You covered bed \(index + 1) of the planting plan.", count: 21))
        }
        let ben = script.say(.them, 28_000, 32_000, "Ben says the shed keys stay with Cleo until Friday.")
        // Ben puts the call on hold: music on his track from just before his chunk is due, with no pause to cut at.
        script.say(.them, 205_000, 275_000, nil)
        // Meanwhile you read out the seed order for 62 s, so your chunk closes and new lines come in.
        script.say(.me, 205_000, 267_000, "You read out the seed order for the spring beds.")
        let benText = try #require(script.line(ben)?.text)

        try await MeetingIntegrationRig.run(script: script.whisperScript) { rig in
            let summary = SummaryEngine(store: rig.store, scheduler: rig.llm, clock: rig.clock)
            let id = try await rig.newMeeting()
            let transcriber = rig.transcriber()
            rig.start(transcriber)
            var recorder = MeetingIntegrationRecorder(rig: rig, meetingID: id, transcriber: transcriber, spans: script.spans)
            recorder.stepMs = 1_000
            recorder.afterLines = { await summary.transcriptAdvanced(id) }
            try await recorder.record(until: 277_000)
            try await recorder.stop()
            _ = try await summary.finish(id)

            // The first part went out once, after Ben's chunk closed, with his line in it.
            let first = rig.llm.calls("part").filter { $0.key.hasSuffix("/part/0") }
            #expect(first.count == 1)
            #expect(first.allSatisfy { $0.request.user.contains(benText) })
            #expect(rig.llm.kinds == ["part", "part", "summary", "title"])
            let parts = try await rig.store.artifacts(meetingID: id, kind: .part).sorted { ($0.partIndex ?? 0) < ($1.partIndex ?? 0) }
            #expect(parts.map(\.partIndex) == [0, 1] && parts.allSatisfy { SummaryEngine.flag("final", in: $0) })
        }
    }

    /// The recorder holds your frames back while a dictation take runs, so a chunk of yours open when the take
    /// starts closes only after it ends, however long it runs: the notes and the summary wait for it.
    @Test func aLongTakeHoldsTheNotesAndTheSummaryUntilYourLineIsIn() async throws {
        var script = MeetingIntegrationScript()
        var filler = GardenFiller()
        // Six long lines of Ana's make most of a summary part; her seventh starts the next one.
        for (index, start) in [1_000, 4_000, 7_000, 10_000, 13_000, 16_000, 35_000].enumerated() {
            script.say(.them, start, start + 2_000, filler.line("Ana covered bed \(index + 1) of the planting plan.", count: 21))
        }
        // A short line of Ana's in the notes' windows: what they would go out with before your line came in.
        script.say(.them, 20_000, 22_000, "Ana says the tap by the gate drips again.")
        let yours = script.say(.me, 28_000, 32_000, "I will ask the council about the water barrels on Monday.")
        // Ben reads out the seed order much later: his chunk closes while your take still runs.
        script.say(.them, 220_000, 282_000, "Ben read out the seed order for the spring beds.")
        // Just after your line you dictate into another app for over four minutes.
        let take = MeetingIntegrationTake(startMs: 33_000, endMs: 290_000)
        let typed = [(2_000, "Watering rota for the dry weeks"), (3_000, "Water barrel numbers"),
                     (4_000, "Tap pressure in the evening"), (5_000, "Labels for the tool shelves")]
        let yourText = try #require(script.line(yours)?.text)

        try await MeetingIntegrationRig.run(script: script.whisperScript) { rig in
            let summary = SummaryEngine(store: rig.store, scheduler: rig.llm, clock: rig.clock)
            let enhancer = NoteEnhancer(store: rig.store, scheduler: rig.llm, clock: rig.clock)
            let id = try await rig.newMeeting()
            let transcriber = rig.transcriber()
            rig.start(transcriber)
            var recorder = MeetingIntegrationRecorder(rig: rig, meetingID: id, transcriber: transcriber,
                                                      spans: script.spans, takes: [take])
            recorder.stepMs = 1_000
            recorder.afterLines = { await summary.transcriptAdvanced(id) }
            var notes: MeetingNotes?
            var body: [String] = []
            var saved: Int?
            var sent: Int?
            while recorder.positionMs < 297_000 {
                let now = recorder.positionMs + recorder.stepMs
                try await recorder.record(until: now)
                for (ms, text) in typed where ms == now {
                    body.append(text)
                    notes = NoteLineStamps.update(notes, body: body.joined(separator: "\n"), meetingID: id, nowMs: ms,
                                                  at: rig.clock.now())
                    try await rig.store.saveNotes(try #require(notes))
                }
                if saved == nil, try await rig.lines(id).contains(where: { $0.text == yourText }) { saved = now }
                await enhancer.enhanceReady(id)
                if sent == nil, !rig.llm.calls("enhance").isEmpty { sent = now }
            }
            try await recorder.stop()
            _ = try await summary.finish(id)

            // Your line came in when the take ended, and the notes went out once its frames were surely in, with it.
            let end = try #require(take.endMs)
            #expect(saved == end)
            #expect(try #require(sent) >= end)
            let enhanced = rig.llm.calls("enhance")
            #expect(enhanced.count == 1)
            #expect(enhanced.first.map(MeetingIntegrationLLM.itemIDs) == ["L1", "L2", "L3", "L4"])
            #expect(enhanced.first?.request.user.contains(yourText) == true)
            // The first part went out once, after Ben's chunk and yours, with your line in it.
            let first = rig.llm.calls("part").filter { $0.key.hasSuffix("/part/0") }
            #expect(first.count == 1 && first.allSatisfy { $0.request.user.contains(yourText) })
            #expect(rig.llm.kinds.filter { $0 != "enhance" } == ["part", "part", "summary", "title"])
        }
    }

    /// The chunker's longest open chunk is what the engines wait for: the enhancer's ready check and the summary's
    /// final parts both treat audio this old as chunked.
    @Test func noChunkStaysOpenLongerThanTheEnginesWait() throws {
        let config = MeetingChunkerConfig()
        var longest = 0
        // One word on a quiet track, then sound with no pause to cut at (hold music) from around the time the chunk
        // is due.
        for musicMs in [176_000, 180_000, 181_000, 184_000] {
            var chunker = MeetingChunker(meetingID: MeetingID(), track: .them)
            var open: Int?
            var frame = 0
            while open == nil, frame < 20_000 {
                let batch = (frame..<frame + 5).map { index -> VADFrame in
                    let ms = index * 20
                    let voiced = (1_000..<1_400).contains(ms) || (musicMs..<musicMs + 90_000).contains(ms)
                    return VADFrame(rmsDBFS: voiced ? -20 : -120, voiced: voiced)
                }
                let jobs = chunker.append(TrackVADBatch(track: .them, startSample: frame * 320, frames: batch))
                frame += 5
                if let job = jobs.first { open = frame * 20 - job.startMs }
            }
            longest = max(longest, try #require(open))
        }
        #expect(longest > config.wallFlushHardMs + 5_000)
        #expect(longest <= config.longestOpenMs)
        #expect(NoteEnhancer.openChunkMs >= config.longestOpenMs)
        #expect(SummaryEngine.trackLagMs >= config.longestOpenMs)

        // Counted from where the track's frames have reached its chunker: for you, no further than the start of an
        // open take, or of one that ended moments ago.
        let id = MeetingID()
        let open = MeetingMark(meetingID: id, kind: .dictated, track: .me, startMs: 40_000)
        let done = MeetingMark(meetingID: id, kind: .dictated, track: .me, startMs: 10_000, endMs: 12_000)
        let ended = MeetingMark(meetingID: id, kind: .dictated, track: .me, startMs: 200_000, endMs: 298_000)
        #expect(MeetingChunkerConfig.framesReachedMs(.me, recordedMs: 300_000, marks: [done, open]) == 40_000)
        #expect(MeetingChunkerConfig.framesReachedMs(.them, recordedMs: 300_000, marks: [done, open]) == 300_000)
        #expect(MeetingChunkerConfig.framesReachedMs(.me, recordedMs: 300_000, marks: [done]) == 300_000)
        #expect(MeetingChunkerConfig.framesReachedMs(.me, recordedMs: 300_000, marks: [done, ended]) == 200_000)
        #expect(MeetingChunkerConfig.framesReachedMs(.me, recordedMs: 303_000, marks: [done, ended]) == 303_000)

        // A take whose end was never saved: the recorder closed it after 20 minutes, so a minute later (and the
        // release after it) it holds nothing back.
        let limit = 40_000 + 21 * 60_000 + 5_000
        #expect(MeetingChunkerConfig.framesReachedMs(.me, recordedMs: limit - 1, marks: [done, open]) == 40_000)
        #expect(MeetingChunkerConfig.framesReachedMs(.me, recordedMs: limit, marks: [done, open]) == limit)

        // When the frames reach a time: at once, or once the takes before it let theirs go.
        #expect(MeetingChunkerConfig.reachedAt(.them, ms: 100_000, marks: [open]) == 100_000)
        #expect(MeetingChunkerConfig.reachedAt(.me, ms: 30_000, marks: [done, open]) == 30_000)
        #expect(MeetingChunkerConfig.reachedAt(.me, ms: 250_000, marks: [done, ended]) == 303_000)
        #expect(MeetingChunkerConfig.reachedAt(.me, ms: 100_000, marks: [done, open, ended]) == limit)
        for ms in [30_000, 100_000, 250_000, 400_000] {
            let at = MeetingChunkerConfig.reachedAt(.me, ms: ms, marks: [done, open, ended])
            #expect(MeetingChunkerConfig.framesReachedMs(.me, recordedMs: at, marks: [done, open, ended]) >= ms)
            #expect(MeetingChunkerConfig.framesReachedMs(.me, recordedMs: at - 1, marks: [done, open, ended]) < ms
                || at == ms)
        }
    }

    // MARK: - Ask and search

    @Test func askAndSearchTakeAnyQuestion() async throws {
        let talk = PlotTalk()
        try await MeetingIntegrationRig.run(script: talk.script.whisperScript) { rig in
            let id = try await rig.newMeeting("Allotment plots")
            let transcriber = rig.transcriber()
            rig.start(transcriber)
            var recorder = MeetingIntegrationRecorder(rig: rig, meetingID: id, transcriber: transcriber,
                                                      spans: talk.script.spans)
            try await recorder.record(until: talk.endMs)
            try await recorder.stop()
            try await rig.drain(id)
            let lines = try await rig.lines(id)
            #expect(lines.count == talk.script.lines.count)
            // Long enough that Ask sends excerpts, so search picks what goes in.
            #expect(AskEngineContext.tokens(AskEngineContext.lines(lines)) > AskEngine.wholeTranscriptTokens)

            let ask = AskEngine(store: rig.store, scheduler: rig.llm, clock: rig.clock)
            let questions: [(String, String)] = [
                ("Who gets plot 7?", PlotTalk.seven),
                ("What's Ana's view on the shed's roof?", PlotTalk.shed),
                ("Who owns the follow-up on the rain-water tank?", PlotTalk.tank),
                ("What did Ben mean by \"seed swap\"?", PlotTalk.swap),
                ("compost* schedule", PlotTalk.compost),
                ("Budget: how much for paint?", PlotTalk.budget),
                ("(the gate) colour?", PlotTalk.gate),
                ("Is the bake sale on Saturday AND Sunday OR NOT NEAR the school?", PlotTalk.bake),
                ("NEAR(plot 7)", PlotTalk.seven),
            ]
            for (question, expected) in questions {
                let record = try await ask.ask(question, meetingID: id, live: false)
                #expect(record.answer != nil)
                let sent = try #require(rig.llm.calls("ask").last).request.user
                #expect(sent.contains("<excerpts>") && sent.contains(expected), "\(question)")
            }
            #expect(try await rig.store.asks(meetingID: id).count == questions.count)

            // Hub search: every word must be in the line, the last as a prefix; nothing typed is syntax.
            let found: [(String, String)] = [
                ("plot 7", PlotTalk.seven), ("Ana's shed", PlotTalk.shed), ("follow-up", PlotTalk.tank),
                ("\"seed swap\"", PlotTalk.swap), ("compost*", PlotTalk.compost), ("budget: paint", PlotTalk.budget),
                ("(gate)", PlotTalk.gate), ("bake AND sale", PlotTalk.bake), ("Saturday OR Sunday", PlotTalk.bake),
                ("NOT near school", PlotTalk.bake),
            ]
            for (query, expected) in found {
                let line = try #require(lines.first { $0.text.hasPrefix(expected) })
                let hits = try await rig.store.search(query)
                #expect(hits.contains { $0.meetingID == id && $0.source == .transcript && $0.ms == line.startMs }, "\(query)")
            }
            for query in ["\"", "*", ":", "(", ")", "-", "NEAR(", "plot\" OR \"x", "body:plot", "^plot", "plot NOT",
                          "AND", "OR OR", "\"\"\"", "7*", "Ana's\"", "a\u{0}b"] {
                _ = try await rig.store.search(query)
                _ = try await ask.ask(query, meetingID: id, live: false)
            }
        }
    }

    // MARK: - Retention and deletion

    @Test func purgeNeverDeletesAudioStillToBeTranscribed() async throws {
        var script = MeetingIntegrationScript()
        script.say(.them, 1_000, 3_000, "Ana wants the hedge trimmed before the nesting season.")
        script.say(.me, 4_000, 6_000, "I will bring the long shears on Sunday.")
        try await MeetingIntegrationRig.run(script: script.whisperScript) { rig in
            let now = rig.clock.now()
            let week = try await rig.newMeeting("Hedge planning", startedAt: now.addingTimeInterval(-8 * 86_400))
            let month = try await rig.newMeeting("Autumn planning", startedAt: now.addingTimeInterval(-31 * 86_400))
            let transcriber = rig.transcriber()
            for id in [week, month] {
                var recorder = MeetingIntegrationRecorder(rig: rig, meetingID: id, transcriber: transcriber,
                                                          spans: script.spans)
                recorder.settleEachChunk = false
                try await recorder.record(until: 8_000)
                try await recorder.stop()
            }
            var settings = NotetakerSettings()
            settings.audioRetention = .days7
            settings.notesRetention = .days30

            // Both are past their retention, but their chunks are still queued (offline since): nothing goes, under
            // "Delete once transcribed" either.
            let first = try await rig.store.purge(settings: settings, now: now)
            #expect(first.audioDeleted.isEmpty && first.meetingsDeleted.isEmpty)
            #expect(Set(first.keptPending) == [week, month])
            var eager = settings
            eager.audioRetention = .afterTranscript
            let early = try await rig.store.purge(settings: eager, now: now.addingTimeInterval(MeetingRetention.settleDelay))
            #expect(early.audioDeleted.isEmpty && early.meetingsDeleted.isEmpty && Set(early.keptPending) == [week, month])
            for id in [week, month] {
                #expect(try await rig.store.meeting(id)?.audioState == .pcm)
                for track in Track.allCases {
                    #expect(MeetingPCMReader(files: rig.files).sampleCount(id, track) == 8 * MeetingTimeline.sampleRate)
                }
            }

            // Once the backlog is transcribed, the old audio goes, and the month-old meeting with all it holds.
            rig.start(transcriber)
            for id in [week, month] { try await rig.drain(id) }
            let second = try await rig.store.purge(settings: settings, now: now)
            #expect(second.audioDeleted == [week] && second.meetingsDeleted == [month] && second.keptPending.isEmpty)
            #expect(try await rig.store.meeting(week)?.audioState == .deleted)
            #expect(try await rig.lines(week).count == 2)
            for track in Track.allCases {
                #expect(!FileManager.default.fileExists(atPath: rig.files.pcm(week, track).path))
            }
            #expect(try await rig.store.meeting(month) == nil)
            #expect(try await rig.store.chunks(meetingID: month).isEmpty)
            #expect(try await rig.lines(month).isEmpty)
            #expect(!FileManager.default.fileExists(atPath: rig.files.folder(month).path))
        }
    }

    @Test func deletingAMeetingMidWorkDropsItQuietlyAndLeavesNothing() async throws {
        var script = MeetingIntegrationScript()
        script.say(.them, 1_000, 3_000, "Ben has the keys to the polytunnel.")
        script.say(.me, 4_000, 6_000, "I'll water the polytunnel on Friday.")
        let late = script.say(.them, 10_000, 12_000, "Cleo wants a rota for the polytunnel.")
        let other = script.say(.them, 30_000, 32_000, "Dev will sharpen the hoes before spring.")
        try await MeetingIntegrationRig.run(script: script.whisperScript) { rig in
            let id = try await rig.newMeeting("Polytunnel rota")
            let transcriber = rig.transcriber()
            rig.start(transcriber)
            var recorder = MeetingIntegrationRecorder(rig: rig, meetingID: id, transcriber: transcriber,
                                                      spans: script.spans.filter { $0.amplitude != other })
            try await recorder.record(until: 8_000)
            try await recorder.pause(forMs: 1_000)
            try await rig.store.saveNotes(NoteLineStamps.update(nil, body: "Keys for the polytunnel", meetingID: id,
                                                                nowMs: 5_000, at: rig.clock.now()))
            let ask = AskEngine(store: rig.store, scheduler: rig.llm, clock: rig.clock)
            _ = try await ask.ask("Who has the polytunnel keys?", meetingID: id, live: true)

            // Stop with the last chunk out at Groq and Summarize now writing.
            rig.whisper.hold(late)
            recorder.settleEachChunk = false
            try await recorder.record(until: 14_000)
            try await recorder.stop()
            await rig.whisper.arrival(of: late)
            rig.llm.hold("summary")
            let summary = SummaryEngine(store: rig.store, scheduler: rig.llm, clock: rig.clock)
            let writing = Task { try await summary.finish(id, force: true) }
            await rig.llm.arrival(of: "summary")
            let caughtUp = await rig.events.caughtUpCount(id)

            try await rig.store.deleteMeeting(id)
            rig.whisper.release()
            rig.llm.release()
            await #expect(throws: MeetingStoreError.notFound) { try await writing.value }

            // The work is dropped and nothing of the meeting is left.
            #expect(rig.llm.kinds == ["ask", "summary"])
            #expect(try await rig.store.meeting(id) == nil)
            #expect(try await rig.store.chunks(meetingID: id).isEmpty)
            #expect(try await rig.store.segments(meetingID: id, includeHidden: true).isEmpty)
            #expect(try await rig.store.marks(meetingID: id).isEmpty)
            #expect(try await rig.store.notes(meetingID: id) == nil)
            #expect(try await rig.store.artifacts(meetingID: id, kind: nil).isEmpty)
            #expect(try await rig.store.actionItems(meetingID: id).isEmpty)
            #expect(try await rig.store.asks(meetingID: id).isEmpty)
            #expect(try await rig.store.search("polytunnel").isEmpty)
            #expect(try await rig.store.backlogs()[id] == nil)
            #expect(!FileManager.default.fileExists(atPath: rig.files.folder(id).path))
            #expect(try await transcriber.backlog(meetingID: id) == MeetingBacklog())

            // The same transcriber goes on with the next meeting.
            let next = try await rig.newMeeting("Tool care")
            var nextRecorder = MeetingIntegrationRecorder(rig: rig, meetingID: next, transcriber: transcriber,
                                                          spans: script.spans.filter { $0.amplitude == other })
            try await nextRecorder.record(until: 34_000)
            try await nextRecorder.stop()
            try await rig.drain(next)
            #expect(try await rig.lines(next).map(\.text) == [script.line(other)?.text])
            #expect(await rig.events.caughtUpCount(id) == caughtUp)
            #expect(await rig.events.gaps(id).isEmpty)
            #expect(await !rig.events.savedLines(id).contains { $0.text == script.line(late)?.text })
        }
    }

    // MARK: - Crash recovery

    @Test func recoveryAfterACrashResumesWithoutRepeatsOrDictatedWords() async throws {
        var script = MeetingIntegrationScript()
        let early = script.say(.me, 1_000, 4_000, "Morning everyone, the side door code changed last night.")
        let pending = script.say(.them, 2_000, 5_000, "Ana says the new code is on the noticeboard.")
        let walk = script.say(.me, 9_000, 70_000, "I walked the whole site this morning and the beds by the fence are ready.")
        let late = script.say(.them, 20_000, 23_000, "Ben will bring the trays over on the weekend.")
        // A dictation take starts as your long line ends, and the app crashes during it.
        let take = MeetingIntegrationTake(startMs: 70_000, endMs: nil)
        let afterTake = MeetingTimeline.sample(fromMs: take.startMs + 1_000)

        try await MeetingIntegrationRig.run(script: script.whisperScript) { rig in
            let id = try await rig.newMeeting()
            let before = rig.transcriber()
            rig.start(before)
            rig.whisper.hold(pending)
            var recorder = MeetingIntegrationRecorder(rig: rig, meetingID: id, transcriber: before, spans: script.spans,
                                                      takes: [take])
            recorder.settleEachChunk = false
            try await recorder.record(until: 8_000)
            try await recorder.pause(forMs: 2_000)
            await rig.whisper.arrival(of: pending)
            try await recorder.record(until: 76_000)

            // Your long line's chunk was due as the take began, but the recorder holds your frames from the take's
            // start until it ends, so the pause that would close it never reached the chunker: only your first
            // chunk went out.
            #expect(recorder.queued.filter { $0.track == .me }.count == 1)
            try await rig.until {
                let rows = try await rig.store.chunks(meetingID: id).filter { $0.track == .me }
                return rows.count == 1 && rows.allSatisfy { $0.status == .done }
            }
            #expect(try await rig.store.marks(meetingID: id).first { $0.kind == .dictated }?.endMs == nil)

            // The crash: the loop dies with Them's chunk out at Groq; the store keeps it sending and the mark open,
            // and nothing was flushed.
            await rig.stop()
            var stuck = try #require(try await rig.store.chunks(meetingID: id).first { $0.track == .them })
            stuck.status = .sending
            try await rig.store.updateChunk(stuck)
            rig.whisper.release()

            // Recovery at launch, in the app's order: close open marks at the file length, plan each track from its
            // last chunk with the dictated spans silenced, queue, then resume.
            let after = rig.transcriber()
            let reader = MeetingPCMReader(files: rig.files)
            var planned: [ChunkJob] = []
            let live = try await rig.store.liveMeetings()
            #expect(live.map(\.id) == [id])
            for meeting in live {
                let length = Dictionary(uniqueKeysWithValues: Track.allCases.map { ($0, reader.sampleCount(meeting.id, $0)) })
                for mark in try await rig.store.marks(meetingID: meeting.id) where mark.endMs == nil {
                    var closed = mark
                    closed.endMs = ((mark.track.flatMap { length[$0] } ?? length.values.max() ?? 0) + 15) / 16
                    try await rig.store.addMark(closed)
                }
                planned += try await Self.plan(rig, meeting.id, length: length)
                // Without the mark the take would go out as your speech.
                let you = try await rig.store.chunks(meetingID: meeting.id).filter { $0.track == .me }
                let unmarked = try MeetingChunker.plan(meetingID: meeting.id, track: .me, reader: reader,
                                                       fromSample: you.map(\.endSample).max() ?? 0)
                #expect(unmarked.last?.trimMap.pieces.last.map { $0.end > afterTake } == true)
                try await after.enqueue(planned)
                _ = try await rig.store.modifyMeeting(meeting.id) { $0.state = .interrupted }
            }
            // Your long line comes back from the file, its chunk ending at the take; Them's open chunk too.
            #expect(planned.map(\.track) == [.me, .them])
            #expect(planned.first?.trimMap.pieces.last.map { $0.end < afterTake } == true)
            let dictated = try await rig.store.marks(meetingID: id).filter { $0.kind == .dictated }
            #expect(dictated.count == 1 && dictated.first?.endMs == (reader.sampleCount(id, .me) + 15) / 16)

            rig.start(after)
            try await rig.drain(id)
            let lines = try await rig.lines(id)
            #expect(lines.map(\.text) == [early, pending, walk, late].map { script.line($0)?.text })
            #expect(!rig.whisper.heard.contains(MeetingIntegrationScript.dictated))
            // The chunk lost in flight went again; nothing else was sent twice.
            #expect([early, walk, late].map(rig.whisper.uploads(of:)) == [1, 1, 1])
            #expect(rig.whisper.uploads(of: pending) == 2)
            let chunks = try await rig.store.chunks(meetingID: id)
            #expect(chunks.count == 4 && chunks.allSatisfy { $0.status == .done })
            #expect(try await after.backlog(meetingID: id) == MeetingBacklog())
            #expect(try await rig.store.meeting(id)?.pendingSeconds == 0)
            // Recovery run again finds nothing more to plan.
            #expect(try await Self.plan(rig, id, length: Dictionary(uniqueKeysWithValues: Track.allCases.map {
                ($0, reader.sampleCount(id, $0))
            })).isEmpty)
        }
    }

    // MARK: - Budget

    @Test func aMeetingHourLeavesDictationItsReserve() async throws {
        let budget = WhisperBudget()
        let limits = budget.limits
        let start = MeetingSamples.start
        let takes = MeetingBudgetHour.takes
        let chunks = MeetingBudgetHour.chunks()
        #expect((100...120).contains(chunks.count))

        // As the settings allow: You on turbo and Them on v3 (the default), or both tracks on turbo.
        for models in [(me: WhisperModel.turbo, them: WhisperModel.v3), (me: .turbo, them: .turbo)] {
            let quota = QuotaTracker()
            // Dictation used its full hourly reserve before the meeting, a 30 s take every four minutes.
            for minute in stride(from: 0, to: 60, by: 4) {
                await quota.recordWhisper(model: .turbo, audioSeconds: 30, rateLimit: nil,
                                          at: start.addingTimeInterval(Double(minute * 60 - 3_570)))
            }
            var queues = Dictionary(grouping: chunks, by: \.track)
            var blocked: [Track: Date] = [:]
            var dictation = takes.map { start.addingTimeInterval(Double($0 + MeetingBudgetHour.takeMs) / 1_000) }
            var routed: [Track: [WhisperModel]] = [:]
            var last = start
            while true {
                let sends = Track.allCases.compactMap { track -> (Track, Date)? in
                    guard let head = queues[track]?.first else { return nil }
                    return (track, max(head.ready, blocked[track] ?? head.ready))
                }
                let send = sends.min { $0.1 < $1.1 }
                if let take = dictation.first, send.map({ take <= $0.1 }) ?? true {
                    // Dictation never asks the budget: it must always find room under Groq's own limits.
                    let usage = await quota.whisperUsage(model: .turbo, at: take)
                    #expect(usage.billedSecondsLastHour + 30 <= Double(limits.whisperAudioSecondsPerHour))
                    #expect(usage.requestsLastMinute + 1 <= limits.whisperRequestsPerMinute)
                    #expect(usage.requestsToday + 1 <= limits.whisperRequestsPerDay)
                    await quota.recordWhisper(model: .turbo, audioSeconds: 30, rateLimit: nil, at: take)
                    dictation.removeFirst()
                    continue
                }
                guard let (track, at) = send, let chunk = queues[track]?.first else { break }
                var usage: [WhisperModel: WhisperUsage] = [:]
                for model in WhisperModel.allCases { usage[model] = await quota.whisperUsage(model: model, at: at) }
                let preferred = track == .me ? models.me : models.them
                switch budget.route(track: track, billedSeconds: chunk.seconds, preferred: preferred, usage: usage,
                                    localAvailable: false, now: at) {
                case .groq(let model):
                    await quota.recordWhisper(model: model, audioSeconds: chunk.seconds, rateLimit: nil, at: at)
                    let after = await quota.whisperUsage(model: model, at: at)
                    #expect(after.billedSecondsLastHour <= budget.meetingHourSeconds(model) + 0.001)
                    #expect(after.requestsLastMinute <= limits.whisperRequestsPerMinute - budget.reserve.requestsPerMinute)
                    #expect(after.billedSecondsToday <= budget.meetingDaySeconds(model))
                    #expect(after.requestsToday <= limits.whisperRequestsPerDay - budget.reserve.requestsPerDay)
                    routed[track, default: []].append(model)
                    queues[track]?.removeFirst()
                    blocked[track] = nil
                    last = max(last, at)
                case .wait(let until):
                    guard until > at else {
                        Issue.record("a wait that ends at once")
                        return
                    }
                    blocked[track] = until
                case .local:
                    Issue.record("no on-device transcriber was offered")
                    return
                }
            }
            #expect(queues.values.allSatisfy(\.isEmpty) && dictation.isEmpty)
            // A busy two-track hour takes multiple rolling windows even when both models are used.
            #expect(last > start.addingTimeInterval(2 * 3_600))
            #expect(last <= start.addingTimeInterval(4 * 3_600))
            #expect(routed.values.joined().contains(.v3) && routed.values.joined().contains(.turbo))
        }
    }

    @Test func theTranscriberSendsYouToV3WhenOnlyDictationsShareOfTurboIsLeft() async throws {
        var script = MeetingIntegrationScript()
        let line = script.say(.me, 1_000, 4_000, "I will order the potatoes for the far beds this week.")
        let quota = QuotaTracker()
        let start = MeetingSamples.start
        // Dictation used turbo's rolling hour up to the meetings' share: one more meeting second would eat the
        // reserve.
        let budget = WhisperBudget()
        let share = budget.meetingHourSeconds(.turbo)
        for minute in 0..<54 {
            await quota.recordWhisper(model: .turbo, audioSeconds: share / 54, rateLimit: nil,
                                      at: start.addingTimeInterval(Double(minute - 55) * 60))
        }
        try await MeetingIntegrationRig.run(script: script.whisperScript, quota: quota) { rig in
            let id = try await rig.newMeeting()
            let transcriber = rig.transcriber()
            rig.start(transcriber)
            var recorder = MeetingIntegrationRecorder(rig: rig, meetingID: id, transcriber: transcriber, spans: script.spans)
            try await recorder.record(until: 6_000)
            try await recorder.stop()
            try await rig.drain(id)
            #expect(try await rig.lines(id).map(\.text) == [script.line(line)?.text])
            #expect(rig.whisper.uploads.map(\.model) == [.v3])
            let turbo = await quota.whisperUsage(model: .turbo, at: rig.clock.now())
            #expect(abs(turbo.billedSecondsLastHour - share) < 0.001)
            #expect(await quota.whisperUsage(model: .v3, at: rig.clock.now()).requestsLastHour == 1)
        }
    }

    // MARK: - Helpers

    private static func gap(in items: [TranscriptItem]) -> ChunkID? {
        for item in items {
            if case .gap(let chunk, .them, _, _) = item { return chunk }
        }
        return nil
    }

    private static func lineTexts(_ item: TranscriptItem) -> [String]? {
        guard case .turn(let turn) = item else { return nil }
        return turn.lines.map(\.text)
    }

    /// Each track planned from its last stored chunk with the dictated spans silenced, as recovery does.
    private static func plan(_ rig: MeetingIntegrationRig, _ id: MeetingID, length: [Track: Int]) async throws -> [ChunkJob] {
        let reader = MeetingPCMReader(files: rig.files)
        let marks = try await rig.store.marks(meetingID: id)
        let chunks = try await rig.store.chunks(meetingID: id)
        var planned: [ChunkJob] = []
        for track in Track.allCases {
            let silenced = marks.filter { $0.kind == .dictated && ($0.track ?? track) == track }
                .map { $0.sampleRange(openEnd: length[track] ?? 0) }
            planned += try MeetingChunker.plan(meetingID: id, track: track, reader: reader,
                                               fromSample: chunks.filter { $0.track == track }.map(\.endSample).max() ?? 0,
                                               silenced: silenced)
        }
        return planned
    }
}

// MARK: - Synthetic meetings

/// Garden chat that fills the transcript: sentences with none of the words the plot meeting is searched for. Each
/// line takes the next sentences in turn, so neighbouring lines of up to 13 sentences share none (and are never read
/// as echo).
private struct GardenFiller {
    static let sentences = [
        "The raised beds along the north fence need fresh soil before the first sowing of the year.",
        "Volunteers on the Tuesday shift asked for clearer labels on the tool shelves by the door.",
        "The barrels filled up twice last month, so the watering can stay light for a while.",
        "Several neighbours offered spare plants, mostly tomatoes, beans and trays of lettuce.",
        "The path by the herb spiral is uneven and someone almost tripped there on the open day.",
        "Bees have been busy around the lavender, which bodes well for the fruit trees this year.",
        "The kids from the youth club want their own small bed where they can watch it grow.",
        "Our library of donated packets has more squash than anything else this spring.",
        "The bench by the pond needs sanding and a coat of oil before people sit there again.",
        "Slugs ate most of the early lettuce, so copper tape is on the list for the next order.",
        "The noticeboard is full of old flyers and should be cleared before the fair notices go up.",
        "Two of the fruit trees need pruning and the ladder has a loose rung that worries everyone.",
        "The leaf bays sit too close to the fence and the neighbours mentioned the smell last summer.",
        "Pressure at the far tap drops in the evening, probably because everyone uses the hose at once.",
        "We still have half a pallet of wood chips that could go on the paths around the beds.",
        "The greenhouse door sticks in damp weather, which makes it hard to close properly at night.",
        "A local cafe offered coffee grounds every week, which would help the soil a great deal.",
        "The strawberry patch spread into the path again and needs edging before it flowers.",
        "Some members have not visited since autumn and their beds are full of weeds by now.",
        "The wildflower strip by the road came back well and people keep stopping to look at it.",
        "The hose reel by the greenhouse is cracked and leaks every time someone turns it on.",
        "Frost cloth from last winter is folded in the cupboard and looks fine to use again.",
        "The bird feeders need refilling more often now that the blue tits have found them.",
        "A few members asked whether the club could run a pruning workshop in the spring.",
        "The worm bin is thriving and could supply castings for the pots on the terrace.",
        "Our wheelbarrow tyre is flat again and a solid tyre might save everyone the bother.",
    ]

    private var next = 0

    /// `key` and then the next `count` sentences.
    mutating func line(_ key: String, count: Int) -> String {
        defer { next += count }
        return ([key] + (0..<count).map { Self.sentences[(next + $0) % Self.sentences.count] }).joined(separator: " ")
    }
}

/// A garden committee meeting long enough for two summary parts: twenty long lines (about 3,900 tokens, so the
/// first eighteen make a part), a pause, six more.
private struct GardenTalk {
    static let task = "order new hose fittings from the hardware shop"
    static let decision = "We agreed the open day moves to the first weekend of May."
    /// When your action item was said.
    static let actionMs = 10_000

    var script = MeetingIntegrationScript()

    init() {
        let topics = ["the tool inventory", "the pond edge", "the fruit cage", "the leaf mould", "the beehive visit",
                      "the youth club bed", "the open day", "the soil delivery", "the herb spiral", "the bench repair",
                      "the bird feeders", "the frost cloth", "the greenhouse door", "the path edging", "the noticeboard",
                      "the strawberry patch", "the worm bin", "the wildflower strip", "the wheelbarrow", "the hose reel",
                      "the pruning workshop", "the lettuce trays", "the squash packets", "the copper tape",
                      "the wood chips", "the coffee grounds"]
        var filler = GardenFiller()
        for index in 0..<26 {
            let track: Track = index % 2 == 0 ? .them : .me
            let start = index < 20 ? 1_000 + index * 3_000 : 62_000 + (index - 20) * 3_000
            let text: String
            switch index {
            case 3: text = "I'll " + Self.task + "."
            case 6: text = Self.decision
            default:
                let key = track == .them ? "Ana went through \(topics[index]) next." : "You added a point on \(topics[index])."
                text = filler.line(key, count: 8)
            }
            script.say(track, start, start + 2_000, text)
        }
    }

    /// Records the meeting through a pause into a stop, with the summary told of each new chunk of lines as the
    /// app does; `paused` sees the kinds of the calls made by the pause.
    func record(_ rig: MeetingIntegrationRig, summary: SummaryEngine,
                paused: ([String]) -> Void) async throws -> MeetingID {
        let id = try await rig.newMeeting()
        let transcriber = rig.transcriber()
        rig.start(transcriber)
        var recorder = MeetingIntegrationRecorder(rig: rig, meetingID: id, transcriber: transcriber, spans: script.spans)
        recorder.afterLines = { await summary.transcriptAdvanced(id) }
        try await recorder.record(until: 61_000)
        try await recorder.pause(forMs: 30_000)
        paused(rig.llm.kinds)
        try await recorder.record(until: 82_000)
        try await recorder.stop()
        return id
    }
}

/// An allotment meeting whose lines Ask and the Hub search for: twenty plot handovers and the lines the hostile
/// questions are about, all long enough that Ask sends excerpts. Plot 7's line comes first, is the longest, and
/// is said more than 30 s before any other plot line, so a search for "plot" alone ranks it last and the excerpts
/// around the other plots never reach it: only its number finds it.
private struct PlotTalk {
    static let seven = "Plot 7 goes to Ben, who wants the sunny corner by the hedge."
    static let shed = "Ana's shed roof needs new felt before the wet weather."
    static let tank = "Cleo owns the follow-up on the rain-water tank order."
    static let swap = "Ben wants a seed swap table at the fair."
    static let compost = "The compost schedule moves to the weekend from next month."
    static let budget = "The paint budget is ninety pounds for the benches."
    static let gate = "Ben will paint the gate dark green next week."
    static let bake = "Ana and Ben run the bake sale on Saturday or Sunday, not near the school."

    var script = MeetingIntegrationScript()
    var endMs = 0

    init() {
        let names = ["Ana", "Cleo", "Dev", "Eli", "Fay"]
        var filler = GardenFiller()
        var said = [(1_000, filler.line(Self.seven, count: 8))]
        for (offset, key) in [Self.shed, Self.tank, Self.swap, Self.compost, Self.budget, Self.gate, Self.bake].enumerated() {
            said.append((3_000 + offset * 2_000, filler.line(key, count: 6)))
        }
        for (offset, plot) in (1...20).filter({ $0 != 7 }).enumerated() {
            let key = "Plot \(plot) goes to \(names[plot % names.count]) for the season."
            said.append((35_000 + offset * 2_000, filler.line(key, count: 6)))
        }
        for (index, (start, text)) in said.enumerated() {
            script.say(index % 2 == 0 ? .them : .me, start, start + 1_000, text)
        }
        endMs = (said.last?.0 ?? 0) + 4_000
    }
}

/// A worst-case meeting hour for the budget: both tracks have sound nearly all the time (speakers, no headphones),
/// and you dictate a 30 s take every 3 minutes, which the recorder forces unvoiced on your track (holding your frames
/// until the take ends). Its chunks come from the real chunker, fed the frames the track processor would give it.
private enum MeetingBudgetHour {
    static let takeMs = 30_000
    static let takes = (0..<20).map { 60_000 + $0 * 180_000 }

    struct Chunk {
        var track: Track
        var ready: Date
        var seconds: Double
    }

    static func chunks() -> [Chunk] {
        let id = MeetingID()
        let frames = 3_600_000 / 20
        var out: [Chunk] = []
        for track in Track.allCases {
            var chunker = MeetingChunker(meetingID: id, track: track)
            var frame = 0
            while frame < frames {
                let batch = (frame..<min(frames, frame + 50)).map { index -> VADFrame in
                    let ms = index * 20
                    var voiced = ms % 8_000 < 7_500
                    if track == .me, ms >= 60_000, (ms - 60_000) % 180_000 < takeMs, (ms - 60_000) / 180_000 < 20 {
                        voiced = false
                    }
                    return VADFrame(rmsDBFS: voiced ? -24 : -120, voiced: voiced)
                }
                frame += batch.count
                var readyMs = frame * 20
                if track == .me, let take = takes.first(where: { $0 < readyMs && readyMs <= $0 + takeMs }) {
                    readyMs = take + takeMs
                }
                let ready = MeetingSamples.start.addingTimeInterval(Double(readyMs) / 1_000)
                for job in chunker.append(TrackVADBatch(track: track, startSample: (frame - batch.count) * 320,
                                                        frames: batch)) {
                    out.append(Chunk(track: track, ready: ready, seconds: job.uploadSeconds))
                }
            }
            if let job = chunker.flush() {
                out.append(Chunk(track: track, ready: MeetingSamples.start.addingTimeInterval(3_600),
                                 seconds: job.uploadSeconds))
            }
        }
        return out
    }
}
