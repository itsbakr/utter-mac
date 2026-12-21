import Darwin
import Foundation

/// The file operations a meeting track needs, so tests can play a full disk or a file deleted while recording.
public protocol MeetingTrackFileIO: AnyObject {
    /// The `errno` of the last call that failed (0 when none has), for logs.
    var lastError: Int32 { get }
    /// Writes `bytes` at `offset`; returns how many were written before an error stopped it (all of them on success).
    func write(_ bytes: UnsafeRawBufferPointer, at offset: UInt64) -> Int
    /// Reads up to `buffer.count` bytes at `offset`; returns how many were read (0 at the end or on an error).
    func read(into buffer: UnsafeMutableRawBufferPointer, at offset: UInt64) -> Int
    /// The file's length in bytes; nil when it cannot be read.
    func size() -> UInt64?
    /// Sets the file's length; a longer file reads zeros past its old end (a hole, which takes no space on APFS).
    func setSize(_ size: UInt64) -> Bool
    /// Pushes what was written to the disk: `fsync`, or with `full` through the drive's own cache (`F_FULLFSYNC`).
    func synchronize(full: Bool) -> Bool
    /// Whether this open file is still the one at `url`: not deleted, moved away or replaced.
    func isFile(at url: URL) -> Bool
    /// Puts a copy of this open file at `url`, where nothing may be (a clone on APFS: no time, no space); false when
    /// it cannot.
    func clone(to url: URL) -> Bool
    func close()
}

/// One track's raw PCM file while a meeting records (SPEC 14.7): Int16 little endian (host order on every Mac),
/// sample `i` at byte `2i`. Confined to its owner's queue.
///
/// Samples go to their own offset in 100 ms batches. A batch that cannot be written (a full disk, a failing one) is
/// lost, and the next batch tries again at its own offset, so later audio lands where it belongs and the lost span
/// reads as silence; `takeLost` hands each lost span to the recorder, which marks it `not_saved`. `sync` pushes the
/// file to the disk; `close` first sets its length to everything appended (both tracks end together even when the
/// last batches were lost), then pushes it through the drive's cache (`F_FULLFSYNC`).
///
/// A file deleted or moved away while recording (Finder, the Trash) is still open and still written:
/// `restoreIfMissing` puts it back at its path from the open file and goes on writing there.
public final class MeetingTrackFile {
    public static let batchSamples = 1_600

    public enum PathState: Sendable, Equatable {
        /// The file is at its path.
        case present
        /// It was not, and it is again, with everything written so far.
        case restored
        /// It is not, and was not put back.
        case missing
    }

    public let url: URL
    /// Samples the file holds, lost spans inside it included (they read as silence): how far VAD may go.
    public private(set) var fileSamples: Int
    /// Samples appended so far: the track's length on the timeline.
    public private(set) var appendedSamples: Int
    /// Batches that were not (or not wholly) written, and the samples they lost.
    public private(set) var failures = 0
    public private(set) var lostSamples = 0
    public private(set) var syncFailures = 0
    /// Whether the last sync failed. A later successful sync covers all previous writes to this file.
    public private(set) var syncFailed = false
    /// A short file could not be extended to the recorded timeline when it closed.
    public private(set) var finalSizeFailed = false
    /// Times the file was put back at its path.
    public private(set) var restores = 0
    public var lastError: Int32 { io.lastError }

    private var io: MeetingTrackFileIO
    private let reopen: (URL) throws -> MeetingTrackFileIO
    private var pending: [Int16] = []
    private var lost: [Range<Int>] = []
    private var closed = false

    /// `io` is the open file with `samples` samples; `reopen` creates (mode 0600) or opens a file at a path, for a
    /// restore.
    public init(url: URL, io: MeetingTrackFileIO, samples: Int, reopen: @escaping (URL) throws -> MeetingTrackFileIO) {
        self.url = url
        self.io = io
        self.reopen = reopen
        fileSamples = max(0, samples)
        appendedSamples = max(0, samples)
        pending.reserveCapacity(Self.batchSamples * 2)
    }

    /// Creates the file with mode 0600, or reopens it to go on after sleep, dropping half a sample left by a write
    /// cut short.
    public static func open(_ url: URL, files: MeetingFiles) throws -> MeetingTrackFile {
        let reopen: (URL) throws -> MeetingTrackFileIO = { url in
            try files.createProtectedFile(url)
            return try PosixTrackFileIO(url: url)
        }
        let io = try reopen(url)
        guard var size = io.size() else {
            io.close()
            throw CocoaError(.fileReadUnknown)
        }
        if size % 2 != 0 {
            size -= 1
            guard io.setSize(size) else {
                io.close()
                throw CocoaError(.fileWriteUnknown)
            }
        }
        return MeetingTrackFile(url: url, io: io, samples: Int(size / 2), reopen: reopen)
    }

