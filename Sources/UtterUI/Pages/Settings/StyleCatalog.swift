import Foundation
import UtterCore

/// One app or site a style card lists.
public struct StyleTarget: Sendable, Hashable {
    public enum Kind: Sendable, Hashable { case app, site }

    public var kind: Kind
    /// A bundle ID or a domain.
    public var value: String
    public var name: String

    public init(_ kind: Kind, _ value: String, name: String) {
        self.kind = kind
        self.value = value
        self.name = name
    }
}

/// What each style card says (DESIGN 8.17): the written-out name, tile, one-line rule, a sample of what the style
/// writes, and the apps and sites that pick it without a rule. The lists name the apps the style resolver knows;
/// `targets(for:)` keeps only entries the resolver really sends to that style, so a card never lists an app the
/// resolver moved elsewhere.
public enum StyleCatalog {
    public static let order: [AppStyle] = [.general, .code, .aiChat, .chat, .email, .raw]

    public static func name(_ style: AppStyle) -> String {
        switch style {
        case .general: "Dev and AI"
        case .code: "Code and terminal"
        case .aiChat: "AI chat"
        case .chat: "Chat"
        case .email: "Email"
        case .raw: "Raw"
        }
    }

    public static func symbol(_ style: AppStyle) -> String {
        switch style {
        case .general: "chevron.left.forwardslash.chevron.right"
        case .code: "terminal.fill"
        case .aiChat: "sparkles"
        case .chat: "bubble.left.and.bubble.right.fill"
        case .email: "envelope.fill"
        case .raw: "text.quote"
        }
    }

    public static func tile(_ style: AppStyle) -> HubTile {
        switch style {
        case .general: .violet
        case .code: .indigo
        case .aiChat: .coral
        case .chat: .blue
        case .email: .amber
        case .raw: .mint
        }
    }

    public static func summary(_ style: AppStyle) -> String {
        switch style {
        case .general: "Clear prompts, code names kept"
        case .code: "One line, no Markdown, no final period"
        case .aiChat: "Keeps your lists and questions intact"
        case .chat: "Casual, short, no period on one line"
        case .email: "Greeting, short paragraphs, sign-off"
        case .raw: "Your words, minus the fillers"
        }
    }

    /// A short sample of what the style writes, two lines at most. Synthetic.
    public static func sample(_ style: AppStyle) -> [String] {
        switch style {
        case .general: ["Rename formatDate and", "update every call site."]
        case .code: ["git commit -m \"fix retry\""]
        case .aiChat: ["Which limiter is fairer?", "• token bucket  • window"]
        case .chat: ["sounds good, on it"]
        case .email: ["Hi Sam,", "Thanks, the build is up."]
        case .raw: ["so the export is slow once", "a team has a lot of rows"]
        }
    }

    /// The chip in the card header: "Default" on Dev and AI, "No cleanup" on Raw.
    public static func chip(_ style: AppStyle) -> (text: String, tone: ChipTone)? {
        switch style {
        case .general: ("Default", .accent)
        case .raw: ("No cleanup", .neutral)
        default: nil
        }
    }

    /// Apps and sites that pick `style` with no rule, as the resolver decides.
    public static func targets(for style: AppStyle) -> [StyleTarget] {
        known.filter { target in
            let resolved = switch target.kind {
            case .app: StyleResolver.resolve(bundleID: target.value, domain: nil, windowTitle: nil, overrides: [])
            case .site: StyleResolver.resolve(bundleID: nil, domain: target.value, windowTitle: nil, overrides: [])
            }
            return resolved == style && !(style == .general && target.kind == .site)
        }
    }

    /// The app's name when it is not installed.
    public static func name(bundleID: String) -> String? {
        known.first { $0.kind == .app && $0.value == bundleID }?.name
    }

    /// The apps and sites the resolver has a style for. Conductor is listed under Dev and AI.
    public static let known: [StyleTarget] = [
        .init(.app, "com.conductor.app", name: "Conductor"),
        .init(.app, "com.todesktop.230313mzl4w4u92", name: "Cursor"),
        .init(.app, "dev.warp.Warp-Stable", name: "Warp"),
        .init(.app, "com.apple.Terminal", name: "Terminal"),
        .init(.app, "com.microsoft.VSCode", name: "Visual Studio Code"),
        .init(.app, "com.apple.dt.Xcode", name: "Xcode"),
        .init(.app, "dev.zed.Zed", name: "Zed"),
        .init(.app, "com.googlecode.iterm2", name: "iTerm"),
        .init(.app, "com.mitchellh.ghostty", name: "Ghostty"),
        .init(.app, "net.kovidgoyal.kitty", name: "kitty"),
        .init(.app, "com.github.wez.wezterm", name: "WezTerm"),
        .init(.app, "io.alacritty", name: "Alacritty"),
        .init(.app, "com.google.antigravity", name: "Antigravity"),
        .init(.site, "github.com", name: "github.com"),
        .init(.app, "com.anthropic.claudefordesktop", name: "Claude"),
        .init(.site, "claude.ai", name: "claude.ai"),
        .init(.app, "com.openai.chat", name: "ChatGPT"),
        .init(.site, "chatgpt.com", name: "chatgpt.com"),
        .init(.site, "gemini.google.com", name: "Gemini"),
        .init(.site, "perplexity.ai", name: "Perplexity"),
        .init(.app, "com.apple.MobileSMS", name: "Messages"),
        .init(.app, "com.hnc.Discord", name: "Discord"),
        .init(.app, "com.tinyspeck.slackmacgap", name: "Slack"),
        .init(.app, "net.whatsapp.WhatsApp", name: "WhatsApp"),
        .init(.app, "ru.keepcoder.Telegram", name: "Telegram"),
        .init(.app, "com.microsoft.teams2", name: "Microsoft Teams"),
        .init(.app, "com.facebook.archon", name: "Messenger"),
        .init(.site, "app.slack.com", name: "Slack on the web"),
        .init(.site, "discord.com", name: "discord.com"),
        .init(.site, "web.whatsapp.com", name: "WhatsApp Web"),
        .init(.site, "web.telegram.org", name: "Telegram Web"),
        .init(.site, "teams.microsoft.com", name: "Teams on the web"),
        .init(.app, "com.apple.mail", name: "Mail"),
        .init(.site, "mail.google.com", name: "Gmail"),
        .init(.app, "com.microsoft.Outlook", name: "Outlook"),
        .init(.site, "outlook.office.com", name: "Outlook on the web"),
        .init(.site, "outlook.live.com", name: "Outlook.com"),
    ]

    /// "Cursor, Warp and 10 more", "Mail, Gmail and Outlook", "Notes".
    public static func list(_ names: [String]) -> String {
        switch names.count {
        case 0: return ""
        case 1: return names[0]
        case 2: return "\(names[0]) and \(names[1])"
        case 3: return "\(names[0]), \(names[1]) and \(names[2])"
        default: return "\(names[0]), \(names[1]) and \(names.count - 2) more"
        }
    }

    /// Lowercase host without scheme, "www." or path: "linear.app" from "https://www.linear.app/team".
    public static func normalizedDomain(_ text: String) -> String {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for prefix in ["https://", "http://"] where value.hasPrefix(prefix) { value.removeFirst(prefix.count) }
        if value.hasPrefix("www.") { value.removeFirst(4) }
        return String(value.prefix { $0 != "/" && $0 != "?" && $0 != ":" })
    }
}
