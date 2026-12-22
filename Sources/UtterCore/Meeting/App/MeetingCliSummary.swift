import Foundation

// What `yapnip-cli meeting summarize` reads and prints, and the summary as both meeting commands show it.

/// A written summary as the meeting commands print it.
public struct MeetingCliSummary: Codable, Sendable, Equatable {
    public var title: String
    /// `SummaryMarkdown.render` with the checked action items.
    public var markdown: String
    public var actionItems: [ActionItem]
    /// Seconds from asking for it to the saved summary.
    public var seconds: Double

    public init(title: String, markdown: String, actionItems: [ActionItem], seconds: Double) {
        self.title = title
        self.markdown = markdown
        self.actionItems = actionItems
        self.seconds = seconds
    }

    /// The title and time, the Markdown, and how many action items `ActionItemChecker` found in the transcript,
    /// naming the ones it could not.
    public var text: String {
        var out = ["summary  " + (title.isEmpty ? "untitled" : title) + ", written in "
            + MeetingCliText.number(seconds) + " s", "", markdown.isEmpty ? "(empty)" : markdown]
        let items = actionItems.filter { !$0.stale }
        if !items.isEmpty {
            out += ["", "action items  \(items.filter(\.verified).count) of \(items.count) verified against the transcript"]
            for item in items where !item.verified { out.append("  unverified: " + item.text) }
        }
        return out.joined(separator: "\n")
    }
}

/// What `meeting summarize` did: the transcript it read, the prompts it took from `--prompts`, every call and the
/// summary.
public struct MeetingCliSummaryReport: Codable, Sendable, Equatable {
    public var file: String
    /// Visible lines per track; hidden lines are kept hidden and left out of the summary.
    public var meLines: Int
    public var themLines: Int
    public var hiddenLines: Int
    /// Meeting time where the last line ends.
    public var endMs: Int
    /// Prompts read from `--prompts` in place of the bundled ones.
    public var prompts: [String]
    public var maxCalls: Int
    public var calls: [MeetingCliCall] = []
    public var summary: MeetingCliSummary?
    /// Why there is no summary.
    public var error: String?

    public init(file: String, segments: [TranscriptSegment], prompts: [String], maxCalls: Int) {
        self.file = file
        let visible = segments.filter { $0.hidden == nil }
        meLines = visible.filter { $0.track == .me }.count
        themLines = visible.count - meLines
        hiddenLines = segments.count - visible.count
        endMs = segments.map(\.endMs).max() ?? 0
        self.prompts = prompts
        self.maxCalls = maxCalls
    }

    /// The transcript and the prompts, printed before the first call.
    public var header: String {
        typealias T = MeetingCliText
        var transcript = T.pad("transcript", 11) + "\(file): \(meLines) You and \(themLines) Them lines up to "
            + MeetingTimeline.stamp(ms: endMs)
        if hiddenLines > 0 { transcript += ", \(hiddenLines) hidden left out" }
        let prompts = T.pad("prompts", 11)
            + (self.prompts.isEmpty ? "bundled" : self.prompts.joined(separator: ", ") + " from --prompts, the rest bundled")
        return transcript + "\n" + prompts
    }

    /// The summary, or why there is none, and the call totals.
    public var body: String {
        var out = [""]
        if let summary {
            out.append(summary.text)
        } else if let error {
            out.append("summary  none: " + error)
        }
        out += ["", MeetingCliCall.totalsLine(calls, maxCalls: maxCalls)]
        return out.joined(separator: "\n")
    }

    /// The report as one JSON document, with the call totals.
    public func json() throws -> Data {
        try MeetingCliText.json(Document(report: self, totals: MeetingCliCall.totals(calls)))
    }

    private struct Document: Encodable {
        let report: MeetingCliSummaryReport
        let totals: MeetingCliCall.Totals

        func encode(to encoder: any Encoder) throws {
            try report.encode(to: encoder)
            var container = encoder.container(keyedBy: Keys.self)
            try container.encode(totals, forKey: .totals)
        }

        enum Keys: String, CodingKey { case totals }
    }
}

/// The transcript files of `meeting replay --save` and `meeting summarize`.
public enum MeetingCliTranscriptFile {
    /// Every segment, hidden ones included, oldest first, as a JSON array.
    public static func data(_ segments: [TranscriptSegment]) throws -> Data {
        try MeetingCliText.json(segments.sorted { ($0.startMs, $0.track.rawValue) < ($1.startMs, $1.track.rawValue) })
    }

    /// The segments of a saved transcript as lines of `meetingID`: a JSON array of segments, or an object whose
    /// `segments` is one (`meeting replay --json`). Each needs `track` ("me" or "them"), `startMs` and `text`;
    /// `endMs` (else the start), `speaker` and `hidden` are kept, and each line goes to its track's chunk in
    /// `chunkIDs`. Oldest first.
    public static func segments(from data: Data, meetingID: MeetingID, chunkIDs: [Track: ChunkID])
        throws(MeetingCliUsageError) -> [TranscriptSegment] {
        let decoder = JSONDecoder()
        guard let wire = (try? decoder.decode([WireSegment].self, from: data))
            ?? (try? decoder.decode(WireFile.self, from: data))?.segments else {
            throw MeetingCliUsageError("not a transcript: expected a JSON array of segments, each with track "
                + "(\"me\" or \"them\"), startMs and text")
        }
        return wire.map { line in
            let start = max(0, line.startMs)
            return TranscriptSegment(meetingID: meetingID, chunkID: chunkIDs[line.track] ?? ChunkID(), track: line.track,
                                     startMs: start, endMs: max(start, line.endMs ?? start), text: line.text,
                                     speaker: line.speaker, hidden: line.hidden)
        }
        .sorted { ($0.startMs, $0.track.rawValue) < ($1.startMs, $1.track.rawValue) }
    }

    private struct WireSegment: Decodable {
        var track: Track
        var startMs: Int
        var endMs: Int?
        var text: String
        var speaker: String?
        var hidden: SegmentHidden?
    }

    private struct WireFile: Decodable {
        var segments: [WireSegment]
    }
}
