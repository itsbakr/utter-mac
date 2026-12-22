import AVFoundation
import Foundation
import Testing
@testable import UtterCore

/// Synthetic 16 kHz signals: sine tones stand in for speech, low white noise for room silence.
private enum Signal {
    static let rate = 16_000

    static func tone(_ seconds: Double, dbfs: Double = -20, hz: Double = 220) -> [Int16] {
        let amplitude = 32_768 * pow(10, dbfs / 20) * 2.0.squareRoot()
        return (0..<Int(seconds * Double(rate))).map { i in
            Int16(clamping: Int((amplitude * sin(2 * .pi * hz * Double(i) / Double(rate))).rounded()))
        }
    }

    static func quiet(_ seconds: Double, dbfs: Double = -75, seed: UInt64 = 7) -> [Int16] {
        let amplitude = 32_768 * pow(10, dbfs / 20) * 3.0.squareRoot()
        var state = seed
        return (0..<Int(seconds * Double(rate))).map { _ in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let unit = Double(state >> 11) / Double(1 << 53) * 2 - 1
            return Int16(clamping: Int((unit * amplitude).rounded()))
        }
    }

    /// Room tone whose level changes every 20 ms, uniformly within `range` dBFS, like a real mic.
    static func room(_ seconds: Double, range: ClosedRange<Double>, seed: UInt64 = 11) -> [Int16] {
        var state = seed
        var out: [Int16] = []
        for block in 0..<Int(seconds * 50) {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let unit = Double(state >> 11) / Double(1 << 53)
            let level = range.lowerBound + unit * (range.upperBound - range.lowerBound)
            out += quiet(0.02, dbfs: level, seed: seed &+ UInt64(block))
        }
        return out
    }

    static func audio(_ parts: [Int16]...) -> PCMAudio { PCMAudio(samples: parts.flatMap { $0 }) }

    static func tempURL(_ ext: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("utter-test-\(UUID().uuidString).\(ext)")
    }
}

private func frames(_ pattern: [(voiced: Bool, count: Int)]) -> [VADFrame] {
    pattern.flatMap { part in Array(repeating: VADFrame(rmsDBFS: part.voiced ? -20 : -70, voiced: part.voiced),
                                    count: part.count) }
}

@Suite("Voice activity")
struct VoiceActivityTests {
    @Test func toneBurstIsVoicedWithHangover() {
        let audio = Signal.audio(Signal.quiet(0.5), Signal.tone(1.0), Signal.quiet(0.5))
        let result = VoiceActivityDetector.analyze(audio)
        #expect(result.count == 100)
        #expect(result.firstIndex(where: \.voiced) == 25)
        #expect(result.lastIndex(where: \.voiced) == 79)          // 50 tone frames plus 5 hangover frames
        #expect(abs(VoiceActivityDetector.voicedDuration(result) - 1.1) < 1e-9)
        #expect(abs(VoiceActivityDetector.longestVoicedRun(result) - 1.1) < 1e-9)
        #expect(result[40].rmsDBFS > -21 && result[40].rmsDBFS < -19)
    }

    @Test func roomNoiseIsNotVoiced() {
        for dbfs in [-80.0, -70, -65] {
            let result = VoiceActivityDetector.analyze(PCMAudio(samples: Signal.quiet(3, dbfs: dbfs)))
            #expect(!result.contains { $0.voiced }, "noise at \(dbfs) dBFS")
        }
        let digital = VoiceActivityDetector.analyze(PCMAudio(samples: Array(repeating: 0, count: 16_000)))
        #expect(digital.allSatisfy { !$0.voiced && $0.rmsDBFS == -120 })
    }

    @Test func meetingThresholdHearsAQuieterVoice() {
        // A quiet room, then a voice at -56.5 dBFS: under dictation's -55 floor, over the meeting's -62
        let audio = Signal.audio(Signal.quiet(1, dbfs: -69.5), Signal.tone(0.5, dbfs: -56.5, hz: 250))
        let dictation = VoiceActivityDetector.analyze(audio)
        let meeting = VoiceActivityDetector.analyze(audio, absoluteThreshold: VoiceActivityDetector.meetingAbsoluteThreshold)
        #expect(dictation.count == 75 && meeting.count == 75)
        #expect(!dictation[50...].contains { $0.voiced })
        #expect(meeting[50...].allSatisfy { $0.voiced })
        #expect(!meeting[..<50].contains { $0.voiced })
    }

