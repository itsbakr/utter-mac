import Foundation

public typealias TakeID = UUID

public enum DictationMode: String, Codable, Sendable, CaseIterable {
    case dictation
    case command
}

/// User-facing style. Every style except `raw` maps to one prompt fragment file.
public enum AppStyle: String, Codable, Sendable, CaseIterable, Identifiable {
    case general   // "Dev and AI", the default and the style for unknown apps
    case code      // code editors and terminals
    case aiChat    // Claude, ChatGPT, Gemini apps and sites
    case chat      // Slack, Discord, Messages, WhatsApp, Telegram
    case email     // Mail, Gmail, Outlook
    case raw       // rules pass only, never the LLM

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .general: "Dev and AI"
        case .code: "Code and terminal"
        case .aiChat: "AI chat"
        case .chat: "Chat"
        case .email: "Email"
        case .raw: "Raw"
        }
    }

    /// Path inside Resources/Prompts, or nil when the style never calls the LLM.
    public var promptFile: String? {
        switch self {
        case .general: "styles/default.md"
        case .code: "styles/code.md"
        case .aiChat: "styles/chat_ai.md"
        case .chat: "styles/slack.md"
        case .email: "styles/email.md"
        case .raw: nil
        }
    }
}

public struct TargetTraits: OptionSet, Codable, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let terminal = TargetTraits(rawValue: 1 << 0)
    public static let codeEditor = TargetTraits(rawValue: 1 << 1)
    public static let browser = TargetTraits(rawValue: 1 << 2)
    /// Electron and Chromium apps read the pasteboard asynchronously and need longer paste delays.
    public static let electron = TargetTraits(rawValue: 1 << 3)
}

public struct TargetApp: Codable, Sendable, Equatable {
    public var bundleID: String?
    public var name: String?
    public var pid: Int32
    /// Browsers only. Used locally to pick the style; never sent anywhere.
    public var domain: String?
    /// Local only: style keyword fallback and the same-window spacing heuristic.
    public var windowTitle: String?
    public var traits: TargetTraits

    public init(bundleID: String?, name: String?, pid: Int32, domain: String? = nil,
                windowTitle: String? = nil, traits: TargetTraits = []) {
        self.bundleID = bundleID
        self.name = name
        self.pid = pid
        self.domain = domain
        self.windowTitle = windowTitle
        self.traits = traits
    }

    public static let unknown = TargetApp(bundleID: nil, name: nil, pid: 0)
}

/// What AX reported about the focused element at key-down. Never leaves the Mac.
public struct CaretContext: Sendable, Equatable {
    public var role: String?
    public var subrole: String?
    /// nil when AX cannot tell (most Electron apps and terminals).
    public var isEditable: Bool?
    public var isSecureField: Bool
    /// Up to 200 characters before the caret; nil when unavailable. Placeholder text counts as empty.
    public var textBefore: String?
    /// Up to 50 characters after the caret.
    public var textAfter: String?
    /// Command Mode only.
    public var selectedText: String?
    public var selectionLength: Int

    public init(role: String? = nil, subrole: String? = nil, isEditable: Bool? = nil, isSecureField: Bool = false,
                textBefore: String? = nil, textAfter: String? = nil, selectedText: String? = nil,
                selectionLength: Int = 0) {
        self.role = role
        self.subrole = subrole
        self.isEditable = isEditable
        self.isSecureField = isSecureField
        self.textBefore = textBefore
        self.textAfter = textAfter
        self.selectedText = selectedText
        self.selectionLength = selectionLength
    }
}

public struct DictationContext: Sendable {
    public var takeID: TakeID
    public var mode: DictationMode
    public var target: TargetApp
    public var style: AppStyle
    public var caret: CaretContext?
    /// Name of the app holding Secure Event Input at key-down, if any.
    public var secureInputHolder: String?
    /// Set when the take must not be recorded (password field or denylisted app).
    public var blockedReason: NoticeKind?
    public var capturedAt: Date

    public init(takeID: TakeID, mode: DictationMode, target: TargetApp, style: AppStyle,
                caret: CaretContext? = nil, secureInputHolder: String? = nil,
                blockedReason: NoticeKind? = nil, capturedAt: Date = Date()) {
        self.takeID = takeID
        self.mode = mode
        self.target = target
        self.style = style
        self.caret = caret
        self.secureInputHolder = secureInputHolder
        self.blockedReason = blockedReason
        self.capturedAt = capturedAt
    }
}

public enum NoticeKind: String, Codable, Sendable {
    case cancelled          // "Cancelled" with Undo when audio was kept
    case noSpeech           // "No speech heard"
    case noAudioInput       // "No audio from <device>. Mic muted?"
    case cleanupFallback    // "Cleanup unavailable, inserted lightly cleaned text"
    case speechRateLimited  // "Speech rate limited, saved for retry"
    case noTextField        // "No text field, copied"
    case secureInputCopied  // "Secure input is on in <App>, text copied. Press Cmd+V"
    case passwordField      // "Password field, dictation off"
    case appDenylisted      // "Yapnip is off in <App>"
    case offlineSaved       // "Offline, saved for retry"
    case failed             // "Could not transcribe, saved in History"
    case copied             // "Copied"
    case selectionTooLong   // "Selection too long"
    case capWarning         // "1 min left"
    case missingKey         // "Add your Groq key in Settings"
    case needsPermission    // "Yapnip needs Accessibility" (or Microphone)
    case recovered          // "Recovered text copied"
    case commandFailed      // "Command failed, selection unchanged"
    case micSwitched        // "Mic disconnected, using <name>"
    case cleanupUndone      // "Using raw text"
    case rawCopied          // "Raw text copied. Select the cleaned text and press Cmd+V"
}

public struct Notice: Sendable, Equatable, Identifiable {
    public var id: UUID
    public var kind: NoticeKind
    public var message: String
    public var undoTakeID: TakeID?
    /// The take a click opens in History (failed, offline, rate limited, recovered); nil opens the list.
    public var takeID: TakeID?
    public var duration: TimeInterval

    public init(kind: NoticeKind, message: String, undoTakeID: TakeID? = nil, takeID: TakeID? = nil,
                duration: TimeInterval = 4) {
        self.id = UUID()
        self.kind = kind
        self.message = message
        self.undoTakeID = undoTakeID
        self.takeID = takeID
        self.duration = duration
    }
}
