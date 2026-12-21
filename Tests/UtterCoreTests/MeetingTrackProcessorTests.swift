import Foundation
import Testing
@testable import UtterCore

/// Per-track VAD on the meeting timeline (SPEC 14.6): the -62 dBFS meeting threshold, frames forced unvoiced in
/// dictated or muted spans, about 15 levels a second, and voiced time.
@Suite struct MeetingTrackProcessorTests {
    private static let frame = VoiceActivityDetector.frameSamples

    /// A 440 Hz tone whose RMS is `dBFS`.
    private static func tone(dBFS: Double, seconds: Double, hz: Double = 440) -> [Int16] {
        let amplitude = 2.0.squareRoot() * 32_768 * pow(10, dBFS / 20)
        let count = Int(seconds * 16_000)
        return (0..<count).map { Int16((amplitude * sin(2 * .pi * hz * Double($0) / 16_000)).rounded()) }
    }

    /// Feeds `samples` in 20 ms pieces from `start`, like the recorder's drain, and returns every frame.
    private static func feed(_ processor: inout MeetingTrackProcessor, _ samples: [Int16], start: Int = 0,
                             unvoiced: [Range<Int>] = []) -> (frames: [VADFrame], levels: [Float]) {
        var frames: [VADFrame] = []
        var levels: [Float] = []
        var offset = 0
        while offset < samples.count {
            let piece = Array(samples[offset..<min(samples.count, offset + frame)])
            let result = processor.process(piece, startSample: start + offset, unvoiced: unvoiced)
            #expect(result.batch.startSample == start + frames.count * frame)
            frames += result.batch.frames
            if let level = result.level { levels.append(level) }
            offset += piece.count
        }
        return (frames, levels)
    }

    // MARK: Threshold

    @Test func quietSpeechIsVoicedAtTheMeetingThreshold() {
        // A room at about -69 dBFS for a second, then speech at -57 dBFS for 0.3 s: under dictation's -55 floor, over
        // the meeting's -62 (the floor settles near the room, so the threshold is the room plus 10 dB).
        let room = Self.tone(dBFS: -69, seconds: 1, hz: 180)
        let speech = Self.tone(dBFS: -57, seconds: 0.3)
        #expect(abs(VoiceActivityDetector.rmsDBFS(room.prefix(Self.frame)) + 69) < 0.5)
        #expect(abs(VoiceActivityDetector.rmsDBFS(speech.prefix(Self.frame)) + 57) < 0.5)

        var meeting = MeetingTrackProcessor(track: .me)
        var dictation = MeetingTrackProcessor(track: .me, absoluteThreshold: VoiceActivityDetector.absoluteThreshold)
        let meetingFrames = Self.feed(&meeting, room + speech).frames
        let dictationFrames = Self.feed(&dictation, room + speech).frames
        let speechFrames = speech.count / Self.frame
        let meetingVoiced = meetingFrames.suffix(speechFrames).filter(\.voiced).count
        let dictationVoiced = dictationFrames.suffix(speechFrames).filter(\.voiced).count
        #expect(meetingVoiced == speechFrames)
        #expect(dictationVoiced == 0)
        // The room itself is never speech.
        #expect(meetingFrames.prefix(room.count / Self.frame).allSatisfy { !$0.voiced })
        #expect(meeting.voicedMs == speechFrames * 20 && dictation.voicedMs == 0)
    }

    @Test func silenceAndPaddingAreUnvoiced() {
        var processor = MeetingTrackProcessor(track: .them)
        let result = Self.feed(&processor, [Int16](repeating: 0, count: 16_000))
        #expect(result.frames.count == 50 && result.frames.allSatisfy { !$0.voiced && $0.rmsDBFS == -120 })
        #expect(result.levels.allSatisfy { $0 == 0 } && processor.voicedMs == 0)
    }

    // MARK: Forced spans

