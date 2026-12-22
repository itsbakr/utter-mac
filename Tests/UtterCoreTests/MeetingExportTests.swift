import Foundation
import Testing
@testable import UtterCore

/// Copy as Markdown and Export .md (`MeetingExport`, NOTETAKER.md 5.5): the golden document, the summary-only
/// copy, YAML quoting, times and lengths, file names, and what the store hands over.
@Suite struct MeetingExportTests {
    private static let utc = TimeZone(secondsFromGMT: 0)!
    /// 2026-11-30 14:00 UTC.
    private static let start = Date(timeIntervalSince1970: 1_796_047_200)
    private static let id = UUID(uuidString: "6F9C2B4E-1D3A-4C5B-8E7F-0A1B2C3D4E5F")!

    @Test func goldenMarkdown() {
        let markdown = MeetingExport.markdown(Self.input(), timeZone: Self.utc)
        let expected = """
            ---
            title: Pricing review
            date: 2026-11-30 14:00
            length: 52 min
            app: Zoom
            people: [Ben, Ana]
            utter_meeting_id: 6F9C2B4E-1D3A-4C5B-8E7F-0A1B2C3D4E5F
            ---
            # Pricing review

            ## My thoughts
            - ship annual plan first
            - ask Ben about the quote

            ## Summary
            **TL;DR** Annual plan ships first; Ana sends the revised quote.

            ### Decisions
            - Annual before monthly [12:31]

            ## Action items
            - [ ] **You:** Send the revised quote (within a week) [12:31]
            - [x] **Ana:** Update the pricing page [03:05]
            - [ ] Draft the FAQ

            ## Transcript
            [00:04] **Ana:** Thanks for joining.
            [00:09] **You:** Happy to. Let's start with pricing.
            [12:31] **Ana:** I'll send the revised quote within a week.
            [1:02:05] **You:** Wrapping up.

            """
        #expect(markdown == expected)

        var footer = Self.input()
        footer.footer = true
        #expect(MeetingExport.markdown(footer, timeZone: Self.utc) == expected + "\nNotes taken with Yapnip\n")
    }

    @Test func summaryOnlyCopyLeavesNotesAndTranscriptOut() {
        var input = Self.input()
        input.includeNotes = false
        input.segments = []
        input.frontMatter = false
        let expected = """
            # Pricing review
            2026-11-30 14:00 · 52 min · Zoom · Ben

            ## Summary
            **TL;DR** Annual plan ships first; Ana sends the revised quote.

            ### Decisions
            - Annual before monthly [12:31]

            ## Action items
            - [ ] **You:** Send the revised quote (within a week) [12:31]
            - [x] **Ana:** Update the pricing page [03:05]
            - [ ] Draft the FAQ

            """
        #expect(MeetingExport.markdown(input, timeZone: Self.utc) == expected)
    }

