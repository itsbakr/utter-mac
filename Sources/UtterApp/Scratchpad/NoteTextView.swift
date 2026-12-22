import AppKit
import SwiftUI
import UtterCore
import UtterUI

/// The note body: a plain AppKit text view, so dictation pastes into it like any app and the Edit menu, Find,
/// spelling and Undo work. Note body type (14 regular, line spacing 5, paragraphs 10 apart), the insertion point in
/// the accent, no dash or quote substitution (Yapnip never writes em or en dashes). A text change from outside,
/// such as a kept polish, lands as one undoable edit. It takes focus when its window opens.
struct NoteTextView: NSViewRepresentable {
    @Environment(\.hubPalette) private var p
    @Binding var text: String
    var editable: Bool
    /// Called when a take's paste lands in the empty note.
    var filledByDictation: () -> Void = {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        guard let textView = scroll.documentView as? NSTextView else { return scroll }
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
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.setAccessibilityLabel("Note")
        textView.string = text
        style(textView, context.coordinator)
        textView.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        DispatchQueue.main.async { [weak textView] in
            guard let textView, let window = textView.window else { return }
            window.makeFirstResponder(textView)
            textView.scrollRangeToVisible(textView.selectedRange())
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scroll.documentView as? NSTextView else { return }
        textView.isEditable = editable
        style(textView, context.coordinator)
        guard textView.string != text, !textView.hasMarkedText() else { return }
        let range = NSRange(location: 0, length: (textView.string as NSString).length)
        if textView.shouldChangeText(in: range, replacementString: text) {
            textView.textStorage?.replaceCharacters(in: range, with: NSAttributedString(string: text,
                                                                                       attributes: textView.typingAttributes))
            textView.didChangeText()
            textView.undoManager?.setActionName("Polish")
        } else {
            textView.string = text
        }
    }

    /// Applies the palette's text and caret colours; only when the appearance changed, never while typing.
    private func style(_ textView: NSTextView, _ coordinator: Coordinator) {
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
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: NoteTextView
        /// The appearance the text was last styled for.
        var styledFor: String?

        init(_ parent: NoteTextView) {
            self.parent = parent
        }

        /// Dictation pastes with Yapnip's own Cmd+V, which carries `AppIdentity.syntheticEventTag`; one that lands in
        /// the empty note makes it a dictated note.
        func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString text: String?) -> Bool {
            if let text, !text.isEmpty, textView.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               NSApp.currentEvent?.cgEvent?.getIntegerValueField(.eventSourceUserData) == AppIdentity.syntheticEventTag {
                parent.filledByDictation()
            }
            return true
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            if parent.text != textView.string { parent.text = textView.string }
        }
    }
}
