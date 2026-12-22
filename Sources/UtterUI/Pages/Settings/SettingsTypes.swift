import Foundation
import UtterCore

/// Why "Launch at login" cannot take effect yet: Yapnip is not in an Applications folder, or macOS waits for the
/// user's approval in System Settings.
public enum SettingsLoginNote: Sendable, Equatable {
    case notInstalled
    case needsApproval
}

/// What the Groq key row last did: tested, saved, removed or imported.
public enum GroqKeyStatus: Sendable, Equatable {
    case none, testing, valid, invalid, saved, saveFailed, imported, importFailed, removed
}

/// The Groq key as Settings shows it. The key itself never reaches the page.
public struct GroqKeyState: Sendable, Equatable {
    public var hasKey: Bool
    /// The launch Keychain read was denied: requests have no key until it is saved again.
    public var keychainDenied: Bool
    public var status: GroqKeyStatus
    /// Development builds read Groq_API_KEY from the repository .env.
    public var canImportFromEnv: Bool

    public init(hasKey: Bool, keychainDenied: Bool = false, status: GroqKeyStatus = .none, canImportFromEnv: Bool = false) {
        self.hasKey = hasKey
        self.keychainDenied = keychainDenied
        self.status = status
        self.canImportFromEnv = canImportFromEnv
    }
}

/// The chords that work in every app.
public enum ShortcutSlot: String, CaseIterable, Sendable, Hashable {
    case pasteLast, copyLast, undoCleanup, newNote, toggleMeeting
}

/// One anywhere chord: its keycaps, whether it is on, whether it is listening for new keys, and why the last
/// keys were refused.
public struct ShortcutState: Sendable, Equatable {
    public var keys: [String]
    public var isOn: Bool
    public var recording: Bool
    public var problem: String?

    public init(keys: [String], isOn: Bool, recording: Bool = false, problem: String? = nil) {
        self.keys = keys
        self.isOn = isOn
        self.recording = recording
        self.problem = problem
    }
}

/// The newest take, shown under the practice field: its audio length, what happened and key up to text.
public struct PracticeResult: Sendable, Equatable {
    public var audioSeconds: Double
    public var words: Int
    public var status: TakeStatus
    public var latencyMs: Double?

    public init(audioSeconds: Double, words: Int, status: TakeStatus, latencyMs: Double?) {
        self.audioSeconds = audioSeconds
        self.words = words
        self.status = status
        self.latencyMs = latencyMs
    }
}

/// An app in "Never dictate into".
public struct DenylistApp: Identifiable, Sendable, Equatable {
    public var bundleID: String
    public var name: String
    public var isInstalled: Bool
    /// Part of the default list (password managers and Keychain Access).
    public var isBuiltIn: Bool

    public var id: String { bundleID }

    public init(bundleID: String, name: String, isInstalled: Bool, isBuiltIn: Bool) {
        self.bundleID = bundleID
        self.name = name
        self.isInstalled = isInstalled
        self.isBuiltIn = isBuiltIn
    }
}

/// The app in front before Yapnip: "Add Conductor" in Styles and Privacy.
public struct LastApp: Sendable, Equatable {
    public var bundleID: String
    public var name: String

    public init(bundleID: String, name: String) {
        self.bundleID = bundleID
        self.name = name
    }
}

/// A macOS permission Yapnip asks for.
public enum SettingsPermission: String, CaseIterable, Sendable {
    case microphone, accessibility, inputMonitoring
}

/// A permission's state as its card shows it.
public enum PermissionState: Sendable, Equatable {
    case allowed
    /// Missing; macOS will show its prompt when asked.
    case askable
    /// Missing; only System Settings can change it.
    case needed
    /// Not granted and not needed now (Input Monitoring while the key listener runs).
    case notNeeded

    public var isMissing: Bool { self == .askable || self == .needed }
}

/// Live permission state for Settings > Permissions (SPEC 8.2), refreshed every second while the pane shows.
public struct PermissionsData: Sendable, Equatable {
    public var microphone: PermissionState
    public var accessibility: PermissionState
    public var inputMonitoring: PermissionState
    /// The microphone takes record from.
    public var microphoneName: String
    /// The app takes paste into next.
    public var lastApp: LastApp?
    /// The trigger key listener is running; `hotkeyProblem` says why not.
    public var hotkeyRunning: Bool
    public var hotkeyProblem: String?
    public var triggerKey: String
    public var triggerSide: String?
    /// The app holding Secure Event Input right now.
    public var secureInputHolder: String?
    public var hasGroqKey: Bool
    public var keychainDenied: Bool
    public var checkedAt: Date

