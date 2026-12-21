import Foundation

/// The Scratchpad's part of the resting bar (DESIGN 8.20): whether the bar shows the New note button, and what the
/// button does. The pill reads `showsNewNote` inside its observation, so turning "Add to resting bar" on or off,
/// or hiding the bar in Settings, redraws it.
@MainActor
enum ScratchpadRestingBar {
    static var showsNewNote: Bool { ScratchpadController.shared?.showsOnRestingBar ?? false }

    static func newNote() {
        ScratchpadController.shared?.newNote()
    }
}
