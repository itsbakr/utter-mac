import AVFoundation
import UtterCore

/// Short cues synthesized at launch and preloaded (SPEC 10.4). No sound files are bundled and every cue is under 150 ms.
@MainActor
final class Sounds {
    enum Cue: CaseIterable { case start, stop, lock, cancel, notice, capWarning }

    private let settings: SettingsStore
    private var players: [Cue: AVAudioPlayer] = [:]

    init(settings: SettingsStore) {
        self.settings = settings
        for cue in Cue.allCases {
            guard let player = try? AVAudioPlayer(data: ToneSynth.wav(for: cue)) else { continue }
            player.prepareToPlay()
            players[cue] = player
        }
    }

    func play(_ cue: Cue) {
        let current = settings.settings
        guard current.soundsEnabled, current.soundVolume > 0, let player = players[cue] else { return }
        player.stop()
        player.currentTime = 0
        player.volume = Float(min(max(current.soundVolume, 0), 1))
        player.play()
    }
}

/// Sine tones with 5 ms fades, 16-bit 44.1 kHz mono, peak about -18 dBFS.
enum ToneSynth {
    static let sampleRate = 44_100
    static let peak = 0.126
    static let fadeSeconds = 0.005

    /// A tone, or silence when `hz` is 0.
    struct Segment: Equatable {
        var hz: Double
        var seconds: Double
    }

    static func segments(for cue: Sounds.Cue) -> [Segment] {
        switch cue {
        case .start: [Segment(hz: 880, seconds: 0.045), Segment(hz: 1_320, seconds: 0.045)]
        case .stop: [Segment(hz: 1_320, seconds: 0.045), Segment(hz: 880, seconds: 0.045)]
        case .lock: [Segment(hz: 1_320, seconds: 0.040), Segment(hz: 0, seconds: 0.030), Segment(hz: 1_320, seconds: 0.040)]
        case .cancel: [Segment(hz: 440, seconds: 0.090)]
        case .notice, .capWarning: [Segment(hz: 660, seconds: 0.070)]
        }
    }

    static func samples(_ segments: [Segment]) -> [Int16] {
        let rate = Double(sampleRate)
        let fade = fadeSeconds * rate
        var out: [Int16] = []
        for segment in segments {
            let count = Int(segment.seconds * rate)
            for index in 0..<count {
                guard segment.hz > 0 else {
                    out.append(0)
                    continue
                }
                // Each tone fades in and out on its own, so joins between tones never click.
                let envelope = min(1, Double(index) / fade, Double(count - 1 - index) / fade)
                let value = sin(2 * .pi * segment.hz * Double(index) / rate) * peak * envelope
                out.append(Int16(value * Double(Int16.max)))
            }
        }
        return out
    }

    static func wav(for cue: Sounds.Cue) -> Data {
        let pcm = samples(segments(for: cue)).withUnsafeBufferPointer { Data(buffer: $0) }
        return WAV.wrap(pcm, sampleRate: sampleRate)
    }
}

/// A 44-byte RIFF header around 16-bit mono little-endian PCM. History uses it to play raw `.pcm` takes.
enum WAV {
    static func wrap(_ pcm: Data, sampleRate: Int) -> Data {
        var data = Data(capacity: 44 + pcm.count)
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: Array("RIFF".utf8))
        append(UInt32(36 + pcm.count))
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(UInt32(sampleRate))
        append(UInt32(sampleRate * 2))
        append(UInt16(2))
        append(UInt16(16))
        data.append(contentsOf: Array("data".utf8))
        append(UInt32(pcm.count))
        data.append(pcm)
        return data
    }
}
