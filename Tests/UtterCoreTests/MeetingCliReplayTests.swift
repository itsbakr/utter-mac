import Foundation
import Testing
@testable import UtterCore

/// `yapnip-cli meeting replay`'s pure parts: the call lines, the chunk plan, the turn check against a synthetic
/// meeting's turns, the transcript lines with their lag, and the report's text and JSON.
@Suite struct MeetingCliReplayTests {
    private let meetingID = MeetingID()

    private func line(_ id: Int64, _ track: Track, _ startMs: Int, _ endMs: Int, _ text: String,
                      hidden: SegmentHidden? = nil) -> TranscriptSegment {
        TranscriptSegment(id: id, meetingID: meetingID, chunkID: ChunkID(), track: track, startMs: startMs,
                          endMs: endMs, text: text, hidden: hidden)
    }

    /// A 220 Hz tone whose RMS is about -20 dBFS.
    private static func tone(seconds: Double) -> [Int16] {
        (0..<Int(seconds * 16_000)).map { Int16((4_634 * sin(2 * .pi * 220 * Double($0) / 16_000)).rounded()) }
    }

    private static func silence(seconds: Double) -> [Int16] { [Int16](repeating: 0, count: Int(seconds * 16_000)) }

    // MARK: Calls

    @Test func failedCallsShowTheStatusNeverTheMessage() {
        #expect(MeetingCliCall.status(for: GroqError.rateLimited(retryAfter: 12)) == "429, retry after 12 s")
        #expect(MeetingCliCall.status(for: GroqError.rateLimited(retryAfter: nil)) == "429")
        #expect(MeetingCliCall.status(for: GroqError.badRequest(status: 413, message: "Ana's notes")) == "HTTP 413")
        #expect(MeetingCliCall.status(for: GroqError.server(status: 503)) == "HTTP 503")
        #expect(MeetingCliCall.status(for: GroqError.transport("lost")) == "network error")
        #expect(MeetingCliCall.status(for: GroqError.unauthorized) == "401, key rejected")
        #expect(MeetingCliCall.status(for: GroqError.timeout) == "timeout")
        #expect(MeetingCliCall.status(for: CancellationError()) == "cancelled")
        #expect(MeetingCliCall.status(for: SummaryError.malformed) == "failed")
    }

    @Test func callLinesNameTheModelTheBillAndTheStatus() {
        let whisper = MeetingCliCall(service: .whisper, model: "whisper-large-v3", audioSeconds: 6.25,
                                     billedSeconds: 10, status: "ok", ok: true, ms: 1_204)
        #expect(whisper.line.hasPrefix("whisper  whisper-large-v3"))
        #expect(whisper.line.contains("6.3 s audio, billed 10 s") && whisper.line.hasSuffix("ok  1,204 ms"))
        let chat = MeetingCliCall(service: .chat, model: "openai/gpt-oss-120b", prompt: "final_summary", json: true,
                                  promptTokens: 2_310, completionTokens: 640, status: "ok", ok: true, ms: 5_020)
        #expect(chat.line.contains("final_summary, json, 2,310 + 640 tokens") && chat.line.hasSuffix("ok  5,020 ms"))
        let refused = MeetingCliCall(service: .chat, model: "openai/gpt-oss-20b", prompt: "title", json: false,
                                     status: "429, retry after 4 s", ok: false, ms: 80)
        #expect(refused.line.contains("title, markdown") && refused.line.contains("429, retry after 4 s"))
    }

