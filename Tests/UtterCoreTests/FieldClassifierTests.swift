import Foundation
import Testing
@testable import UtterCore

@Suite struct FieldClassifierTests {
    private func editable(_ role: String?, settable: Bool = false, ancestor: Bool = false,
                          traits: TargetTraits = [], bundleID: String? = "com.apple.TextEdit") -> Bool? {
        FieldClassifier.isEditable(role: role, valueSettable: settable, hasEditableAncestor: ancestor,
                                   traits: traits, bundleID: bundleID)
    }

    @Test func textFieldsAreEditableEverywhere() {
        #expect(editable("AXTextArea") == true)
        #expect(editable("AXTextField", traits: .electron) == true)
        #expect(editable("AXGroup", settable: true) == true)
        #expect(editable("AXWebArea", ancestor: true, traits: .browser) == true)
    }

    @Test func clearlyNotTextInNativeApps() {
        #expect(editable("AXButton") == false)
        #expect(editable("AXStaticText") == false)
        #expect(editable("AXMenuItem") == false)
        #expect(editable("AXOutline") == false)
        #expect(editable("AXScrollArea", bundleID: "com.apple.finder") == false)
    }

    @Test func unknownWhenAXCannotTell() {
        // Electron and Chromium windows whose tree is not built yet report a container, not the field.
        for role in ["AXGroup", "AXScrollArea", "AXWebArea", "AXWindow", "AXUnknown", "AXButton"] {
            #expect(editable(role, traits: .electron) == nil, "\(role)")
        }
        #expect(editable("AXStaticText", traits: .browser) == nil)
        #expect(editable("AXGroup") == nil)
        #expect(editable("AXScrollArea") == nil)
        #expect(editable(nil) == nil)
    }

    @Test func antigravityIsAnElectronCodeEditor() {
        #expect(StyleResolver.traits(bundleID: "com.google.antigravity") == [.codeEditor, .electron])
    }
}
