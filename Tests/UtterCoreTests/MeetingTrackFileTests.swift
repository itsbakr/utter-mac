import Darwin
import Foundation
import Testing
@testable import UtterCore

/// A meeting track's PCM file (SPEC 14.7): batches at their own offsets, lost batches as silent holes handed out for
/// `not_saved` marks, the full length and a full sync at close, and a file deleted or moved while recording put
/// back. A fake file plays the full disk; real files in a temporary folder play Finder.
@Suite struct MeetingTrackFileTests {
    /// An in-memory file whose disk can fill up.
    final class FakeIO: MeetingTrackFileIO {
        var bytes: [UInt8] = []
        var lastError: Int32 = 0
        /// Bytes the disk still takes; nil for no limit.
        var room: Int?
        var syncs: [Bool] = []
        var syncWorks = true
        var resizeWorks = true
        var atPath = true
        var cloneWorks = true
        var closed = false
        var clonedTo: [URL] = []
        var onRead: () -> Void = {}

        init(bytes: [UInt8] = []) { self.bytes = bytes }

        func write(_ buffer: UnsafeRawBufferPointer, at offset: UInt64) -> Int {
            var count = buffer.count
            if let room {
                count = min(count, max(0, room))
                self.room = room - count
            }
            if count < buffer.count { lastError = ENOSPC }
            guard count > 0 else { return 0 }
            let start = Int(offset)
            if bytes.count < start + count { bytes += [UInt8](repeating: 0, count: start + count - bytes.count) }
            for index in 0..<count { bytes[start + index] = buffer[index] }
            return count
        }

        func read(into buffer: UnsafeMutableRawBufferPointer, at offset: UInt64) -> Int {
            onRead()
            let start = Int(offset)
            guard start < bytes.count else { return 0 }
            let count = min(buffer.count, bytes.count - start)
            for index in 0..<count { buffer[index] = bytes[start + index] }
            return count
        }

        func size() -> UInt64? { UInt64(bytes.count) }

        func setSize(_ size: UInt64) -> Bool {
            guard resizeWorks else {
                lastError = EIO
                return false
            }
            let size = Int(size)
            if size < bytes.count { bytes.removeLast(bytes.count - size) } else {
                bytes += [UInt8](repeating: 0, count: size - bytes.count)
            }
            return true
        }

        func synchronize(full: Bool) -> Bool {
            syncs.append(full)
            return syncWorks
        }

        func isFile(at url: URL) -> Bool { atPath }

        func clone(to url: URL) -> Bool {
            guard cloneWorks else { return false }
            clonedTo.append(url)
            return true
        }

        func close() { closed = true }

        /// The samples the file holds.
        var samples: [Int16] {
            stride(from: 0, to: bytes.count - 1, by: 2).map {
                Int16(bitPattern: UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8)
            }
        }
    }

    static let url = URL(fileURLWithPath: "/nonexistent/utter-tests/me.pcm")

    static func file(_ io: FakeIO, samples: Int = 0, reopen: @escaping (URL) throws -> MeetingTrackFileIO = { _ in
        throw CocoaError(.fileNoSuchFile)
    }) -> MeetingTrackFile {
        MeetingTrackFile(url: url, io: io, samples: samples, reopen: reopen)
    }

    static func batch(_ value: Int16, _ count: Int = MeetingTrackFile.batchSamples) -> [Int16] {
        [Int16](repeating: value, count: count)
    }

    // MARK: Writing

    @Test func aBatchTheDiskRefusesIsLostAndTheNextLandsAtItsOwnOffset() {
        let io = FakeIO()
        let file = Self.file(io)
        file.append(Self.batch(1))
        #expect(file.fileSamples == 1_600 && !file.hasLost)
        io.room = 0
        file.append(Self.batch(2))
        #expect(file.failures == 1 && file.lostSamples == 1_600 && file.fileSamples == 1_600)
        #expect(file.appendedSamples == 3_200 && io.lastError == ENOSPC && file.lastError == ENOSPC)
        io.room = nil
        file.append(Self.batch(3))
        #expect(file.fileSamples == 4_800)
        // The lost batch reads as silence, and everything after it sits where it belongs.
        #expect(io.samples == Self.batch(1) + Self.batch(0) + Self.batch(3))
        #expect(file.takeLost() == [1_600..<3_200])
        #expect(file.takeLost().isEmpty && !file.hasLost)
    }

    @Test func aWriteCutShortKeepsTheWholeSamplesItWrote() {
        let io = FakeIO()
        io.room = 1_001
        let file = Self.file(io)
        file.append(Self.batch(7))
        #expect(file.fileSamples == 500 && file.lostSamples == 1_100)
        #expect(file.takeLost() == [500..<1_600])
    }

    @Test func lossesInARowAreOneSpanAndTheDiskIsTriedAgainEachBatch() {
        let io = FakeIO()
        io.room = 0
        let file = Self.file(io)
        for value in 1...3 { file.append(Self.batch(Int16(value))) }
        #expect(file.failures == 3 && file.takeLost() == [0..<4_800])
        io.room = nil
        file.append(Self.batch(4))
        #expect(file.fileSamples == 6_400 && file.failures == 3)
    }

