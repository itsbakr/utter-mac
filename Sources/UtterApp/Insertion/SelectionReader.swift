import AppKit
import ApplicationServices

enum SelectionReader {
    /// `kAXSelectedTextAttribute` of the focused element; nil for password fields and empty selections.
    /// Blocking AX calls: run inside `AXContextProvider`, never on the main actor.
    static func axSelectedText(_ ax: AXReader, appPID: pid_t) -> String? {
        guard let element = ax.focusedElement(appPID: appPID), !ax.isSecureField(element),
              let text = ax.string(element, AXName.selectedText), !text.isEmpty
        else { return nil }
        return text
    }

    /// Cmd+C fallback for apps without an AX selection: snapshot the pasteboard, post a tagged Cmd+C with the
    /// layout-correct C, wait up to `timeout` for the app to write, read the text, restore the snapshot.
    @MainActor
    static func readWithCopy(timeout: TimeInterval = 0.25) async -> String? {
        await PasteboardGate.run { await readWithCopyNow(timeout: timeout) }
    }

    @MainActor
    private static func readWithCopyNow(timeout: TimeInterval) async -> String? {
        guard AXIsProcessTrusted(), !SecureInput.isEnabled else { return nil }
        // A paste moments ago may not have been read yet; a Cmd+C now would replace its text.
        await ClipboardRestore.settle(timeout: 1)
        // A still-held Shift would turn this into Cmd+Shift+C (Chrome opens the element picker), so give up.
        guard await SyntheticKeys.waitForModifiersToClear(timeout: 0.4) else { return nil }

        let pasteboard = NSPasteboard.general
        let original = ClipboardRestore.baseline(pasteboard)
        let startCount = pasteboard.changeCount
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        guard await SyntheticKeys.copy() != nil else { return nil }

        var text: String?
        while ProcessInfo.processInfo.systemUptime < deadline {
            // Electron apps bump changeCount first and write the data a moment later.
            if pasteboard.changeCount != startCount, let copied = pasteboard.string(forType: .string) {
                text = copied
                break
            }
            await sleepIgnoringCancellation(0.01)
        }
        // Nothing changed means nothing was selected, and the pasteboard was never touched.
        guard pasteboard.changeCount != startCount else { return nil }
        ClipboardRestore.restore(original, to: pasteboard)
        guard let text, !text.isEmpty else { return nil }
        return text
    }
}
