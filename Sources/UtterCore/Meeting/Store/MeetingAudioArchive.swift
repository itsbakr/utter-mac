import AVFoundation
import Foundation

/// A meeting's audio once its transcript is complete (SPEC 14.15, NOTETAKER.md 5.1): each track's raw
/// `<track>.pcm` becomes `<track>.m4a`, AAC 32 kbps mono at 16 kHz, mode 0600: about 14.4 MB an hour a track
/// instead of 115 MB (NOTETAKER.md 2.7). File work on AVAudioFile only: no engine, no capture. It takes seconds
/// for a long meeting, so it runs off the main thread (`MeetingStore.archiveAudio` runs it at utility priority and
/// checks the chunks first).
public enum MeetingAudioArchive {
    public enum ArchiveError: Error, Sendable, Equatable {
        /// The track's PCM could not be read.
        case unreadable(Track)
        /// The m4a could not be written, or did not decode back.
        case encodeFailed(Track)
        /// The m4a read back with another length than the PCM had, in samples.
        case lengthMismatch(Track, expected: Int, found: Int)
        /// The final filename could not be committed to the meeting folder.
        case directorySyncFailed
        /// The encoded track could not be synced to disk.
        case syncFailed(Track)
    }

    public static let bitRate = 32_000
    /// Samples read and encoded at a time.
    static let blockFrames = 32_768
    /// Samples the m4a may differ from the PCM by: one AAC packet. On macOS 26 the length reads back exact.
    static let tolerance = 1_024

    /// Converts `me.pcm` and `them.pcm` to m4a, streamed in blocks. The PCM stays until every archive has been
    /// decoded, checked and synced to disk at its final path. A track without PCM is skipped (its m4a,
    /// when there is one, is kept); an empty PCM is deleted. Returns `.m4a`, or `.deleted` when no audio is left.
    /// Throws `ArchiveError` with every PCM kept and no new m4a left beside it. Never call it for a meeting with
    /// unfinished chunks or one still recording: the transcriber reads the PCM.
    public static func archive(_ meetingID: MeetingID, files: MeetingFiles) throws -> MeetingAudioState {
        let state = try encode(meetingID, files: files)
        removePCM(meetingID, files: files)
        return state
    }

    /// Audio bytes on disk across every meeting folder (PCM and m4a), for Settings.
    public static func audioBytes(files: MeetingFiles) -> Int64 {
        files.folderIDs().reduce(Int64(0)) { total, id in
            total + Track.allCases.reduce(Int64(0)) { sum, track in
                let pcm = files.pcm(id, track)
                return sum + size(of: pcm) + size(of: MeetingTrackFile.restoreURL(for: pcm)) + size(of: files.m4a(id, track))
            }
        }
    }

    // MARK: - Steps (MeetingStore runs them apart, checking the chunks in between)

    /// Writes, checks and syncs every track's m4a, keeping the PCM. On failure removes what this run wrote.
    static func encode(_ meetingID: MeetingID, files: MeetingFiles, sync: (URL) -> Bool = syncArchive)
        throws -> MeetingAudioState {
        let fm = FileManager.default
        do {
            for track in Track.allCases {
                let pcm = files.pcm(meetingID, track)
                guard fm.fileExists(atPath: pcm.path) else { continue }
                let samples = size(of: pcm) / 2
                guard samples > 0 else { continue }
                let temporary = files.folder(meetingID).appendingPathComponent("\(track.rawValue).archiving.m4a")
                try? fm.removeItem(at: temporary)
                do {
                    let written = try write(pcm, to: temporary, track: track)
                    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
                    try verify(temporary, samples: written, track: track)
                    let final = files.m4a(meetingID, track)
                    if fm.fileExists(atPath: final.path) { try fm.removeItem(at: final) }
                    try fm.moveItem(at: temporary, to: final)
                } catch {
                    try? fm.removeItem(at: temporary)
                    if let archiveError = error as? ArchiveError { throw archiveError }
                    throw ArchiveError.encodeFailed(track)
                }
            }
            let kept = Track.allCases.filter { fm.fileExists(atPath: files.m4a(meetingID, $0).path) }
            guard !kept.isEmpty else { return .deleted }
            // Sync the directory entries first, then the files through the drive's cache before the PCM goes.
            guard PosixTrackFileIO.syncDirectory(at: files.folder(meetingID)) else {
                throw ArchiveError.directorySyncFailed
            }
            for track in kept {
                guard sync(files.m4a(meetingID, track)) else { throw ArchiveError.syncFailed(track) }
            }
            return .m4a
        } catch {
            removeEncoded(meetingID, files: files)
            throw error
        }
    }

