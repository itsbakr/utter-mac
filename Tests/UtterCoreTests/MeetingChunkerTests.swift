import Foundation
import Testing
@testable import UtterCore

@Suite struct MeetingChunkerTests {
    private let meetingID = MeetingID()
    private let frame = VoiceActivityDetector.frameSamples

    /// What a chunk covers, without its random ID.
    private struct Shape: Equatable {
        let startSample: Int
        let endSample: Int
        let trimMap: TrimMap
        let voicedMs: Int

        init(_ job: ChunkJob) {
            startSample = job.startSample
            endSample = job.endSample
            trimMap = job.trimMap
            voicedMs = job.voicedMs
        }
    }

    /// Frames for spans of speech and silence, in milliseconds (multiples of 20).
    private func frames(_ spans: [(voiced: Bool, ms: Int)]) -> [VADFrame] {
        spans.flatMap { span in
            [VADFrame](repeating: VADFrame(rmsDBFS: span.voiced ? -20 : -75, voiced: span.voiced), count: span.ms / 20)
        }
    }

    /// `repeats` runs of `runMs` of speech, each followed by `pauseMs` of silence, after `leadMs` of silence.
    private func pattern(runMs: Int, pauseMs: Int, repeats: Int, leadMs: Int = 0) -> [VADFrame] {
        frames([(false, leadMs)] + Array(repeating: [(true, runMs), (false, pauseMs)], count: repeats).flatMap { $0 })
    }

    /// Streams `frames` from sample `start` in batches of `batch` frames, then flushes.
    private func chunk(_ frames: [VADFrame], start: Int = 0, batch: Int = 5, visible: Bool = false,
                       track: Track = .them) -> [ChunkJob] {
        var chunker = MeetingChunker(meetingID: meetingID, track: track)
        chunker.windowVisible = visible
        var jobs: [ChunkJob] = []
        var index = 0
        while index < frames.count {
            let slice = Array(frames[index..<min(frames.count, index + batch)])
            jobs += chunker.append(TrackVADBatch(track: track, startSample: start + index * frame, frames: slice))
            index += batch
        }
        if let last = chunker.flush() { jobs.append(last) }
        return jobs
    }

    // MARK: - Cuts

    @Test func cutsAtTheFirstPauseAfterSixtySecondsOfIslands() throws {
        // 5 s of speech and 0.5 s pauses form one island. The first pause after 60 s begins at 60 s.
        let jobs = chunk(pattern(runMs: 5_000, pauseMs: 500, repeats: 40))
        let first = try #require(jobs.first)
        #expect(first.startSample == 0 && first.endSample == 3_010 * frame)    // 200 ms into the pause
        #expect(first.voicedMs == 55_000 && first.status == .pending && first.track == .them)
        #expect(first.meetingID == meetingID)
        #expect(first.trimMap == TrimMap(pieces: [TrimMap.Piece(start: 0, count: 3_010 * frame)], gapSamples: 4_800))
        try #require(jobs.count == 4)
        #expect(jobs[1].startSample == first.endSample && jobs[1].endSample == 6_035 * frame)
        for job in jobs.dropLast() {
            #expect(job.uploadSeconds >= 60 && job.uploadSeconds < 75)
        }
    }

    @Test func thirtySecondsWhileTheMeetingWindowShows() throws {
        let jobs = chunk(pattern(runMs: 5_000, pauseMs: 500, repeats: 20), visible: true)
        #expect(try #require(jobs.first).endSample == 1_635 * frame)
        for job in jobs.dropLast() {
            #expect(job.uploadSeconds >= 30 && job.uploadSeconds < 45)
        }
    }

    @Test func hardCutAtSeventyFiveSecondsOnTheQuietestHundredMs() throws {
        // Speech without a 400 ms pause, with one quieter 100 ms in the last 2 s before 75 s.
        var speech = [VADFrame](repeating: VADFrame(rmsDBFS: -20, voiced: true), count: 4_500)
        for index in 3_700..<3_705 { speech[index] = VADFrame(rmsDBFS: -40, voiced: true) }
        let jobs = chunk(speech)
        try #require(jobs.count == 2)
        #expect(jobs[0].endSample == 3_702 * frame)
        #expect(jobs[1].startSample == 3_702 * frame)
    }

