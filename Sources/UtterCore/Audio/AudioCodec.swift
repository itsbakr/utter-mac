// `PCMResampler.downmix` is adapted from Yap `Sources/Services/AudioDownmix.swift` (MIT, Copyright (c) 2026
// Frigade, Inc.); see THIRD_PARTY_NOTICES.md.

import AVFoundation
import Foundation

public enum AudioCodecError: Error, Sendable { case unreadable, encodeFailed(String) }

/// How a finished take's audio is kept for history: FLAC while it may be retried, AAC once it succeeded.
public enum AudioArchiveFormat: String, Sendable, CaseIterable {
    case flac, aac

    public var fileExtension: String { self == .flac ? "flac" : "m4a" }
}

/// File-level codecs on AVAudioFile. No AVAudioEngine here.
public enum AudioCodec {
    static let blockFrames: AVAudioFrameCount = 32_768

    /// Encodes 16 kHz mono Int16 PCM for upload: FLAC through a temp file, WAV built in memory.
    /// Throws `encodeFailed` for empty audio; skip the upload instead.
    public static func encode(_ audio: PCMAudio, as format: AudioUploadFormat) throws -> EncodedAudio {
        guard !audio.samples.isEmpty else { throw AudioCodecError.encodeFailed("empty audio") }
        switch format {
        case .wav:
            return EncodedAudio(data: wavData(audio), format: .wav, duration: audio.duration)
        case .flac:
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("utter-\(UUID().uuidString).flac")
            defer { try? FileManager.default.removeItem(at: url) }
            try writeFLAC(audio, to: url)
            guard let data = try? Data(contentsOf: url) else { throw AudioCodecError.encodeFailed("temp file unreadable") }
            return EncodedAudio(data: data, format: .flac, duration: audio.duration)
        }
    }