    @Test func emptySectionsAreLeftOut() {
        let meeting = MeetingRecord(id: Self.id, title: "  ", startedAt: Self.start, source: .menu)
        let input = MeetingExport.Input(meeting: meeting, notes: MeetingNotes(meetingID: Self.id, body: " \n ", lineStamps: [],
                                                                               updatedAt: Self.start),
                                        summaryMarkdown: "\n", actionItems: [], segments: [])
        #expect(MeetingExport.markdown(input, timeZone: Self.utc) == """
            ---
            title: Meeting
            date: 2026-11-30 14:00
            utter_meeting_id: 6F9C2B4E-1D3A-4C5B-8E7F-0A1B2C3D4E5F
            ---
            # Meeting

            """)
    }

    @Test func yamlValuesAreQuotedWhenTheyWouldNotReadBack() {
        func header(_ title: String, attendees: [String] = [], app: String? = nil) -> [String] {
            let meeting = MeetingRecord(id: Self.id, title: title, startedAt: Self.start, source: .menu,
                                        app: app.map { CallApp(bundleID: "com.example.call", name: $0) }, attendees: attendees)
            return MeetingExport.markdown(MeetingExport.Input(meeting: meeting), timeZone: Self.utc)
                .split(separator: "\n").map(String.init)
        }
        #expect(header("Q3: pricing").contains(#"title: "Q3: pricing""#))
        #expect(header("1:1 with Ana").contains(#"title: "1:1 with Ana""#))
        #expect(header(#"Ana's "big" review"#).contains(#"title: "Ana's \"big\" review""#))
        #expect(header("Notes #3").contains(#"title: "Notes #3""#))
        #expect(header("true").contains(#"title: "true""#))
        #expect(header("Pricing, hiring and travel").contains("title: Pricing, hiring and travel"))
        #expect(header("Two\nlines").contains("title: Two lines"))
        #expect(header("Two\nlines").contains("# Two lines"))
        #expect(header("Sync", attendees: ["Lee, Sam", "Ana", "ana"]).contains(#"people: ["Lee, Sam", Ana]"#))
        #expect(header("Sync", app: "Google Meet").contains("app: Google Meet"))
    }

    @Test func timesAndLengths() {
        #expect(MeetingExport.stamp(ms: 4_000) == "00:04")
        #expect(MeetingExport.stamp(ms: 751_000) == "12:31")
        #expect(MeetingExport.stamp(ms: 3_599_999) == "59:59")
        #expect(MeetingExport.stamp(ms: 3_725_000) == "1:02:05")
        #expect(MeetingExport.stamp(ms: -10) == "00:00")
        #expect(MeetingExport.lengthText(ms: 45_000) == "45 s")
        #expect(MeetingExport.lengthText(ms: 59_999) == "59 s")
        #expect(MeetingExport.lengthText(ms: 60_000) == "1 min")
        #expect(MeetingExport.lengthText(ms: 89_000) == "1 min")
        #expect(MeetingExport.lengthText(ms: 3_120_000) == "52 min")
        #expect(MeetingExport.lengthText(ms: 3_900_000) == "1 h 5 min")
        #expect(MeetingExport.lengthText(ms: 7_200_000) == "2 h")
    }

    @Test func fileNamesAreSafeEverywhere() {
        func name(_ title: String, _ zone: TimeZone = Self.utc) -> String {
            MeetingExport.fileName(MeetingRecord(title: title, startedAt: Self.start, source: .menu), timeZone: zone)
        }
        #expect(name("Pricing review") == "2026-11-30 1400 Pricing review.md")
        #expect(name("Pricing review", TimeZone(identifier: "America/New_York")!) == "2026-11-30 0900 Pricing review.md")
        #expect(name("Q3: plan/budget?") == "2026-11-30 1400 Q3 plan budget.md")
        #expect(name("..hidden\tfile") == "2026-11-30 1400 hidden file.md")
        #expect(name(" \n ") == "2026-11-30 1400 Meeting.md")
        let long = name(Array(repeating: "quarterly", count: 12).joined(separator: " "))
        let title = long.dropFirst("2026-11-30 1400 ".count).dropLast(".md".count)
        #expect(title.count <= 80 && title.hasPrefix("quarterly") && title.hasSuffix("quarterly"))
    }

    @Test func theStoreHandsOverTheEditedSummaryAndVisibleLines() async throws {
        let files = MeetingSamples.temporaryFiles()
        defer { try? FileManager.default.removeItem(at: files.base) }
        let store = try MeetingStore(files: files, clock: ManualMeetingClock(start: Self.start))
        var meeting = Self.input().meeting
        meeting.id = MeetingID()
        try await store.insertMeeting(meeting)
        try await store.saveNotes(MeetingNotes(meetingID: meeting.id, body: "- ship annual plan first", lineStamps: [],
                                               updatedAt: Self.start))
        try await store.saveArtifact(Artifact(meetingID: meeting.id, kind: .summary, json: "{}", markdown: "Generated text",
                                              inputRevision: 1, model: "openai/gpt-oss-120b", promptVersion: "p",
                                              createdAt: Self.start))
        try await store.editSummary("Edited text", meetingID: meeting.id)
        let job = ChunkJob(meetingID: meeting.id, track: .them, startSample: 0, endSample: 160_000,
                           trimMap: .whole(start: 0, count: 160_000), voicedMs: 8_000, status: .done)
        try await store.insertChunk(job)
        let lines = try await store.completeChunk(job, segments: [
            MeetingSamples.segment(meeting.id, .them, 4_000, 6_000, "Thanks for joining.", chunk: job.id),
            MeetingSamples.segment(meeting.id, .me, 6_000, 8_000, "Thanks for joining.", chunk: job.id),
        ])
        try await store.setHidden(.echo, segmentIDs: [try #require(lines[1].id)])
        try await store.replaceActionItems([ActionItem(meetingID: meeting.id, taskKey: "quote|you",
                                                       text: "Send the revised quote", owner: "You", verified: true)],
                                           meetingID: meeting.id)

        let all = MeetingExport.markdown(try await store.exportInput(meeting.id, footer: true), timeZone: Self.utc)
        #expect(all.contains("## My thoughts\n- ship annual plan first"))
        #expect(all.contains("## Summary\nEdited text") && !all.contains("Generated text"))
        #expect(all.contains("## Transcript\n[00:04] **Them:** Thanks for joining.\n\nNotes taken with Yapnip\n"))
        #expect(all.contains("- [ ] **You:** Send the revised quote"))

        let summary = MeetingExport.markdown(try await store.exportInput(meeting.id, includeNotes: false, includeTranscript: false,
                                                                         frontMatter: false), timeZone: Self.utc)
        #expect(summary.hasPrefix("# Pricing review\n2026-11-30 14:00 · 52 min · Zoom · Ben\n\n## Summary\nEdited text"))
        #expect(!summary.contains("My thoughts") && !summary.contains("Transcript") && !summary.contains("utter_meeting_id"))
    }

    // MARK: Fixture

    /// A finished meeting about pricing with made-up people: one attendee, one renamed speaker, one echo line,
    /// action items of every kind.
    private static func input() -> MeetingExport.Input {
        let meeting = MeetingRecord(id: id, title: "Pricing review", titleSource: .user, startedAt: start,
                                    endedAt: start.addingTimeInterval(3_150), recordedMs: 3_120_000, state: .ready,
                                    source: .detected, app: CallApp(bundleID: "us.zoom.xos", name: "Zoom"), attendees: ["Ben"])
        let chunk = ChunkID()
        let notes = MeetingNotes(meetingID: id, body: "\n- ship annual plan first\n- ask Ben about the quote\n\n",
                                 lineStamps: [LineStamp(id: "L1", ms: 4_000, hash: "a")], updatedAt: start)
        let summary = "**TL;DR** Annual plan ships first; Ana sends the revised quote.\n\n### Decisions\n- Annual before monthly [12:31]\n"
        let items = [
            ActionItem(meetingID: id, taskKey: "quote|you", text: "Send the revised quote", owner: "You", due: "within a week",
                       citeMs: 751_000, verified: true),
            ActionItem(meetingID: id, taskKey: "page|ana", text: "Update the pricing page", owner: "Ana", done: true,
                       citeMs: 185_000, verified: true),
            ActionItem(meetingID: id, taskKey: "faq|", text: "Draft the FAQ", verified: false, manual: true, stale: true),
            ActionItem(meetingID: id, taskKey: "deck|", text: "An idea the latest summary dropped", verified: true, stale: true),
        ]
        let segments = [
            TranscriptSegment(id: 3, meetingID: id, chunkID: chunk, track: .me, startMs: 9_000, endMs: 12_000,
                              text: "Happy to. Let's start with pricing."),
            TranscriptSegment(id: 1, meetingID: id, chunkID: chunk, track: .them, startMs: 4_000, endMs: 8_000,
                              text: "Thanks for joining.", speaker: "Ana"),
            TranscriptSegment(id: 2, meetingID: id, chunkID: chunk, track: .them, startMs: 6_000, endMs: 7_000,
                              text: "Happy to.", speaker: "Ana", hidden: .echo),
            TranscriptSegment(id: 4, meetingID: id, chunkID: chunk, track: .them, startMs: 751_000, endMs: 755_000,
                              text: "I'll send the revised\nquote within a week.", speaker: "Ana"),
            TranscriptSegment(id: 5, meetingID: id, chunkID: chunk, track: .me, startMs: 3_725_000, endMs: 3_727_000,
                              text: "  Wrapping up. "),
        ]
        return MeetingExport.Input(meeting: meeting, notes: notes, summaryMarkdown: summary, actionItems: items,
                                   segments: segments)
    }
}
