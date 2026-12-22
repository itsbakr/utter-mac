import Foundation
import Testing
@testable import UtterCore

/// `yapnip-cli meeting summarize`: the transcript files it reads (`meeting replay --save` and `--json`), and what it
/// prints.
@Suite struct MeetingCliSummaryTests {
    private let meetingID = MeetingID()

    /// Lines as a replay saves them: row IDs, one hidden echo, out of order.
    private var saved: [TranscriptSegment] {
        [
            TranscriptSegment(id: 3, meetingID: meetingID, chunkID: ChunkID(), track: .them, startMs: 6_300, endMs: 9_000,
                              text: "Yes, I can book the community hall.", speaker: "Ben"),
            TranscriptSegment(id: 1, meetingID: meetingID, chunkID: ChunkID(), track: .me, startMs: 1_000, endMs: 5_500,
                              text: "Shall we hold the book swap on Saturday?"),
            TranscriptSegment(id: 2, meetingID: meetingID, chunkID: ChunkID(), track: .me, startMs: 6_400, endMs: 7_000,
                              text: "Yes, I can book", hidden: .echo),
        ]
    }

    // MARK: Transcript files

    @Test func aSavedTranscriptReadsBackAsLinesOfANewMeeting() throws {
        let data = try MeetingCliTranscriptFile.data(saved)
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.hasPrefix("[\n") && text.contains("\"track\" : \"me\""))
        let other = MeetingID()
        let chunks = [Track.me: ChunkID(), .them: ChunkID()]
        let lines = try MeetingCliTranscriptFile.segments(from: data, meetingID: other, chunkIDs: chunks)
        #expect(lines.map(\.text) == ["Shall we hold the book swap on Saturday?", "Yes, I can book the community hall.",
                                      "Yes, I can book"])
        #expect(lines.map(\.track) == [.me, .them, .me])
        #expect(lines.map(\.startMs) == [1_000, 6_300, 6_400] && lines.map(\.endMs) == [5_500, 9_000, 7_000])
        #expect(lines.map(\.hidden) == [nil, nil, .echo] && lines.map(\.speaker) == [nil, "Ben", nil])
        #expect(lines.allSatisfy { $0.meetingID == other && $0.id == nil && $0.chunkID == chunks[$0.track] })
    }

    @Test func aReplayReportIsATranscriptToo() throws {
        var report = MeetingCliReplayReport(realtime: false, audio: [], durationMs: 9_000, maxCalls: 20,
                                            summarize: false, chunks: [])
        report.segments = saved
        let lines = try MeetingCliTranscriptFile.segments(from: report.json(), meetingID: meetingID,
                                                          chunkIDs: [.me: ChunkID(), .them: ChunkID()])
        #expect(lines.count == 3 && lines.first?.text == "Shall we hold the book swap on Saturday?")
    }

    @Test func aHandWrittenTranscriptNeedsOnlyTrackStartAndText() throws {
        let json = #"[{"track": "them", "startMs": 4000, "text": "Magazines too?"}, "#
            + #"{"track": "me", "startMs": -20, "endMs": 900, "text": "Welcome, everyone."}]"#
        let lines = try MeetingCliTranscriptFile.segments(from: Data(json.utf8), meetingID: meetingID,
                                                          chunkIDs: [.me: ChunkID(), .them: ChunkID()])
        #expect(lines.map(\.startMs) == [0, 4_000] && lines.map(\.endMs) == [900, 4_000])
        #expect(lines.map(\.track) == [.me, .them])
    }

    @Test func anythingElseIsNamedAsNotATranscript() {
        for junk in ["{}", "[{\"track\": \"you\", \"startMs\": 0, \"text\": \"Hi\"}]", "not json", "[1]"] {
            #expect(throws: MeetingCliUsageError("not a transcript: expected a JSON array of segments, each with "
                + "track (\"me\" or \"them\"), startMs and text")) {
                try MeetingCliTranscriptFile.segments(from: Data(junk.utf8), meetingID: meetingID, chunkIDs: [:])
            }
        }
    }

    // MARK: The report

    private let summary = MeetingCliSummary(
        title: "Riverside book swap",
        markdown: "**TL;DR** The book swap moves to the community hall on Saturday.",
        actionItems: [],
        seconds: 7.25)

    @Test func theSummaryNamesTheActionItemsItCouldNotCheck() {
        var summary = summary
        summary.actionItems = [
            ActionItem(meetingID: meetingID, taskKey: "hall", text: "Book the hall", owner: "Ben", verified: true),
            ActionItem(meetingID: meetingID, taskKey: "flyers", text: "Print the flyers", owner: "Ana", verified: false),
            ActionItem(meetingID: meetingID, taskKey: "tea", text: "Bring tea", verified: false, stale: true),
        ]
        #expect(summary.text == """
            summary  Riverside book swap, written in 7.3 s

            **TL;DR** The book swap moves to the community hall on Saturday.

            action items  1 of 2 verified against the transcript
              unverified: Print the flyers
            """)
        summary.actionItems = []
        summary.title = ""
        #expect(summary.text.hasPrefix("summary  untitled, written in 7.3 s") && !summary.text.contains("action items"))
    }

    @Test func theReportCountsTheTranscriptAndNamesThePrompts() {
        var report = MeetingCliSummaryReport(file: "swap.json", segments: saved, prompts: [], maxCalls: 6)
        #expect(report.meLines == 1 && report.themLines == 1 && report.hiddenLines == 1 && report.endMs == 9_000)
        #expect(report.header == """
            transcript swap.json: 1 You and 1 Them lines up to 0:09, 1 hidden left out
            prompts    bundled
            """)
        report.prompts = ["final_summary", "title"]
        #expect(report.header.hasSuffix("prompts    final_summary, title from --prompts, the rest bundled"))
    }

    @Test func theBodyIsTheSummaryOrWhyThereIsNone() throws {
        var report = MeetingCliSummaryReport(file: "swap.json", segments: saved, prompts: [], maxCalls: 6)
        report.calls = [MeetingCliCall(service: .chat, model: "openai/gpt-oss-120b", prompt: "final_summary", json: true,
                                       promptTokens: 1_200, completionTokens: 300, status: "ok", ok: true, ms: 4_100)]
        report.summary = summary
        #expect(report.body.contains("summary  Riverside book swap, written in 7.3 s"))
        #expect(report.body.hasSuffix("Groq calls: 0 Whisper (billed 0 s), 1 chat (1,500 tokens), 1 of --max-calls 6"))
        report.summary = nil
        report.error = "--max-calls 6 reached"
        #expect(report.body.contains("summary  none: --max-calls 6 reached"))

        let object = try #require(try JSONSerialization.jsonObject(with: report.json()) as? [String: Any])
        #expect((object["totals"] as? [String: Any])?["tokens"] as? Int == 1_500)
        #expect(object["error"] as? String == "--max-calls 6 reached" && object["file"] as? String == "swap.json")
    }
}
