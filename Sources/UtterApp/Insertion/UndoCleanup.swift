import AppKit
import ApplicationServices
import UtterCore

/// The last cleaned insertion that Undo cleanup can replace with the light text (SPEC 7.7). Memory only.
struct CleanedInsertion {
    let takeID: TakeID
    /// The rules-pass text of the take, before smart spacing.
    let lightText: String
    /// `InsertionRecord.serial` of the take's insertion.
    let serial: Int
    var undone = false
}

/// Carries out Undo cleanup (SPEC 7.7). `UndoCleanupPlanner` decides; this gathers its inputs and runs the
/// plan: an AX-verified replace, one Cmd+Z and a paste, or a plain copy.
@MainActor
enum UndoCleanup {
    enum Outcome: Equatable {
        case replaced
        case copied(UndoCleanupPlan.CopyReason)
        case unavailable(UndoCleanupPlan.Unavailable)
    }

    /// `activityAllowance` covers the key-down or click that asked for the undo, since the tap counted it too.
    static func run(_ cleaned: CleanedInsertion, inserter: PasteInserter, activityCount: Int,
                    activityAllowance: Int) async -> Outcome {
        guard let record = inserter.lastInsertion, record.serial == cleaned.serial else {
            return .unavailable(cleaned.undone ? .alreadyUndone : .nothingToUndo)
        }
        let light = inserter.fitted(cleaned.lightText, like: record)
        var sameTarget = false
        var field: UndoFieldSnapshot?
        if !cleaned.undone, frontmostPID() == record.pid {
            let now = await UndoCleanupAX.read(pid: record.pid, insertedLength: record.text.utf16.count)
            sameTarget = now.windowTitle == record.windowTitle
            field = now.field
        }
        // A newer insertion may have landed while AX was read.
        guard inserter.lastInsertion?.serial == cleaned.serial else { return .unavailable(.nothingToUndo) }
        let input = UndoCleanupInput(insertedText: record.text, lightText: light, alreadyUndone: cleaned.undone,
                                     method: record.method == .accessibility ? .accessibility : .paste,
                                     sameTarget: sameTarget, field: field,
                                     activityChanged: activityCount - record.activity > activityAllowance,
                                     targetReadPaste: record.targetRead, pressedReturn: record.pressedEnter,
                                     traits: record.traits, secureInput: SecureInput.isEnabled,
                                     age: ProcessInfo.processInfo.systemUptime - record.uptime)

        let replaced: InsertionOutcome?
        switch UndoCleanupPlanner.plan(input) {
        case .unavailable(let why):
            return .unavailable(why)
        case .copyOnly(let why):
            await inserter.copy(cleaned.lightText)
            return .copied(why)
        case .axReplace(let range):
            replaced = await inserter.replace(replacement(light, for: record)) {
                // A newer take may have pasted while this waited for the gate.
                guard inserter.lastInsertion?.serial == record.serial else { return false }
                await SyntheticKeys.waitForModifiersToClear()
                guard frontmostPID() == record.pid else { return false }
                return await UndoCleanupAX.select(range, expecting: record.text, pid: record.pid)
            }
        case .commandZ:
            let settle = record.traits.contains(.electron) ? 0.3 : 0.15
            replaced = await inserter.replace(replacement(light, for: record)) {
                // Cmd+Z undoes the last paste, so that must still be this take's.
                guard inserter.lastInsertion?.serial == record.serial else { return false }
                await SyntheticKeys.waitForModifiersToClear()
                guard frontmostPID() == record.pid, await SyntheticKeys.undo() != nil else { return false }
                await sleepIgnoringCancellation(settle)
                // When AX can read the field now, the inserted text must be gone.
                let now = await UndoCleanupAX.read(pid: record.pid, insertedLength: record.text.utf16.count)
                if let field = now.field, UndoCleanupPlanner.replaceRange(inserted: record.text, field: field) != nil {
                    return false
                }
                return true
            }
        }
        if replaced == .pasted || replaced == .insertedAX { return .replaced }
        // A newer take landed first, so this one is no longer the last insertion.
        if replaced == nil, inserter.lastInsertion?.serial != record.serial { return .unavailable(.nothingToUndo) }
        // Not verified, or the paste fell back to a copy: the light text ends up on the clipboard either way.
        if replaced == nil { await inserter.copy(cleaned.lightText) }
        return .copied(.unverified)
    }

