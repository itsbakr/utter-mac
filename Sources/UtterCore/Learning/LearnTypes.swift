import Foundation

/// One delivered dictation take with both texts, the input of `CorrectionMiner` (SPEC 9.11).
public struct LearnSample: Sendable, Equatable {
    public var id: TakeID
    public var createdAt: Date
    /// Whisper's text.
    public var raw: String
    /// The text that was inserted.
    public var final: String

    public init(id: TakeID, createdAt: Date, raw: String, final: String) {
        self.id = id
        self.createdAt = createdAt
        self.raw = raw
        self.final = final
    }
}

/// "Yapnip noticed": a heard-as spelling worth adding to the dictionary. Never applied without a click.
public struct LearnSuggestion: Sendable, Equatable, Identifiable, Codable {
    public enum Kind: String, Sendable, Codable {
        /// The term is in the dictionary: add the heard-as spelling to it.
        case newVariant
        /// The term is not in the dictionary yet: add it with the heard-as spelling.
        case newTerm
    }

    public enum Evidence: String, Sendable, Codable {
        /// Cleanup turned the heard words into the term.
        case cleanupFixed
        /// The heard words reached the final text unchanged; only for dictionary terms.
        case stillMisheard
    }

    /// `CorrectionMiner.key(heardAs:term:)`; accepted and dismissed keys are never suggested again.
    public var id: String
    public var heardAs: String
    public var term: String
    public var kind: Kind
    public var evidence: Evidence
    /// Distinct takes.
    public var count: Int
    /// Takes where the final text had the term in place of the heard words.
    public var fixedCount: Int
    public var lastSeen: Date
    /// Newest first, at most `CorrectionMiner.Options.exampleLimit`.
    public var exampleTakeIDs: [TakeID]

    public init(id: String, heardAs: String, term: String, kind: Kind, evidence: Evidence, count: Int,
                fixedCount: Int, lastSeen: Date, exampleTakeIDs: [TakeID]) {
        self.id = id
        self.heardAs = heardAs
        self.term = term
        self.kind = kind
        self.evidence = evidence
        self.count = count
        self.fixedCount = fixedCount
        self.lastSeen = lastSeen
        self.exampleTakeIDs = exampleTakeIDs
    }
}