    private static func syncArchive(_ url: URL) -> Bool {
        guard let file = try? PosixTrackFileIO(url: url) else { return false }
        return file.synchronize(full: true)
    }

    /// Deletes both tracks' PCM and any files left by an interrupted restore.
    static func removePCM(_ meetingID: MeetingID, files: MeetingFiles) {
        for track in Track.allCases {
            let pcm = files.pcm(meetingID, track)
            try? FileManager.default.removeItem(at: pcm)
            try? FileManager.default.removeItem(at: MeetingTrackFile.restoreURL(for: pcm))
        }
    }

    /// Deletes each m4a that still has its PCM beside it: the PCM stays the audio of record.
    static func removeEncoded(_ meetingID: MeetingID, files: MeetingFiles) {
        let fm = FileManager.default
        for track in Track.allCases where fm.fileExists(atPath: files.pcm(meetingID, track).path) {
            try? fm.removeItem(at: files.m4a(meetingID, track))
            try? fm.removeItem(at: files.folder(meetingID).appendingPathComponent("\(track.rawValue).archiving.m4a"))
        }
    }

    /// Retention: deletes both tracks' PCM and m4a, keeping `diagnostics.json`. True when no audio is left.
    static func deleteAudio(_ meetingID: MeetingID, files: MeetingFiles) -> Bool {
        let fm = FileManager.default
        let urls = Track.allCases.flatMap { track in
            let pcm = files.pcm(meetingID, track)
            return [pcm, MeetingTrackFile.restoreURL(for: pcm), files.m4a(meetingID, track),
             files.folder(meetingID).appendingPathComponent("\(track.rawValue).archiving.m4a")]
        }
        for url in urls where fm.fileExists(atPath: url.path) { try? fm.removeItem(at: url) }
        return !urls.contains { fm.fileExists(atPath: $0.path) }
    }

    // MARK: - AVAudioFile

    /// Streams the PCM (Int16 little endian, a trailing odd byte ignored) into an AAC file. Returns the samples
    /// written.
    private static func write(_ pcm: URL, to url: URL, track: Track) throws -> Int {
        let handle: FileHandle
        do { handle = try FileHandle(forReadingFrom: pcm) } catch { throw ArchiveError.unreadable(track) }
        defer { try? handle.close() }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: Double(MeetingTimeline.sampleRate),
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: bitRate,
        ]
        let file: AVAudioFile
        do {
            file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatInt16, interleaved: false)
        } catch {
            throw ArchiveError.encodeFailed(track)
        }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(blockFrames)),
              let channel = buffer.int16ChannelData?[0] else { throw ArchiveError.encodeFailed(track) }
        var written = 0
        while true {
            let data: Data
            do { data = try handle.read(upToCount: blockFrames * 2) ?? Data() } catch { throw ArchiveError.unreadable(track) }
            let frames = data.count / 2
            guard frames > 0 else { break }
            data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                UnsafeMutableRawPointer(channel).copyMemory(from: base, byteCount: frames * 2)
            }
            #if _endian(big)
            for index in 0..<frames { channel[index] = Int16(littleEndian: channel[index]) }
            #endif
            buffer.frameLength = AVAudioFrameCount(frames)
            do { try file.write(from: buffer) } catch { throw ArchiveError.encodeFailed(track) }
            written += frames
            if data.count < blockFrames * 2 { break }
        }
        file.close()
        return written
    }

    /// Opens the m4a again: its length must match `samples` within `tolerance` and its last block must decode.
    static func verify(_ url: URL, samples: Int, track: Track) throws {
        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: false)
        } catch {
            throw ArchiveError.encodeFailed(track)
        }
        let length = Int(file.length)
        guard abs(length - samples) <= tolerance else {
            throw ArchiveError.lengthMismatch(track, expected: samples, found: length)
        }
        let tail = min(length, 4_096)
        guard tail > 0 else { return }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(tail))
        else { throw ArchiveError.encodeFailed(track) }
        file.framePosition = AVAudioFramePosition(length - tail)
        do { try file.read(into: buffer, frameCount: AVAudioFrameCount(tail)) } catch { throw ArchiveError.encodeFailed(track) }
        guard Int(buffer.frameLength) == tail else {
            throw ArchiveError.lengthMismatch(track, expected: samples, found: length - tail + Int(buffer.frameLength))
        }
    }

    private static func size(of url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }
}
