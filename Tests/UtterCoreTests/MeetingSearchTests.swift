import Foundation
import Testing
@testable import UtterCore

/// Search across meetings (`MeetingStore.search`, `MeetingSearch`): porter stemming and prefixes over titles, My
/// thoughts, summaries and visible lines, the ranking between them, snippets with bold ranges, query safety and
/// the time it takes across 50 synthetic meetings.
@Suite struct MeetingSearchTests {
    // MARK: Matching

    @Test func findsEverySourceWithStemsAndPrefixes() async throws {
        let (store, files) = try makeStore()
        defer { remove(files) }
        let (pricing, hiring) = try await seed(store)

        let hits = try await store.search("annual plan")
        #expect(Set(hits.map(\.source)) == [.notes, .summary, .transcript])
        #expect(hits.allSatisfy { $0.meetingID == pricing.id })
        let notes = try #require(hits.first { $0.source == .notes })
        #expect(notes.snippet == "ship annual plan first ask Ben about the quote")
        #expect(bold(notes) == ["annual", "plan"])
        let line = try #require(hits.first { $0.source == .transcript })
        #expect(line.ms == 1_000 && line.snippet == "We priced the annual plans last week")
        #expect(bold(line) == ["annual", "plans"])
        #expect(hits.allSatisfy { $0.source == .transcript || $0.ms == nil })

        // "pricing", "prices" and "priced" share a stem; the last word may be cut short.
        for query in ["pricing", "prices", "pric"] {
            let found = try await store.search(query)
            #expect(Set(found.map(\.source)) == [.title, .summary, .transcript], "\(query)")
            #expect(found.allSatisfy { $0.meetingID == pricing.id }, "\(query)")
        }
        let hire = try await store.search("hire")
        #expect(Set(hire.map(\.meetingID)) == [pricing.id, hiring.id])
        #expect(hire.contains { $0.meetingID == hiring.id && $0.source == .title })

        // Every word must match somewhere in the same text.
        #expect(try await store.search("annual hiring").isEmpty)
        #expect(try await store.search("invoice").isEmpty)
    }