    /// Silence up to `samples` (a resumed meeting whose files differ in length).
    public func pad(to samples: Int) throws {
        flush()
        guard samples > appendedSamples else { return }
        guard io.setSize(UInt64(samples) * 2) else { throw CocoaError(.fileWriteOutOfSpace) }
        appendedSamples = samples
        fileSamples = max(fileSamples, samples)
    }

    public func append(_ samples: [Int16]) {
        guard !samples.isEmpty, !closed else { return }
        pending.append(contentsOf: samples)
        appendedSamples += samples.count
        if pending.count >= Self.batchSamples { flush() }
    }

    /// Writes what is pending and pushes the file to the disk; false when the push failed.
    @discardableResult
    public func sync() -> Bool {
        guard !closed else { return true }
        flush()
        synchronize(full: false)
        return !syncFailed
    }

    /// Writes what is pending, sets the length to everything appended, pushes the file through the drive's cache and
    /// closes it. Later calls do nothing.
    public func close() {
        guard !closed else { return }
        flush()
        if fileSamples < appendedSamples {
            finalSizeFailed = !io.setSize(UInt64(appendedSamples) * 2)
            if !finalSizeFailed { fileSamples = appendedSamples }
        }
        synchronize(full: true)
        io.close()
        closed = true
    }

    private func synchronize(full: Bool) {
        syncFailed = !io.synchronize(full: full)
        if syncFailed { syncFailures += 1 }
    }

    /// Whether a span was lost since the last `takeLost`.
    public var hasLost: Bool { !lost.isEmpty }

    /// The spans lost since the last call (track samples, which are timeline samples).
    public func takeLost() -> [Range<Int>] {
        defer { lost.removeAll() }
        return lost
    }

    /// When the file is no longer at its path and `allowed`, puts it back from the open file (after `prepare`, which
    /// recreates its folder) and goes on there. Readers see the restored file only after it is complete. When the
    /// restore is blocked or fails, writes continue on the open file.
    public func restoreIfMissing(allowed: Bool, prepare: () throws -> Void) -> PathState {
        guard !closed, !io.isFile(at: url) else { return .present }
        guard allowed else { return .missing }
        flush()
        let staged = Self.restoreURL(for: url)
        defer { try? FileManager.default.removeItem(at: staged) }
        do {
            try prepare()
            if FileManager.default.fileExists(atPath: staged.path) { try FileManager.default.removeItem(at: staged) }
            let cloned = io.clone(to: staged)
            let restored = try reopen(staged)
            guard (cloned || copy(to: restored)), Darwin.rename(staged.path, url.path) == 0 else {
                restored.close()
                return .missing
            }
            io.close()
            io = restored
            restores += 1
            return .restored
        } catch {
            return .missing
        }
    }

    /// Restore files contain raw audio and follow PCM retention if a crash leaves one behind.
    static func restoreURL(for url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).restore")
    }

    // MARK: Internals

    private func flush() {
        guard !pending.isEmpty else { return }
        let start = appendedSamples - pending.count
        let written = pending.withUnsafeBytes { io.write($0, at: UInt64(start) * 2) }
        let whole = min(pending.count, max(0, written) / 2)
        if whole > 0 { fileSamples = max(fileSamples, start + whole) }
        if whole < pending.count {
            failures += 1
            noteLost((start + whole)..<appendedSamples)
        }
        pending.removeAll(keepingCapacity: true)
    }

    private func noteLost(_ range: Range<Int>) {
        lostSamples += range.count
        if let last = lost.last, last.upperBound == range.lowerBound {
            lost[lost.count - 1] = last.lowerBound..<range.upperBound
        } else {
            lost.append(range)
        }
    }

    /// Copies the open file into `target` in 1 MB blocks (holes come back as zeros).
    private func copy(to target: MeetingTrackFileIO) -> Bool {
        let total = UInt64(fileSamples) * 2
        var buffer = [UInt8](repeating: 0, count: 1 << 20)
        var offset: UInt64 = 0
        while offset < total {
            let want = Int(min(UInt64(buffer.count), total - offset))
            let read = buffer.withUnsafeMutableBytes {
                io.read(into: UnsafeMutableRawBufferPointer(rebasing: $0[0..<want]), at: offset)
            }
            guard read > 0 else { return false }
            let written = buffer.withUnsafeBytes {
                target.write(UnsafeRawBufferPointer(rebasing: $0[0..<read]), at: offset)
            }
            guard written == read else { return false }
            offset += UInt64(read)
        }
        return target.size() == total
    }
}

