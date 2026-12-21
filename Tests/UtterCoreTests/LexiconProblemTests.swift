import Foundation
import Testing
@testable import UtterCore

/// The line the Dictionary and Snippets problem banners show when a hand-edited file cannot be read: it names the
/// place in the file the way the file is written, "entries[1].term".
@Suite struct LexiconProblemTests {
    private func problem(_ json: String, snippets: Bool = false) -> String? {
        let data = Data(json.utf8)
        do {
            if snippets { _ = try LexiconFiles.decodeSnippets(data) } else { _ = try LexiconFiles.decodeEntries(data) }
            return nil
        } catch {
            return LexiconFiles.describe(error)
        }
    }

    @Test func wrappedFileNamesTheEntry() {
        #expect(problem(#"{"version": 1, "entries": [{"term": "Alpha"}, {"term": 5}]}"#) == "wrong value at entries[1].term")
        #expect(problem(#"{"version": 1, "entries": [{"term": "Alpha"}, {"heardAs": ["beta"]}]}"#)
                == #"missing "term" at entries[1]"#)
        #expect(problem(#"{"snippets": [{"trigger": "sig", "expansion": "Best"}, {"trigger": "addr", "expansion": 4}]}"#,
                        snippets: true) == "wrong value at snippets[1].expansion")
    }

    @Test func bareArrayNamesTheIndex() {
        #expect(problem(#"[{"term": "Alpha"}, {"term": ["Beta"]}]"#) == "wrong value at [1].term")
        #expect(problem(#"[{"trigger": "sig"}]"#, snippets: true) == #"missing "expansion" at [0]"#)
    }

    @Test func topLevelProblems() {
        #expect(problem(#"{"version": 1}"#) == #"missing "entries""#)
        #expect(problem(#""entries""#) == "wrong value")
        #expect(problem(#"[{"term": "Alpha"}]"#) == nil)
        #expect(problem(#"{"entries": [{"term": "Alpha"}]}"#) == nil)
    }
}
