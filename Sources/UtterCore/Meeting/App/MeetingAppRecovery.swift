import Foundation

/// Crash recovery for a meeting left recording or paused (SPEC 14.7, 14.9): what to write and what to plan before
/// anything else runs on it. Pure; the app reads the inputs, writes the closed marks, runs `MeetingChunker.plan`
/// off the main thread with each track plan, enqueues the chunks, and only then changes the state and purges.
///
/// The order matters. An open mark silences everything from its start to the end of whatever is read, so every
/// open mark is closed first, at the end of its own track's file (`me.pcm` for a dictated span, the longer file
/// for a mark with no track). Each track is then planned from the end of its last stored chunk: planning makes new
/// chunk IDs, so planning twice from the same point would queue the same audio twice.
public enum MeetingAppRecovery {
    /// One track's plan: `MeetingChunker.plan(meetingID:track:reader:fromSample:silenced:)` with these values.
    public struct TrackPlan: Sendable, Equatable {
        public var track: Track
        /// The end of the track's last stored chunk; 0 when none was stored.
        public var fromSample: Int
        /// Dictated spans, which read as silence (the Me track only).
        public var silenced: [Range<Int>]

        public init(track: Track, fromSample: Int, silenced: [Range<Int>]) {
            self.track = track
            self.fromSample = fromSample
            self.silenced = silenced
        }
    }

    public struct Plan: Sendable, Equatable {
        /// The marks a crash left open, closed; write each with `addMark` (it replaces the row in place) before
        /// planning.
        public var closedMarks: [MeetingMark]
        /// Me, then Them.
        public var tracks: [TrackPlan]
        /// The recorded length, from the longer file, for the record's `recordedMs`.
        public var recordedMs: Int

        public init(closedMarks: [MeetingMark], tracks: [TrackPlan], recordedMs: Int) {
            self.closedMarks = closedMarks
            self.tracks = tracks
            self.recordedMs = recordedMs
        }
    }

    /// The plan for one meeting from its stored marks and chunks and each file's length in samples.
    public static func plan(marks: [MeetingMark], chunks: [ChunkJob], sampleCounts: [Track: Int]) -> Plan {
        let longest = sampleCounts.values.max() ?? 0
        var closed: [MeetingMark] = []
        var current: [MeetingMark] = []
        for mark in marks {
            guard mark.endMs == nil else {
                current.append(mark)
                continue
            }
            let length = mark.track.map { sampleCounts[$0] ?? 0 } ?? longest
            var done = mark
            done.endMs = max(mark.startMs, endMs(samples: length))
            closed.append(done)
            current.append(done)
        }
        let tracks = Track.allCases.map { track -> TrackPlan in
            let from = chunks.filter { $0.track == track }.map(\.endSample).max() ?? 0
            let count = sampleCounts[track] ?? 0
            let silenced = track == .me
                ? current.filter { $0.kind == .dictated && ($0.track ?? .me) == .me }
                    .map { $0.sampleRange(openEnd: count) }
                    .filter { !$0.isEmpty }
                : []
            return TrackPlan(track: track, fromSample: from, silenced: silenced)
        }
        return Plan(closedMarks: closed, tracks: tracks, recordedMs: endMs(samples: longest))
    }

    /// A file length in samples as a mark's end: milliseconds rounded up, as the recorder rounds span ends.
    public static func endMs(samples: Int) -> Int {
        (max(0, samples) + MeetingTimeline.samplesPerMs - 1) / MeetingTimeline.samplesPerMs
    }
}