    public init(microphone: PermissionState, accessibility: PermissionState, inputMonitoring: PermissionState,
                microphoneName: String, lastApp: LastApp?, hotkeyRunning: Bool, hotkeyProblem: String? = nil,
                triggerKey: String = "⌥", triggerSide: String? = "right", secureInputHolder: String? = nil,
                hasGroqKey: Bool, keychainDenied: Bool = false, checkedAt: Date) {
        self.microphone = microphone
        self.accessibility = accessibility
        self.inputMonitoring = inputMonitoring
        self.microphoneName = microphoneName
        self.lastApp = lastApp
        self.hotkeyRunning = hotkeyRunning
        self.hotkeyProblem = hotkeyProblem
        self.triggerKey = triggerKey
        self.triggerSide = triggerSide
        self.secureInputHolder = secureInputHolder
        self.hasGroqKey = hasGroqKey
        self.keychainDenied = keychainDenied
        self.checkedAt = checkedAt
    }

    /// Permissions still missing, in card order.
    public var missing: [SettingsPermission] {
        var out: [SettingsPermission] = []
        if microphone.isMissing { out.append(.microphone) }
        if accessibility.isMissing { out.append(.accessibility) }
        if inputMonitoring.isMissing { out.append(.inputMonitoring) }
        return out
    }
}

/// Everything Settings shows that is not a stored setting. The settings themselves come in as a binding.
public struct SettingsPageData: Sendable {
    public var now: Date
    // General
    public var loginNote: SettingsLoginNote?
    public var microphone: MicrophoneChoices
    /// A click on the resting bar starts a hands-free take; otherwise the bar points at the trigger key.
    public var restingBarClicks: Bool
    // Shortcuts
    public var triggerKey: String
    public var triggerSide: String?
    public var shortcuts: [ShortcutSlot: ShortcutState]
    public var practice: PracticeResult?
    // Models
    public var groqKey: GroqKeyState
    public var quota: HomeQuota
    // Privacy
    public var denylist: [DenylistApp]
    public var lastApp: LastApp?
    public var takeCount: Int
    public var noteCount: Int
    /// "Suggest spellings from my history"; nil hides the row.
    public var suggestSpellings: Bool?
    /// A line after Delete ("History deleted").
    public var deleteMessage: String?
    // Permissions
    public var permissions: PermissionsData
    // Notetaker
    public var notetaker: NotetakerSettingsData

    public init(now: Date, loginNote: SettingsLoginNote? = nil, microphone: MicrophoneChoices, restingBarClicks: Bool = true,
                triggerKey: String = "⌥",
                triggerSide: String? = "right", shortcuts: [ShortcutSlot: ShortcutState], practice: PracticeResult? = nil,
                groqKey: GroqKeyState, quota: HomeQuota, denylist: [DenylistApp], lastApp: LastApp?, takeCount: Int,
                noteCount: Int, suggestSpellings: Bool? = nil, deleteMessage: String? = nil, permissions: PermissionsData,
                notetaker: NotetakerSettingsData = NotetakerSettingsData()) {
        self.now = now
        self.loginNote = loginNote
        self.microphone = microphone
        self.restingBarClicks = restingBarClicks
        self.triggerKey = triggerKey
        self.triggerSide = triggerSide
        self.shortcuts = shortcuts
        self.practice = practice
        self.groqKey = groqKey
        self.quota = quota
        self.denylist = denylist
        self.lastApp = lastApp
        self.takeCount = takeCount
        self.noteCount = noteCount
        self.suggestSpellings = suggestSpellings
        self.deleteMessage = deleteMessage
        self.permissions = permissions
        self.notetaker = notetaker
    }

    /// "⌥ right", or "⌥" for either side.
    public var triggerLabel: String { triggerSide.map { "\(triggerKey) \($0)" } ?? triggerKey }
}

