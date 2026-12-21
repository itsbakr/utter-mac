import Foundation

public enum SkipRule {
    public static let maxWordsToSkip = 25

    private static let markers: RulesFlags = [
        .fillersOrHedges, .correction, .spokenFormatting, .glossaryNearMiss, .snippetPlaceholder,
    ]

    /// nil means call the LLM. The first matching rule of SPEC 5.7 wins.
    public static func decide(_ rules: RulesResult, style: AppStyle, cleanupEnabled: Bool, lean: Bool) -> SkipReason? {
        if rules.wholeTakeSnippet != nil { return .wholeTakeSnippet }
        if rules.pressEnterOnly { return .pressEnterOnly }
        if style == .raw { return .styleRaw }
        if !cleanupEnabled { return .cleanupDisabled }
        if style == .email { return nil }
        if lean { return rules.flags.isDisjoint(with: [.correction, .spokenFormatting]) ? .leanMode : nil }
        if rules.wordCount <= maxWordsToSkip, rules.flags.isDisjoint(with: markers) { return .shortAndClean }
        return nil
    }
}
