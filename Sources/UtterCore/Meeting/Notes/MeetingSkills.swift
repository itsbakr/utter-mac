import Foundation

/// A skill of the Ask bar's "/" menu (NOTETAKER.md 4.5, SPEC 14.13): a Markdown prompt file with a small header,
/// run by `AskEngine` over one meeting. Built-ins ship in `Resources/Prompts/meeting/skills/`; user skills (v1.1)
/// come from `AppPaths.skills` with the same header:
///
///     ---
///     name: Follow-up email
///     slash: email
///     description: A short recap to send after the call
///     symbol: envelope
///     scope: meeting
///     input: summary+notes
///     model: openai/gpt-oss-120b
///     search: decided, agreed
///     ---
///     Write a short follow-up email ...
///
/// `description`, `symbol` and `search` are optional; `scope` defaults to `meeting` and `model` to gpt-oss-120b.
public struct MeetingSkill: Sendable, Equatable, Identifiable {
    /// What the skill reads besides the question.
    public enum Input: String, Sendable, CaseIterable {
        /// The meeting's summary (the edited one when there is one); the transcript until a summary exists.
        case summary
        /// The summary plus My thoughts.
        case summaryAndNotes = "summary+notes"
        /// A short meeting's whole transcript; a long one's part summaries plus excerpts, never its raw transcript.
        case transcript
        /// Excerpts picked for the question and the skill's search words only.
        case excerpts
    }

    public var id: String { slash }
    /// The menu title: "Follow-up email".
    public var name: String
    /// What follows "/", lowercase: "email".
    public var slash: String
    /// "meeting" (asks across meetings come later).
    public var scope: String
    public var input: Input
    /// A meeting chat model (`GroqEndpoint.meetingChatModels`), never the dictation cleanup model.
    public var model: String
    /// The task, added to the Ask prompt after its rules.
    public var body: String
    public var builtIn: Bool
    /// One line for the menu ("A short recap to send after the call"); empty when the file has none.
    public var detail: String
    /// An SF Symbols name for the menu.
    public var symbol: String
    /// Words that find this skill's evidence in a long meeting's transcript ("decided", "agreed"), searched with
    /// the words of the question.
    public var search: [String]

    public init(name: String, slash: String, scope: String = MeetingSkills.meetingScope, input: Input,
                model: String = GroqEndpoint.meetingLargeModel, body: String, builtIn: Bool, detail: String = "",
                symbol: String = MeetingSkills.defaultSymbol, search: [String] = []) {
        self.name = name
        self.slash = slash
        self.scope = scope
        self.input = input
        self.model = model
        self.body = body
        self.builtIn = builtIn
        self.detail = detail
        self.symbol = symbol
        self.search = search
    }
}

/// Reads skill files (NOTETAKER.md 4.5). A file the Ask bar could not run is skipped, never shown: no header, a
/// missing name, slash or input, an unknown input or scope, a model meetings may not use, an empty body or one
/// over `maxBodyTokens`.
public enum MeetingSkills {
    /// The only scope v1 runs: one meeting.
    public static let meetingScope = "meeting"
    public static let defaultSymbol = "text.bubble"
    /// The skill behind the "What did I miss?" chip: the last 5 minutes on gpt-oss-20b.
    public static let whatDidIMissSlash = "missed"
    /// The skill behind the "Suggest questions" chip.
    public static let suggestQuestionsSlash = "suggest"
    /// A skill's body goes into every call it makes, inside the 6,000 token input ceiling.
    public static let maxBodyTokens = 800
    static let maxNameCharacters = 60
    static let maxSlashCharacters = 24

    /// The bundled skills in file name order; bad files are skipped, and a repeated slash keeps the first file.
    public static func builtIns() -> [MeetingSkill] {
        read(MeetingPrompts.skillFiles(), builtIn: true)
    }

    /// User skills from a folder of `.md` files (v1.1), with the same rules as the built-ins.
    public static func load(directory: URL) -> [MeetingSkill] {
        read(MeetingPrompts.skillFiles(directory: directory), builtIn: false)
    }

