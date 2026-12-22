import Foundation
import Synchronization

/// `learned.json` (SPEC 9.8): the Teach Yapnip suggestions the user accepted or dismissed, so neither is
/// suggested again. Suggestions themselves are never stored: they are mined from history each time.
public final class LearnedStore: Sendable {
    public struct Decision: Codable, Sendable, Equatable {
        public var key: String
        public var heardAs: String
        public var term: String
        public var at: Date

        public init(key: String, heardAs: String, term: String, at: Date) {
            self.key = key
            self.heardAs = heardAs
            self.term = term
            self.at = at
        }
    }

    private struct File: Codable, Equatable {
        var version = 1
        var accepted: [Decision] = []
        var dismissed: [Decision] = []
    }

    public let url: URL
    private let state = Mutex(File())

    public init(url: URL = AppPaths.learned) {
        self.url = url
    }

    /// Reads the file; a missing or unreadable file means nothing was decided yet.
    public func load() {
        let file = (try? Data(contentsOf: url)).flatMap { try? Self.decoder.decode(File.self, from: $0) } ?? File()
        state.withLock { $0 = file }
    }

    public var accepted: [Decision] { state.withLock { $0.accepted } }
    public var dismissed: [Decision] { state.withLock { $0.dismissed } }

    /// Keys `CorrectionMiner` must skip.
    public var decidedKeys: Set<String> {
        state.withLock { Set(($0.accepted + $0.dismissed).map(\.key)) }
    }

    public func accept(_ suggestion: LearnSuggestion, at now: Date = Date()) throws {
        try record(suggestion, at: now, accepted: true)
    }

    public func dismiss(_ suggestion: LearnSuggestion, at now: Date = Date()) throws {
        try record(suggestion, at: now, accepted: false)
    }

    /// "Show dismissed suggestions again".
    public func resetDismissed() throws {
        try update { $0.dismissed = [] }
    }

    /// With "Delete all history": the keys come from dictated text.
    public func deleteAll() throws {
        state.withLock { $0 = File() }
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }

    private func record(_ suggestion: LearnSuggestion, at now: Date, accepted: Bool) throws {
        let decision = Decision(key: suggestion.id, heardAs: suggestion.heardAs, term: suggestion.term,
                                at: LexiconFiles.wholeSeconds(now))
        try update { file in
            file.accepted.removeAll { $0.key == decision.key }
            file.dismissed.removeAll { $0.key == decision.key }
            if accepted { file.accepted.append(decision) } else { file.dismissed.append(decision) }
        }
    }

    /// Changes memory and disk together; a failed write leaves memory as it was.
    private func update(_ body: (inout File) -> Void) throws {
        try state.withLock { file in
            var next = file
            body(&next)
            let dir = url.deletingLastPathComponent()
            if !FileManager.default.fileExists(atPath: dir.path) {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
            }
            try AppPaths.writeProtected(try Self.encoder.encode(next) + Data("\n".utf8), to: url)
            file = next
        }
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

/// The one place a suggestion reaches the dictionary, and only from a click (SPEC 9.11).
public enum TeachUtter {
    /// Teaches the term and heard-as spelling, then records the key as accepted. When the dictionary write
    /// fails, nothing is recorded and the error is thrown.
    public static func accept(_ suggestion: LearnSuggestion, lexicon: LexiconStore, learned: LearnedStore,
                              source: DictionaryEntry.Source = .historyFix, at now: Date = Date()) throws {
        try lexicon.teach(term: suggestion.term, heardAs: suggestion.heardAs, source: source)
        try learned.accept(suggestion, at: now)
    }
}
