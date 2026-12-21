import Foundation

public enum StyleResolver {
    public static func traits(bundleID: String?) -> TargetTraits {
        guard let bundleID else { return [] }
        var traits: TargetTraits = []
        if AppCatalog.terminals.contains(bundleID) { traits.insert(.terminal) }
        if AppCatalog.codeEditors.contains(bundleID) { traits.insert(.codeEditor) }
        if AppCatalog.browsers.contains(bundleID) { traits.insert(.browser) }
        if AppCatalog.electron.contains(bundleID) { traits.insert(.electron) }
        return traits
    }

    /// Overrides (domain before bundle ID), then the default map, then `.general`.
    public static func resolve(bundleID: String?, domain: String?, windowTitle: String?,
                               overrides: [StyleOverride]) -> AppStyle {
        let host = domain.flatMap(normalizedHost)
        if let host, let hit = overrides.first(where: { $0.match == .domain && matches(host, normalizedHost($0.value)) }) {
            return hit.style
        }
        if let bundleID, let hit = overrides.first(where: { $0.match == .bundleID && $0.value == bundleID }) {
            return hit.style
        }
        if let host, let style = domainStyle(host) { return style }
        if let bundleID, let style = AppCatalog.styleByBundleID[bundleID] { return style }
        if traits(bundleID: bundleID).contains(.browser), let windowTitle {
            for (keyword, style) in AppCatalog.titleKeywords where windowTitle.localizedCaseInsensitiveContains(keyword) {
                return style
            }
        }
        return .general
    }

    private static func domainStyle(_ host: String) -> AppStyle? {
        AppCatalog.styleByDomain.filter { matches(host, $0.key) }.max { $0.key.count < $1.key.count }?.value
    }

    /// `host` equals `domain` or is one of its subdomains.
    private static func matches(_ host: String, _ domain: String?) -> Bool {
        guard let domain, !domain.isEmpty else { return false }
        return host == domain || host.hasSuffix("." + domain)
    }

    /// Lowercase host without scheme, "www.", port or path; also accepts a full URL.
    static func normalizedHost(_ value: String) -> String? {
        var text = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if text.contains("://"), let host = URL(string: text)?.host() { text = host }
        text = String(text.prefix { $0 != "/" && $0 != ":" && $0 != "?" })
        if text.hasPrefix("www.") { text.removeFirst(4) }
        return text.isEmpty ? nil : text
    }
}
