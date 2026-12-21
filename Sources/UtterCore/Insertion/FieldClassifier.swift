import Foundation

/// Whether the focused element takes typed text, from what AX reported about it.
public enum FieldClassifier {
    public static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]
    /// Roles that never take text, in apps whose AX tree can be trusted.
    static let nonTextRoles: Set<String> = [
        "AXButton", "AXImage", "AXStaticText", "AXList", "AXTable", "AXOutline", "AXCheckBox", "AXRadioButton",
        "AXPopUpButton", "AXSlider",
    ]
    static let finderBundleID = "com.apple.finder"

    /// true for a text field; false only when the element is clearly not one in an app with a trustworthy AX
    /// tree; nil when AX cannot tell. Electron and browser content reports a group, scroll area or web area
    /// until its tree is built, so anything short of a text field there is nil. A wrong "not editable" loses the
    /// insertion, while a wrong "editable" costs at most a Cmd+V that does nothing.
    public static func isEditable(role: String?, valueSettable: Bool, hasEditableAncestor: Bool,
                                  traits: TargetTraits, bundleID: String?) -> Bool? {
        if let role, textRoles.contains(role) { return true }
        if valueSettable || hasEditableAncestor { return true }
        if traits.contains(.electron) || traits.contains(.browser) { return nil }
        if bundleID == finderBundleID { return false }
        guard let role else { return nil }
        if nonTextRoles.contains(role) || role.hasPrefix("AXMenu") { return false }
        return nil
    }
}
