import Foundation

/// A spoken Notetaker command (SPEC 14.1).
public enum MeetingVoiceCommand: Sendable, Equatable {
    case startNotes
    case stopNotes
}

/// Whole-take voice commands (SPEC 14.1): "Utter, start notes" and "Utter, stop notes". Matched on the take's
/// whole transcript before the rules pass, in dictation and Command Mode; a match inserts nothing, makes no cleanup
/// call and leaves no history row. "Take notes" alone and anything longer stay ordinary dictation.
public enum VoiceCommand {
    /// Lower case, punctuation removed, spaces collapsed; an optional leading name ("utter", or "otter" and
    /// "udder", which Whisper writes for it); then exactly one of the phrases.
    public static func match(_ transcript: String) -> MeetingVoiceCommand? {
        var words = normalizedWords(transcript)
        if let first = words.first, names.contains(first) { words.removeFirst() }
        return phrases[words.joined(separator: " ")]
    }

    private static let names: Set<String> = ["utter", "otter", "udder"]

    private static let phrases: [String: MeetingVoiceCommand] = [
        "start notes": .startNotes,
        "start taking notes": .startNotes,
        "stop notes": .stopNotes,
        "stop taking notes": .stopNotes,
    ]

    /// Punctuation and symbols become spaces ("Utter,start notes." still splits), so only words remain.
    private static func normalizedWords(_ text: String) -> [String] {
        let separators = CharacterSet.punctuationCharacters.union(.symbols).union(.whitespacesAndNewlines)
        return text.lowercased().components(separatedBy: separators).filter { !$0.isEmpty }
    }
}
