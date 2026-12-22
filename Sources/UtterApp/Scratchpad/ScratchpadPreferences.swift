import Foundation
import UtterCore

extension KeyChord {
    /// Control-Option-N: a new Scratchpad note from anywhere.
    static let scratchpadNewNoteDefault = KeyChord(keyCode: 45, modifiers: [.control, .option])  // kVK_ANSI_N
}

/// The Scratchpad's settings (DESIGN 10.10, 10.12): the anywhere shortcut for a new note and "Add to resting bar".
/// Decoding is lenient, so a key added later keeps its default.
struct ScratchpadPreferences: Codable, Equatable, Sendable {
    var newNoteEnabled = true
    var newNoteChord = KeyChord.scratchpadNewNoteDefault
    /// "Add to resting bar": the resting bar shows a New note button while it is shown at all.
    var inRestingBar = false

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = ScratchpadPreferences()
        newNoteEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .newNoteEnabled)) ?? defaults.newNoteEnabled
        newNoteChord = (try? c.decodeIfPresent(KeyChord.self, forKey: .newNoteChord)) ?? defaults.newNoteChord
        inRestingBar = (try? c.decodeIfPresent(Bool.self, forKey: .inRestingBar)) ?? defaults.inRestingBar
    }
}

/// What Yapnip remembers about a note beside its file: a kept polish and the last app the note went into. Only
/// dates and an app name, never note text.
struct ScratchpadMark: Codable, Equatable, Sendable {
    var polishedAt: Date?
    var sentTo: String?
    var sentAt: Date?

    var isEmpty: Bool { polishedAt == nil && sentTo == nil }
}

/// Reads and writes the preferences and marks as JSON in UserDefaults ("scratchpad.v1", "scratchpad.marks.v1").
struct ScratchpadDefaults {
    static let preferencesKey = "scratchpad.v1"
    static let marksKey = "scratchpad.marks.v1"

    let defaults: UserDefaults

    func preferences() -> ScratchpadPreferences {
        defaults.data(forKey: Self.preferencesKey)
            .flatMap { try? JSONDecoder().decode(ScratchpadPreferences.self, from: $0) } ?? ScratchpadPreferences()
    }

    func save(_ preferences: ScratchpadPreferences) {
        if let data = try? JSONEncoder().encode(preferences) { defaults.set(data, forKey: Self.preferencesKey) }
    }

    func marks() -> [UUID: ScratchpadMark] {
        guard let data = defaults.data(forKey: Self.marksKey),
              let stored = try? JSONDecoder().decode([String: ScratchpadMark].self, from: data) else { return [:] }
        var out: [UUID: ScratchpadMark] = [:]
        for (key, mark) in stored { if let id = UUID(uuidString: key), !mark.isEmpty { out[id] = mark } }
        return out
    }

    func save(_ marks: [UUID: ScratchpadMark]) {
        let stored = Dictionary(uniqueKeysWithValues: marks.filter { !$0.value.isEmpty }.map { ($0.key.uuidString, $0.value) })
        if let data = try? JSONEncoder().encode(stored) { defaults.set(data, forKey: Self.marksKey) }
    }
}