    @Test func framesInDictatedOrMutedSpansAreForcedUnvoiced() {
        let loud = Self.tone(dBFS: -20, seconds: 1)
        var processor = MeetingTrackProcessor(track: .me)
        // A dictated span from 300 to 600 ms, and a muted span that only touches the last sample of frame 45.
        let spans = [4_800..<9_600, 14_719..<14_720]
        let result = Self.feed(&processor, loud, unvoiced: spans)
        #expect(result.frames.count == 50)
        for (index, frame) in result.frames.enumerated() {
            let start = index * Self.frame
            let forced = (15..<30).contains(index) || index == 45
            #expect(frame.voiced == !forced, "frame \(index) at sample \(start)")
            // The level is kept for the meter and diagnostics.
            #expect(frame.rmsDBFS > -21 && frame.rmsDBFS < -19)
        }
        #expect(processor.voicedMs == (50 - 16) * 20)
        // Spans before or after the batch, and empty spans, change nothing.
        var other = MeetingTrackProcessor(track: .me)
        let untouched = Self.feed(&other, loud, start: 32_000, unvoiced: [0..<32_000, 48_000..<60_000, 40_000..<40_000])
        #expect(untouched.frames.allSatisfy { $0.voiced })
    }

    @Test func overlapCountsAnySharedSample() {
        #expect(MeetingTrackProcessor.overlaps(0..<320, [319..<400]))
        #expect(!MeetingTrackProcessor.overlaps(0..<320, [320..<400]))
        #expect(!MeetingTrackProcessor.overlaps(320..<640, [0..<320]))
        #expect(!MeetingTrackProcessor.overlaps(0..<320, [100..<100]))
        #expect(MeetingTrackProcessor.overlaps(0..<320, [-50..<1]))
    }

    // MARK: Levels

    @Test func levelsComeFifteenTimesASecondOfAudio() {
        var processor = MeetingTrackProcessor(track: .them)
        let result = Self.feed(&processor, Self.tone(dBFS: -30, seconds: 3))
        #expect(result.levels.count == 45)
        // -30 dBFS sits 60% up the -60 to -10 dBFS meter.
        #expect(result.levels.allSatisfy { abs($0 - 0.6) < 0.02 })
    }

    @Test func aLongBatchReturnsOnlyTheLatestLevel() {
        var processor = MeetingTrackProcessor(track: .them)
        let loudThenSilent = Self.tone(dBFS: -10, seconds: 1) + [Int16](repeating: 0, count: 16_000)
        let result = processor.process(loudThenSilent, startSample: 0, unvoiced: [])
        #expect(result.batch.frames.count == 100)
        #expect(result.level == 0)
        // Under 1/15 s of audio has no level yet.
        var short = MeetingTrackProcessor(track: .me)
        #expect(short.process(Self.tone(dBFS: -20, seconds: 0.06), startSample: 0, unvoiced: []).level == nil)
        #expect(short.process(Self.tone(dBFS: -20, seconds: 0.02), startSample: 960, unvoiced: []).level != nil)
    }

    // MARK: Frames on the timeline

    @Test func framesFollowTheTimelineAcrossUnevenCalls() {
        var processor = MeetingTrackProcessor(track: .me)
        let audio = Self.tone(dBFS: -25, seconds: 0.2)   // 3200 samples, 10 frames
        let first = processor.process(Array(audio[0..<100]), startSample: 16_000, unvoiced: [])
        #expect(first.batch.frames.isEmpty && first.batch.startSample == 16_000)
        let second = processor.process(Array(audio[100..<1_000]), startSample: 16_100, unvoiced: [])
        #expect(second.batch.startSample == 16_000 && second.batch.frames.count == 3)
        let third = processor.process(Array(audio[1_000...]), startSample: 17_000, unvoiced: [])
        #expect(third.batch.startSample == 16_960 && third.batch.frames.count == 7)
        #expect(third.batch.endSample == 19_200 && processor.nextFrameStart == 19_200)
        #expect(processor.voicedMs == 200)
    }

    @Test func aJumpStartsANewFrameGrid() {
        var processor = MeetingTrackProcessor(track: .them)
        _ = processor.process(Self.tone(dBFS: -25, seconds: 0.03), startSample: 0, unvoiced: [])   // 480: one frame + 160
        let jumped = processor.process(Self.tone(dBFS: -25, seconds: 0.04), startSample: 10_000, unvoiced: [])
        #expect(jumped.batch.startSample == 10_000 && jumped.batch.frames.count == 2)
    }
}
