import Foundation

/// 16 kHz mono signed 16-bit PCM, the only in-memory audio format.
public struct PCMAudio: Sendable, Equatable {
    public static let sampleRate: Double = 16_000
    public var samples: [Int16]

    public init(samples: [Int16] = []) { self.samples = samples }

    public var duration: TimeInterval { Double(samples.count) / Self.sampleRate }
}

public enum AudioUploadFormat: String, Codable, Sendable, CaseIterable {
    case flac, wav

    public var mimeType: String { self == .flac ? "audio/flac" : "audio/wav" }
}

public struct EncodedAudio: Sendable {
    public var data: Data
    public var format: AudioUploadFormat
    /// Seconds of audio in this payload, after silence trimming.
    public var duration: TimeInterval

    public init(data: Data, format: AudioUploadFormat, duration: TimeInterval) {
        self.data = data
        self.format = format
        self.duration = duration
    }

    public var filename: String { "yapnip.\(format.rawValue)" }
}

/// A piece of a take for upload. Non-final chunks are cut at pauses while the user is still talking.
public struct AudioChunk: Sendable {
    public var index: Int
    public var isFinal: Bool
    /// Untrimmed PCM; the transcription session trims and encodes it.
    public var audio: PCMAudio
    /// Offset of the first sample from the start of the take.
    public var startOffset: TimeInterval

    public init(index: Int, isFinal: Bool, audio: PCMAudio, startOffset: TimeInterval) {
        self.index = index
        self.isFinal = isFinal
        self.audio = audio
        self.startOffset = startOffset
    }
}

/// One 20 ms analysis frame.
public struct VADFrame: Sendable, Equatable {
    public var rmsDBFS: Float
    public var voiced: Bool

    public init(rmsDBFS: Float, voiced: Bool) {
        self.rmsDBFS = rmsDBFS
        self.voiced = voiced
    }
}

public struct RecordedTake: Sendable {
    public var id: TakeID
    /// Raw PCM written while recording (crash safe). Converted for history after the take.
    public var pcmURL: URL
    public var duration: TimeInterval
    public var voicedDuration: TimeInterval
    public var longestVoicedRun: TimeInterval
    /// Audio since the last progressive cut (the whole take when it was never cut).
    public var tail: AudioChunk
    public var chunksEmitted: Int
    public var inputDeviceName: String?

    public init(id: TakeID, pcmURL: URL, duration: TimeInterval, voicedDuration: TimeInterval,
                longestVoicedRun: TimeInterval, tail: AudioChunk, chunksEmitted: Int, inputDeviceName: String? = nil) {
        self.id = id
        self.pcmURL = pcmURL
        self.duration = duration
        self.voicedDuration = voicedDuration
        self.longestVoicedRun = longestVoicedRun
        self.tail = tail
        self.chunksEmitted = chunksEmitted
        self.inputDeviceName = inputDeviceName
    }
}

public enum RecorderEvent: Sendable {
    /// The first converted buffer of the take arrived: the mic is live.
    case started(TakeID)
    /// Normalized 0...1 input level, about 30 per second.
    case level(Float)
    /// A progressive chunk was cut (takes over 25 s).
    case chunkReady(TakeID, AudioChunk)
    /// Input stayed below -70 dBFS for the first 1.5 s.
    case silentInput(TakeID, deviceName: String?)
    case failed(TakeID, message: String)
    /// The chosen or recording microphone went away and `name` is used instead (SPEC 5.12). The take is
    /// the one recording at that moment, nil while idle.
    case deviceSwitched(TakeID?, name: String)
    /// The device list, the system default input or the chosen device changed (SPEC 5.12).
    case inputsChanged
}

/// How an audio device is connected (CoreAudio's transport type, reduced to what the picker shows).
public enum AudioTransport: String, Codable, Sendable, CaseIterable {
    case builtIn, bluetooth, usb, virtual, aggregate, other
}

/// One input device as CoreAudio lists it (SPEC 5.12). `uid` is stable across reboots and reconnects.
public struct AudioInputDevice: Codable, Sendable, Hashable, Identifiable {
    public var uid: String
    public var name: String
    public var transport: AudioTransport
    public var inputChannels: Int
    public var isDefault: Bool

    public var id: String { uid }

    public init(uid: String, name: String, transport: AudioTransport, inputChannels: Int = 1, isDefault: Bool = false) {
        self.uid = uid
        self.name = name
        self.transport = transport
        self.inputChannels = inputChannels
        self.isDefault = isDefault
    }
}
