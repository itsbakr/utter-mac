import Foundation

/// A Scratchpad note (SPEC 9.13): a brain dump, a to-do list or a message being polished before it is sent.
public struct ScratchNote: Codable, Sendable, Identifiable, Equatable {
    public enum Source: String, Codable, Sendable {
        case typed
        /// The note started from dictation.
        case dictated
    }

    public var id: UUID
    /// A title the user set; nil takes the first line of the body.
    public var customTitle: String?
    public var body: String
    public var createdAt: Date
    public var updatedAt: Date
    public var pinned: Bool
    public var source: Source

    public init(id: UUID = UUID(), customTitle: String? = nil, body: String = "", createdAt: Date = Date(),
                updatedAt: Date? = nil, pinned: Bool = false, source: Source = .typed) {
        self.id = id
        self.customTitle = customTitle
        self.body = body
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.pinned = pinned
        self.source = source
    }

    /// Hand edits and files from a later version decode: only `body` is required.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        customTitle = try? c.decodeIfPresent(String.self, forKey: .customTitle)
        body = try c.decode(String.self, forKey: .body)
        createdAt = (try? c.decodeIfPresent(Date.self, forKey: .createdAt)) ?? Date()
        updatedAt = (try? c.decodeIfPresent(Date.self, forKey: .updatedAt)) ?? createdAt
        pinned = (try? c.decodeIfPresent(Bool.self, forKey: .pinned)) ?? false
        source = (try? c.decodeIfPresent(Source.self, forKey: .source)) ?? .typed
    }

    public static let untitled = "New note"
    static let maxTitleLength = 60

    /// The custom title, else the first line of the body, else "New note".
    public var title: String {
        if let customTitle, case let trimmed = LexiconFiles.clean(customTitle), !trimmed.isEmpty { return trimmed }
        return Self.derivedTitle(from: body) ?? Self.untitled
    }

    /// The text after the title line, on one line, for list rows.
    public var preview: String {
        let lines = body.split(whereSeparator: \.isNewline).map { LexiconFiles.clean(String($0)) }.filter { !$0.isEmpty }
        let rest = customTitle.map { LexiconFiles.clean($0).isEmpty } == false ? lines : Array(lines.dropFirst())
        return String(rest.joined(separator: " ").prefix(160))
    }

    public var wordCount: Int { TextTools.wordCount(body) }

    public var isEmpty: Bool {
        body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (customTitle ?? "").isEmpty
    }

    /// The first non-empty line without list or heading markers, cut at a word boundary to 60 characters.
    public static func derivedTitle(from body: String) -> String? {
        guard let line = body.split(whereSeparator: \.isNewline).lazy
            .map({ stripMarkers(LexiconFiles.clean(String($0))) }).first(where: { !$0.isEmpty }) else { return nil }
        guard line.count > maxTitleLength else { return line }
        let cut = line.prefix(maxTitleLength)
        let words = cut.split(separator: " ")
        let shortened = words.count > 1 ? words.dropLast().joined(separator: " ") : String(cut)
        return shortened + "…"
    }

    /// Heading, quote, bullet, number and checkbox markers at the start of a line ("# ", "- [ ] ", "1. ").
    private static let markers = TextPattern(#"^(?:#{1,6}\s+|[-*•>]\s+|\d+[.)]\s+|\[[ xX]\]\s+)+"#)

    private static func stripMarkers(_ line: String) -> String {
        markers.replace(line, with: "")
    }
}