    @Test func floorRisesUnderSteadyNoiseThenSpeechStandsOut() {
        // A -45 dBFS fan starts out voiced (floor -60) until the floor has risen 5 dB, 0.05 dB a frame.
        let audio = Signal.audio(Signal.quiet(4, dbfs: -45), Signal.tone(1, dbfs: -25), Signal.quiet(1, dbfs: -45))
        let result = VoiceActivityDetector.analyze(audio)
        #expect(result[0].voiced)
        #expect(result[150..<200].allSatisfy { !$0.voiced })
        #expect(result[200..<250].allSatisfy { $0.voiced })
        #expect(result[260..<300].allSatisfy { !$0.voiced })
    }

    /// What the built-in mic delivers after start: about 160 ms of near silence, a short ramp, then the room.
    private static func warmUp() -> [Int16] {
        Array(repeating: 0, count: 2_560) + Signal.quiet(0.02, dbfs: -87) + Signal.quiet(0.02, dbfs: -63)
    }

    @Test func micWarmUpDoesNotTurnTheRoomIntoSpeech() {
        // Measured live on a MacBook Air built-in mic: after the warm-up, a room at -53 to -47 dBFS.
        let audio = Signal.audio(Self.warmUp(), Signal.room(1.2, range: -53 ... -47), Signal.tone(1, dbfs: -28))
        let result = VoiceActivityDetector.analyze(audio)
        #expect(VoiceActivityDetector.longestVoicedRun(Array(result[..<70])) < 0.25)
        #expect(result[70..<120].allSatisfy { $0.voiced })
    }

    @Test func twentySilentHoldsNeverPassTheVoicedCheck() {
        for seed in UInt64(1)...20 {
            let seconds = 1 + Double(seed % 5)
            let hold = Signal.audio(Self.warmUp(), Signal.room(seconds, range: -60 ... -47, seed: seed * 101))
            let run = VoiceActivityDetector.longestVoicedRun(VoiceActivityDetector.analyze(hold))
            #expect(run < 0.25, "seed \(seed), \(seconds) s hold, run \(run) s")
        }
    }

    @Test func thinkingPauseInARealisticRoomIsNotSpeech() {
        // Like a recorded take: room tone before speaking, then a 3.5 s pause at -60 to -48 dBFS.
        let room: ClosedRange<Double> = -60 ... -48
        let audio = Signal.audio(Signal.room(0.4, range: room, seed: 5), Signal.tone(1.5, dbfs: -25),
                                 Signal.room(3.5, range: room), Signal.tone(1.5, dbfs: -25),
                                 Signal.room(0.3, range: room, seed: 9))
        let result = VoiceActivityDetector.analyze(audio)
        #expect(VoiceActivityDetector.voicedDuration(Array(result[100..<270])) < 0.1)
        let trimmed = SilenceTrimmer.trim(audio, frames: result)
        #expect(trimmed.duration < audio.duration - 2.7)            // the pause keeps 0.6 s plus hangover
    }

    @Test func backgroundAsLoudAsSpeechKeepsEverything() {
        let audio = Signal.audio(Signal.room(2, range: -34 ... -28), Signal.tone(1, dbfs: -24),
                                 Signal.room(3, range: -34 ... -28), Signal.tone(1, dbfs: -24))
        let result = VoiceActivityDetector.analyze(audio)
        #expect(SilenceTrimmer.trim(audio, frames: result).samples.count == audio.samples.count)
    }

    @Test func streamingMatchesBatchForAnySliceSizes() {
        let audio = Signal.audio(Signal.quiet(0.3), Signal.tone(0.7), Signal.quiet(0.4), Signal.tone(0.2))
        var detector = VoiceActivityDetector()
        var streamed: [VADFrame] = []
        var offset = 0
        for size in [1, 7, 319, 320, 321, 1_000, 4_801].cycled(until: audio.samples.count) {
            let end = min(audio.samples.count, offset + size)
            streamed += detector.feed(audio.samples[offset..<end])
            offset = end
        }
        #expect(streamed == VoiceActivityDetector.analyze(audio))
    }