    /// Reads any CoreAudio-readable file (WAV, FLAC, M4A) and converts it to 16 kHz mono Int16.
    public static func decode(contentsOf url: URL) throws -> PCMAudio {
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: url) } catch { throw AudioCodecError.unreadable }
        let source = file.fileFormat
        if source.sampleRate == PCMAudio.sampleRate, source.channelCount == 1 {
            // Reading 16 kHz mono straight as Int16 keeps lossless round trips bit exact.
            guard let direct = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: false)
            else { throw AudioCodecError.unreadable }
            return try readInt16(direct)
        }
        return try readResampled(file)
    }

    /// Reads a raw Int16 little-endian PCM file written during recording. A trailing odd byte is ignored.
    public static func readRawPCM(_ url: URL) throws -> PCMAudio {
        guard let data = try? Data(contentsOf: url) else { throw AudioCodecError.unreadable }
        let count = data.count / 2
        var samples = [Int16](repeating: 0, count: count)
        _ = samples.withUnsafeMutableBytes { data.copyBytes(to: $0, from: 0..<(count * 2)) }
        #if _endian(big)
        samples = samples.map { Int16(littleEndian: $0) }
        #endif
        return PCMAudio(samples: samples)
    }

    /// History storage: FLAC for takes that may be retried, AAC 32 kbps M4A once a take succeeded.
    public static func writeFLAC(_ audio: PCMAudio, to url: URL) throws {
        try write(audio, to: url, settings: [
            AVFormatIDKey: kAudioFormatFLAC,
            AVSampleRateKey: PCMAudio.sampleRate,
            AVNumberOfChannelsKey: 1,
        ])
    }

    public static func writeAAC(_ audio: PCMAudio, to url: URL, bitRate: Int = 32_000) throws {
        try write(audio, to: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: PCMAudio.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: bitRate,
        ])
    }

    /// Converts a take's raw `<id>.pcm` into `<id>.flac` or `<id>.m4a` beside it (mode 0600), then deletes
    /// the `.pcm`. Returns the new file. The `.pcm` is kept when anything fails.
    @discardableResult
    public static func archive(pcmAt pcmURL: URL, as format: AudioArchiveFormat) throws -> URL {
        let audio = try readRawPCM(pcmURL)
        let url = pcmURL.deletingPathExtension().appendingPathExtension(format.fileExtension)
        switch format {
        case .flac: try writeFLAC(audio, to: url)
        case .aac: try writeAAC(audio, to: url)
        }
        try? FileManager.default.removeItem(at: pcmURL)
        return url
    }

    // MARK: Helpers

    private static func write(_ audio: PCMAudio, to url: URL, settings: [String: Any]) throws {
        guard !audio.samples.isEmpty else { throw AudioCodecError.encodeFailed("empty audio") }
        do {
            let file = try AVAudioFile(forWriting: url, settings: settings,
                                       commonFormat: .pcmFormatInt16, interleaved: false)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: blockFrames),
                  let channel = buffer.int16ChannelData?[0]
            else { throw AudioCodecError.encodeFailed("no buffer") }
            try audio.samples.withUnsafeBufferPointer { all in
                guard let base = all.baseAddress else { return }
                var offset = 0
                while offset < all.count {
                    let count = min(Int(blockFrames), all.count - offset)
                    channel.update(from: base + offset, count: count)
                    buffer.frameLength = AVAudioFrameCount(count)
                    try file.write(from: buffer)
                    offset += count
                }
            }
            file.close()
        } catch {
            try? FileManager.default.removeItem(at: url)
            if let codecError = error as? AudioCodecError { throw codecError }
            throw AudioCodecError.encodeFailed(error.localizedDescription)
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private static func readInt16(_ file: AVAudioFile) throws -> PCMAudio {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: blockFrames)
        else { throw AudioCodecError.unreadable }
        var samples: [Int16] = []
        samples.reserveCapacity(Int(max(0, file.length)))
        while file.framePosition < file.length {
            do { try file.read(into: buffer, frameCount: blockFrames) } catch { throw AudioCodecError.unreadable }
            guard buffer.frameLength > 0, let channel = buffer.int16ChannelData?[0] else { break }
            samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        }
        return PCMAudio(samples: samples)
    }

    private static func readResampled(_ file: AVAudioFile) throws -> PCMAudio {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: blockFrames)
        else { throw AudioCodecError.unreadable }
        let rate = file.processingFormat.sampleRate
        let resampler = PCMResampler()
        var samples: [Int16] = []
        samples.reserveCapacity(Int(Double(max(0, file.length)) * PCMAudio.sampleRate / rate) + 1_024)
        var mono: [Float] = []
        while file.framePosition < file.length {
            do { try file.read(into: buffer, frameCount: blockFrames) } catch { throw AudioCodecError.unreadable }
            guard buffer.frameLength > 0 else { break }
            PCMResampler.downmix(buffer, into: &mono)
            samples.append(contentsOf: mono.withUnsafeBufferPointer { resampler.convert($0, sampleRate: rate) })
        }
        samples.append(contentsOf: resampler.flush())
        return PCMAudio(samples: samples)
    }

    static func wavData(_ audio: PCMAudio) -> Data {
        let dataBytes = UInt32(audio.samples.count * 2)
        var data = Data(capacity: 44 + Int(dataBytes))
        func ascii(_ text: String) { data.append(contentsOf: Array(text.utf8)) }
        func u32(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        func u16(_ value: UInt16) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let rate = UInt32(PCMAudio.sampleRate)
        ascii("RIFF"); u32(36 + dataBytes); ascii("WAVE")
        ascii("fmt "); u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16)
        ascii("data"); u32(dataBytes)
        #if _endian(big)
        let samples = audio.samples.map(\.littleEndian)
        #else
        let samples = audio.samples
        #endif
        samples.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }
}

