import Foundation
import Testing
@testable import UtterCore

struct StyleFixture: Decodable, Sendable, CustomTestStringConvertible {
    let bundleID: String
    let domain: String?
    let windowTitle: String?
    let style: String
    let traits: [String]
    var testDescription: String { [bundleID, domain, windowTitle].compactMap { $0 }.joined(separator: " ") }
}

private struct StyleFixtureFile: Decodable { let cases: [StyleFixture] }

private func styleFixtures() -> [StyleFixture] {
    (try? Fixtures.decode(StyleFixtureFile.self, "style_fixtures.json").cases) ?? []
}

@Suite struct StyleResolverTests {
    @Test func twelveFixtures() {
        #expect(styleFixtures().count == 12)
    }

    @Test(arguments: styleFixtures())
    func fixture(_ fixture: StyleFixture) {
        let style = StyleResolver.resolve(bundleID: fixture.bundleID, domain: fixture.domain,
                                          windowTitle: fixture.windowTitle, overrides: [])
        #expect(style.rawValue == fixture.style)
        let names: [String: TargetTraits] = ["terminal": .terminal, "codeEditor": .codeEditor, "browser": .browser,
                                             "electron": .electron]
        let expected = fixture.traits.reduce(into: TargetTraits()) { $0.insert(names[$1] ?? []) }
        #expect(StyleResolver.traits(bundleID: fixture.bundleID) == expected)
    }

    @Test func overridesWinDomainFirst() {
        let overrides = [
            StyleOverride(match: .bundleID, value: "com.google.Chrome", style: .raw),
            StyleOverride(match: .domain, value: "linear.app", style: .chat),
            StyleOverride(match: .bundleID, value: "com.tinyspeck.slackmacgap", style: .general),
        ]
        #expect(StyleResolver.resolve(bundleID: "com.google.Chrome", domain: "team.linear.app", windowTitle: nil,
                                      overrides: overrides) == .chat)
        #expect(StyleResolver.resolve(bundleID: "com.google.Chrome", domain: "claude.ai", windowTitle: nil,
                                      overrides: overrides) == .raw)
        #expect(StyleResolver.resolve(bundleID: "com.tinyspeck.slackmacgap", domain: nil, windowTitle: nil,
                                      overrides: overrides) == .general)
    }

    @Test func windowTitleOnlyForBrowsers() {
        #expect(StyleResolver.resolve(bundleID: "com.google.Chrome", domain: nil, windowTitle: "ChatGPT", overrides: []) == .aiChat)
        #expect(StyleResolver.resolve(bundleID: "com.apple.Notes", domain: nil, windowTitle: "Gmail notes", overrides: []) == .general)
        #expect(StyleResolver.resolve(bundleID: nil, domain: nil, windowTitle: nil, overrides: []) == .general)
    }

    @Test func hostNormalization() {
        #expect(StyleResolver.normalizedHost("https://Mail.Google.com/mail/u/0/#inbox") == "mail.google.com")
        #expect(StyleResolver.normalizedHost("www.github.com:443/x") == "github.com")
        #expect(StyleResolver.normalizedHost("  ") == nil)
        #expect(StyleResolver.resolve(bundleID: "com.apple.Safari", domain: "https://chatgpt.com/c/1", windowTitle: nil,
                                      overrides: []) == .aiChat)
        #expect(StyleResolver.resolve(bundleID: "com.apple.Safari", domain: "notgithub.com", windowTitle: nil,
                                      overrides: []) == .general)
    }
}