    /// One skill file: the header between two `---` lines, then the body. `key: value` lines; a `#` after a space
    /// starts a comment; values may be quoted; keys are case-insensitive and unknown keys are ignored.
    public static func parse(_ text: String, builtIn: Bool) -> MeetingSkill? {
        let lines = text.replacingOccurrences(of: "\u{FEFF}", with: "")
            .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        guard let open = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
              lines[open].trimmingCharacters(in: .whitespaces) == "---",
              let close = lines[(open + 1)...].firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" })
        else { return nil }

        var fields: [String: String] = [:]
        for raw in lines[(open + 1)..<close] {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard let colon = line.firstIndex(of: ":") else { return nil }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            guard !key.isEmpty else { return nil }
            fields[key] = value(String(line[line.index(after: colon)...]))
        }

        guard let name = fields["name"], !name.isEmpty, name.count <= maxNameCharacters,
              let slash = fields["slash"].flatMap(slashName),
              let input = fields["input"].flatMap(input)
        else { return nil }
        let scope = (fields["scope"].map { $0.lowercased() }).flatMap { $0.isEmpty ? nil : $0 } ?? meetingScope
        guard scope == meetingScope else { return nil }
        let model = fields["model"].flatMap { $0.isEmpty ? nil : $0 } ?? GroqEndpoint.meetingLargeModel
        guard GroqEndpoint.meetingChatModels.contains(model) else { return nil }

        let body = lines[(close + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, PromptBuilder.estimateTokens(body) <= maxBodyTokens else { return nil }

        return MeetingSkill(name: name, slash: slash, scope: scope, input: input, model: model, body: body,
                            builtIn: builtIn, detail: fields["description"] ?? "",
                            symbol: fields["symbol"].flatMap(symbolName) ?? defaultSymbol,
                            search: fields["search"].map(searchWords) ?? [])
    }

    // MARK: - Fields

    private static func read(_ files: [URL], builtIn: Bool) -> [MeetingSkill] {
        var seen = Set<String>()
        var skills: [MeetingSkill] = []
        for file in files {
            guard let text = try? String(contentsOf: file, encoding: .utf8),
                  let skill = parse(text, builtIn: builtIn), seen.insert(skill.slash).inserted else { continue }
            skills.append(skill)
        }
        return skills
    }

    /// The value after the colon: a trailing comment dropped, outer spaces and one pair of quotes removed.
    private static func value(_ raw: String) -> String {
        var text = raw
        var previous: Character = " "
        for index in text.indices {
            if text[index] == "#", previous.isWhitespace {
                text = String(text[..<index])
                break
            }
            previous = text[index]
        }
        text = text.trimmingCharacters(in: .whitespaces)
        if text.count >= 2, let first = text.first, first == "\"" || first == "'", text.last == first {
            text = String(text.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        }
        return text
    }

    private static let slashCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-_")
    private static let symbolCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789.")

    /// "email" from "email", "/Email"; nil for anything but lowercase letters, digits, "-" and "_".
    private static func slashName(_ raw: String) -> String? {
        var text = raw.lowercased()
        if text.hasPrefix("/") { text.removeFirst() }
        guard !text.isEmpty, text.count <= maxSlashCharacters, text.unicodeScalars.allSatisfy(slashCharacters.contains),
              let first = text.unicodeScalars.first, first != "-", first != "_"
        else { return nil }
        return text
    }

    /// "summary+notes" also as "Summary + notes".
    private static func input(_ raw: String) -> MeetingSkill.Input? {
        MeetingSkill.Input(rawValue: raw.lowercased().filter { !$0.isWhitespace })
    }

    /// SF Symbols names are lowercase words joined by dots.
    private static func symbolName(_ raw: String) -> String? {
        let text = raw.lowercased()
        guard !text.isEmpty, text.count <= 60, text.unicodeScalars.allSatisfy(symbolCharacters.contains) else { return nil }
        return text
    }

    /// "decided, agreed" or "[decided, agreed]" to their words, lowercased, each once.
    private static func searchWords(_ raw: String) -> [String] {
        var seen = Set<String>()
        return MeetingTextMatch.words(raw).filter { seen.insert($0).inserted }
    }
}