    @Test func wallFlushAfterNinetySecondsWithEightSecondsOfIslands() throws {
        // A 1 s line every 10 s makes 1.6 s islands, far from 60 s. Due at 90 s, cut at the next pause.
        let lines = pattern(runMs: 1_000, pauseMs: 9_000, repeats: 20, leadMs: 5_000)
        let first = try #require(chunk(lines).first)
        #expect(first.startSample == 235 * frame)        // 300 ms before the first line
        #expect(first.endSample == 4_810 * frame)        // 200 ms into the pause after the line at 95 s
        #expect(first.uploadSeconds >= 8 && first.uploadSeconds < 30)
        #expect(first.trimMap.pieces.count == 10)
    }

    @Test func wallFlushAfterThreeMinutesWithAnyVoice() throws {
        // A 0.5 s "yeah" every 50 s: never 8 s of islands, so the chunk closes after 180 s.
        let lines = pattern(runMs: 500, pauseMs: 49_500, repeats: 6, leadMs: 25_000)
        let jobs = chunk(lines)
        let first = try #require(jobs.first)
        #expect(first.startSample == 1_235 * frame)
        #expect(first.endSample == 10_244 * frame)
        #expect(first.voicedMs == 2_000 && first.trimMap.pieces.count == 4)
        #expect(jobs.count == 2)
    }

    @Test func sparseYouTrackMakesFewRequests() {
        // 30 minutes with a 0.6 s reply every 20 s: about 15 requests instead of the 60 a 30 s clock would send.
        let replies = pattern(runMs: 600, pauseMs: 19_400, repeats: 90, leadMs: 2_000)
        let jobs = chunk(replies, track: .me)
        #expect(jobs.count >= 13 && jobs.count <= 16)
        #expect(jobs.allSatisfy { $0.track == .me })
        let billed = jobs.reduce(0) { $0 + WhisperBudget.billed($1.uploadSeconds) }
        #expect(billed < 200)
    }

    @Test func silenceMakesNoChunk() {
        #expect(chunk(frames([(false, 600_000)])).isEmpty)
        var chunker = MeetingChunker(meetingID: meetingID, track: .me)
        #expect(chunker.flush() == nil)
    }

    @Test func flushClosesWhatIsLeftAndTheTimelineGoesOn() throws {
        var chunker = MeetingChunker(meetingID: meetingID, track: .me)
        let speech = frames([(false, 2_000), (true, 3_000), (false, 1_000)])
        #expect(chunker.append(TrackVADBatch(track: .me, startSample: 16_000, frames: speech)).isEmpty)
        let flushed = chunker.flush()
        let job = try #require(flushed)
        #expect(job.startSample == 16_000 + 85 * frame && job.endSample == 16_000 + 300 * frame)
        #expect(job.voicedMs == 3_000 && job.track == .me)
        #expect(chunker.flush() == nil)
        // After a pause the next batch continues where the chunk ended.
        let more = frames([(true, 1_000)])
        #expect(chunker.append(TrackVADBatch(track: .me, startSample: 16_000 + 300 * frame, frames: more)).isEmpty)
        let next = chunker.flush()
        #expect(next?.startSample == 16_000 + 300 * frame)
    }

    @Test func batchSizesNeverChangeTheChunks() {
        let speech = pattern(runMs: 4_200, pauseMs: 700, repeats: 60, leadMs: 1_300)
        let reference = chunk(speech, batch: 5).map(Shape.init)
        #expect(reference.count > 3)
        for batch in [1, 7, 333, speech.count] {
            #expect(chunk(speech, batch: batch).map(Shape.init) == reference, "batches of \(batch)")
        }
    }

    @Test func aHoleInTheTimelineClosesTheOpenChunk() throws {
        var chunker = MeetingChunker(meetingID: meetingID, track: .them)
        let speech = frames([(true, 10_000)])
        #expect(chunker.append(TrackVADBatch(track: .them, startSample: 0, frames: speech)).isEmpty)
        let closed = chunker.append(TrackVADBatch(track: .them, startSample: 192_000, frames: speech))
        #expect(closed.count == 1 && closed.first?.endSample == 160_000)
        let rest = chunker.flush()
        #expect(rest?.startSample == 192_000)
    }

    @Test func framesSentTwiceAreSkippedAndOtherTracksIgnored() throws {
        var chunker = MeetingChunker(meetingID: meetingID, track: .me)
        let speech = frames([(true, 2_000)])
        #expect(chunker.append(TrackVADBatch(track: .me, startSample: 0, frames: speech)).isEmpty)
        #expect(chunker.append(TrackVADBatch(track: .me, startSample: 50 * frame, frames: speech)).isEmpty)
        #expect(chunker.append(TrackVADBatch(track: .them, startSample: 150 * frame, frames: speech)).isEmpty)
        let flushed = chunker.flush()
        let job = try #require(flushed)
        #expect(job.startSample == 0 && job.endSample == 150 * frame && job.voicedMs == 3_000)
    }