    @Test func typingAWordLetterByLetterKeepsFindingIt() async throws {
        let (store, files) = try makeStore()
        defer { remove(files) }
        let meeting = MeetingSamples.meeting("Weekly meeting notes")
        try await store.insertMeeting(meeting)
        try await saveLines(store, meeting.id, ["The meeting moved to Friday", "Meetings run long on Mondays",
                                                "We met Ana at noon", "Lunch was good"])
        var seen: [String] = []
        for end in 1...7 {
            let typed = String("meeting".prefix(end))
            let hits = try await store.search(typed)
            seen.append("\(typed): \(hits.filter { $0.source == .title }.count) title, "
                        + "\(hits.filter { $0.source == .transcript }.count) lines")
            for hit in hits {
                #expect(!bold(hit).isEmpty && bold(hit).allSatisfy { $0.lowercased().hasPrefix(typed) },
                        "\(typed): \(bold(hit))")
            }
        }
        // One letter is matched whole; from two letters on the word being typed never drops out, though the
        // stemmer keeps "meeting" as "meet" and "meeti" is no prefix of that.
        #expect(seen == ["m: 0 title, 0 lines", "me: 1 title, 3 lines", "mee: 1 title, 2 lines", "meet: 1 title, 2 lines",
                         "meeti: 1 title, 2 lines", "meetin: 1 title, 2 lines", "meeting: 1 title, 2 lines"])

        // Earlier words keep their stems; the last one marks as written.
        let both = try await store.search("fridays meeti")
        #expect(both.map(\.snippet) == ["The meeting moved to Friday"])
        #expect(both.first.map(bold) == ["meeting", "Friday"])
        #expect(try await store.search("mondays meetin").map(\.snippet) == ["Meetings run long on Mondays"])
        #expect(try await store.search("lunch meeti").isEmpty)
    }

    @Test func aLastWordUnderTwoLettersIsNoPrefix() {
        #expect(MeetingSearch.match("m")?.last == "\"m\"")
        #expect(MeetingSearch.match("me")?.last == "\"me\"*")
        #expect(MeetingSearch.match("plan a")?.stemmed == "\"plan\" AND \"a\"")
        #expect(MeetingSearch.match("e-m")?.last == "\"e-m\"")
        #expect(MeetingSearch.match("price*")?.last == "\"price*\"*")
        #expect(MeetingSearch.match("annual pric") == MeetingSearch.Match(
            stemmed: "\"annual\" AND \"pric\"*", last: "\"pric\"*", rest: "\"annual\"",
            any: "\"annual\" OR \"pric\"*"))
        #expect(MeetingSearch.match(" ?! ") == nil)
    }

    @Test func searchReadsThroughItsOwnConnection() async throws {
        let (store, files) = try makeStore()
        defer { remove(files) }
        let (pricing, _) = try await seed(store)
        #expect(store.reader != nil)
        for query in ["annual plan", "pric", "hire", "plans annu", "b"] {
            let read = try await store.search(query)
            let here = try await store.searchHere(query, limit: 50, perMeeting: 3)
            #expect(read == here, "\(query)")
        }
        // What the store commits shows at once.
        try await store.setTitle("Quokka pricing", source: .user, meetingID: pricing.id)
        #expect(try await store.search("quokk").map(\.snippet) == ["Quokka pricing"])
    }

    @Test func titlesRankAboveWhatWasWrittenAndSaid() async throws {
        let (store, files) = try makeStore()
        defer { remove(files) }
        let (pricing, _) = try await seed(store)
        let hits = try await store.search("pricing")
        #expect(hits.count == 3 && Set(hits.map(\.source)) == [.title, .summary, .transcript])
        #expect(hits.map(\.rank) == hits.map(\.rank).sorted())
        #expect(hits.first?.meetingID == pricing.id && hits.first?.snippet == "Pricing review")
        #expect(hits.first.map(bold) == ["Pricing"])
    }

    @Test func hiddenLinesAndDeletedMeetingsAreNotFound() async throws {
        let (store, files) = try makeStore()
        defer { remove(files) }
        let (pricing, hiring) = try await seed(store)
        let line = try #require(try await store.segments(meetingID: hiring.id, includeHidden: false)
            .first { $0.text.contains("illustrators") })
        try await store.setHidden(.echo, segmentIDs: [try #require(line.id)])
        #expect(try await store.search("illustrators").isEmpty)
        try await store.setHidden(nil, segmentIDs: [try #require(line.id)])
        #expect(try await store.search("illustrators").count == 1)
        try await store.deleteSegment(try #require(line.id), meetingID: hiring.id)
        #expect(try await store.search("illustrators").isEmpty)

        try await store.deleteMeeting(pricing.id)
        #expect(try await store.search("annual").isEmpty)
        #expect(try await store.search("pricing").isEmpty)
    }

    @Test func oneLongCallDoesNotFillTheList() async throws {
        let (store, files) = try makeStore()
        defer { remove(files) }
        let meeting = MeetingSamples.meeting("Budget planning")
        try await store.insertMeeting(meeting)
        try await saveLines(store, meeting.id, (0..<10).map { "Budget line number \($0) about the forecast" }
            + (0..<20).map { "Unrelated chatter \($0) about lunch" })
        let capped = try await store.search("forecast")
        #expect(capped.count == 3 && capped.allSatisfy { $0.source == .transcript })
        #expect(try await store.search("forecast", perMeeting: 10).count == 10)
        #expect(try await store.search("forecast", limit: 2, perMeeting: 10).count == 2)
        #expect(try await store.search("forecast", limit: 0).isEmpty)
    }

    @Test func queriesAreNeverSyntax() async throws {
        let (store, files) = try makeStore()
        defer { remove(files) }
        let (pricing, _) = try await seed(store)
        for query in ["\"", "pricing\" OR \"x", "NEAR(annual plan)", "*", "-", "price*", "annual AND", "(", "plan:",
                      "body:plan", "^annual", "annual NOT plan", "'", "a\u{0}b"] {
            _ = try await store.search(query)
        }
        #expect(try await store.search("").isEmpty)
        #expect(try await store.search("  \n ").isEmpty)
        #expect(try await store.search("?!").isEmpty)
        // Quoted words still match as words.
        let quoted = try await store.search("\"annual\"")
        #expect(!quoted.isEmpty && quoted.allSatisfy { $0.meetingID == pricing.id })
    }

    @Test func titlesEditedSummariesAndJSONOnlySummariesAreSearchable() async throws {
        let (store, files) = try makeStore()
        defer { remove(files) }
        let meeting = MeetingSamples.meeting("Notes 14:00")
        try await store.insertMeeting(meeting)
        try await store.setTitle("Roadmap check", source: .auto, meetingID: meeting.id)
        #expect(try await store.search("roadmap").map(\.source) == [.title])
        #expect(try await store.search("notes").isEmpty)

        let doc = MeetingSummaryDoc(tldr: "Ana moves the launch to May.",
                                    topics: [SummaryTopic(title: "Launch", bullets: [CitedText("Venue is booked")])],
                                    actionItems: [ActionCandidate(task: "Confirm the caterer", owner: "Ben")])
        let json = String(decoding: try JSONEncoder().encode(doc), as: UTF8.self)
        try await store.saveArtifact(Artifact(meetingID: meeting.id, kind: .summary, json: json, inputRevision: 0,
                                              model: "openai/gpt-oss-120b", promptVersion: "p", createdAt: MeetingSamples.start))
        #expect(try await store.search("caterer").map(\.source) == [.summary])
        #expect(try await store.search("venue").map(\.source) == [.summary])

        try await store.editSummary("**TL;DR** Launch stays in April.", meetingID: meeting.id)
        #expect(try await store.search("april").map(\.snippet) == ["TL;DR Launch stays in April."])
        #expect(try await store.search("caterer").isEmpty)
    }

    // MARK: Snippets

    @Test func snippetsKeepShortTextWholeAndMarkTheMatches() {
        let short = MeetingSearch.snippet("We \u{2}priced\u{3} the \u{2}annual\u{3} plan")
        #expect(short.text == "We priced the annual plan")
        #expect(short.matches.map { String(short.text[$0]) } == ["priced", "annual"])

        let spaced = MeetingSearch.snippet("  Ship\n\n  the   \u{2}plan\u{3}\t first \n")
        #expect(spaced.text == "Ship the plan first")
        #expect(spaced.matches.map { String(spaced.text[$0]) } == ["plan"])

        let plain = MeetingSearch.snippet("No match marked here")
        #expect(plain.text == "No match marked here" && plain.matches.isEmpty)
    }

    @Test func longTextIsCutAroundTheMostMatchesAtWordBoundaries() throws {
        let filler = Array(repeating: "we went over the notes again", count: 12).joined(separator: " ")
        let marked = filler + " then the \u{2}pricing\u{3} page and the \u{2}prices\u{3} table, " + filler
            + " and one more \u{2}price\u{3} at the end"
        let cut = MeetingSearch.snippet(marked)
        #expect(cut.text.hasPrefix("…") && cut.text.hasSuffix("…"))
        #expect(cut.text.count <= MeetingSearch.snippetLength + 2)
        #expect(cut.matches.map { String(cut.text[$0]) } == ["pricing", "prices"])
        // Whole words: the snippet sits between two spaces of the text.
        let inner = String(cut.text.dropFirst().dropLast())
        let plain = marked.replacingOccurrences(of: "\u{2}", with: "").replacingOccurrences(of: "\u{3}", with: "")
        let found = try #require(plain.range(of: inner))
        #expect(found.lowerBound > plain.startIndex && plain[plain.index(before: found.lowerBound)] == " ")
        #expect(found.upperBound < plain.endIndex && plain[found.upperBound] == " ")

        // A match near the end shows the end, with nothing cut after it.
        let tail = MeetingSearch.snippet(filler + " the last word is \u{2}budget\u{3}")
        #expect(tail.text.hasPrefix("…") && tail.text.hasSuffix("budget"))
        #expect(tail.matches.map { String(tail.text[$0]) } == ["budget"])
    }

    @Test func markdownIsIndexedAsPlainText() {
        let markdown = """
            # Plan
            > - [x] **Ship** the `annual` plan
            1. Ask [Ben](https://example.com/ben) about ~~monthly~~ pricing
            ---
            ![chart](chart.png) *soon*
            """
        #expect(MeetingSearch.plainText(markdown: markdown)
            == "Plan\nShip the annual plan\nAsk Ben about monthly pricing\nchart soon")
        #expect(MeetingSearch.summaryText(markdown: nil, json: "not json").isEmpty)
        #expect(MeetingSearch.summaryText(markdown: "  ", json: nil).isEmpty)
    }

    // MARK: Speed

    @Test func fiftyMeetingsSearchUnder100ms() async throws {
        let (store, files) = try makeStore()
        defer { remove(files) }
        let topics = ["pricing", "hiring", "roadmap", "budget", "launch", "onboarding", "security", "design", "support", "travel"]
        let names = ["Ana", "Ben", "Chloe", "Dev"]
        for index in 0..<50 {
            let topic = topics[index % topics.count]
            let meeting = MeetingSamples.meeting("Weekly \(topic) sync \(index)", minutesAgo: Double(index) * 1_440)
            try await store.insertMeeting(meeting)
            let body = (0..<8).map { "- follow up on \(topics[($0 + index) % 10]) item \($0)" }.joined(separator: "\n")
            try await store.saveNotes(MeetingNotes(meetingID: meeting.id, body: body, lineStamps: [], updatedAt: meeting.startedAt))
            try await store.saveArtifact(Artifact(meetingID: meeting.id, kind: .summary,
                                                  markdown: "**TL;DR** The team reviewed \(topic) and agreed next steps.",
                                                  inputRevision: 1, model: "openai/gpt-oss-120b", promptVersion: "p",
                                                  createdAt: meeting.startedAt))
            try await saveLines(store, meeting.id, (0..<200).map { line in
                "\(names[line % 4]) said the \(topics[(line + index) % 10]) plan needs another look before Friday, item \(line)"
            })
        }
        #expect(try await store.ftsRowIDCount() == 10_000)
        _ = try await store.search("pricing")
        var best = Duration.seconds(60)
        for _ in 0..<5 {
            let start = ContinuousClock.now
            let hits = try await store.search("pricing")
            best = min(best, ContinuousClock.now - start)
            #expect(hits.count == 50)
        }
        #expect(best < .milliseconds(100), "best of five: \(best)")
    }

    // MARK: Helpers

    private func makeStore() throws -> (MeetingStore, MeetingFiles) {
        let files = MeetingSamples.temporaryFiles()
        return (try MeetingStore(files: files, clock: ManualMeetingClock(start: MeetingSamples.start)), files)
    }

    private func remove(_ files: MeetingFiles) {
        try? FileManager.default.removeItem(at: files.base)
    }

    private func bold(_ hit: MeetingSearchHit) -> [String] {
        hit.matches.map { String(hit.snippet[$0]) }
    }

    /// Saves the lines through one done chunk, one second apart.
    private func saveLines(_ store: MeetingStore, _ meetingID: MeetingID, _ texts: [String]) async throws {
        let job = ChunkJob(meetingID: meetingID, track: .them, startSample: 0, endSample: 160_000,
                           trimMap: .whole(start: 0, count: 160_000), voicedMs: 8_000, status: .done)
        try await store.insertChunk(job)
        _ = try await store.completeChunk(job, segments: texts.enumerated().map { index, text in
            MeetingSamples.segment(meetingID, index % 2 == 0 ? .them : .me, index * 1_000, index * 1_000 + 900, text,
                                   chunk: job.id)
        })
    }

    /// Two meetings about pricing and hiring among four about other things, so word frequencies look like a real
    /// archive's.
    private func seed(_ store: MeetingStore) async throws -> (pricing: MeetingRecord, hiring: MeetingRecord) {
        let pricing = MeetingSamples.meeting("Pricing review", minutesAgo: 60)
        let hiring = MeetingSamples.meeting("Hiring sync", minutesAgo: 120)
        for meeting in [pricing, hiring] { try await store.insertMeeting(meeting) }
        let notes = "- ship **annual** plan first\n- ask Ben about the [quote](https://example.com/q)"
        try await store.saveNotes(MeetingNotes(meetingID: pricing.id, body: notes, lineStamps: [], updatedAt: MeetingSamples.start))
        try await store.saveArtifact(Artifact(meetingID: pricing.id, kind: .summary,
                                              markdown: "**TL;DR** Ana will price the annual plan before the launch.",
                                              inputRevision: 1, model: "openai/gpt-oss-120b", promptVersion: "p",
                                              createdAt: MeetingSamples.start))
        try await saveLines(store, pricing.id, ["Thanks for joining", "We priced the annual plans last week",
                                                "Hiring is on hold until March", "The office moves in May",
                                                "Lunch was good", "Travel is booked"])
        try await saveLines(store, hiring.id, ["Ben is hiring two illustrators", "The venue is booked", "Support is busy"])
        for (index, title) in ["Standup", "Design crit", "Roadmap prep", "Quarterly offsite"].enumerated() {
            let filler = MeetingSamples.meeting(title, minutesAgo: Double(200 + index * 60))
            try await store.insertMeeting(filler)
            try await store.saveNotes(MeetingNotes(meetingID: filler.id, body: "- check the \(title.lowercased()) notes",
                                                   lineStamps: [], updatedAt: MeetingSamples.start))
            try await saveLines(store, filler.id, ["Morning everyone", "The build is green", "Ana is out on Friday",
                                                   "Ben has the agenda", "Let's wrap up"])
        }
        return (pricing, hiring)
    }
}

extension MeetingStore {
    /// Entries in the line index (one per saved line).
    fileprivate func ftsRowIDCount() throws -> Int {
        try count("SELECT COUNT(*) FROM segments_fts")
    }
}
