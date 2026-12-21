import Foundation
import Synchronization
import Testing
@testable import UtterCore

/// An enhancement pass that fails after the summary is written (SPEC 14.11): the store and
/// `MeetingAppFinish.meetingsToEnhance` find the meeting again, and agree with `NoteEnhancer` on which lines it
/// enhances. A synthetic meeting with made-up people.
@Suite struct MeetingEnhanceRetryTests {
    @Test func aPassThatFailedIsFoundAndAgreesWithTheEnhancer() async throws {
        let files = MeetingSamples.temporaryFiles()
        defer { try? FileManager.default.removeItem(at: files.base) }
        let clock = ManualMeetingClock(start: MeetingSamples.start)
        let store = try MeetingStore(files: files, clock: clock)
        var meeting = MeetingSamples.meeting("Launch review")
        meeting.state = .ready
        meeting.recordedMs = 600_000
        try await store.insertMeeting(meeting)
        let job = ChunkJob(meetingID: meeting.id, track: .them, startSample: 0, endSample: 9_600_000,
                           trimMap: .whole(start: 0, count: 9_600_000), voicedMs: 300_000, status: .done)
        try await store.insertChunk(job)
        _ = try await store.completeChunk(job, segments: [
            MeetingSamples.segment(meeting.id, .them, 60_000, 66_000, "Ana will send the launch deck on Monday.", chunk: job.id),
            MeetingSamples.segment(meeting.id, .them, 120_000, 126_000, "Ben owns the marketing budget this quarter.",
                                   chunk: job.id),
            MeetingSamples.segment(meeting.id, .them, 240_000, 246_000, "The venue holds two hundred people.", chunk: job.id),
        ])
        let body = ["# Launch", "Ana sends the deck", "Budget:", "Ben owns the budget",
                    Array(repeating: "long", count: 45).joined(separator: " "), "Venue size"].joined(separator: "\n")
        let notes = NoteLineStamps.update(nil, body: body, meetingID: meeting.id, nowMs: 130_000, at: MeetingSamples.start)
        try await store.saveNotes(notes)
        let items = Set(NoteLineStamps.stamped(notes).filter { MeetingAppFinish.enhancesLine($0.text) }.map(\.stamp.id))
        #expect(items == ["L2", "L4", "L6"])

        // Offline right after the summary: the pass fails, and the meeting is found.
        let offline = Scheduler { _ in throw GroqError.offline }
        await #expect(throws: GroqError.offline) {
            try await NoteEnhancer(store: store, scheduler: offline, clock: clock).finish(meeting.id)
        }
        #expect(!offline.calls.isEmpty)
        #expect(MeetingAppFinish.meetingsToEnhance(try await store.enhanceStatuses()) == [meeting.id])

        // The retry it asks for completes the notes, enhancing exactly the lines the rule counts.
        let online = Scheduler { call in
            ChatResponse(text: #"{"items": []}"#, finishReason: "stop",
                         usage: TokenUsage(promptTokens: call.estimatedInputTokens, completionTokens: 20), latency: 0.1,
                         model: call.request.model, rateLimit: nil)
        }
        try await NoteEnhancer(store: store, scheduler: online, clock: clock).finish(meeting.id)
        let enhanced = try #require(try await store.enhanceStatuses().first).enhanced
        #expect(Set(enhanced.keys.filter { $0.hasPrefix("L") }) == items)
        #expect(MeetingAppFinish.meetingsToEnhance(try await store.enhanceStatuses()).isEmpty)
    }
}

/// Answers every call from `reply` and keeps the calls.
private final class Scheduler: LLMScheduling {
    private let reply: @Sendable (LLMCall) async throws -> ChatResponse
    private let log = Mutex<[LLMCall]>([])

    init(_ reply: @escaping @Sendable (LLMCall) async throws -> ChatResponse) { self.reply = reply }

    var calls: [LLMCall] { log.withLock { $0 } }

    func perform(_ call: LLMCall) async throws -> ChatResponse {
        log.withLock { $0.append(call) }
        return try await reply(call)
    }
}