/// A track file through its POSIX descriptor: `pwrite` at offsets, `fstat` to see whether the path still names it,
/// `fclonefileat` to put it back, `F_FULLFSYNC` at the end.
public final class PosixTrackFileIO: MeetingTrackFileIO {
    public private(set) var lastError: Int32 = 0
    private var descriptor: Int32

    /// Opens an existing file for reading and writing.
    public init(url: URL) throws {
        descriptor = Darwin.open(url.path, O_RDWR | O_CLOEXEC)
        guard descriptor >= 0 else { throw CocoaError(.fileReadNoSuchFile) }
    }

    deinit { close() }

    public func write(_ bytes: UnsafeRawBufferPointer, at offset: UInt64) -> Int {
        guard let base = bytes.baseAddress, !bytes.isEmpty, descriptor >= 0 else { return 0 }
        var done = 0
        while done < bytes.count {
            let count = pwrite(descriptor, base + done, bytes.count - done, off_t(offset) + off_t(done))
            if count > 0 {
                done += count
            } else if count < 0, errno == EINTR {
                continue
            } else {
                lastError = count < 0 ? errno : ENOSPC
                break
            }
        }
        return done
    }

    public func read(into buffer: UnsafeMutableRawBufferPointer, at offset: UInt64) -> Int {
        guard let base = buffer.baseAddress, !buffer.isEmpty, descriptor >= 0 else { return 0 }
        var done = 0
        while done < buffer.count {
            let count = pread(descriptor, base + done, buffer.count - done, off_t(offset) + off_t(done))
            if count > 0 {
                done += count
            } else if count < 0, errno == EINTR {
                continue
            } else {
                if count < 0 { lastError = errno }
                break
            }
        }
        return done
    }

    public func size() -> UInt64? {
        var info = stat()
        guard descriptor >= 0, fstat(descriptor, &info) == 0 else {
            lastError = errno
            return nil
        }
        return UInt64(max(0, info.st_size))
    }

    public func setSize(_ size: UInt64) -> Bool {
        guard descriptor >= 0, Self.retryInterrupted({ ftruncate(descriptor, off_t(size)) }) == 0 else {
            lastError = errno
            return false
        }
        return true
    }

    public func synchronize(full: Bool) -> Bool {
        guard descriptor >= 0 else { return false }
        // F_FULLFSYNC is not supported everywhere (some network and external volumes): fsync then.
        if full {
            if Self.retryInterrupted({ fcntl(descriptor, F_FULLFSYNC) }) == 0 { return true }
            let fullSyncError = errno
            if fullSyncError != EINVAL, fullSyncError != ENOTSUP, fullSyncError != EOPNOTSUPP {
                _ = Self.retryInterrupted { fsync(descriptor) }
                lastError = fullSyncError
                return false
            }
        }
        guard Self.retryInterrupted({ fsync(descriptor) }) == 0 else {
            lastError = errno
            return false
        }
        return true
    }

    /// Commits name changes before the caller flushes the volume with a full sync on a file.
    static func syncDirectory(at url: URL) -> Bool {
        let descriptor = Darwin.open(url.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else { return false }
        defer { Darwin.close(descriptor) }
        return retryInterrupted { fsync(descriptor) } == 0
    }

    private static func retryInterrupted(_ operation: () -> Int32) -> Int32 {
        var status: Int32
        repeat { status = operation() } while status == -1 && errno == EINTR
        return status
    }

    public func isFile(at url: URL) -> Bool {
        var own = stat()
        var there = stat()
        guard descriptor >= 0, fstat(descriptor, &own) == 0, own.st_nlink > 0,
              stat(url.path, &there) == 0 else { return false }
        return own.st_ino == there.st_ino && own.st_dev == there.st_dev
    }

    public func clone(to url: URL) -> Bool {
        guard descriptor >= 0, fclonefileat(descriptor, AT_FDCWD, url.path, 0) == 0 else {
            lastError = errno
            return false
        }
        return true
    }

    public func close() {
        guard descriptor >= 0 else { return }
        Darwin.close(descriptor)
        descriptor = -1
    }
}
