import Foundation

public struct DictionaryEntry: Codable, Sendable, Identifiable, Equatable {
    public enum Source: String, Codable, Sendable {
        case manual, seed, wisprImport, csvImport, historyFix, selection, learned
    }

    public var id: UUID
    /// Exact spelling, at most 60 characters.
    public var term: String
    /// Misspellings Whisper produces for this term; replaced case-insensitively on whole words.
    public var heardAs: [String]
    public var starred: Bool
    public var useCount: Int
    public var lastUsed: Date?
    public var source: Source
    public var createdAt: Date

    public init(id: UUID = UUID(), term: String, heardAs: [String] = [], starred: Bool = false, useCount: Int = 0,
                lastUsed: Date? = nil, source: Source = .manual, createdAt: Date = Date()) {
        self.id = id
        self.term = term
        self.heardAs = heardAs
        self.starred = starred
        self.useCount = useCount
        self.lastUsed = lastUsed
        self.source = source
        self.createdAt = createdAt
    }
}

public struct Snippet: Codable, Sendable, Identifiable, Equatable {
    public var id: UUID
    /// Spoken trigger, matched case- and punctuation-insensitively on whole words.
    public var trigger: String
    /// Plain text, at most 4,000 characters; supports {date}, {time} and {clipboard}.
    public var expansion: String
    public var useCount: Int
    public var lastUsed: Date?

    public init(id: UUID = UUID(), trigger: String, expansion: String, useCount: Int = 0, lastUsed: Date? = nil) {
        self.id = id
        self.trigger = trigger
        self.expansion = expansion
        self.useCount = useCount
        self.lastUsed = lastUsed
    }
}

/// Immutable snapshot of the dictionary and snippets, taken at key-down and passed into the pipeline.
/// Behaviour (Whisper prompt, glossary, replacements) is implemented in Text/Lexicon.swift.
public struct Lexicon: Sendable, Equatable {
    public var entries: [DictionaryEntry]
    public var snippets: [Snippet]

    public init(entries: [DictionaryEntry] = [], snippets: [Snippet] = []) {
        self.entries = entries
        self.snippets = snippets
    }

    public static let empty = Lexicon()
}
