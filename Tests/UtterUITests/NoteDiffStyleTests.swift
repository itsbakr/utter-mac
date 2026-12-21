import SwiftUI
import Testing
@testable import UtterUI

/// The note diff draws a strike or an underline on the changed words only; the spaces around them stay plain, as in
/// History, so two words never look joined.
@Suite struct NoteDiffStyleTests {
    private func styled(_ runs: [NoteDiffRun]) -> [(text: String, struck: Bool, underlined: Bool)] {
        let text = HubPalette.light.noteDiff(runs, size: 14)
        return text.runs.map { run in
            (String(text[run.range].characters), run.strikethroughStyle != nil, run.underlineStyle != nil)
        }
    }

    @Test func spacesAroundChangesStayPlain() {
        let runs = styled([NoteDiffRun(kind: .same, text: "I agree"), NoteDiffRun(kind: .removed, text: " that "),
                           NoteDiffRun(kind: .same, text: "the sidebar is busy,"), NoteDiffRun(kind: .removed, text: " because"),
                           NoteDiffRun(kind: .added, text: " where they are"), NoteDiffRun(kind: .same, text: " hard to read.")])
        #expect(runs.map(\.text).joined() == "I agree that the sidebar is busy, because where they are hard to read.")
        #expect(runs.filter(\.struck).map(\.text) == ["that", "because"])
        #expect(runs.filter(\.underlined).map(\.text) == ["where they are"])
        #expect(runs.filter { $0.struck || $0.underlined }.allSatisfy { !$0.text.hasPrefix(" ") && !$0.text.hasSuffix(" ") })
    }

    @Test func aRunOfOnlySpacesDrawsNothing() {
        #expect(styled([NoteDiffRun(kind: .removed, text: " ")]).allSatisfy { !$0.struck })
    }
}