    @Test func longestRunToleratesGapsUpTo60ms() {
        let bridged = frames([(true, 10), (false, 3), (true, 10)])
        #expect(abs(VoiceActivityDetector.longestVoicedRun(bridged) - 0.46) < 1e-9)
        #expect(abs(VoiceActivityDetector.voicedDuration(bridged) - 0.40) < 1e-9)
        let split = frames([(false, 4), (true, 10), (false, 4), (true, 12)])
        #expect(abs(VoiceActivityDetector.longestVoicedRun(split) - 0.24) < 1e-9)
        #expect(VoiceActivityDetector.longestVoicedRun([]) == 0)
    }

    @Test func clickIsShorterThanTheVoicedCheck() {
        let audio = Signal.audio(Signal.quiet(1), Signal.tone(0.02, dbfs: -10), Signal.quiet(1))
        #expect(VoiceActivityDetector.longestVoicedRun(VoiceActivityDetector.analyze(audio)) < 0.25)
    }
}

@Suite("Silence trimming")
struct SilenceTrimmerTests {
    @Test func keepsPaddingAndShortensLongPause() {
        let audio = Signal.audio(Signal.quiet(1), Signal.tone(2), Signal.quiet(3), Signal.tone(2), Signal.quiet(1))
        let trimmed = SilenceTrimmer.trim(audio, frames: VoiceActivityDetector.analyze(audio))
        // Span 0.85 s to 8.25 s; the 2.9 s unvoiced pause keeps 0.3 s on each side.
        #expect(trimmed.samples.count == 81_600)
        #expect(trimmed.samples.first == audio.samples[13_600])
        #expect(trimmed.samples.last == audio.samples[131_999])
    }

    @Test func shortPausesStay() {
        let audio = Signal.audio(Signal.tone(1), Signal.quiet(1.4), Signal.tone(1))
        let trimmed = SilenceTrimmer.trim(audio, frames: VoiceActivityDetector.analyze(audio))
        #expect(trimmed.samples.count == audio.samples.count)
    }

    @Test func fortyFiveSecondTakeWithFiveSecondsOfPausesUploadsAboutForty() {
        let audio = Signal.audio(Signal.quiet(0.5), Signal.tone(13.5), Signal.quiet(2.5), Signal.tone(13),
                                 Signal.quiet(2.5), Signal.tone(12.5), Signal.quiet(0.5))
        #expect(audio.duration == 45)
        let trimmed = SilenceTrimmer.trim(audio, frames: VoiceActivityDetector.analyze(audio))
        #expect(trimmed.duration > 39.5 && trimmed.duration < 41.5)
    }

    @Test func nothingVoicedGivesEmptyAudio() {
        let audio = PCMAudio(samples: Signal.quiet(2))
        #expect(SilenceTrimmer.trim(audio, frames: VoiceActivityDetector.analyze(audio)).samples.isEmpty)
        #expect(SilenceTrimmer.trim(PCMAudio(), frames: []).samples.isEmpty)
    }

    @Test func toleratesFramesLongerThanAudio() {
        let audio = PCMAudio(samples: Signal.tone(0.1))
        let trimmed = SilenceTrimmer.trim(audio, frames: frames([(true, 50)]))
        #expect(trimmed.samples.count == audio.samples.count)
    }
}

@Suite("Chunk planning")
struct ChunkPlannerTests {
    @Test func takesUnder25SecondsAreNeverCut() {
        var parts: [[Int16]] = []
        for _ in 0..<8 { parts += [Signal.tone(2.4), Signal.quiet(0.6)] }
        let audio = PCMAudio(samples: parts.flatMap { $0 })
        #expect(audio.duration == 24)
        #expect(ChunkPlanner.plan(audio).isEmpty)
    }

    @Test func cutsInFirstPauseAfter25Seconds() {
        let audio = Signal.audio(Signal.tone(10), Signal.quiet(0.6), Signal.tone(9.4), Signal.quiet(0.6),
                                 Signal.tone(7.4), Signal.quiet(0.6), Signal.tone(6.4))
        // The pause at 28 s is unvoiced from 28.1 s (hangover); the cut lands 200 ms later.
        #expect(ChunkPlanner.plan(audio) == [1_415 * 320])
    }

    @Test func pauseStraddling25SecondsCountsFromTheMark() {
        let audio = Signal.audio(Signal.tone(24.5), Signal.quiet(1.5), Signal.tone(5))
        #expect(ChunkPlanner.plan(audio) == [1_260 * 320])
    }