    /// Pasted over the selection as is (already fitted), into the window the cleaned text went to.
    private static func replacement(_ text: String, for record: InsertionRecord) -> InsertionRequest {
        let target = TargetApp(bundleID: record.bundleID, name: nil, pid: record.pid, windowTitle: record.windowTitle,
                               traits: record.traits)
        let context = DictationContext(takeID: record.takeID ?? UUID(), mode: .dictation, target: target, style: .general)
        return InsertionRequest(text: text, context: context, replaceSelection: true, takeID: record.takeID)
    }

    private static func frontmostPID() -> pid_t {
        NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
    }
}

/// AX reads and the selection write for Undo cleanup, off the main actor since AX calls block.
enum UndoCleanupAX {
    /// The focused window's title and the focused field: its selection, the selected text and the text right
    /// before it. The field is nil when AX cannot read that text, which is what lets Cmd+Z be considered.
    @concurrent
    static func read(pid: pid_t, insertedLength: Int) async -> (windowTitle: String?, field: UndoFieldSnapshot?) {
        guard AXIsProcessTrusted(), pid > 0 else { return (nil, nil) }
        let ax = AXReader()
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, AXReader.messagingTimeout)
        let title = ax.element(app, AXName.focusedWindow).flatMap { ax.string($0, AXName.title) }
        guard let element = ax.focusedElement(appPID: pid), !ax.isSecureField(element),
              let range = ax.range(element, AXName.selectedTextRange), range.location >= 0, range.length >= 0
        else { return (title, nil) }
        let selection = NSRange(location: range.location, length: range.length)
        if range.length > 0 {
            guard let selected = ax.string(element, AXName.selectedText) else { return (title, nil) }
            return (title, UndoFieldSnapshot(selection: selection, selectedText: selected))
        }
        let start = max(0, range.location - insertedLength)
        guard range.location > start else { return (title, UndoFieldSnapshot(selection: selection, textBefore: "")) }
        var before = ax.string(element, in: CFRange(location: start, length: range.location - start))
        if before == nil, let value = ax.string(element, AXName.value) {
            before = utf16Slice(value, from: start, to: range.location)
        }
        guard let before else { return (title, nil) }
        return (title, UndoFieldSnapshot(selection: selection, textBefore: before))
    }

    /// Selects `range` and reads the selection back; true only when it is exactly `text`. Electron and web
    /// fields apply a selection a moment later, so the read is tried a few times.
    @concurrent
    static func select(_ range: NSRange, expecting text: String, pid: pid_t) async -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let ax = AXReader()
        guard let element = ax.focusedElement(appPID: pid) else { return false }
        var cfRange = CFRange(location: range.location, length: range.length)
        guard let value = AXValueCreate(.cfRange, &cfRange), ax.set(element, AXName.selectedTextRange, value) else {
            return false
        }
        for attempt in 0..<4 {
            if attempt > 0 { await sleepIgnoringCancellation(0.02) }
            if ax.string(element, AXName.selectedText) == text { return true }
        }
        return false
    }

    /// UTF-16 units `from..<to` of `text`, nil when out of range or when a bound splits a character.
    private static func utf16Slice(_ text: String, from: Int, to: Int) -> String? {
        let units = text.utf16
        guard from >= 0, to <= units.count, from <= to else { return nil }
        let lower = units.index(units.startIndex, offsetBy: from)
        let upper = units.index(units.startIndex, offsetBy: to)
        guard let start = lower.samePosition(in: text), let end = upper.samePosition(in: text) else { return nil }
        return String(text[start..<end])
    }
}
