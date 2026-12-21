import AVFoundation
import Foundation
import UtterCore
import UtterUI

/// Plays one take's kept audio for History and measures its loudness for the player's bars. Raw `.pcm` files
/// (takes in flight, crash recovery) get a WAV header in memory. Nothing runs while nothing plays.
@MainActor
final class HistoryPlayer {
    let state = HistoryPlaybackState()
    private var player: AVAudioPlayer?
    private var url: URL?
    private var ticker: Task<Void, Never>?
    private var loading: Task<Void, Never>?
    /// Loudness of recently shown takes, so moving through the list does not decode the same file twice.
    private var levels: [TakeID: [Double]] = [:]
    private var order: [TakeID] = []

    /// Shows `id`'s audio in the player, stopped at the start. `url` nil means no audio was kept.
    func load(_ id: TakeID, url: URL?, duration: Double) {
        guard state.takeID != id || self.url != url else { return }
        stop()
        self.url = url
        state.takeID = id
        state.isAvailable = url != nil
        state.position = 0
        state.duration = duration
        state.waveform = levels[id] ?? []
        loading?.cancel()
        guard let url, levels[id] == nil else { return }
        loading = Task { [weak self] in
            let measured = await Task.detached(priority: .utility) { Self.loudness(of: url, slices: 160) }.value
            guard let self, !Task.isCancelled, self.state.takeID == id else { return }
            self.remember(measured, for: id)
            self.state.waveform = measured
        }
    }

    func clear() {
        stop()
        loading?.cancel()
        url = nil
        state.takeID = nil
        state.isAvailable = false
        state.waveform = []
    }

    func toggle() {
        if state.isPlaying { pause() } else { play() }
    }

    func seek(_ fraction: Double) {
        let target = max(0, min(1, fraction)) * state.duration
        state.position = target
        if let player { player.currentTime = min(target, player.duration) }
    }

    func setRate(_ rate: Double) {
        state.rate = rate
        player?.rate = Float(rate)
    }

    func stop() {
        ticker?.cancel()
        ticker = nil
        player?.stop()
        player = nil
        state.isPlaying = false
    }

    private func play() {
        guard let url else { return }
        if player == nil {
            let made: AVAudioPlayer?
            if url.pathExtension == "pcm" {
                made = (try? Data(contentsOf: url)).flatMap { try? AVAudioPlayer(data: WAV.wrap($0, sampleRate: 16_000)) }
            } else {
                made = try? AVAudioPlayer(contentsOf: url)
            }
            guard let made else { return }
            made.enableRate = true
            made.prepareToPlay()
            player = made
            if made.duration > 0 { state.duration = made.duration }
        }
        guard let player else { return }
        if state.position >= player.duration - 0.05 { state.position = 0 }
        player.currentTime = state.position
        player.rate = Float(state.rate)
        guard player.play() else { return }
        state.isPlaying = true
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, let player = self.player else { return }
                if player.isPlaying {
                    self.state.position = player.currentTime
                } else {
                    self.state.isPlaying = false
                    self.state.position = player.currentTime < 0.05 ? self.state.duration : player.currentTime
                    return
                }
            }
        }
    }

    private func pause() {
        ticker?.cancel()
        ticker = nil
        if let player {
            player.pause()
            state.position = player.currentTime
        }
        state.isPlaying = false
    }

    private func remember(_ measured: [Double], for id: TakeID) {
        levels[id] = measured
        order.append(id)
        if order.count > 24 { levels[order.removeFirst()] = nil }
    }

    /// The peak level of `slices` equal parts of the file, scaled so the loudest part is 1 and quiet parts stay
    /// visibly low. Read in blocks, so a long take never sits in memory whole. Empty when the file cannot be read.
    nonisolated static func loudness(of url: URL, slices: Int) -> [Double] {
        var peaks = [Float](repeating: 0, count: slices)
        if url.pathExtension == "pcm" {
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count >= slices * 2 else { return [] }
            let total = data.count / 2
            data.withUnsafeBytes { raw in
                let samples = raw.bindMemory(to: Int16.self)
                var i = 0
                while i < total {
                    let slice = min(slices - 1, i * slices / total)
                    peaks[slice] = max(peaks[slice], abs(Float(samples[i])) / Float(Int16.max))
                    i += 4
                }
            }
        } else {
            guard let file = try? AVAudioFile(forReading: url), file.length >= slices,
                  let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 65_536) else { return [] }
            let total = Int(file.length)
            var offset = 0
            while offset < total {
                guard (try? file.read(into: buffer)) != nil, buffer.frameLength > 0,
                      let channel = buffer.floatChannelData?[0] else { break }
                let count = Int(buffer.frameLength)
                var i = 0
                while i < count {
                    let slice = min(slices - 1, (offset + i) * slices / total)
                    peaks[slice] = max(peaks[slice], abs(channel[i]))
                    i += 4
                }
                offset += count
            }
        }
        let loudest = max(peaks.max() ?? 0, 0.02)
        return peaks.map { 0.08 + 0.92 * Double(min(1, $0 / loudest)).squareRoot() }
    }
}