    @Test func hardCutOnQuietestWindowBy40Seconds() {
        let audio = Signal.audio(Signal.tone(39), Signal.tone(0.1, dbfs: -50), Signal.tone(5.9))
        #expect(ChunkPlanner.plan(audio) == [1_952 * 320])
    }

    @Test func streamingFeedMatchesOfflinePlan() {
        let audio = Signal.audio(Signal.tone(26), Signal.quiet(0.5), Signal.tone(45))
        let all = VoiceActivityDetector.analyze(audio)
        var planner = ChunkPlanner()
        var cuts: [Int] = []
        var index = 0
        while index < all.count {
            let end = min(all.count, index + 5)
            cuts += planner.feed(Array(all[index..<end]))
            index = end
        }
        #expect(cuts.map { $0 * 320 } == ChunkPlanner.plan(audio))
        #expect(cuts.count == 2)
        #expect(cuts[0] < cuts[1] && cuts[1] - cuts[0] <= ChunkPlanner.maxChunkFrames)
    }

    @Test func sixtySecondsOfNonstopSpeechNeedsAtMostThreeRequests() {
        let cuts = ChunkPlanner.plan(PCMAudio(samples: Signal.tone(60)))
        #expect(cuts.count + 1 <= 3)
        #expect(cuts.allSatisfy { $0 >= 25 * 16_000 })
    }
}

@Suite("Audio codec")
struct AudioCodecTests {
    private let speechLike = Signal.audio(Signal.quiet(0.3, dbfs: -50), Signal.tone(1.2, dbfs: -12, hz: 330),
                                          Signal.quiet(0.5, dbfs: -40, seed: 3), Signal.tone(1, dbfs: -6, hz: 97))

    @Test func flacRoundTripIsBitExactAndSmallerThanWav() throws {
        let flac = try AudioCodec.encode(speechLike, as: .flac)
        let wav = try AudioCodec.encode(speechLike, as: .wav)
        #expect(flac.format == .flac && flac.filename == "yapnip.flac")
        #expect(flac.duration == speechLike.duration)
        #expect(flac.data.count < wav.data.count)
        #expect(try decoded(flac) == speechLike.samples)
    }

    @Test func wavRoundTripIsBitExact() throws {
        let wav = try AudioCodec.encode(speechLike, as: .wav)
        #expect(wav.data.count == 44 + speechLike.samples.count * 2)
        #expect(wav.data.prefix(4) == Data("RIFF".utf8))
        #expect(try decoded(wav) == speechLike.samples)
    }

    @Test func emptyAudioIsNotEncoded() {
        #expect(throws: AudioCodecError.self) { try AudioCodec.encode(PCMAudio(), as: .flac) }
        #expect(throws: AudioCodecError.self) { try AudioCodec.encode(PCMAudio(), as: .wav) }
    }

    @Test func rawPCMReaderIgnoresTrailingOddByte() throws {
        let url = Signal.tempURL("pcm")
        defer { try? FileManager.default.removeItem(at: url) }
        var data = speechLike.samples.withUnsafeBytes { Data($0) }
        data.append(0x7F)
        try data.write(to: url)
        #expect(try AudioCodec.readRawPCM(url) == speechLike)
        #expect(throws: AudioCodecError.self) { try AudioCodec.readRawPCM(Signal.tempURL("pcm")) }
    }

    @Test func archiveAsFLACReplacesThePCMFile() throws {
        let pcm = try writePCM(speechLike)
        let flac = try AudioCodec.archive(pcmAt: pcm, as: .flac)
        defer { try? FileManager.default.removeItem(at: flac) }
        #expect(flac.pathExtension == "flac")
        #expect(!FileManager.default.fileExists(atPath: pcm.path))
        #expect(try permissions(flac) == 0o600)
        #expect(try AudioCodec.decode(contentsOf: flac) == speechLike)
    }

    @Test func archiveAsAACKeepsTheDuration() throws {
        let pcm = try writePCM(speechLike)
        let m4a = try AudioCodec.archive(pcmAt: pcm, as: .aac)
        defer { try? FileManager.default.removeItem(at: m4a) }
        #expect(m4a.pathExtension == "m4a")
        #expect(try permissions(m4a) == 0o600)
        let size = try #require(try FileManager.default.attributesOfItem(atPath: m4a.path)[.size] as? Int)
        #expect(size < speechLike.samples.count)                    // well under 16-bit PCM size
        let back = try AudioCodec.decode(contentsOf: m4a)
        #expect(abs(back.duration - speechLike.duration) < 0.1)
    }

