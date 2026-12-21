import Foundation

/// Default bundle ID and domain tables of SPEC 7.6.
enum AppCatalog {
    static let styleByBundleID: [String: AppStyle] = [
        "com.todesktop.230313mzl4w4u92": .code,   // Cursor
        "dev.zed.Zed": .code,
        "dev.warp.Warp-Stable": .code,
        "com.apple.Terminal": .code,
        "com.googlecode.iterm2": .code,
        "com.mitchellh.ghostty": .code,
        "net.kovidgoyal.kitty": .code,
        "com.github.wez.wezterm": .code,
        "io.alacritty": .code,
        "com.microsoft.VSCode": .code,
        "com.google.antigravity": .code,
        "com.apple.dt.Xcode": .code,
        "com.anthropic.claudefordesktop": .aiChat,
        "com.openai.chat": .aiChat,
        "com.conductor.app": .general,
        "com.tinyspeck.slackmacgap": .chat,
        "com.hnc.Discord": .chat,
        "net.whatsapp.WhatsApp": .chat,
        "ru.keepcoder.Telegram": .chat,
        "com.apple.MobileSMS": .chat,
        "com.facebook.archon": .chat,   // Messenger
        "com.microsoft.teams2": .chat,
        "com.apple.mail": .email,
        "com.microsoft.Outlook": .email,
    ]

    static let styleByDomain: [String: AppStyle] = [
        "github.com": .code,
        "claude.ai": .aiChat,
        "chatgpt.com": .aiChat,
        "gemini.google.com": .aiChat,
        "perplexity.ai": .aiChat,
        "app.slack.com": .chat,
        "discord.com": .chat,
        "web.whatsapp.com": .chat,
        "web.telegram.org": .chat,
        "teams.microsoft.com": .chat,
        "mail.google.com": .email,
        "outlook.office.com": .email,
        "outlook.live.com": .email,
    ]

    /// Browser window title keywords, checked in order when the domain is unknown.
    static let titleKeywords: [(keyword: String, style: AppStyle)] = [
        ("Gmail", .email), ("Outlook", .email), ("Slack", .chat),
        ("Claude", .aiChat), ("ChatGPT", .aiChat), ("Gemini", .aiChat),
    ]

    static let terminals: Set<String> = [
        "com.apple.Terminal", "dev.warp.Warp-Stable", "com.googlecode.iterm2", "com.mitchellh.ghostty",
        "net.kovidgoyal.kitty", "com.github.wez.wezterm", "io.alacritty",
    ]

    static let codeEditors: Set<String> = [
        "com.todesktop.230313mzl4w4u92", "dev.zed.Zed", "com.microsoft.VSCode", "com.google.antigravity",
        "com.apple.dt.Xcode",
    ]

    static let browsers: Set<String> = [
        "com.google.Chrome", "com.apple.Safari", "company.thebrowser.Browser", "company.thebrowser.dia",
        "com.brave.Browser", "com.microsoft.edgemac", "org.mozilla.firefox",
    ]

    /// Known Electron and Chromium apps. Other Electron apps are detected at runtime from their bundle.
    static let electron: Set<String> = [
        "com.conductor.app", "com.todesktop.230313mzl4w4u92", "com.microsoft.VSCode", "com.google.antigravity",
        "com.tinyspeck.slackmacgap",
        "com.hnc.Discord", "com.anthropic.claudefordesktop", "net.whatsapp.WhatsApp", "com.microsoft.teams2",
        "com.google.Chrome", "company.thebrowser.Browser", "company.thebrowser.dia", "com.brave.Browser",
        "com.microsoft.edgemac",
    ]
}