/// Streaming conversion of mono Float32 PCM at any rate to 16 kHz mono Int16. The converter keeps its
/// filter state between calls, so a stream cut into buffers converts like one piece. A new input rate
/// flushes the old converter first. Not thread safe: one owner at a time.
public final class PCMResampler {
    private let outputFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: PCMAudio.sampleRate,
                                             channels: 1, interleaved: false)
    private var converter: AVAudioConverter?
    private var inputRate: Double = 0

    public init() {}

    public func convert(_ samples: UnsafeBufferPointer<Float>, sampleRate: Double) -> [Int16] {
        guard let base = samples.baseAddress, !samples.isEmpty, sampleRate > 0 else { return [] }
        var out: [Int16] = []
        if converter != nil, inputRate != sampleRate { out = flush() }
        guard let converter = converter(for: sampleRate),
              let input = AVAudioPCMBuffer(pcmFormat: converter.inputFormat,
                                           frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = input.floatChannelData?[0]
        else { return out }
        channel.update(from: base, count: samples.count)
        input.frameLength = AVAudioFrameCount(samples.count)
        let capacity = Int((Double(samples.count) * PCMAudio.sampleRate / sampleRate).rounded(.up)) + 1_024
        pull(converter, feeder: Feeder(input), capacity: capacity, into: &out)
        return out
    }

    /// Drains the samples held in the converter's filter; the next `convert` starts a fresh stream.
    public func flush() -> [Int16] {
        guard let converter else { return [] }
        var out: [Int16] = []
        pull(converter, feeder: Feeder(nil), capacity: 4_096, into: &out)
        converter.reset()
        return out
    }

    /// Drops buffered samples without reading them.
    public func reset() { converter?.reset() }

    private func converter(for rate: Double) -> AVAudioConverter? {
        if let converter, inputRate == rate { return converter }
        guard let outputFormat,
              let inputFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate,
                                              channels: 1, interleaved: false),
              let made = AVAudioConverter(from: inputFormat, to: outputFormat)
        else { return nil }
        converter = made
        inputRate = rate
        return made
    }

    private func pull(_ converter: AVAudioConverter, feeder: Feeder, capacity: Int, into out: inout [Int16]) {
        guard let outputFormat else { return }
        while true {
            guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: AVAudioFrameCount(capacity))
            else { return }
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, inputStatus in
                feeder.next(inputStatus)
            }
            if output.frameLength > 0, let channel = output.int16ChannelData?[0] {
                out.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
            }
            // Only a completely full buffer can leave converted audio behind.
            guard status == .haveData, output.frameLength == output.frameCapacity else { return }
        }
    }

    /// Hands the converter one buffer, then reports no data (streaming) or end of stream (flush).
    private final class Feeder: @unchecked Sendable {
        private var buffer: AVAudioPCMBuffer?
        private let endOfStream: Bool

        init(_ buffer: AVAudioPCMBuffer?) {
            self.buffer = buffer
            endOfStream = buffer == nil
        }

        func next(_ status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
            if let buffer {
                self.buffer = nil
                status.pointee = .haveData
                return buffer
            }
            status.pointee = endOfStream ? .endOfStream : .noDataNow
            return nil
        }
    }

    /// Averages every channel of a Float32 buffer into `out` (resized to the frame count). Another app's
    /// voice processing can hand over layout-less multichannel input that a converter would turn into
    /// silence; averaging first avoids that.
    public static func downmix(_ buffer: AVAudioPCMBuffer, into out: inout [Float]) {
        let frames = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        out.removeAll(keepingCapacity: true)
        guard frames > 0, channels > 0, let source = buffer.floatChannelData else { return }
        if channels == 1 {
            out.append(contentsOf: UnsafeBufferPointer(start: source[0], count: frames))
            return
        }
        out.reserveCapacity(frames)
        let interleaved = buffer.format.isInterleaved
        let stride = buffer.stride
        let scale = 1 / Float(channels)
        for frame in 0..<frames {
            var sum: Float = 0
            for channel in 0..<channels {
                sum += interleaved ? source[0][frame * stride + channel] : source[channel][frame]
            }
            out.append(sum * scale)
        }
    }
}
