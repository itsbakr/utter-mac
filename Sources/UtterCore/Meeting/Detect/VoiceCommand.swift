import Foundation

/// A spoken Notetaker command (SPEC 14.1).
public enum MeetingVoiceCommand: Sendable, Equatable {
    case startNotes
    case stopNotes
}

/// Whole-take voice commands (SPEC 14.1): "Yapnip, start notes" and "Yapnip, stop notes". Matched on the take's
/// whole transcript before the rules pass, in dictation and Command Mode; a match inserts nothing, makes no cleanup
/// call and leaves no history row. "Take notes" alone and anything longer stay ordinary dictation.
public enum VoiceCommand {
    /// Accept Yapnip as one word or two, plus the names recognized by the previous preview.
    /// Strip at most one prefix so extra words always stay ordinary dictation.
    public static func match(_ transcript: String) -> MeetingVoiceCommand? {
        var words = normalizedWords(transcript)
        if words.starts(with: ["yap", "nip"]) {
            words.removeFirst(2)
        } else if let first = words.first, names.contains(first) {
            words.removeFirst()
        }
        return phrases[words.joined(separator: " ")]
    }

    private static let names: Set<String> = [AppIdentity.name.lowercased(), "utter", "otter", "udder"]

    private static let phrases: [String: MeetingVoiceCommand] = [
        "start notes": .startNotes,
        "start taking notes": .startNotes,
        "stop notes": .stopNotes,
        "stop taking notes": .stopNotes,
    ]

    /// Punctuation and symbols become spaces ("Yapnip,start notes." still splits), so only words remain.
    private static func normalizedWords(_ text: String) -> [String] {
        let separators = CharacterSet.punctuationCharacters.union(.symbols).union(.whitespacesAndNewlines)
        return text.lowercased().components(separatedBy: separators).filter { !$0.isEmpty }
    }
}
