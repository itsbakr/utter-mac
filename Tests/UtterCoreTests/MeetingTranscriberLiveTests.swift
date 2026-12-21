import Foundation
import Synchronization
import Testing
@testable import UtterCore

/// Opt-in (UTTER_LIVE_TESTS=1): two whisper-large-v3 calls on Groq, one per track. The speech is made with `say`
/// into a temporary folder at test time and deleted after; no audio is kept.
@Suite(.enabled(if: LiveKey.enabled)) struct MeetingTranscriberLiveTests {
    @Test func trimmedChunksComeBackInMeetingTime() async throws {
        let key = try #require(LiveKey.groq())
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("utter-live-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        // Them: two sentences 8 s apart, which the trim map cuts to 0.9 s of silence.
        let ana = try spoken("Ana will review the launch plan on Thursday.", in: folder)
        let ben = try spoken("Ben is sending the budget numbers tomorrow morning.", in: folder)
        let them = silence(2) + ana + silence(8) + ben + silence(2)
        // You: three sentences, the middle one dictated into another app while the meeting records.
        let design = try spoken("I can take the design review next week.", in: folder)
        let dictated = try spoken("Remind me to water the plants tonight.", in: folder)
        let friday = try spoken("Let us meet again on Friday.", in: folder)
        let pause = silence(0.8)
        let me = silence(1) + design + pause + dictated + pause + friday + silence(1)

        let meetingID = MeetingID()
        let files = MeetingFiles(base: folder.appendingPathComponent("Meetings", isDirectory: true))
        try writePCM(them, files: files, meetingID: meetingID, track: .them)
        try writePCM(me, files: files, meetingID: meetingID, track: .me)
        let reader = MeetingPCMReader(files: files)
        let themChunks = try MeetingChunker.plan(meetingID: meetingID, track: .them, reader: reader, fromSample: 0)
        let meChunks = try MeetingChunker.plan(meetingID: meetingID, track: .me, reader: reader, fromSample: 0)
        let themChunk = try #require(themChunks.first)
        let meChunk = try #require(meChunks.first)
        #expect(themChunks.count == 1 && meChunks.count == 1)
        #expect(themChunk.trimMap.pieces.count == 2 && themChunk.uploadSeconds < 10)

        let store = InMemoryMeetingStore(meetings: [MeetingSamples.meeting("Launch planning", id: meetingID)])
        let dictationStart = MeetingTimeline.ms(fromSample: 16_000 + design.count + pause.count)
        try await store.addMark(MeetingMark(meetingID: meetingID, kind: .dictated, track: .me, startMs: dictationStart,
                                            endMs: dictationStart + MeetingTimeline.ms(fromSample: dictated.count)))
        let groq = Recorder(client: GroqClient(apiKey: { key }), cap: 4)
        let quota = QuotaTracker()
        let options = MeetingTranscriberOptions(themModel: .v3, meModel: .v3,
                                                context: [meetingID: "Meeting: Launch planning. With Ana and Ben."])
        let transcriber = MeetingTranscriber(store: store, whisper: groq, quota: quota, reader: reader, options: options)
        try await transcriber.enqueue([themChunk, meChunk])
        let loop = Task { await transcriber.run() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(120))
        while ContinuousClock.now < deadline, !groq.stopped {
            if await store.chunkRows.allSatisfy({ $0.status.isSettled }) { break }
            try await Task.sleep(for: .milliseconds(200))
        }
        loop.cancel()
        await loop.value
        #expect(!groq.stopped, "Groq answered \(groq.failure ?? "with an error"); live work stops here")
        #expect(groq.calls == 2)

        // verbose_json times on the trimmed upload map back across the removed 8 s.
        let lines = await store.segments(meetingID: meetingID, includeHidden: false)
        let theirs = lines.filter { $0.track == .them }
        let anaStart = 2_000
        let benEnd = MeetingTimeline.ms(fromSample: 32_000 + ana.count + 128_000 + ben.count)
        let anaLine = try #require(theirs.first { $0.text.localizedCaseInsensitiveContains("Thursday") })
        let benLine = try #require(theirs.first { $0.text.localizedCaseInsensitiveContains("budget") })
        #expect(abs(anaLine.startMs - anaStart) <= 1_000, "Ana's line starts at \(anaLine.startMs) ms")
        #expect(abs(benLine.endMs - benEnd) <= 1_000, "Ben's line ends at \(benLine.endMs) ms, not \(benEnd) ms")
        #expect(benLine.startMs > anaLine.startMs)

        // The dictated sentence never reached Groq.
        let mine = lines.filter { $0.track == .me }.map(\.text).joined(separator: " ")
        #expect(mine.localizedCaseInsensitiveContains("Friday"))
        #expect(!mine.localizedCaseInsensitiveContains("plants"))

        // Each request is billed at least 10 s, and the rate-limit headers decode.
        let rows = await store.chunkRows
        let themRow = try #require(rows.first { $0.id == themChunk.id })
        let meRow = try #require(rows.first { $0.id == meChunk.id })
        #expect(themRow.status == .done && themRow.model == .v3 && themRow.billedSeconds == 10)
        #expect(meRow.status == .done && meRow.billedSeconds == max(10, meChunk.uploadSeconds))
        let usage = await quota.whisperUsage(model: .v3)
        #expect(abs(usage.billedSecondsLastHour - 10 - max(10, meChunk.uploadSeconds)) < 0.001)
        for answer in groq.answers {
            #expect(answer.segments?.isEmpty == false)
            #expect(answer.rateLimit?.limitRequests != nil && answer.rateLimit?.remainingRequests != nil)
        }
    }

    /// Spoken text as 16 kHz mono samples, through a WAV file in `folder`.
    private func spoken(_ text: String, in folder: URL) throws -> [Int16] {
        let url = folder.appendingPathComponent("\(UUID().uuidString).wav")
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-o", url.path, "--data-format=LEI16@16000", text]
        try say.run()
        say.waitUntilExit()
        try #require(say.terminationStatus == 0)
        defer { try? FileManager.default.removeItem(at: url) }
        return try AudioCodec.decode(contentsOf: url).samples
    }

    private func silence(_ seconds: Double) -> [Int16] {
        [Int16](repeating: 0, count: Int((seconds * 16_000).rounded()))
    }

    private func writePCM(_ samples: [Int16], files: MeetingFiles, meetingID: MeetingID, track: Track) throws {
        try files.ensureFolder(meetingID)
        var data = Data(capacity: samples.count * 2)
        for sample in samples { withUnsafeBytes(of: sample.littleEndian) { data.append(contentsOf: $0) } }
        try data.write(to: files.pcm(meetingID, track))
    }
}

/// Sends to Groq and keeps each answer. A 429 or any call past `cap` stops the test's live work: the transcriber
/// gets a key problem and waits.
private final class Recorder: TranscriptionService {
    private struct State {
        var calls = 0
        var answers: [TranscriptionResponse] = []
        var failure: String?
    }

    private let client: GroqClient
    private let cap: Int
    private let state = Mutex(State())

    init(client: GroqClient, cap: Int) {
        self.client = client
        self.cap = cap
    }

    var calls: Int { state.withLock { $0.calls } }
    var answers: [TranscriptionResponse] { state.withLock { $0.answers } }
    var failure: String? { state.withLock { $0.failure } }
    var stopped: Bool { failure != nil }

    func transcribe(_ request: TranscriptionRequest) async throws -> TranscriptionResponse {
        let call = state.withLock { state -> Int in
            state.calls += 1
            return state.calls
        }
        guard call <= cap else {
            state.withLock { $0.failure = "more than \(cap) calls" }
            throw GroqError.missingKey
        }
        do {
            let response = try await client.transcribe(request)
            state.withLock { $0.answers.append(response) }
            return response
        } catch let error as GroqError {
            if case .rateLimited(let retryAfter) = error {
                state.withLock { $0.failure = "HTTP 429, retry after \(retryAfter.map { "\($0) s" } ?? "an unknown time")" }
                throw GroqError.missingKey
            }
            state.withLock { $0.failure = "\(error)" }
            throw error
        }
    }
}
