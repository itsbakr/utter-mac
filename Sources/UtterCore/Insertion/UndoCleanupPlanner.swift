import Foundation

/// The focused field as AX reports it when Undo cleanup runs. Ranges count UTF-16 units, as AX does.
public struct UndoFieldSnapshot: Sendable, Equatable {
    /// The selection, or the caret when its length is 0.
    public var selection: NSRange
    /// The selected text; nil or empty when nothing is selected.
    public var selectedText: String?
    /// The text right before the selection, at least as long (in UTF-16 units) as the inserted text when the
    /// field has that much; nil when AX could not read it.
    public var textBefore: String?

    public init(selection: NSRange, selectedText: String? = nil, textBefore: String? = nil) {
        self.selection = selection
        self.selectedText = selectedText
        self.textBefore = textBefore
    }
}

/// Everything the undo decision needs, as plain values (SPEC 7.7). The app gathers them; the planner decides.
public struct UndoCleanupInput: Sendable, Equatable {
    public enum Method: Sendable, Equatable { case paste, accessibility }

    /// What the last insertion put in the field, after smart spacing.
    public var insertedText: String
    /// The light text fitted with the same caret context, so the spacing stays identical. Nil when the
    /// take has none (skipped, fallback, Command Mode).
    public var lightText: String?
    /// The last insertion was this take (no newer take or stored insertion came after it).
    public var isLatestInsertion: Bool
    public var alreadyUndone: Bool
    public var method: Method
    /// The frontmost app and window are the ones the text went to.
    public var sameTarget: Bool
    /// The focused field now; nil when AX cannot read it.
    public var field: UndoFieldSnapshot?
    /// A key or click happened since the insertion.
    public var activityChanged: Bool
    /// The target read the pasted text from the pasteboard.
    public var targetReadPaste: Bool
    public var pressedReturn: Bool
    public var traits: TargetTraits
    public var secureInput: Bool
    /// Seconds since the insertion.
    public var age: TimeInterval

    public init(insertedText: String, lightText: String?, isLatestInsertion: Bool = true, alreadyUndone: Bool = false,
                method: Method = .paste, sameTarget: Bool = true, field: UndoFieldSnapshot? = nil,
                activityChanged: Bool = false, targetReadPaste: Bool = true, pressedReturn: Bool = false,
                traits: TargetTraits = [], secureInput: Bool = false, age: TimeInterval = 5) {
        self.insertedText = insertedText
        self.lightText = lightText
        self.isLatestInsertion = isLatestInsertion
        self.alreadyUndone = alreadyUndone
        self.method = method
        self.sameTarget = sameTarget
        self.field = field
        self.activityChanged = activityChanged
        self.targetReadPaste = targetReadPaste
        self.pressedReturn = pressedReturn
        self.traits = traits
        self.secureInput = secureInput
        self.age = age
    }
}

/// What Undo cleanup does. The first safe tier wins: an AX-verified replace, then one Cmd+Z and a paste,
/// then a plain copy (SPEC 7.7).
public enum UndoCleanupPlan: Sendable, Equatable {
    public enum Unavailable: Sendable, Equatable {
        /// No cleaned insertion: nothing was inserted, the LLM output was not used, or a newer one came after.
        case nothingToUndo
        case alreadyUndone
        /// More than 10 minutes ago.
        case tooOld
        /// The light text equals what was inserted.
        case identical
    }

    public enum CopyReason: Sendable, Equatable {
        /// Return was pressed after the paste: the text is already sent.
        case sent
        /// Yapnip cannot verify what the field holds now.
        case unverified
    }

    case unavailable(Unavailable)
    /// Select `range` (UTF-16), verify the selection equals the inserted text, then paste the light text over it.
    case axReplace(range: NSRange)
    /// Post one Cmd+Z, verify the inserted text is gone when AX can tell, then paste the light text.
    case commandZ
    case copyOnly(CopyReason)
}

public enum UndoCleanupPlanner {
    /// Undo is offered this long after the insertion.
    public static let window: TimeInterval = 600
    /// Cmd+Z is only trusted this soon after the insertion.
    public static let commandZWindow: TimeInterval = 120

    public static func plan(_ input: UndoCleanupInput) -> UndoCleanupPlan {
        if input.alreadyUndone { return .unavailable(.alreadyUndone) }
        guard input.isLatestInsertion, let light = input.lightText, !input.insertedText.isEmpty
        else { return .unavailable(.nothingToUndo) }
        if input.age > window { return .unavailable(.tooOld) }
        if isIdentical(light, input.insertedText) { return .unavailable(.identical) }
        if input.pressedReturn { return .copyOnly(.sent) }
        if input.secureInput || !input.sameTarget { return .copyOnly(.unverified) }

        if let field = input.field {
            // AX can read the field: replace only what is exactly Yapnip's text, and never fall back to Cmd+Z.
            guard let range = replaceRange(inserted: input.insertedText, field: field) else { return .copyOnly(.unverified) }
            return .axReplace(range: range)
        }
        guard input.method == .paste, input.targetReadPaste, !input.activityChanged,
              !input.traits.contains(.terminal), input.age <= commandZWindow
        else { return .copyOnly(.unverified) }
        return .commandZ
    }

    /// The UTF-16 range of the inserted text: the selection when it is exactly that text, else the text that
    /// ends at the caret. Nil when the field does not hold it there.
    public static func replaceRange(inserted: String, field: UndoFieldSnapshot) -> NSRange? {
        let length = inserted.utf16.count
        let selection = field.selection
        guard length > 0, selection.location != NSNotFound, selection.location >= 0, selection.length >= 0 else { return nil }
        if selection.length > 0 {
            guard selection.length == length, field.selectedText == inserted else { return nil }
            return selection
        }
        guard selection.location >= length, let before = field.textBefore,
              let tail = utf16Suffix(before, length), tail == inserted else { return nil }
        return NSRange(location: selection.location - length, length: length)
    }

    /// The history row once its cleanup is undone: the light text becomes the final text (SPEC 7.7).
    public static func undone(_ record: HistoryRecord, lightText: String) -> HistoryRecord {
        var record = record
        record.finalText = lightText
        record.cleanupUndone = true
        return record
    }

    /// Whitespace runs collapse, so a spacing-only difference is not a cleanup to undo.
    public static func isIdentical(_ light: String, _ inserted: String) -> Bool {
        normalized(light) == normalized(inserted)
    }

    static func normalized(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The last `count` UTF-16 units of `text`, nil when that cuts a character in two or `text` is shorter.
    private static func utf16Suffix(_ text: String, _ count: Int) -> String? {
        let units = text.utf16
        guard units.count >= count else { return nil }
        let start = units.index(units.endIndex, offsetBy: -count)
        guard let index = start.samePosition(in: text) else { return nil }
        return String(text[index...])
    }
}