    @Test func syncWritesTheTailAndCountsAFailedPush() {
        let io = FakeIO()
        let file = Self.file(io)
        file.append(Self.batch(5, 100))
        #expect(io.bytes.isEmpty)
        #expect(file.sync())
        #expect(io.samples == Self.batch(5, 100) && io.syncs == [false])
        io.syncWorks = false
        #expect(!file.sync() && file.syncFailed && file.syncFailures == 1)
        #expect(file.lostSamples == 0 && file.fileSamples == 100)
        io.syncWorks = true
        #expect(file.sync() && !file.syncFailed && file.syncFailures == 1)
    }

    /// R6: the last sync goes through the drive's cache, after the length is set to everything appended, so a lost
    /// tail still ends both tracks together.
    @Test func closeSetsTheFullLengthAndSyncsThroughTheDrivesCache() {
        let io = FakeIO()
        let file = Self.file(io)
        file.append(Self.batch(1))
        io.room = 0
        file.append(Self.batch(2, 400))
        file.close()
        #expect(io.syncs.last == true && io.closed)
        #expect(io.bytes.count == 4_000 && file.fileSamples == 2_000)
        #expect(file.takeLost() == [1_600..<2_000])
        // Closed for good.
        file.append(Self.batch(3))
        #expect(file.appendedSamples == 2_000 && file.sync())
    }

    @Test func aFailedFinalResizeLeavesTheActualLengthAndStillSyncs() {
        let io = FakeIO()
        let file = Self.file(io)
        file.append(Self.batch(1))
        io.room = 0
        io.resizeWorks = false
        file.append(Self.batch(2, 400))
        file.close()
        #expect(file.finalSizeFailed && !file.syncFailed)
        #expect(file.fileSamples == 1_600 && file.appendedSamples == 2_000)
        #expect(file.takeLost() == [1_600..<2_000])
        #expect(io.syncs == [true] && io.closed)
        file.close()
        #expect(io.syncs == [true])
    }

    @Test func failedFullSyncDoesNotReportWrittenSamplesAsLost() {
        let io = FakeIO()
        let file = Self.file(io)
        file.append(Self.batch(1, 400))
        io.syncWorks = false
        file.close()
        #expect(file.syncFailed && file.syncFailures == 1 && !file.finalSizeFailed)
        #expect(file.fileSamples == 400 && io.samples == Self.batch(1, 400))
        #expect(file.takeLost().isEmpty && io.syncs == [true] && io.closed)
        file.close()
        #expect(file.syncFailures == 1)
    }

    @Test func padExtendsWithSilence() throws {
        let io = FakeIO(bytes: [1, 0, 2, 0])
        let file = Self.file(io, samples: 2)
        try file.pad(to: 5)
        #expect(io.samples == [1, 2, 0, 0, 0] && file.appendedSamples == 5 && file.fileSamples == 5)
        try file.pad(to: 3)
        #expect(file.appendedSamples == 5)
    }

    // MARK: Put back

    @Test func aMissingFileIsPutBackByACloneAndWritingGoesOnThere() throws {
        let (files, id) = try Self.meetingFiles()
        defer { try? FileManager.default.removeItem(at: files.base) }
        try files.ensureFolder(id)
        let url = files.pcm(id, .me)
        let old = FakeIO()
        let restored = FakeIO()
        var opened: [URL] = []
        let file = MeetingTrackFile(url: url, io: old, samples: 0) { url in
            opened.append(url)
            try Data().write(to: url)
            return restored
        }
        file.append(Self.batch(1, 100))
        #expect(file.restoreIfMissing(allowed: true, prepare: {}) == .present)
        old.atPath = false
        var prepared = 0
        #expect(file.restoreIfMissing(allowed: false, prepare: { prepared += 1 }) == .missing)
        #expect(prepared == 0 && !old.closed)
        // The pending tail reaches the old file before the clone.
        #expect(file.restoreIfMissing(allowed: true, prepare: { prepared += 1 }) == .restored)
        #expect(prepared == 1 && old.samples == Self.batch(1, 100) && old.closed)
        #expect(old.clonedTo == opened && opened.count == 1 && opened.first != url && file.restores == 1)
        #expect(FileManager.default.fileExists(atPath: url.path))
        file.append(Self.batch(2))
        #expect(restored.bytes.count == 3_400 && old.bytes.count == 200)
    }

