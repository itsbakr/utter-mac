import AppKit
import AVFoundation
import Observation
import UtterCore

/// Plays up to five minutes of both tracks from a transcript time, with dictated spans silenced on the mic track.
/// The mix is loaded off the main actor. One meeting can load or play at a time.
@MainActor
@Observable
final class MeetingAudioPlayer {
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var ending: Task<Void, Never>?
    private(set) var playing: MeetingID?

    private nonisolated static let windowSamples = 300 * MeetingTimeline.sampleRate

    func play(_ meeting: MeetingRecord, fromMs ms: Int, files: MeetingFiles, reader: MeetingPCMReader,
              snapshot: @escaping @MainActor () async throws -> (marks: [MeetingMark], endSample: Int?)) {
        stop()
        guard meeting.audioState != .deleted else { return NSSound.beep() }
        let id = meeting.id
        let maxMs = (Int.max - Self.windowSamples) / MeetingTimeline.samplesPerMs
        let from = MeetingTimeline.sample(fromMs: min(maxMs, max(0, ms)))
        playing = id
        loading = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let playback: (marks: [MeetingMark], endSample: Int?)
            do {
                playback = try await snapshot()
            } catch {
                guard !Task.isCancelled else { return }
                self?.stop()
                return NSSound.beep()
            }
            guard !Task.isCancelled else { return }
            let dictated = playback.marks.filter { $0.kind == .dictated && ($0.track ?? .me) == .me }
            let work = Task.detached(priority: .userInitiated) {
                let tracks: ([Int16], [Int16]) = switch meeting.audioState {
                case .pcm:
                    Self.readPCM(id, from: from, dictated: dictated, reader: reader, endSample: playback.endSample)
                case .m4a:
                    Self.readArchive(id, from: from, dictated: dictated, files: files)
                case .deleted:
                    ([], [])
                }
                return Self.mixedWAV(mine: tracks.0, theirs: tracks.1)
            }
            let wav = await withTaskCancellationHandler {
                await work.value
            } onCancel: {
                work.cancel()
            }
            guard let self, !Task.isCancelled else { return }
            self.loading = nil
            guard let wav, let player = try? AVAudioPlayer(data: wav), player.play() else {
                self.stop()
                return NSSound.beep()
            }
            self.player = player
            self.ending = Task { [weak self] in
                try? await Task.sleep(for: .seconds(player.duration))
                guard !Task.isCancelled else { return }
                self?.stop()
            }
        }
    }

    func stop() {
        loading?.cancel()
        loading = nil
        ending?.cancel()
        ending = nil
        player?.stop()
        player = nil
        playing = nil
    }

    /// A window close or delete also cancels audio still loading for that meeting.
    func stop(_ id: MeetingID) {
        if playing == id { stop() }
    }

    private nonisolated static func readPCM(_ id: MeetingID, from: Int, dictated: [MeetingMark],
                                           reader: MeetingPCMReader, endSample: Int?) -> ([Int16], [Int16]) {
        // Newly appended samples can include dictation that began after the snapshot.
        let limit = endSample ?? Int.max
        let me = min(limit, reader.sampleCount(id, .me))
        let them = min(limit, reader.sampleCount(id, .them))
        let silenced = dictated.map { $0.sampleRange(openEnd: me) }.filter { !$0.isEmpty }
        let mine = from < me ? (try? reader.read(id, .me, range: from..<min(me, from + windowSamples), silenced: silenced)) ?? [] : []
        guard !Task.isCancelled else { return ([], []) }
        let theirs = from < them ? (try? reader.read(id, .them, range: from..<min(them, from + windowSamples))) ?? [] : []
        return (mine, theirs)
    }

    /// Current and older archives use the same 16-kHz mono timeline as PCM. Mask the mic after decoding so
    /// existing archives also respect dictated marks.
    private nonisolated static func readArchive(_ id: MeetingID, from: Int, dictated: [MeetingMark],
                                               files: MeetingFiles) -> ([Int16], [Int16]) {
        var mine = readArchiveTrack(files.m4a(id, .me), from: from)
        let end = from + mine.count
        for mark in dictated {
            let overlap = mark.sampleRange(openEnd: end).clamped(to: from..<end)
            for sample in overlap { mine[sample - from] = 0 }
        }
        guard !Task.isCancelled else { return ([], []) }
        return (mine, readArchiveTrack(files.m4a(id, .them), from: from))
    }

    private nonisolated static func readArchiveTrack(_ url: URL, from: Int) -> [Int16] {
        guard !Task.isCancelled,
              let file = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: false),
              file.processingFormat.channelCount == 1,
              file.processingFormat.sampleRate == Double(MeetingTimeline.sampleRate),
              file.length > AVAudioFramePosition(from) else { return [] }
        let count = AVAudioFrameCount(min(Int(file.length) - from, windowSamples))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count) else { return [] }
        file.framePosition = AVAudioFramePosition(from)
        guard (try? file.read(into: buffer, frameCount: count)) != nil,
              let channel = buffer.int16ChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
    }

    /// Both sides summed with clipping as a 16-kHz mono WAV; nil when nothing is recorded there.
    private nonisolated static func mixedWAV(mine: [Int16], theirs: [Int16]) -> Data? {
        let count = max(mine.count, theirs.count)
        guard count > 0, !Task.isCancelled else { return nil }
        var mixed = [Int16](repeating: 0, count: count)
        for index in mixed.indices {
            let sum = Int32(index < mine.count ? mine[index] : 0) + Int32(index < theirs.count ? theirs[index] : 0)
            mixed[index] = Int16(clamping: sum)
        }
        return WAV.wrap(mixed.withUnsafeBufferPointer { Data(buffer: $0) }, sampleRate: MeetingTimeline.sampleRate)
    }
}
