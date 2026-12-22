import Foundation

/// ~/Library/Application Support/<bundle identifier> and its children; created with mode 0700 on first use.
public enum AppPaths {
    public static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(AppIdentity.bundleID, isDirectory: true)
    }
    public static var history: URL { root.appendingPathComponent("history.sqlite") }
    public static var audio: URL { root.appendingPathComponent("Audio", isDirectory: true) }
    public static var dictionary: URL { root.appendingPathComponent("dictionary.json") }
    public static var snippets: URL { root.appendingPathComponent("snippets.json") }
    public static var quota: URL { root.appendingPathComponent("quota.json") }
    /// Teach Yapnip decisions (SPEC 9.8).
    public static var learned: URL { root.appendingPathComponent("learned.json") }
    /// Scratchpad notes, one JSON file each (SPEC 9.13).
    public static var scratchpad: URL { root.appendingPathComponent("Scratchpad", isDirectory: true) }
    public static func pcm(for id: TakeID) -> URL { audio.appendingPathComponent("\(id.uuidString).pcm") }
    /// Meeting notes: the database and one folder per meeting (SPEC 14, `MeetingFiles`).
    public static var meetings: URL { root.appendingPathComponent("Meetings", isDirectory: true) }
    public static var meetingsDatabase: URL { MeetingFiles(base: meetings).database }
    /// User skills for Ask (v1.1), Markdown files with the built-in skills' header.
    public static var skills: URL { root.appendingPathComponent("Skills", isDirectory: true) }
    public static func ensureDirectories() throws { try ensureDirectories(root: root) }

    /// Audio file extensions Yapnip writes; anything else in the Audio directory is left alone.
    public static let audioExtensions: Set<String> = ["pcm", "flac", "m4a", "wav"]

    /// Creates `root` and `root/Audio` with mode 0700, tightening existing directories that are more open.
    public static func ensureDirectories(root: URL) throws {
        let fm = FileManager.default
        for dir in [root, root.appendingPathComponent("Audio", isDirectory: true)] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        }
    }

    /// Atomic write, then mode 0600. The parent directory must exist.
    public static func writeProtected(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Sets mode 0600 on each file that exists (for example history.sqlite and its -wal and -shm).
    public static func protectFiles(_ urls: [URL]) {
        for url in urls where FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }

    /// The URL of an audio file named in a history row, or nil when the name is not a plain file name
    /// with an audio extension (so a corrupt row can never point a delete outside the Audio directory).
    public static func audioFile(named name: String, in directory: URL = audio) -> URL? {
        guard !name.isEmpty, name == (name as NSString).lastPathComponent, !name.hasPrefix("."),
              audioExtensions.contains((name as NSString).pathExtension.lowercased())
        else { return nil }
        return directory.appendingPathComponent(name, isDirectory: false)
    }

    /// Deletes the named audio files (names as returned by `HistoryStore.purge`). Returns how many were removed.
    @discardableResult
    public static func deleteAudioFiles(named names: [String], in directory: URL = audio) -> Int {
        names.reduce(0) { count, name in
            guard let url = audioFile(named: name, in: directory),
                  (try? FileManager.default.removeItem(at: url)) != nil else { return count }
            return count + 1
        }
    }

    /// "Delete all history": removes every audio file Yapnip wrote. Returns how many were removed.
    @discardableResult
    public static func deleteAllAudio(in directory: URL = audio) -> Int {
        deleteAudioFiles(named: audioFileNames(in: directory), in: directory)
    }

    /// Raw recordings left on disk, for crash recovery at launch (a `.pcm` exists only until the take is converted).
    public static func pcmFiles(in directory: URL = audio) -> [(id: TakeID, url: URL)] {
        audioFileNames(in: directory).compactMap { name in
            guard (name as NSString).pathExtension == "pcm",
                  let id = UUID(uuidString: (name as NSString).deletingPathExtension) else { return nil }
            return (id, directory.appendingPathComponent(name))
        }
    }

    /// Applies the retention settings: `HistoryStore.purge` updates the rows, then the audio it released is deleted.
    @discardableResult
    public static func purgeRetention(history: HistoryStore, audio audioRetention: AudioRetention,
                                      text textRetention: TextRetention, now: Date = Date(),
                                      audioDirectory: URL = audio) async -> Int {
        let names = await history.purge(audio: audioRetention, text: textRetention, now: now)
        return deleteAudioFiles(named: names, in: audioDirectory)
    }

    private static func audioFileNames(in directory: URL) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { audioFile(named: $0, in: directory) != nil }.sorted()
    }
}

/// The Notetaker's files (SPEC 14.7): `meetings.sqlite` and one folder per meeting holding the raw tracks
/// (`me.pcm`, `them.pcm`) until the transcript is complete, then `me.m4a` and `them.m4a`, and `diagnostics.json`.
/// Folders are 0700 and files 0600. Tests pass a temporary `base`; nothing here touches the real folder unless
/// asked to.
public struct MeetingFiles: Sendable, Equatable {
    public var base: URL

    public init(base: URL = AppPaths.meetings) {
        self.base = base
    }

    public var database: URL { base.appendingPathComponent("meetings.sqlite") }

    /// `database` and its WAL companions, for `AppPaths.protectFiles`.
    public var databaseFiles: [URL] {
        [database, URL(fileURLWithPath: database.path + "-wal"), URL(fileURLWithPath: database.path + "-shm")]
    }

    public func folder(_ id: MeetingID) -> URL { base.appendingPathComponent(id.uuidString, isDirectory: true) }

    /// Raw Int16 little-endian 16 kHz mono, appended while recording (`MeetingPCMReader` reads it).
    public func pcm(_ id: MeetingID, _ track: Track) -> URL { folder(id).appendingPathComponent("\(track.rawValue).pcm") }

    /// AAC 32 kbps mono, written once the track's transcript is complete.
    public func m4a(_ id: MeetingID, _ track: Track) -> URL { folder(id).appendingPathComponent("\(track.rawValue).m4a") }

    /// Capture health for support: devices, rates, rebuilds and timings, never audio or text.
    public func diagnostics(_ id: MeetingID) -> URL { folder(id).appendingPathComponent("diagnostics.json") }

    /// Creates `base` with mode 0700, tightening it when it exists.
    public func ensureBase() throws {
        try Self.makeDirectory(base)
    }

    /// Creates `base` and the meeting's folder with mode 0700 and returns the folder.
    @discardableResult
    public func ensureFolder(_ id: MeetingID) throws -> URL {
        try ensureBase()
        let folder = folder(id)
        try Self.makeDirectory(folder)
        return folder
    }

    /// Creates an empty file with mode 0600 (or tightens an existing one), for appending.
    public func createProtectedFile(_ url: URL) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            guard fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// IDs of the meeting folders on disk, for retention and crash recovery.
    public func folderIDs() -> [MeetingID] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? []
        return names.compactMap(UUID.init(uuidString:)).sorted { $0.uuidString < $1.uuidString }
    }

    /// Deletes the meeting's folder and everything in it. A missing folder is not an error.
    public func deleteFolder(_ id: MeetingID) throws {
        let folder = folder(id)
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        try FileManager.default.removeItem(at: folder)
    }

    private static func makeDirectory(_ url: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }
}
