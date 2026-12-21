import Foundation

/// Where words go, for Insights (SPEC 9.10). Resolved when a report is built, from each take's bundle ID and
/// browser host, so a later table fix applies to old takes too.
public enum AppCategory: String, Sendable, Codable, CaseIterable, Identifiable {
    case coding, aiChat, messaging, email, docs, web, other

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .coding: "Coding"
        case .aiChat: "AI chat"
        case .messaging: "Messages"
        case .email: "Email"
        case .docs: "Docs and tasks"
        case .web: "Web"
        case .other: "Other"
        }
    }

    /// A known host wins for browsers (claude.ai in Chrome is AI chat); a browser on another or no host is Web.
    public static func resolve(bundleID: String?, domain: String?) -> AppCategory {
        let isBrowser = bundleID.map(AppCatalog.browsers.contains) ?? false
        if isBrowser || bundleID == nil, let host = domain.flatMap(StyleResolver.normalizedHost),
           let category = byHost(host) {
            return category
        }
        if isBrowser { return .web }
        guard let bundleID else { return .other }
        return knownApps[bundleID]?.category ?? .other
    }

    /// The host of a browser take as shown in Insights ("claude.ai"), or nil for other apps and unknown hosts.
    public static func host(bundleID: String?, domain: String?) -> String? {
        guard let bundleID, AppCatalog.browsers.contains(bundleID) else { return nil }
        return domain.flatMap(StyleResolver.normalizedHost)
    }

    /// A readable app name for a bundle ID when the take did not record one.
    public static func appName(bundleID: String) -> String? { knownApps[bundleID]?.name }

    /// The longest listed domain that `host` equals or is a subdomain of.
    private static func byHost(_ host: String) -> AppCategory? {
        var best: (length: Int, category: AppCategory)?
        for (domain, category) in hosts where host == domain || host.hasSuffix("." + domain) {
            if domain.count > (best?.length ?? 0) { best = (domain.count, category) }
        }
        return best?.category
    }

    static let knownApps: [String: (name: String, category: AppCategory)] = [
        "com.conductor.app": ("Conductor", .coding),
        "com.todesktop.230313mzl4w4u92": ("Cursor", .coding),
        "com.microsoft.VSCode": ("VS Code", .coding),
        "com.microsoft.VSCodeInsiders": ("VS Code Insiders", .coding),
        "dev.zed.Zed": ("Zed", .coding),
        "dev.zed.Zed-Preview": ("Zed Preview", .coding),
        "com.apple.dt.Xcode": ("Xcode", .coding),
        "com.google.antigravity": ("Antigravity", .coding),
        "com.apple.Terminal": ("Terminal", .coding),
        "com.googlecode.iterm2": ("iTerm", .coding),
        "dev.warp.Warp-Stable": ("Warp", .coding),
        "com.mitchellh.ghostty": ("Ghostty", .coding),
        "net.kovidgoyal.kitty": ("kitty", .coding),
        "com.github.wez.wezterm": ("WezTerm", .coding),
        "io.alacritty": ("Alacritty", .coding),
        "com.anthropic.claudefordesktop": ("Claude", .aiChat),
        "com.openai.chat": ("ChatGPT", .aiChat),
        "com.tinyspeck.slackmacgap": ("Slack", .messaging),
        "com.hnc.Discord": ("Discord", .messaging),
        "com.apple.MobileSMS": ("Messages", .messaging),
        "net.whatsapp.WhatsApp": ("WhatsApp", .messaging),
        "ru.keepcoder.Telegram": ("Telegram", .messaging),
        "com.facebook.archon": ("Messenger", .messaging),
        "com.microsoft.teams2": ("Microsoft Teams", .messaging),
        "com.apple.mail": ("Mail", .email),
        "com.microsoft.Outlook": ("Outlook", .email),
        "notion.id": ("Notion", .docs),
        "com.linear": ("Linear", .docs),
        "com.apple.Notes": ("Notes", .docs),
        "com.apple.TextEdit": ("TextEdit", .docs),
        "com.apple.iWork.Pages": ("Pages", .docs),
        "com.microsoft.Word": ("Word", .docs),
        "md.obsidian": ("Obsidian", .docs),
        "com.google.Chrome": ("Google Chrome", .web),
        "com.apple.Safari": ("Safari", .web),
        "company.thebrowser.Browser": ("Arc", .web),
        "company.thebrowser.dia": ("Dia", .web),
        "com.brave.Browser": ("Brave", .web),
        "com.microsoft.edgemac": ("Microsoft Edge", .web),
        "org.mozilla.firefox": ("Firefox", .web),
    ]

    static let hosts: [String: AppCategory] = [
        "github.com": .coding,
        "gitlab.com": .coding,
        "claude.ai": .aiChat,
        "chatgpt.com": .aiChat,
        "chat.openai.com": .aiChat,
        "gemini.google.com": .aiChat,
        "aistudio.google.com": .aiChat,
        "perplexity.ai": .aiChat,
        "app.slack.com": .messaging,
        "discord.com": .messaging,
        "web.whatsapp.com": .messaging,
        "web.telegram.org": .messaging,
        "teams.microsoft.com": .messaging,
        "mail.google.com": .email,
        "outlook.office.com": .email,
        "outlook.live.com": .email,
        "docs.google.com": .docs,
        "notion.so": .docs,
        "notion.site": .docs,
        "linear.app": .docs,
    ]
}
