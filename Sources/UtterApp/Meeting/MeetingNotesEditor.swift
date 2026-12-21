import AppKit
import SwiftUI
import UtterCore
import UtterUI

/// The window model's handle on My thoughts' text view: what it holds now, the changes it reports, and Ask's
/// Insert, which lands at the cursor as one edit Undo takes back.
@MainActor
final class MeetingNotesText {
    weak var textView: NSTextView?
    var onChange: ((String) -> Void)?

    var string: String { textView?.string ?? "" }

    /// Inserts `text` as its own paragraph at the cursor (the end when the editor never had one). False when no
    /// editor is mounted or the edit was refused.
    func insert(_ text: String) -> Bool {
        guard let textView, let storage = textView.textStorage else { return false }
        let current = textView.string as NSString
        let location = min(textView.selectedRange().location, current.length)
        var insertion = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !insertion.isEmpty else { return false }
        if location > 0, current.character(at: location - 1) != 0x0A { insertion = "\n" + insertion }
        if location < current.length, current.character(at: location) != 0x0A { insertion += "\n" }
        let range = NSRange(location: location, length: 0)
        // The editor is read-only while another tab shows; Insert still lands in it.
        let wasEditable = textView.isEditable
        textView.isEditable = true
        defer { textView.isEditable = wasEditable }
        guard textView.shouldChangeText(in: range, replacementString: insertion) else { return false }
        storage.replaceCharacters(in: range, with: NSAttributedString(string: insertion,
                                                                     attributes: textView.typingAttributes))
        textView.didChangeText()
        textView.undoManager?.setActionName("Insert Answer")
        let end = location + (insertion as NSString).length
        textView.setSelectedRange(NSRange(location: end, length: 0))
        textView.scrollRangeToVisible(NSRange(location: end, length: 0))
        return true
    }
}

/// My thoughts (SPEC 14.11): a plain AppKit text view like the Scratchpad's note body, so dictation pastes into it
/// like any app and the Edit menu, Find, spelling and Undo work. Note body type, the insertion point in the
/// accent, no dash or quote substitution, and the placeholder while empty. The window keeps it mounted under the
/// other tabs; disabled there, it gives up the keyboard. The text is the view's own after it opens: changes go
/// out through `MeetingNotesText.onChange`, and nothing from outside replaces it.
struct MeetingNotesEditor: NSViewRepresentable {
    @Environment(\.hubPalette) private var p
    @Environment(\.isEnabled) private var isEnabled
    let initialText: String
    let handle: MeetingNotesText
    /// Takes the keyboard when the window opens on My thoughts.
    var focusOnOpen: Bool

    func makeCoordinator() -> Coordinator { Coordinator(handle) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let size = scroll.contentSize
        let textView = MeetingNotesTextView(frame: NSRect(origin: .zero, size: size))
        textView.minSize = NSSize(width: 0, height: size.height)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.containerSize = NSSize(width: size.width, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.drawsBackground = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.smartInsertDeleteEnabled = true
        textView.textContainerInset = NSSize(width: 0, height: 2)
        textView.textContainer?.lineFragmentPadding = 0
        textView.setAccessibilityLabel("My thoughts")
        textView.string = initialText
        scroll.documentView = textView
        style(textView, context.coordinator)
        textView.setSelectedRange(NSRange(location: (initialText as NSString).length, length: 0))
        handle.textView = textView
        if focusOnOpen {
            DispatchQueue.main.async { [weak textView] in
                guard let textView, let window = textView.window, textView.isEditable else { return }
                window.makeFirstResponder(textView)
                textView.scrollRangeToVisible(textView.selectedRange())
            }
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let textView = scroll.documentView as? MeetingNotesTextView else { return }
        handle.textView = textView
        textView.isEditable = isEnabled
        if !isEnabled, let window = textView.window, window.firstResponder === textView {
            window.makeFirstResponder(nil)
        }
        style(textView, context.coordinator)
    }

    /// The palette's text, caret and placeholder colours; only when the appearance changed, never while typing.
    private func style(_ textView: MeetingNotesTextView, _ coordinator: Coordinator) {
        let key = "\(p.isDark) \(p.highContrast)"
        guard coordinator.styledFor != key else { return }
        coordinator.styledFor = key
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 5
        paragraph.paragraphSpacing = 10
        let font = NSFont.systemFont(ofSize: 14)
        let color = NSColor(p.text)
        textView.font = font
        textView.textColor = color
        textView.insertionPointColor = NSColor(p.accent)
        textView.defaultParagraphStyle = paragraph
        textView.typingAttributes = [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
        if let storage = textView.textStorage, storage.length > 0 {
            storage.addAttributes([.paragraphStyle: paragraph, .foregroundColor: color],
                                  range: NSRange(location: 0, length: storage.length))
        }
        textView.selectedTextAttributes = [.backgroundColor: NSColor(p.accentWash).withAlphaComponent(0.35)]
        textView.placeholder = NSAttributedString(string: MeetingWindowText.thoughtsPlaceholder,
                                                  attributes: [.font: font, .foregroundColor: NSColor(p.text3),
                                                               .paragraphStyle: paragraph])
        textView.needsDisplay = true
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        let handle: MeetingNotesText
        /// The appearance the text was last styled for.
        var styledFor: String?

        init(_ handle: MeetingNotesText) {
            self.handle = handle
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            textView.needsDisplay = true
            handle.onChange?(textView.string)
        }
    }
}

/// Draws the placeholder while the text is empty.
final class MeetingNotesTextView: NSTextView {
    var placeholder: NSAttributedString?

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, let placeholder else { return }
        let origin = textContainerOrigin
        let padding = textContainer?.lineFragmentPadding ?? 0
        let width = bounds.width - origin.x * 2 - padding * 2
        placeholder.draw(with: NSRect(x: origin.x + padding, y: origin.y, width: max(0, width), height: bounds.height),
                         options: [.usesLineFragmentOrigin])
    }
}