    @Test func withoutACloneTheFileBecomesVisibleOnlyAfterCopying() throws {
        let (files, id) = try Self.meetingFiles()
        defer { try? FileManager.default.removeItem(at: files.base) }
        try files.ensureFolder(id)
        let url = files.pcm(id, .me)
        let old = FakeIO()
        old.cloneWorks = false
        old.onRead = { #expect(!FileManager.default.fileExists(atPath: url.path)) }
        let file = MeetingTrackFile(url: url, io: old, samples: 0) { staged in
            try files.createProtectedFile(staged)
            return try PosixTrackFileIO(url: staged)
        }
        file.append(Self.batch(1))
        old.room = 0
        file.append(Self.batch(2))
        old.room = nil
        file.append(Self.batch(3))
        old.atPath = false
        #expect(file.restoreIfMissing(allowed: true, prepare: {}) == .restored)
        #expect(Self.contents(url) == Self.batch(1) + Self.batch(0) + Self.batch(3))
        file.append(Self.batch(4))
        file.close()
        #expect(Self.contents(url).count == 6_400)
        #expect(try FileManager.default.contentsOfDirectory(atPath: files.folder(id).path) == [url.lastPathComponent])
    }

    @Test func aRestoreThatFailsLeavesTheOpenFileWriting() {
        let old = FakeIO()
        let file = Self.file(old)
        old.atPath = false
        #expect(file.restoreIfMissing(allowed: true, prepare: {}) == .missing)
        #expect(file.restoreIfMissing(allowed: true, prepare: { throw CocoaError(.fileWriteNoPermission) }) == .missing)
        file.append(Self.batch(1))
        #expect(old.bytes.count == 3_200 && !old.closed)
    }

    // MARK: Real files

    /// A meeting folder with a database file beside it, as `Meetings/` has.
    static func meetingFiles() throws -> (MeetingFiles, MeetingID) {
        let files = MeetingSamples.temporaryFiles()
        try files.ensureBase()
        #expect(FileManager.default.createFile(atPath: files.database.path, contents: Data()))
        return (files, MeetingID())
    }

    static func contents(_ url: URL) -> [Int16] {
        guard let data = FileManager.default.contents(atPath: url.path) else { return [] }
        return data.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
    }

    @Test func aFileDeletedWithItsFolderIsPutBackWithEverythingWritten() throws {
        let (files, id) = try Self.meetingFiles()
        defer { try? FileManager.default.removeItem(at: files.base) }
        try files.ensureFolder(id)
        let url = files.pcm(id, .me)
        let file = try MeetingTrackFile.open(url, files: files)
        file.append(Self.batch(1))
        file.append(Self.batch(2, 100))
        #expect(file.sync())
        try FileManager.default.removeItem(at: files.folder(id))
        #expect(!FileManager.default.fileExists(atPath: url.path))
        // Still open: writing goes on into the deleted file meanwhile.
        file.append(Self.batch(3, 1_500))
        #expect(file.failures == 0)
        #expect(file.restoreIfMissing(allowed: true, prepare: { try files.ensureFolder(id) }) == .restored)
        file.append(Self.batch(4))
        file.close()
        #expect(Self.contents(url) == Self.batch(1) + Self.batch(2, 100) + Self.batch(3, 1_500) + Self.batch(4))
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test func aFileMovedAwayIsPutBackAndTheMovedCopyStopsGrowing() throws {
        let (files, id) = try Self.meetingFiles()
        defer { try? FileManager.default.removeItem(at: files.base) }
        try files.ensureFolder(id)
        let url = files.pcm(id, .them)
        let file = try MeetingTrackFile.open(url, files: files)
        file.append(Self.batch(1))
        let moved = files.base.appendingPathComponent("moved.pcm")
        try FileManager.default.moveItem(at: url, to: moved)
        #expect(file.restoreIfMissing(allowed: true, prepare: { try files.ensureFolder(id) }) == .restored)
        file.append(Self.batch(2))
        file.close()
        #expect(Self.contents(url) == Self.batch(1) + Self.batch(2))
        #expect(Self.contents(moved) == Self.batch(1))
    }

    @Test func notAllowedTheDeletedFileStaysGoneAndWritingGoesOn() throws {
        let (files, id) = try Self.meetingFiles()
        defer { try? FileManager.default.removeItem(at: files.base) }
        try files.ensureFolder(id)
        let url = files.pcm(id, .me)
        let file = try MeetingTrackFile.open(url, files: files)
        try FileManager.default.removeItem(at: url)
        #expect(file.restoreIfMissing(allowed: false, prepare: { try files.ensureFolder(id) }) == .missing)
        file.append(Self.batch(1))
        file.close()
        #expect(!FileManager.default.fileExists(atPath: url.path) && file.failures == 0)
    }

    @Test func openDropsAHalfSampleAndGoesOnAtTheEnd() throws {
        let (files, id) = try Self.meetingFiles()
        defer { try? FileManager.default.removeItem(at: files.base) }
        try files.ensureFolder(id)
        let url = files.pcm(id, .me)
        #expect(FileManager.default.createFile(atPath: url.path, contents: Data([1, 0, 9])))
        let file = try MeetingTrackFile.open(url, files: files)
        #expect(file.appendedSamples == 1 && file.fileSamples == 1)
        file.append([2])
        file.close()
        #expect(Self.contents(url) == [1, 2])
    }
}