    @Test func totalsCountBilledSecondsAndTokens() {
        let calls = [
            MeetingCliCall(service: .whisper, model: "whisper-large-v3-turbo", audioSeconds: 3, billedSeconds: 10,
                           status: "ok", ok: true, ms: 1),
            MeetingCliCall(service: .whisper, model: "whisper-large-v3", audioSeconds: 31.5, status: "timeout",
                           ok: false, ms: 1),
            MeetingCliCall(service: .chat, model: "openai/gpt-oss-20b", promptTokens: 900, completionTokens: 100,
                           status: "ok", ok: true, ms: 1),
        ]
        let totals = MeetingCliCall.totals(calls)
        #expect(totals == MeetingCliCall.Totals(whisper: 2, chat: 1, billedSeconds: 10, tokens: 1_000))
        #expect(totals.calls == 3)
        #expect(MeetingCliCall.totalsLine(calls, maxCalls: 14)
            == "Groq calls: 2 Whisper (billed 10 s), 1 chat (1,000 tokens), 3 of --max-calls 14")
    }

    // MARK: The plan

    @Test func thePlanClosesChunksWhereTheRecorderWould() throws {
        // You: 1 s of silence, 65 s of speech, 2 s of silence, 5 s of speech, 1 s of silence. Them: silence.
        let me = Self.silence(seconds: 1) + Self.tone(seconds: 65) + Self.silence(seconds: 2) + Self.tone(seconds: 5)
            + Self.silence(seconds: 1)
        let plan = MeetingCliReplayPlan(meetingID: meetingID,
                                        tracks: [.me: PCMAudio(samples: me),
                                                 .them: PCMAudio(samples: Self.silence(seconds: 74))])
        #expect(plan.durationMs == 74_000)
        #expect(plan.voicedMs[.them] == 0)
        #expect(abs((plan.voicedMs[.me] ?? 0) - 70_000) <= 500)
        try #require(plan.chunks.count == 2)
        let (first, last) = (plan.chunks[0], plan.chunks[1])
        #expect(first.job.track == .me && first.job.meetingID == meetingID && first.job.status == .pending)
        // Due at 60 s of speech, closed by the pause after it, in the batch that saw the pause.
        #expect(first.readyMs > 66_000 && first.readyMs < 67_500 && first.readyMs % 100 == 0)
        #expect(first.job.endMs <= first.readyMs)
        // The rest closes at the end of the audio, as at stop.
        #expect(last.readyMs == 74_000 && last.job.startMs >= first.job.endMs)
        // 5.1 s of voice (100 ms of hangover) and 300 ms of padding on each side.
        #expect((5_100...6_000).contains(last.job.voicedMs))
    }

    @Test func thePlanMakesTheChunksTheFilesMake() throws {
        // The recorder's batches and a crash recovery's read of the file give the same chunks.
        var samples: [Int16] = []
        for index in 0..<14 {
            samples += Self.tone(seconds: Double(3 + index % 4)) + Self.silence(seconds: 0.3 + Double(index % 3) * 0.4)
        }
        let plan = MeetingCliReplayPlan(meetingID: meetingID, tracks: [.them: PCMAudio(samples: samples)])
        let folder = FileManager.default.temporaryDirectory.appending(path: "yapnip-cli-plan-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = MeetingFiles(base: folder)
        try files.ensureFolder(meetingID)
        try samples.map(\.littleEndian).withUnsafeBytes { Data($0) }.write(to: files.pcm(meetingID, .them))
        let fromFile = try MeetingChunker.plan(meetingID: meetingID, track: .them, reader: MeetingPCMReader(files: files),
                                               fromSample: 0)
        #expect(plan.chunks.count >= 2)
        #expect(plan.chunks.map(\.job.trimMap) == fromFile.map(\.trimMap))
        #expect(plan.chunks.map(\.job.startSample) == fromFile.map(\.startSample))
        #expect(plan.chunks.map(\.job.voicedMs) == fromFile.map(\.voicedMs))
    }

    // MARK: Answers

    @Test func answersFindTheirChunkAndRoundTrip() throws {
        let map = TrimMap(pieces: [TrimMap.Piece(start: 16_000, count: 48_000),
                                   TrimMap.Piece(start: 160_000, count: 32_000)], gapSamples: 4_800)
        let them = ChunkJob(meetingID: meetingID, track: .them, startSample: 0, endSample: 240_000, trimMap: map,
                            voicedMs: 5_000)
        let me = ChunkJob(meetingID: meetingID, track: .me, startSample: 0, endSample: 240_000, trimMap: map,
                          voicedMs: 5_000)
        let other = ChunkJob(meetingID: meetingID, track: .me, startSample: 240_000, endSample: 480_000,
                             trimMap: TrimMap(pieces: [TrimMap.Piece(start: 250_000, count: 40_000)], gapSamples: 4_800),
                             voicedMs: 2_000)
        let chunks = [them, me, other]
        func request(_ chunk: ChunkJob) -> TranscriptionRequest {
            TranscriptionRequest(audio: EncodedAudio(data: Data([1]), format: .flac, duration: chunk.uploadSeconds),
                                 model: .v3, prompt: nil, timeout: 10, responseFormat: .verboseJSON,
                                 wordTimestamps: true)
        }
        let response = TranscriptionResponse(
            text: " Ship it. Then test.", model: .v3, latency: 0.4, rateLimit: nil,
            segments: [WhisperSegment(start: 0, end: 5.1, text: " Ship it. Then test.")],
            words: [WhisperWord(text: "Ship", start: 0.3, end: 0.6), WhisperWord(text: "it", start: 0.6, end: 0.9),
                    WhisperWord(text: "Then", start: 3.6, end: 3.9), WhisperWord(text: "test", start: 3.9, end: 4.4)])
        // Two chunks upload the same length: answers go to them in turn.
        var answers: [MeetingCliAnswers.Answer] = []
        for chunk in [them, me, other] {
            let found = try #require(MeetingCliAnswers.chunk(for: request(chunk), in: chunks, answered: answers))
            answers.append(MeetingCliAnswers.Answer(found, response: response))
        }
        #expect(answers.map(\.track) == [.them, .me, .me] && answers.map(\.startSample) == [0, 0, 240_000])
        #expect(MeetingCliAnswers.chunk(for: request(me), in: chunks, answered: answers) == nil)
        #expect(answers[0].trimMap == map && answers[0].words?.count == 4 && answers[0].model == .v3)

        let file = MeetingCliAnswers(answers: answers.reversed())
        let read = try MeetingCliAnswers.read(try file.data())
        // In time order, You first at the same time.
        #expect(read.answers.map(\.track) == [.me, .them, .me])
        #expect(read.answers.map(\.startSample) == [0, 0, 240_000])
        #expect(read.answers[1] == answers[0])
        #expect(throws: MeetingCliUsageError.self) { try MeetingCliAnswers.read(Data(#"{"turns":[]}"#.utf8)) }
    }

    // MARK: Turns

    private let turns = [
        MeetingCliTurns.Turn(track: .me, speaker: "Ana", startMs: 1_000, endMs: 6_000),
        MeetingCliTurns.Turn(track: .them, speaker: "Ben", startMs: 6_800, endMs: 12_000),
        MeetingCliTurns.Turn(track: .me, speaker: "Ana", startMs: 13_000, endMs: 16_000),
        MeetingCliTurns.Turn(track: .them, speaker: "Ben", startMs: 17_000, endMs: 20_000),
    ]

    @Test func theTurnsFileIsWhatTheScriptWrites() throws {
        let json = """
            {"durationMs": 21000, "echo": false, "turns": [
              {"track": "me", "speaker": "Ana", "startMs": 1000, "endMs": 6000, "text": "Shall we book the hall?"},
              {"track": "them", "speaker": "Ben", "startMs": 6800, "endMs": 12000}
            ]}
            """
        let file = try MeetingCliTurns.read(Data(json.utf8))
        #expect(file.durationMs == 21_000 && file.echo == false)
        #expect(file.turns == [
            MeetingCliTurns.Turn(track: .me, speaker: "Ana", startMs: 1_000, endMs: 6_000, text: "Shall we book the hall?"),
            MeetingCliTurns.Turn(track: .them, speaker: "Ben", startMs: 6_800, endMs: 12_000),
        ])
        #expect(throws: MeetingCliUsageError.self) { try MeetingCliTurns.read(Data(#"{"turns": []}"#.utf8)) }
        #expect(throws: MeetingCliUsageError.self) { try MeetingCliTurns.read(Data("[1, 2]".utf8)) }
    }

    @Test func eachTurnNeedsALineOnItsTrackNearItsStart() {
        let segments = [
            // Ana's two turns came in one chunk with Ben's turn trimmed out, and Whisper made them one line.
            line(1, .me, 1_240, 15_800, "Shall we book the community hall for Saturday? I will print the flyers."),
            line(2, .them, 6_300, 11_800, "Yes, I can call them tomorrow morning."),
            line(4, .them, 17_300, 19_900, "Great, then magazines are the open question."),
            // An echo of Ben on You that was hidden, and one that was not.
            line(5, .me, 6_420, 8_000, "Yes, I can call them", hidden: .echo),
            line(6, .me, 9_000, 10_500, "tomorrow morning"),
        ]
        let check = MeetingCliTurnCheck.check(turns, segments: segments)
        #expect(check.rows.map(\.offsetMs) == [240, -500, nil, 300])
        #expect(check.rows.map(\.merged) == [false, false, true, false])
        #expect(check.matched == 3 && check.medianOffsetMs == 300 && check.worstOffsetMs == 500)
        #expect(check.strays == [MeetingCliTurnCheck.Stray(track: .me, startMs: 9_000, endMs: 10_500,
                                                          text: "tomorrow morning")])
        #expect(check.text.hasPrefix("turns    3 of 4 have a line on their track starting within 1 s; "
            + "offsets median 0.3 s, worst 0.5 s"))
        #expect(check.text.contains("turn 3, You at 0:13: no line of its own (joined to the line before)"))
        #expect(check.text.contains("stray [0:09] You: tomorrow morning (no You turn there)"))
    }

    @Test func aLineOfItsOwnCanStartTooEarlyOrTooLate() {
        let segments = [
            line(1, .me, 1_100, 5_900, "Shall we book the hall?"),
            line(2, .them, 6_900, 11_700, "Yes, I can call them tomorrow morning."),
            // Ana's second line begins late. Whisper began Ben's second line where his first ended, a moment before
            // his first turn did, and the pause between his turns was cut from the upload.
            line(3, .me, 14_500, 16_000, "Then I will print the flyers."),
            line(4, .them, 11_700, 19_900, "Great, then magazines are the open question."),
        ]
        let check = MeetingCliTurnCheck.check(turns, segments: segments)
        #expect(check.rows.map(\.offsetMs) == [100, 100, 1_500, -5_300])
        #expect(check.rows.map(\.merged) == [false, false, false, false])
        #expect(check.matched == 2 && check.medianOffsetMs == 100 && check.worstOffsetMs == 100)
        #expect(check.text.hasPrefix("turns    2 of 4 have a line on their track starting within 1 s; "
            + "offsets median 0.1 s, worst 0.1 s"))
        #expect(check.text.contains("turn 3, You at 0:13: its line starts 1.5 s late, at 0:14"))
        #expect(check.text.contains("turn 4, Them at 0:17: its line starts 5.3 s early, at 0:11"))
        #expect(check.strays.isEmpty)

        // A line that one turn starts is never also the next turn's own: here Whisper joined Ana's short turn and
        // the one after it.
        let short = [
            MeetingCliTurns.Turn(track: .me, speaker: "Ana", startMs: 1_000, endMs: 1_600),
            MeetingCliTurns.Turn(track: .me, speaker: "Ana", startMs: 2_400, endMs: 6_000),
        ]
        let joined = MeetingCliTurnCheck.check(short, segments: [line(5, .me, 1_100, 6_000, "Yes. Then the flyers.")])
        #expect(joined.rows.map(\.offsetMs) == [100, nil] && joined.rows.map(\.merged) == [false, true])
    }

    @Test func aLineOnTheWrongTrackDoesNotCount() {
        let segments = [line(1, .them, 1_000, 5_000, "Shall we book the hall?")]
        let check = MeetingCliTurnCheck.check(Array(turns.prefix(1)), segments: segments, toleranceMs: 1_000)
        #expect(check.matched == 0 && check.rows.first?.merged == false)
        #expect(check.strays.count == 1 && check.medianOffsetMs == nil)
        #expect(check.text.contains("turn 1, You at 0:01: no line on its track near it"))
    }

    // MARK: The transcript

    @Test func linesFollowTheAssembledTranscriptWithLagAndGaps() {
        let segments = [
            line(1, .me, 1_000, 4_000, "Shall we book the hall?"),
            line(2, .them, 4_500, 9_000, "Yes, Saturday works."),
            line(3, .me, 4_600, 5_200, "Yes, Saturday", hidden: .echo),
            line(4, .them, 9_500, 12_000, "I will call them."),
        ]
        let failed = ChunkJob(meetingID: meetingID, track: .them, startSample: 31_000 * 16, endSample: 62_000 * 16,
                              trimMap: .whole(start: 31_000 * 16, count: 31_000 * 16), voicedMs: 20_000,
                              status: .failed, attempts: 5, failure: "timeout")
        let items = TranscriptAssembler.items(segments: segments, marks: [], chunks: [failed], showHidden: true)
        let lines = MeetingCliReplayReport.lines(items, savedAtMs: [1: 6_500, 2: 12_000, 4: 12_000])
        #expect(lines.map(\.text) == ["Shall we book the hall?", "Yes, Saturday works.", "Yes, Saturday",
                                      "I will call them.", "Couldn't transcribe 0:31 to 1:02."])
        #expect(lines.map(\.label) == ["You", "Them", "You", "Them", "Them"])
        #expect(lines.map(\.lagSeconds) == [2.5, 3, nil, 0, nil])
        #expect(lines[2].hidden == .echo && lines[4].gap == true && lines[0].gap == nil)

        var report = MeetingCliReplayReport(realtime: true, audio: [], durationMs: 62_000, maxCalls: 20,
                                            summarize: false, chunks: [])
        report.lines = lines
        #expect(report.lag == [
            MeetingCliReplayReport.Lag(track: .me, lines: 1, medianSeconds: 2.5, worstSeconds: 2.5),
            MeetingCliReplayReport.Lag(track: .them, lines: 2, medianSeconds: 1.5, worstSeconds: 3),
        ])
    }

    // MARK: The report

    private func report() -> MeetingCliReplayReport {
        let job = ChunkJob(meetingID: meetingID, track: .them, startSample: 0, endSample: 32_000 * 16,
                           trimMap: .whole(start: 0, count: 31_000 * 16), voicedMs: 30_000, status: .done,
                           engine: .groq, model: .v3, billedSeconds: 31, attempts: 0)
        var report = MeetingCliReplayReport(
            realtime: false,
            audio: [.init(track: .me, file: "me.wav", seconds: 150, voicedSeconds: 61.2),
                    .init(track: .them, file: "them.wav", seconds: 150, voicedSeconds: 80)],
            durationMs: 150_000, maxCalls: 14, summarize: true,
            chunks: [.init(job, readyMs: 32_400, lines: 2)])
        report.calls = [MeetingCliCall(service: .whisper, model: "whisper-large-v3", audioSeconds: 31,
                                       billedSeconds: 31, status: "ok", ok: true, ms: 900)]
        report.lines = [.init(track: .them, label: "Them", startMs: 1_000, endMs: 4_000, text: "Shall we start?")]
        report.segments = [line(1, .them, 1_000, 4_000, "Shall we start?")]
        report.transcriptSeconds = 4.2
        report.summary = MeetingCliSummary(
            title: "Riverside book swap", markdown: "**TL;DR** The swap moves to the community hall.",
            actionItems: [ActionItem(meetingID: meetingID, taskKey: "flyers", text: "Print the flyers", owner: "Ana",
                                     verified: false)],
            seconds: 6.4)
        return report
    }

    @Test func callsArePlannedPerChunkAndForTheSummary() {
        #expect(MeetingCliReplayReport.summaryCalls(durationMs: 150_000) == 2)
        #expect(MeetingCliReplayReport.summaryCalls(durationMs: 600_000) == 2)
        #expect(MeetingCliReplayReport.summaryCalls(durationMs: 1_500_000) == 5)
        var report = report()
        #expect(report.plannedCalls == 3)
        report.summarize = false
        #expect(report.plannedCalls == 1)
    }

    @Test func theTextShowsThePlanTheChunksTheTranscriptAndTheSummary() {
        let report = report()
        #expect(report.header.contains("You      me.wav            150 s, voiced 61.2 s"))
        #expect(report.header.contains("plan     1 chunk (You 0, Them 1) with 31 s to upload; 3 calls if nothing "
            + "fails, of --max-calls 14"))
        #expect(report.header.hasSuffix("mode     fast: every chunk is queued at once"))
        let body = report.body
        #expect(body.contains("  Them  0:00 to 0:32    upload 31 s     v3     billed 31 s     done, 2 lines"))
        #expect(body.contains("  [0:01] Them: Shall we start?"))
        #expect(body.contains("done     the transcript was complete 4.2 s after the start"))
        #expect(body.contains("summary  Riverside book swap, written in 6.4 s"))
        #expect(body.contains("action items  0 of 1 verified against the transcript\n  unverified: Print the flyers"))
        #expect(body.hasSuffix("Groq calls: 1 Whisper (billed 31 s), 0 chat (0 tokens), 1 of --max-calls 14"))
    }

    @Test func theJSONIsTheReportWithItsLagAndTotals() throws {
        let report = report()
        let data = try report.json()
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["lag"] != nil && object["chunks"] != nil && object["segments"] != nil)
        let totals = try #require(object["totals"] as? [String: Any])
        #expect(totals["whisper"] as? Int == 1 && totals["billedSeconds"] as? Double == 31)
        #expect(try JSONDecoder().decode(MeetingCliReplayReport.self, from: data) == report)
    }
}
