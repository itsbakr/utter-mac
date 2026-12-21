import AVFoundation
import Foundation
import Testing
@testable import UtterCore

/// Meeting audio to m4a (`MeetingAudioArchive`, `MeetingStore.archiveAudio`): synthetic samples written as the
/// recorder writes them, encoded, read back at the same length, and the PCM deleted only after every track
/// succeeded. File work on AVAudioFile only; nothing records or plays.
@Suite struct MeetingAudioArchiveTests {
    @Test func tracksBecomeM4AAtTheirLengthAndThePCMGoes() throws {
        let files = MeetingSamples.temporaryFiles()
        defer { remove(files) }
        let id = MeetingID()
        try writePCM(files, id, .me, samples: 20_000)
        // More than two encoder blocks, with a trailing odd byte a crash could leave.
        try writePCM(files, id, .them, samples: 75_001, oddByte: true)
        #expect(MeetingAudioArchive.audioBytes(files: files) == 40_000 + 150_003)

        #expect(try MeetingAudioArchive.archive(id, files: files) == .m4a)
        let fm = FileManager.default
        for (track, samples) in [(Track.me, 20_000), (.them, 75_001)] {
            #expect(!fm.fileExists(atPath: files.pcm(id, track).path))
            let m4a = files.m4a(id, track)
            #expect(try mode(m4a) == 0o600)
            let file = try AVAudioFile(forReading: m4a)
            #expect(file.length == AVAudioFramePosition(samples), "\(track)")
            #expect(file.fileFormat.sampleRate == 16_000 && file.fileFormat.channelCount == 1)
        }
        let names = try fm.contentsOfDirectory(atPath: files.folder(id).path).sorted()
        #expect(names == ["me.m4a", "them.m4a"])
        #expect(MeetingAudioArchive.audioBytes(files: files) < 40_000 + 150_003)
    }

