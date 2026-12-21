import Testing
@testable import UtterCore

/// Which keys an anywhere shortcut may take (SPEC 10.6): never the front app's Command chords or the system's.
@Suite struct KeyChordTests {
    @Test func commandAloneOrWithShiftBelongsToTheAppInFront() {
        #expect(KeyChord(keyCode: 9, modifiers: [.command]).isAppCommand)            // Paste
        #expect(KeyChord(keyCode: 8, modifiers: [.command]).isAppCommand)            // Copy
        #expect(KeyChord(keyCode: 12, modifiers: [.command]).isAppCommand)           // Quit
        #expect(KeyChord(keyCode: 6, modifiers: [.command, .shift]).isAppCommand)    // Redo
        #expect(!KeyChord(keyCode: 45, modifiers: [.command, .option]).isAppCommand)
        #expect(!KeyChord(keyCode: 45, modifiers: [.control, .command]).isAppCommand)
        #expect(!KeyChord(keyCode: 45, modifiers: [.control, .option]).isAppCommand)
    }

    @Test func systemChordsAreReservedAndTheDefaultsAreNot() {
        #expect(KeyChord.systemReserved.contains(KeyChord(keyCode: 49, modifiers: [.control])))            // input source
        #expect(KeyChord.systemReserved.contains(KeyChord(keyCode: 12, modifiers: [.control, .command])))   // Lock Screen
        #expect(KeyChord.systemReserved.contains(KeyChord(keyCode: 53, modifiers: [.command, .option])))    // Force Quit
        #expect(KeyChord.systemReserved.contains(KeyChord(keyCode: 124, modifiers: [.control])))            // next Space
        let newNote = KeyChord(keyCode: 45, modifiers: [.control, .option])
        for chord in [KeyChord.pasteLastDefault, .copyLastDefault, .undoCleanupDefault, newNote] {
            #expect(!KeyChord.systemReserved.contains(chord) && !chord.isAppCommand)
        }
    }
}