    @Test func eachChunkUploadsItsIslands() {
        let speech = pattern(runMs: 2_000, pauseMs: 2_500, repeats: 40, leadMs: 700)
        for job in chunk(speech) {
            let first = job.startSample / frame
            let slice = Array(speech[first..<min(speech.count, job.endSample / frame)])
            #expect(job.trimMap == TrimMap.islands(frames: slice, startSample: job.startSample))
            #expect(job.uploadSeconds <= Double(job.endSample - job.startSample) / 16_000)
        }
    }

    // MARK: - Planning from the file

    /// Speech bursts (a 220 Hz tone) and silences, in seconds.
    private func audio(_ spans: [(speech: Bool, seconds: Double)]) -> [Int16] {
        spans.flatMap { span in
            span.speech ? Fixtures.speech(seconds: span.seconds).samples
                : [Int16](repeating: 0, count: Int(span.seconds * 16_000))
        }
    }

    private func write(_ samples: [Int16], to files: MeetingFiles, track: Track) throws {
        try files.ensureFolder(meetingID)
        var data = Data(capacity: samples.count * 2)
        for sample in samples { withUnsafeBytes(of: sample.littleEndian) { data.append(contentsOf: $0) } }
        try data.write(to: files.pcm(meetingID, track))
    }

    /// What the recorder sends: the meeting VAD over 100 ms batches from `fromSample`.
    private func streamed(_ samples: [Int16], fromSample: Int, track: Track) -> [ChunkJob] {
        var detector = VoiceActivityDetector(absoluteThreshold: VoiceActivityDetector.meetingAbsoluteThreshold)
        var chunker = MeetingChunker(meetingID: meetingID, track: track)
        var jobs: [ChunkJob] = []
        var position = fromSample
        var frameStart = fromSample
        while position < samples.count {
            let end = min(samples.count, position + 1_600)
            let batch = detector.feed(samples[position..<end])
            if !batch.isEmpty {
                jobs += chunker.append(TrackVADBatch(track: track, startSample: frameStart, frames: batch))
                frameStart += batch.count * frame
            }
            position = end
        }
        if let last = chunker.flush() { jobs.append(last) }
        return jobs
    }

    @Test func offlinePlanEqualsStreaming() throws {
        let files = MeetingSamples.temporaryFiles()
        defer { try? FileManager.default.removeItem(at: files.base) }
        var spans: [(speech: Bool, seconds: Double)] = [(false, 1.3)]
        for index in 0..<16 { spans += [(true, 4.1), (false, index % 5 == 4 ? 3.0 : 0.62)] }
        let samples = audio(spans)
        try write(samples, to: files, track: .them)
        let reader = MeetingPCMReader(files: files)

        let planned = try MeetingChunker.plan(meetingID: meetingID, track: .them, reader: reader, fromSample: 0)
        #expect(planned.count >= 2)
        #expect(planned.map(Shape.init) == streamed(samples, fromSample: 0, track: .them).map(Shape.init))

        let later = 40 * 16_000
        let replanned = try MeetingChunker.plan(meetingID: meetingID, track: .them, reader: reader, fromSample: later)
        #expect(replanned.map(Shape.init) == streamed(samples, fromSample: later, track: .them).map(Shape.init))
        #expect(replanned.allSatisfy { $0.startSample >= later })

        // A missing track plans nothing.
        #expect(try MeetingChunker.plan(meetingID: meetingID, track: .me, reader: reader, fromSample: 0).isEmpty)
    }

    @Test func planReadsDictatedSpansAsSilence() throws {
        let files = MeetingSamples.temporaryFiles()
        defer { try? FileManager.default.removeItem(at: files.base) }
        let samples = audio([(false, 1), (true, 3), (false, 2), (true, 3), (false, 1)])
        try write(samples, to: files, track: .me)
        let reader = MeetingPCMReader(files: files)
        let all = try MeetingChunker.plan(meetingID: meetingID, track: .me, reader: reader, fromSample: 0)
        let dictated = try MeetingChunker.plan(meetingID: meetingID, track: .me, reader: reader, fromSample: 0,
                                               silenced: [6 * 16_000..<9 * 16_000])
        #expect(all.reduce(0) { $0 + $1.voicedMs } >= 5_900)
        #expect(dictated.reduce(0) { $0 + $1.voicedMs } <= 3_200)
        #expect(dictated.allSatisfy { job in job.trimMap.pieces.allSatisfy { $0.end <= 6 * 16_000 + 5_000 } })
    }
}