    @Test func decodeResamplesAndDownmixes48kStereo() throws {
        let url = Signal.tempURL("wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let rate = 48_000.0
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate,
                                       AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 32,
                                       AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32,
                                   interleaved: false)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 48_000))
        let channels = try #require(buffer.floatChannelData)
        buffer.frameLength = 48_000
        let amplitude = Float(pow(10, -20.0 / 20) * 2.0.squareRoot())
        for i in 0..<48_000 {
            let value = amplitude * Float(sin(2 * .pi * 1_000 * Double(i) / rate))
            channels[0][i] = value
            channels[1][i] = value
        }
        try file.write(from: buffer)
        file.close()

        let audio = try AudioCodec.decode(contentsOf: url)
        #expect(abs(audio.samples.count - 16_000) <= 64)
        let level = VoiceActivityDetector.rmsDBFS(audio.samples[800..<15_000])
        #expect(abs(level + 20) < 0.5)
        let crossings = zip(audio.samples, audio.samples.dropFirst()).filter { ($0 < 0) != ($1 < 0) }.count
        #expect(abs(crossings - 2_000) <= 20)
    }

    @Test func decodeRejectsNonAudio() throws {
        let url = Signal.tempURL("flac")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("not audio".utf8).write(to: url)
        #expect(throws: AudioCodecError.self) { try AudioCodec.decode(contentsOf: url) }
    }

    @Test func resamplerStreamsBuffersLikeOnePiece() {
        let resampler = PCMResampler()
        let rate = 48_000.0
        let input = (0..<48_000).map { Float(0.25 * sin(2 * .pi * 440 * Double($0) / rate)) }
        var out: [Int16] = []
        for start in stride(from: 0, to: input.count, by: 512) {
            let slice = input[start..<min(input.count, start + 512)]
            out += Array(slice).withUnsafeBufferPointer { resampler.convert($0, sampleRate: rate) }
        }
        out += resampler.flush()
        #expect(abs(out.count - 16_000) <= 32)

        // A rate change mid-stream flushes the old converter instead of dropping its tail.
        let more = Array(repeating: Float(0.1), count: 16_000)
        let changed = more.withUnsafeBufferPointer { resampler.convert($0, sampleRate: 16_000) } + resampler.flush()
        #expect(abs(changed.count - 16_000) <= 32)
    }

    @Test func downmixAveragesChannels() throws {
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2,
                                                interleaved: false))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4))
        let channels = try #require(buffer.floatChannelData)
        buffer.frameLength = 4
        for i in 0..<4 {
            channels[0][i] = 0.5
            channels[1][i] = Float(i) * 0.1
        }
        var mono: [Float] = []
        PCMResampler.downmix(buffer, into: &mono)
        #expect(mono.count == 4)
        #expect(abs(mono[3] - 0.4) < 1e-6)
    }

    @Test func trimAndEncodeTenSecondsIsFast() throws {
        let audio = Signal.audio(Signal.quiet(1), Signal.tone(8), Signal.quiet(1))
        let start = Date()
        let trimmed = SilenceTrimmer.trim(audio, frames: VoiceActivityDetector.analyze(audio))
        _ = try AudioCodec.encode(trimmed, as: .flac)
        #expect(Date().timeIntervalSince(start) < 1.0)               // release target is about 10 ms
    }

    private func decoded(_ encoded: EncodedAudio) throws -> [Int16] {
        let url = Signal.tempURL(encoded.format.rawValue)
        defer { try? FileManager.default.removeItem(at: url) }
        try encoded.data.write(to: url)
        return try AudioCodec.decode(contentsOf: url).samples
    }

    private func writePCM(_ audio: PCMAudio) throws -> URL {
        let url = Signal.tempURL("pcm")
        try audio.samples.withUnsafeBytes { Data($0) }.write(to: url)
        return url
    }

    private func permissions(_ url: URL) throws -> Int {
        try #require(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
    }
}

private extension Array where Element == Int {
    /// Repeats the sizes until they cover `total`.
    func cycled(until total: Int) -> [Int] {
        var out: [Int] = []
        var sum = 0
        while sum < total {
            for size in self where sum < total {
                out.append(size)
                sum += size
            }
        }
        return out
    }
}
