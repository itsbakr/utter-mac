import Testing
@testable import UtterCore

// Whole-take voice commands (SPEC 14.1): the name is optional, the phrase is exact, and anything else is dictation.

@Suite struct VoiceCommandTests {
    @Test(arguments: [
        "Yapnip, start notes.", "YAP NIP start taking notes", "Yap-nip: start notes!",
        "Utter, start notes.", "utter start notes", "Start notes", "  start   notes  ", "Otter: start taking notes!",
        "UDDER START NOTES", "Utter,start notes.", "Utter\u{2026} start taking notes?", "start\nnotes",
    ])
    func startPhrasings(_ transcript: String) {
        #expect(VoiceCommand.match(transcript) == .startNotes)
    }

    @Test(arguments: [
        "Yapnip, stop notes.", "Yap Nip, stop taking notes.",
        "Utter, stop notes.", "stop taking notes", "Otter stop notes?", "STOP NOTES!", "udder, stop taking notes",
    ])
    func stopPhrasings(_ transcript: String) {
        #expect(VoiceCommand.match(transcript) == .stopNotes)
    }

    @Test(arguments: [
        "Yapnip, take notes.", "Yap nip Yapnip start notes", "Yapnip, stop notes please", "Yap start notes",
        "take notes", "Utter, take notes.", "start the notes", "please start notes now", "start notes please",
        "Utter utter start notes", "Ana, start notes", "stop", "notes", "utter", "", "Start notes on the garden plan",
        "start taking the notes", "don't stop notes",
    ])
    func nearMissesAreDictation(_ transcript: String) {
        #expect(VoiceCommand.match(transcript) == nil)
    }
}