    @Test func aFailedTrackKeepsEveryPCMAndLeavesNoNewM4A() throws {
        let files = MeetingSamples.temporaryFiles()
        let id = MeetingID()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: files.pcm(id, .them).path)
            remove(files)
        }
        try writePCM(files, id, .me, samples: 20_000)
        try writePCM(files, id, .them, samples: 20_000)
        // Me encodes first; Them cannot be read, so nothing changes.
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: files.pcm(id, .them).path)
        #expect(throws: MeetingAudioArchive.ArchiveError.unreadable(.them)) { try MeetingAudioArchive.archive(id, files: files) }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: files.pcm(id, .them).path)
        let names = try FileManager.default.contentsOfDirectory(atPath: files.folder(id).path).sorted()
        #expect(names == ["me.pcm", "them.pcm"])
        #expect(MeetingPCMReader(files: files).sampleCount(id, .me) == 20_000)
        #expect(MeetingPCMReader(files: files).sampleCount(id, .them) == 20_000)

        // Once it can be read, the same call finishes the job.
        #expect(try MeetingAudioArchive.archive(id, files: files) == .m4a)
        #expect(try FileManager.default.contentsOfDirectory(atPath: files.folder(id).path).sorted() == ["me.m4a", "them.m4a"])
    }

    @Test func theStoreKeepsRawAudioUntilArchivesAreSyncedAndTheStateIsSaved() async throws {
        let files = MeetingSamples.temporaryFiles()
        defer { remove(files) }
        let store = try MeetingStore(files: files)
        var meeting = MeetingSamples.meeting("Pricing review")
        meeting.state = .ready
        try await store.insertMeeting(meeting)
        for track in Track.allCases { try writePCM(files, meeting.id, track, samples: 16_000) }

        await #expect(throws: MeetingAudioArchive.ArchiveError.syncFailed(.them)) {
            try await store.archiveAudio(meeting.id) { id, files in
                try MeetingAudioArchive.encode(id, files: files) { final in
                    #expect(final.pathExtension == "m4a" && !final.lastPathComponent.contains("archiving"))
                    #expect(Track.allCases.allSatisfy { FileManager.default.fileExists(atPath: files.pcm(id, $0).path) })
                    return final == files.m4a(id, .me)
                }
            }
        }
        #expect(try await store.meeting(meeting.id)?.audioState == .pcm)
        #expect(try FileManager.default.contentsOfDirectory(atPath: files.folder(meeting.id).path).sorted() == ["me.pcm", "them.pcm"])

        let other = try SQLiteDB(path: files.database.path)
        try other.exec("""
            CREATE TRIGGER reject_audio_state BEFORE UPDATE OF audio_state ON meetings
            WHEN new.audio_state = 'm4a' BEGIN SELECT RAISE(ABORT, 'test archive state failure'); END;
            """)
        await #expect(throws: MeetingStoreError.self) { try await store.archiveAudio(meeting.id) }
        #expect(try await store.meeting(meeting.id)?.audioState == .pcm)
        #expect(Track.allCases.allSatisfy { MeetingPCMReader(files: files).sampleCount(meeting.id, $0) == 16_000 })

        try other.exec("DROP TRIGGER reject_audio_state;")
        #expect(try await store.archiveAudio(meeting.id) == .m4a)
        #expect(try FileManager.default.contentsOfDirectory(atPath: files.folder(meeting.id).path).sorted() == ["me.m4a", "them.m4a"])
    }

    @Test func theLengthCheckRejectsAFileThatDoesNotMatch() throws {
        let files = MeetingSamples.temporaryFiles()
        defer { remove(files) }
        let id = MeetingID()
        try writePCM(files, id, .me, samples: 20_000)
        #expect(try MeetingAudioArchive.archive(id, files: files) == .m4a)
        let m4a = files.m4a(id, .me)
        try MeetingAudioArchive.verify(m4a, samples: 20_000, track: .me)
        try MeetingAudioArchive.verify(m4a, samples: 20_500, track: .me)
        #expect(throws: MeetingAudioArchive.ArchiveError.lengthMismatch(.me, expected: 30_000, found: 20_000)) {
            try MeetingAudioArchive.verify(m4a, samples: 30_000, track: .me)
        }
        let broken = files.folder(id).appendingPathComponent("broken.m4a")
        try Data(repeating: 7, count: 4_096).write(to: broken)
        #expect(throws: MeetingAudioArchive.ArchiveError.encodeFailed(.them)) {
            try MeetingAudioArchive.verify(broken, samples: 20_000, track: .them)
        }
    }

    @Test func emptyMissingAndAlreadyArchivedTracks() throws {
        let files = MeetingSamples.temporaryFiles()
        defer { remove(files) }
        let fm = FileManager.default

        // Mic only: no Them track at all.
        let micOnly = MeetingID()
        try writePCM(files, micOnly, .me, samples: 16_000)
        #expect(try MeetingAudioArchive.archive(micOnly, files: files) == .m4a)
        #expect(try fm.contentsOfDirectory(atPath: files.folder(micOnly).path) == ["me.m4a"])

        // An empty track leaves nothing behind.
        let empty = MeetingID()
        try writePCM(files, empty, .me, samples: 0)
        #expect(try MeetingAudioArchive.archive(empty, files: files) == .deleted)
        #expect(try fm.contentsOfDirectory(atPath: files.folder(empty).path).isEmpty)

        // A track converted earlier keeps its m4a while the other one converts now.
        let half = MeetingID()
        try writePCM(files, half, .them, samples: 16_000)
        #expect(try MeetingAudioArchive.archive(half, files: files) == .m4a)
        try writePCM(files, half, .me, samples: 8_000)
        #expect(try MeetingAudioArchive.archive(half, files: files) == .m4a)
        #expect(try fm.contentsOfDirectory(atPath: files.folder(half).path).sorted() == ["me.m4a", "them.m4a"])

        // No folder at all.
        #expect(try MeetingAudioArchive.archive(MeetingID(), files: files) == .deleted)
    }

    @Test func interruptedRestoreFilesFollowRawAudioRetention() throws {
        let files = MeetingSamples.temporaryFiles()
        defer { remove(files) }
        let id = MeetingID()
        try writePCM(files, id, .me, samples: 20_000)
        let staged = MeetingTrackFile.restoreURL(for: files.pcm(id, .them))
        let partialAudio = Data(repeating: 7, count: 4_096)
        try partialAudio.write(to: staged)
        #expect(MeetingAudioArchive.audioBytes(files: files) == 44_096)
        #expect(try MeetingAudioArchive.archive(id, files: files) == .m4a)
        #expect(!FileManager.default.fileExists(atPath: staged.path))

        try partialAudio.write(to: staged)
        #expect(MeetingAudioArchive.deleteAudio(id, files: files))
        #expect(MeetingAudioArchive.audioBytes(files: files) == 0)
    }

    @Test func theStoreArchivesOnlyFinishedMeetings() async throws {
        let files = MeetingSamples.temporaryFiles()
        defer { remove(files) }
        let store = try MeetingStore(files: files, clock: ManualMeetingClock(start: MeetingSamples.start))
        var meeting = MeetingSamples.meeting("Pricing review")
        meeting.state = .transcribing
        try await store.insertMeeting(meeting)
        try writePCM(files, meeting.id, .me, samples: 16_000)
        try writePCM(files, meeting.id, .them, samples: 24_000)
        let job = ChunkJob(meetingID: meeting.id, track: .them, startSample: 0, endSample: 24_000,
                           trimMap: .whole(start: 0, count: 24_000), voicedMs: 1_500)
        try await store.insertChunk(job)

        // A chunk still waits for the transcriber: the PCM stays.
        #expect(try await store.archiveAudio(meeting.id) == .pcm)
        #expect(try FileManager.default.contentsOfDirectory(atPath: files.folder(meeting.id).path).sorted() == ["me.pcm", "them.pcm"])

        var failed = job
        failed.status = .failed
        try await store.updateChunk(failed)
        #expect(try await store.archiveAudio(meeting.id) == .pcm)
        #expect(FileManager.default.fileExists(atPath: files.pcm(meeting.id, .them).path))

        var done = job
        done.status = .done
        _ = try await store.completeChunk(done, segments: [])
        #expect(try await store.archiveAudio(meeting.id) { id, files in
            let state = try MeetingAudioArchive.encode(id, files: files)
            let second = try SQLiteDB(path: files.database.path)
            try second.run("UPDATE chunks SET status = 'failed' WHERE id = ?", [.text(job.id.uuidString)])
            return state
        } == .pcm)
        #expect(FileManager.default.fileExists(atPath: files.pcm(meeting.id, .them).path))
        #expect(!FileManager.default.fileExists(atPath: files.m4a(meeting.id, .them).path))
        try await store.updateChunk(done)

        #expect(try await store.archiveAudio(meeting.id) == .m4a)
        #expect(try await store.meeting(meeting.id)?.audioState == .m4a)
        #expect(try FileManager.default.contentsOfDirectory(atPath: files.folder(meeting.id).path).sorted() == ["me.m4a", "them.m4a"])
        #expect(try await store.archiveAudio(meeting.id) == .m4a)

        // A live meeting is never converted.
        var live = MeetingSamples.meeting("Standup", minutesAgo: 5)
        live.state = .recording
        try await store.insertMeeting(live)
        try writePCM(files, live.id, .me, samples: 16_000)
        #expect(try await store.archiveAudio(live.id) == .pcm)
        #expect(FileManager.default.fileExists(atPath: files.pcm(live.id, .me).path))
    }

    @Test func aMeetingDeletedWhileItsAudioIsEncodedEndsQuietly() async throws {
        let files = MeetingSamples.temporaryFiles()
        defer { remove(files) }
        let store = try MeetingStore(files: files, clock: ManualMeetingClock(start: MeetingSamples.start))
        let gone = MeetingSamples.meeting("Pricing review")
        let kept = MeetingSamples.meeting("Roadmap sync", minutesAgo: 90)
        let other = MeetingSamples.meeting("Hiring plan", minutesAgo: 30)
        for meeting in [gone, kept, other] {
            var finished = meeting
            finished.state = .ready
            try await store.insertMeeting(finished)
            try writePCM(files, meeting.id, .me, samples: 16_000)
        }

        // Deleted mid-encoding: the row goes through another connection, then the folder, so the encoding fails.
        await #expect(throws: MeetingStoreError.notFound) {
            try await store.archiveAudio(gone.id) { id, files in
                let second = try SQLiteDB(path: files.database.path)
                try second.exec("PRAGMA foreign_keys = ON")
                try second.run("DELETE FROM meetings WHERE id = ?", [.text(id.uuidString)])
                try files.deleteFolder(id)
                throw MeetingAudioArchive.ArchiveError.encodeFailed(.me)
            }
        }
        #expect(!FileManager.default.fileExists(atPath: files.folder(gone.id).path))
        #expect(try await store.meeting(gone.id) == nil)

        // Deleted after an encoding that worked: the new files go too.
        await #expect(throws: MeetingStoreError.notFound) {
            try await store.archiveAudio(kept.id) { id, files in
                let state = try MeetingAudioArchive.encode(id, files: files)
                let second = try SQLiteDB(path: files.database.path)
                try second.exec("PRAGMA foreign_keys = ON")
                try second.run("DELETE FROM meetings WHERE id = ?", [.text(id.uuidString)])
                return state
            }
        }
        #expect(!FileManager.default.fileExists(atPath: files.m4a(kept.id, .me).path))
        #expect(try await store.meetings().map(\.id) == [other.id])

        // A failure of a meeting that is still there stays a failure, with its PCM kept.
        await #expect(throws: MeetingAudioArchive.ArchiveError.encodeFailed(.me)) {
            try await store.archiveAudio(other.id) { _, _ in throw MeetingAudioArchive.ArchiveError.encodeFailed(.me) }
        }
        #expect(try await store.meeting(other.id)?.audioState == .pcm)
        #expect(FileManager.default.fileExists(atPath: files.pcm(other.id, .me).path))
        #expect(try await store.archiveAudio(other.id) == .m4a)
    }

    // MARK: Helpers

    private func remove(_ files: MeetingFiles) {
        try? FileManager.default.removeItem(at: files.base)
    }

    private func mode(_ url: URL) throws -> Int {
        try #require(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
    }

    /// A 440 Hz tone as the recorder writes a track: Int16 little endian, 16 kHz mono, mode 0600.
    private func writePCM(_ files: MeetingFiles, _ id: MeetingID, _ track: Track, samples: Int, oddByte: Bool = false) throws {
        try files.ensureFolder(id)
        var data = Data(capacity: samples * 2 + 1)
        for index in 0..<samples {
            let value = Int16(sin(Double(index) * 2 * .pi * 440 / 16_000) * 6_000)
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        if oddByte { data.append(0x7F) }
        let url = files.pcm(id, track)
        try files.createProtectedFile(url)
        try data.write(to: url)
    }
}
