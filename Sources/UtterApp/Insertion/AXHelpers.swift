// The element, string and range getters follow the pattern of Megaphone Sources/AppContextService.swift
// (accessibilityElement, accessibilityRawString, accessibilityRange), MIT, Copyright (c) 2026 Kuber Mehta.
import ApplicationServices
import Foundation

/// AX attribute names as plain strings, so no C globals are touched from actors.
enum AXName {
    static let focusedUIElement = "AXFocusedUIElement"
    static let focusedWindow = "AXFocusedWindow"
    static let role = "AXRole"
    static let subrole = "AXSubrole"
    static let value = "AXValue"
    static let title = "AXTitle"
    static let parent = "AXParent"
    static let selectedText = "AXSelectedText"
    static let selectedTextRange = "AXSelectedTextRange"
    static let numberOfCharacters = "AXNumberOfCharacters"
    static let placeholderValue = "AXPlaceholderValue"
    static let stringForRange = "AXStringForRange"
    static let url = "AXURL"
    static let editableAncestor = "AXEditableAncestor"
    static let manualAccessibility = "AXManualAccessibility"

    static let secureTextField = "AXSecureTextField"
    static let webArea = "AXWebArea"
}

/// Typed AX reads with a 0.25 s messaging timeout. After the first timeout the target counts as unresponsive
/// and every later call returns nil at once, so a hung app costs one timeout, not one per attribute.
/// Not Sendable: create one per capture and use it inside a single actor or task.
final class AXReader {
    static let messagingTimeout: Float = 0.25

    private(set) var unresponsive = false
    let systemWide = AXUIElementCreateSystemWide()

    init() {
        // On the system-wide element this sets the default for every element without its own timeout.
        AXUIElementSetMessagingTimeout(systemWide, Self.messagingTimeout)
    }

    func raw(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        guard !unresponsive else { return nil }
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        if error == .cannotComplete { unresponsive = true }
        return error == .success ? value : nil
    }

    func element(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = raw(element, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    func string(_ element: AXUIElement, _ name: String) -> String? {
        raw(element, name) as? String
    }

    func int(_ element: AXUIElement, _ name: String) -> Int? {
        raw(element, name) as? Int
    }

    func range(_ element: AXUIElement, _ name: String) -> CFRange? {
        guard let value = raw(element, name), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        return AXValueGetValue(unsafeDowncast(value, to: AXValue.self), .cfRange, &range) ? range : nil
    }

    func url(_ element: AXUIElement, _ name: String) -> URL? {
        guard let value = raw(element, name) else { return nil }
        if let url = value as? URL { return url }
        return (value as? String).flatMap(URL.init(string:))
    }

    func isSettable(_ element: AXUIElement, _ name: String) -> Bool {
        guard !unresponsive else { return false }
        var settable: DarwinBoolean = false
        let error = AXUIElementIsAttributeSettable(element, name as CFString, &settable)
        if error == .cannotComplete { unresponsive = true }
        return error == .success && settable.boolValue
    }

    /// `AXStringForRange`; nil when the app does not support it or the range is out of bounds.
    func string(_ element: AXUIElement, in range: CFRange) -> String? {
        guard !unresponsive else { return nil }
        var range = range
        guard let parameter = AXValueCreate(.cfRange, &range) else { return nil }
        var value: CFTypeRef?
        let error = AXUIElementCopyParameterizedAttributeValue(element, AXName.stringForRange as CFString,
                                                               parameter, &value)
        if error == .cannotComplete { unresponsive = true }
        return error == .success ? value as? String : nil
    }

    @discardableResult
    func set(_ element: AXUIElement, _ name: String, _ value: CFTypeRef) -> Bool {
        guard !unresponsive else { return false }
        let error = AXUIElementSetAttributeValue(element, name as CFString, value)
        if error == .cannotComplete { unresponsive = true }
        return error == .success
    }

    /// The focused element, system-wide first. Electron apps sometimes answer only on their app element.
    func focusedElement(appPID pid: pid_t) -> AXUIElement? {
        if let focused = element(systemWide, AXName.focusedUIElement) { return focused }
        guard pid > 0, !unresponsive else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, Self.messagingTimeout)
        return element(app, AXName.focusedUIElement)
    }

    func isSecureField(_ element: AXUIElement) -> Bool {
        string(element, AXName.subrole) == AXName.secureTextField
            || string(element, AXName.role) == AXName.secureTextField
    }
}

/// The opt-in accessibility insertion method (`InsertionMethod.accessibility`).
enum AXInsertion {
    /// Replaces the focused element's selection (or inserts at the caret) through `kAXSelectedTextAttribute`
    /// and checks that the field changed. Runs off the main actor, since AX calls block.
    @concurrent
    static func insert(_ text: String, appPID pid: pid_t) async -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let ax = AXReader()
        guard let element = ax.focusedElement(appPID: pid), !ax.isSecureField(element) else { return false }
        let countBefore = ax.int(element, AXName.numberOfCharacters)
        let valueBefore = ax.string(element, AXName.value)
        guard ax.set(element, AXName.selectedText, text as CFString) else { return false }
        guard countBefore != nil || valueBefore != nil else { return true }

        // Electron and web fields can apply the edit a moment later.
        for attempt in 0..<4 {
            if attempt > 0 { await sleepIgnoringCancellation(0.02) }
            if let countBefore, let count = ax.int(element, AXName.numberOfCharacters), count != countBefore {
                return true
            }
            if let valueBefore, let value = ax.string(element, AXName.value), value != valueBefore {
                return true
            }
        }
        return false
    }
}