/// What Settings can ask the app to do beyond writing a setting.
public struct SettingsActions {
    // General
    public var setLaunchAtLogin: @MainActor (Bool) -> Void
    public var openLoginItems: @MainActor () -> Void
    public var setPaused: @MainActor (Bool) -> Void
    public var playSound: @MainActor () -> Void
    public var selectMicrophone: @MainActor (String?) -> Void
    public var refreshMicrophones: @MainActor () -> Void
    public var hidePill: @MainActor (TimeInterval?) -> Void
    // Shortcuts
    public var setShortcutEnabled: @MainActor (ShortcutSlot, Bool) -> Void
    public var recordShortcut: @MainActor (ShortcutSlot) -> Void
    // Models
    public var saveKey: @MainActor (String) -> Void
    public var testKey: @MainActor (String?) -> Void
    public var removeKey: @MainActor () -> Void
    public var importKeyFromEnv: @MainActor () -> Void
    public var openKeyPage: @MainActor () -> Void
    // Privacy
    public var addDenylistApp: @MainActor (String) -> Void
    public var removeDenylistApp: @MainActor (String) -> Void
    public var restoreDenylist: @MainActor () -> Void
    public var setSuggestSpellings: @MainActor (Bool) -> Void
    public var deleteAllHistory: @MainActor () -> Void
    public var deleteAllNotes: @MainActor () -> Void
    public var openGroqDataControls: @MainActor () -> Void
    // Permissions
    public var requestPermission: @MainActor (SettingsPermission) -> Void
    public var openSystemSettings: @MainActor (SettingsPermission) -> Void
    public var checkPermissions: @MainActor () -> Void
    // Notetaker
    /// The meeting microphone; nil follows the system default.
    public var selectMeetingMicrophone: @MainActor (String?) -> Void
    /// A setup row's button, as on the Notetaker page.
    public var installSpeechModel: @MainActor () -> Void
    public var notetakerSetupAction: @MainActor (NotetakerSetupStep) -> Void
    /// Meetings, their notes, transcripts and audio. A meeting being recorded is kept.
    public var deleteAllMeetings: @MainActor () -> Void

    public init(setLaunchAtLogin: @escaping @MainActor (Bool) -> Void = { _ in },
                openLoginItems: @escaping @MainActor () -> Void = {},
                setPaused: @escaping @MainActor (Bool) -> Void = { _ in },
                playSound: @escaping @MainActor () -> Void = {},
                selectMicrophone: @escaping @MainActor (String?) -> Void = { _ in },
                refreshMicrophones: @escaping @MainActor () -> Void = {},
                hidePill: @escaping @MainActor (TimeInterval?) -> Void = { _ in },
                setShortcutEnabled: @escaping @MainActor (ShortcutSlot, Bool) -> Void = { _, _ in },
                recordShortcut: @escaping @MainActor (ShortcutSlot) -> Void = { _ in },
                saveKey: @escaping @MainActor (String) -> Void = { _ in },
                testKey: @escaping @MainActor (String?) -> Void = { _ in },
                removeKey: @escaping @MainActor () -> Void = {},
                importKeyFromEnv: @escaping @MainActor () -> Void = {},
                openKeyPage: @escaping @MainActor () -> Void = {},
                addDenylistApp: @escaping @MainActor (String) -> Void = { _ in },
                removeDenylistApp: @escaping @MainActor (String) -> Void = { _ in },
                restoreDenylist: @escaping @MainActor () -> Void = {},
                setSuggestSpellings: @escaping @MainActor (Bool) -> Void = { _ in },
                deleteAllHistory: @escaping @MainActor () -> Void = {},
                deleteAllNotes: @escaping @MainActor () -> Void = {},
                openGroqDataControls: @escaping @MainActor () -> Void = {},
                requestPermission: @escaping @MainActor (SettingsPermission) -> Void = { _ in },
                openSystemSettings: @escaping @MainActor (SettingsPermission) -> Void = { _ in },
                checkPermissions: @escaping @MainActor () -> Void = {},
                selectMeetingMicrophone: @escaping @MainActor (String?) -> Void = { _ in },
                installSpeechModel: @escaping @MainActor () -> Void = {},
                notetakerSetupAction: @escaping @MainActor (NotetakerSetupStep) -> Void = { _ in },
                deleteAllMeetings: @escaping @MainActor () -> Void = {}) {
        self.setLaunchAtLogin = setLaunchAtLogin
        self.openLoginItems = openLoginItems
        self.setPaused = setPaused
        self.playSound = playSound
        self.selectMicrophone = selectMicrophone
        self.refreshMicrophones = refreshMicrophones
        self.hidePill = hidePill
        self.setShortcutEnabled = setShortcutEnabled
        self.recordShortcut = recordShortcut
        self.saveKey = saveKey
        self.testKey = testKey
        self.removeKey = removeKey
        self.importKeyFromEnv = importKeyFromEnv
        self.openKeyPage = openKeyPage
        self.addDenylistApp = addDenylistApp
        self.removeDenylistApp = removeDenylistApp
        self.restoreDenylist = restoreDenylist
        self.setSuggestSpellings = setSuggestSpellings
        self.deleteAllHistory = deleteAllHistory
        self.deleteAllNotes = deleteAllNotes
        self.openGroqDataControls = openGroqDataControls
        self.requestPermission = requestPermission
        self.openSystemSettings = openSystemSettings
        self.checkPermissions = checkPermissions
        self.selectMeetingMicrophone = selectMeetingMicrophone
        self.installSpeechModel = installSpeechModel
        self.notetakerSetupAction = notetakerSetupAction
        self.deleteAllMeetings = deleteAllMeetings
    }
}
