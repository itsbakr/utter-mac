// The caret text reads and the secure-field check follow Megaphone Sources/AppContextService.swift
// (textBeforeCaret, selectedText), MIT, Copyright (c) 2026 Kuber Mehta.
import AppKit
import Synchronization
import UtterCore

/// Frontmost app, AX focus, caret text, selection, browser domain and style at key-down. AX calls block, so
/// they run on this actor, never on the main actor. AX objects never leave it.
actor AXContextProvider: ContextProvider {
    static let charactersBefore = 200
    static let charactersAfter = 50
    /// Command Mode limit (section 6.3). Longer selections keep `selectionLength` but no `selectedText`.
    static let maxSelectionCharacters = 6_000
    /// Upper bound for the `AXValue` fallback, so a huge document is never copied just for spacing.
    private static let maxValueFallbackCharacters = 200_000
    private static let maxAncestorSteps = 60

    /// PIDs already asked to build their AX tree with `AXManualAccessibility`.
    private var manualAccessibilityPIDs: Set<pid_t> = []

    func capture(takeID: TakeID, mode: DictationMode, settings: Settings) async -> DictationContext {
        let front = NSWorkspace.shared.frontmostApplication
        let bundleID = front?.bundleIdentifier
        let pid = front?.processIdentifier ?? 0
        var target = TargetApp(bundleID: bundleID, name: front?.localizedName, pid: pid,
                               traits: RunningAppTraits.traits(front))
        func style() -> AppStyle {
            StyleResolver.resolve(bundleID: bundleID, domain: target.domain, windowTitle: target.windowTitle,
                                  overrides: settings.styleOverrides)
        }

        if let bundleID, settings.denylistBundleIDs.contains(bundleID) {
            return DictationContext(takeID: takeID, mode: mode, target: target, style: style(),
                                    blockedReason: .appDenylisted)
        }
        let secureHolder = SecureInput.isEnabled ? SecureInput.holderName() : nil
        guard pid > 0, AXIsProcessTrusted() else {
            return DictationContext(takeID: takeID, mode: mode, target: target, style: style(),
                                    secureInputHolder: secureHolder)
        }

        let ax = AXReader()
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, AXReader.messagingTimeout)

        let focused = ax.focusedElement(appPID: pid)
        var caret: CaretContext?
        if let focused {
            if ax.isSecureField(focused) {
                let secure = CaretContext(role: ax.string(focused, AXName.role),
                                          subrole: ax.string(focused, AXName.subrole),
                                          isEditable: true, isSecureField: true)
                return DictationContext(takeID: takeID, mode: mode, target: target, style: style(), caret: secure,
                                        secureInputHolder: secureHolder, blockedReason: .passwordField)
            }
            caret = readCaret(focused, ax, mode: mode, target: target)
        }

        target.windowTitle = ax.element(app, AXName.focusedWindow).flatMap { ax.string($0, AXName.title) }
        if target.traits.contains(.browser), let focused {
            target.domain = webDomain(above: focused, ax)
        }
        return DictationContext(takeID: takeID, mode: mode, target: target, style: style(), caret: caret,
                                secureInputHolder: secureHolder)
    }

    func readSelectionWithCopy() async -> String? {
        await SelectionReader.readWithCopy()
    }

    /// Asks an Electron app to build its AX tree, once per process, so later takes get its caret context.
    /// Electron treats this like a screen reader attaching (full Chromium trees, a real CPU and memory cost),
    /// so the coordinator asks only after the minimum hold and only when focus could not be read. Code editors
    /// are never asked: VS Code and its forks switch to screen-reader-optimized mode, and pasting into them
    /// never depends on AX.
    func enableManualAccessibility(for target: TargetApp) {
        guard target.pid > 0, target.traits.contains(.electron), !target.traits.contains(.codeEditor),
              AXIsProcessTrusted(), manualAccessibilityPIDs.insert(target.pid).inserted else { return }
        let app = AXUIElementCreateApplication(target.pid)
        AXUIElementSetMessagingTimeout(app, AXReader.messagingTimeout)
        AXReader().set(app, AXName.manualAccessibility, kCFBooleanTrue)
    }

    /// Menu "Add selection to dictionary".
    func selectedText() async -> String? {
        let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
        guard AXIsProcessTrusted() else { return nil }
        let ax = AXReader()
        if let focused = ax.focusedElement(appPID: pid), ax.isSecureField(focused) { return nil }
        var text = SelectionReader.axSelectedText(ax, appPID: pid)
        if text == nil { text = await readSelectionWithCopy() }
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }

    // MARK: - Focused element

    private func readCaret(_ element: AXUIElement, _ ax: AXReader, mode: DictationMode,
                           target: TargetApp) -> CaretContext {
        let role = ax.string(element, AXName.role)
        let subrole = ax.string(element, AXName.subrole)
        let isTextRole = role.map(FieldClassifier.textRoles.contains) == true
        let editable = FieldClassifier.isEditable(
            role: role,
            valueSettable: !isTextRole && ax.isSettable(element, AXName.value),
            hasEditableAncestor: !isTextRole && ax.raw(element, AXName.editableAncestor) != nil,
            traits: target.traits, bundleID: target.bundleID)
        var caret = CaretContext(role: role, subrole: subrole, isEditable: editable)

        let range = ax.range(element, AXName.selectedTextRange)
        if let range { caret.selectionLength = max(0, range.length) }
        // Terminal AX text is the scrollback, not the prompt line, so it would mislead spacing and case.
        if !target.traits.contains(.terminal), let range {
            (caret.textBefore, caret.textAfter) = caretText(element, range: range, ax)
        }

        // Shift can turn a take into Command Mode after key-down, so a small selection is read either way.
        let smallSelection = (1...Self.maxSelectionCharacters).contains(caret.selectionLength)
        if mode == .command || smallSelection, let selected = ax.string(element, AXName.selectedText),
           !selected.isEmpty {
            caret.selectionLength = max(caret.selectionLength, selected.count)
            caret.selectedText = selected.count <= Self.maxSelectionCharacters ? selected : nil
        }
        return caret
    }

    /// Up to 200 characters before and 50 after the selection, through `AXStringForRange`, else sliced from
    /// `AXValue`. A field showing only its placeholder counts as empty.
    private func caretText(_ element: AXUIElement, range: CFRange, _ ax: AXReader) -> (String?, String?) {
        let count = ax.int(element, AXName.numberOfCharacters)
        if count == 0 { return ("", "") }
        if let placeholder = ax.string(element, AXName.placeholderValue), !placeholder.isEmpty,
           count == nil || count == placeholder.utf16.count,
           ax.string(element, AXName.value) == placeholder {
            return ("", "")
        }

        let caret = max(0, range.location)
        let end = caret + max(0, range.length)
        let beforeStart = max(0, caret - Self.charactersBefore)
        let afterLength = count.map { min(Self.charactersAfter, max(0, $0 - end)) } ?? Self.charactersAfter

        var before = caret == 0 ? "" : ax.string(element, in: CFRange(location: beforeStart, length: caret - beforeStart))
        var after = afterLength == 0 ? "" : ax.string(element, in: CFRange(location: end, length: afterLength))
        if before == nil || after == nil, count.map({ $0 <= Self.maxValueFallbackCharacters }) ?? true,
           let value = ax.string(element, AXName.value) {
            let text = value as NSString
            let clampedCaret = min(caret, text.length)
            let clampedEnd = min(max(end, clampedCaret), text.length)
            let start = max(0, clampedCaret - Self.charactersBefore)
            before = before ?? text.substring(with: NSRange(location: start, length: clampedCaret - start))
            after = after ?? text.substring(with: NSRange(location: clampedEnd,
                                                          length: min(Self.charactersAfter, text.length - clampedEnd)))
        }
        return (before, after)
    }

    /// Walks up from the focused element to its `AXWebArea` and returns the page's host without "www.".
    private func webDomain(above element: AXUIElement, _ ax: AXReader) -> String? {
        var node: AXUIElement? = element
        for _ in 0..<Self.maxAncestorSteps {
            guard let current = node else { return nil }
            let role = ax.string(current, AXName.role)
            if role == AXName.webArea {
                guard let host = ax.url(current, AXName.url)?.host()?.lowercased() else { return nil }
                return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            }
            if role == "AXWindow" || role == "AXApplication" { return nil }
            node = ax.element(current, AXName.parent)
        }
        return nil
    }
}

/// A running app's traits: the `AppCatalog` ones, plus Electron when its bundle ships the Electron framework
/// (Electron apps missing from the catalog). The bundle check is cached per path.
enum RunningAppTraits {
    private static let electronBundles = Mutex<[String: Bool]>([:])

    static func traits(_ app: NSRunningApplication?) -> TargetTraits {
        var traits = StyleResolver.traits(bundleID: app?.bundleIdentifier)
        if !traits.contains(.electron), let bundle = app?.bundleURL, isElectron(bundle) { traits.insert(.electron) }
        return traits
    }

    private static func isElectron(_ bundle: URL) -> Bool {
        let path = bundle.path
        if let known = electronBundles.withLock({ $0[path] }) { return known }
        let framework = bundle.appending(path: "Contents/Frameworks/Electron Framework.framework")
        let found = FileManager.default.fileExists(atPath: framework.path)
        electronBundles.withLock { $0[path] = found }
        return found
    }
}
