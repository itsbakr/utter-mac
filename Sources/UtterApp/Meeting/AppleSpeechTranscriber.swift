import AVFoundation
import Speech
import UtterCore

/// Transcribes the same trimmed, dictation-masked PCM as Whisper. SpeechAnalyzer runs on this Mac.
/// Only an explicit request from Settings can start a model download.
actor AppleSpeechTranscriber: LocalTranscriber {
    enum Status: Sendable, Equatable { case unsupported, needsDownload, installed }
    private enum Failure: Error { case unavailable, incompatibleAudio }

    /// Both speech engines use English. Keep the exact locale macOS selected for the installed model.
    private static let english = Locale(identifier: "en-US")
    private var installedLocale: Locale?
    private var checkedAt: ContinuousClock.Instant?

    func status() async -> Status {
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Self.english) else {
            installedLocale = nil
            checkedAt = .now
            return .unsupported
        }
        // A model installed by another app can already be usable even before Yapnip reserves the locale.
        let installed = await SpeechTranscriber.installedLocales.contains(locale)
        installedLocale = installed ? locale : nil
        checkedAt = .now
        return installed ? .installed : .needsDownload
    }

    func isAvailable() async -> Bool {
        if let checkedAt, checkedAt.duration(to: .now) < .seconds(10) { return installedLocale != nil }
        return await status() == .installed
    }

    func install() async throws {
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Self.english) else {
            throw Failure.unavailable
        }
        let module = SpeechTranscriber(locale: locale, preset: .transcription)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            try await request.downloadAndInstall()
        }
        guard await status() == .installed else { throw Failure.unavailable }
    }

    func transcribe(_ audio: PCMAudio) async throws -> [WhisperSegment] {
        try Task.checkCancellation()
        guard !audio.samples.isEmpty else { return [] }
        guard await isAvailable(), let locale = installedLocale else { throw Failure.unavailable }
        let module = SpeechTranscriber(locale: locale, preset: .transcription)
        guard let format = await module.availableCompatibleAudioFormats.first(where: {
            $0.sampleRate == PCMAudio.sampleRate && $0.channelCount == 1 && $0.commonFormat == .pcmFormatInt16
        }) else { throw Failure.incompatibleAudio }
        let inputs = try Self.inputs(audio, format: format)
        let analyzer = SpeechAnalyzer(modules: [module], options: .init(priority: .utility, modelRetention: .lingering))
        return try await withTaskCancellationHandler {
            async let results = Self.segments(module, duration: audio.duration)
            do {
                guard let end = try await analyzer.analyzeSequence(inputs) else { throw Failure.incompatibleAudio }
                try Task.checkCancellation()
                try await analyzer.finalizeAndFinish(through: end)
                let segments = try await results
                try Task.checkCancellation()
                return segments
            } catch {
                await analyzer.cancelAndFinishNow()
                try Task.checkCancellation()
                checkedAt = nil
                throw error
            }
        } onCancel: {
            Task { await analyzer.cancelAndFinishNow() }
        }
    }

    /// Use small contiguous buffers even for long chunks. The first sample starts at zero in trimmed audio time.
    private static func inputs(_ audio: PCMAudio, format: AVAudioFormat) throws -> AsyncStream<AnalyzerInput> {
        let (inputs, writer) = AsyncStream.makeStream(of: AnalyzerInput.self)
        defer { writer.finish() }
        let frames = Int(PCMAudio.sampleRate)
        for offset in stride(from: 0, to: audio.samples.count, by: frames) {
            try Task.checkCancellation()
            let count = min(frames, audio.samples.count - offset)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
                  let samples = buffer.int16ChannelData?[0] else { throw Failure.incompatibleAudio }
            let destination = UnsafeMutableBufferPointer(start: samples, count: count)
            _ = destination.update(from: audio.samples[offset..<(offset + count)])
            buffer.frameLength = AVAudioFrameCount(count)
            writer.yield(AnalyzerInput(buffer: buffer))
        }
        return inputs
    }

    private static func segments(_ module: SpeechTranscriber, duration: TimeInterval) async throws -> [WhisperSegment] {
        var segments: [WhisperSegment] = []
        for try await result in module.results where result.isFinal {
            let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
            let start = max(0, result.range.start.seconds)
            let end = min(duration, result.range.end.seconds)
            guard !text.isEmpty, start < end else { continue }
            segments.append(WhisperSegment(start: start, end: end, text: text))
        }
        return segments
    }
}
