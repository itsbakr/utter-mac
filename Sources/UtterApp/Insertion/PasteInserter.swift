// The paste flow (snapshot, transient write, modifier wait, four-event Cmd+V, guarded restore) is adapted from
// Yap Sources/Services/TextInjector.swift (deliver, scheduleRestore), MIT, Copyright (c) 2026 Frigade, Inc.
// The clipboard-manager marker types follow Megaphone Sources/AppState.swift (writeTranscriptToPasteboard),
// MIT, Copyright (c) 2026 Kuber Mehta.
import AppKit
import os
import UtterCore

/// Inserts text at the caret by pasting (section 7.2): preconditions, optional AX method, smart spacing,
/// clipboard snapshot, Cmd+V, optional Return, guarded restore. Every pasteboard write runs through
/// `PasteboardGate`, one caller at a time.
@MainActor
final class PasteInserter: Inserter {
    private static let prePasteDelay: TimeInterval = 0.02
    private static func enterDelay(_ traits: TargetTraits) -> TimeInterval { traits.contains(.electron) ? 0.25 : 0.15 }
    /// Return waits this long after the target read the text, so the paste lands first.
    private static let enterAfterRead: TimeInterval = 0.1
    /// The restore never runs sooner than this after the paste, even when something read the text at once.
    /// Chromium, Electron and busy terminals handle the Cmd+V late.
    private static func minimumRestoreDelay(_ traits: TargetTraits) -> TimeInterval {
        traits.contains(.electron) || traits.contains(.terminal) ? 0.8 : 0.4
    }
    /// With no read by then the clipboard is restored anyway, and Return is not pressed.
    private static let readCap: TimeInterval = 3
    /// How long a plain copy waits for the previous paste's restore.
    private static let settleTimeout: TimeInterval = 1.5

    private let settings: @MainActor () -> Settings
    private let protectedTerms: @MainActor () -> Set<String>
    private let activityCount: @Sendable () -> Int
    private let log = Logger(subsystem: AppIdentity.bundleID, category: "insert")
    /// Yapnip's own last insertion, for smart spacing (SPEC 7.3) and Undo cleanup (SPEC 7.7). Memory only.
    private(set) var lastInsertion: InsertionRecord?
    private var insertionCount = 0

    /// `systemUptime` when the last insertion's V key-down was posted (or its AX write finished), for
    /// `StageTimings.totalMs`; nil when the last call did not paste.
    private(set) var lastPasteUptime: TimeInterval?
    /// Milliseconds from the last `insert` call to that moment, for `StageTimings.insertMs`.
    private(set) var lastInsertMs: Double?
    /// `systemUptime` of the last plain copy (a take's copy fallback, copy last, a recovered take).
    private(set) var lastPlainCopyUptime: TimeInterval?

    init(settings: @escaping @MainActor () -> Settings, protectedTerms: @escaping @MainActor () -> Set<String>,
         activityCount: @escaping @Sendable () -> Int) {
        self.settings = settings
        self.protectedTerms = protectedTerms
        self.activityCount = activityCount
    }

    func insert(_ request: InsertionRequest) async -> InsertionOutcome {
        await PasteboardGate.run { await self.insertNow(request) }
    }

    /// Undo cleanup (SPEC 7.7): holds the pasteboard gate across `prepare` (select and verify, or Cmd+Z) and
    /// the paste, so no other insertion lands in between. Pastes only when `prepare` returns true; nil otherwise.
    func replace(_ request: InsertionRequest, after prepare: @MainActor () async -> Bool) async -> InsertionOutcome? {
        await PasteboardGate.run {
            guard await prepare() else { return nil }
            return await self.insertNow(request)
        }
    }

    /// `text` fitted to the caret exactly as the recorded insertion was, so a replacement keeps its spacing.
    func fitted(_ text: String, like record: InsertionRecord) -> String {
        guard record.fitted else { return text }
        return SmartSpacing.fit(text, before: record.caretBefore, after: record.caretAfter,
                                protectedTerms: protectedTerms(), assumePrecedingWord: record.assumedPrecedingWord)
    }

    /// Plain text, no transient markers, no restore: copy last, no field, recovered takes. Waits its turn behind
    /// a paste in progress, and for that paste's target to read its text.
    func copy(_ text: String) async {
        await PasteboardGate.run {
            await ClipboardRestore.settle(timeout: Self.settleTimeout)
            self.writePlain(text)
        }
    }

    /// Gives the user's clipboard back now if a restore is still pending. Call at shutdown.
    func flushPendingRestore() {
        ClipboardRestore.flush()
    }

    // MARK: - Steps

    private func insertNow(_ request: InsertionRequest) async -> InsertionOutcome {
        let startedAt = ProcessInfo.processInfo.systemUptime
        lastPasteUptime = nil
        lastInsertMs = nil
        let hasText = !request.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard hasText || request.pressEnter, !Task.isCancelled else { return .failed }

        guard AXIsProcessTrusted() else { return copyFallback(request, .copiedNoPermission) }
        if SecureInput.isEnabled { return copyFallback(request, .copiedSecureInput) }
        let target = InsertTarget(request.context)
        if target.caret?.isEditable == false, !target.traits.contains(.terminal), !target.traits.contains(.codeEditor) {
            return copyFallback(request, .copiedNoField)
        }

        guard hasText else {
            await SyntheticKeys.waitForModifiersToClear()
            await SyntheticKeys.pressReturn()
            remember(target, request, fit: SpacingFit(text: ""), method: .returnOnly, provider: nil, pressedEnter: true,
                     at: Date())
            return .pressedReturnOnly
        }

        let fit = request.replaceSelection ? SpacingFit(text: request.text) : fitted(request.text, for: target)
        let text = fit.text
        var method = InsertionRecord.Method.paste
        var outcome = InsertionOutcome.pasted
        var pastedAt = ProcessInfo.processInfo.systemUptime
        var provider: TransientTextProvider?
        if let bundleID = target.bundleID, settings().insertionOverrides[bundleID] == .accessibility,
           await AXInsertion.insert(text, appPID: target.pid) {
            outcome = .insertedAX
            method = .accessibility
            markPasted(since: startedAt, at: ProcessInfo.processInfo.systemUptime)
        } else {
            guard let pasted = await paste(text, restore: request.restoreClipboard, traits: target.traits) else {
                // No key event could be posted: leave the text where the user can still paste it.
                writePlain(text)
                return .copiedOnly
            }
            pastedAt = pasted.at
            provider = pasted.provider
            markPasted(since: startedAt, at: pasted.at)
        }
        let insertedAt = Date()

        if request.pressEnter {
            var due = pastedAt + Self.enterDelay(target.traits)
            if let provider {
                guard let read = await provider.waitForRead(until: pastedAt + Self.readCap) else {
                    // The target never read the text, so Return would submit whatever the field held before.
                    log.notice("pasted text was not read, Return skipped")
                    remember(target, request, fit: fit, method: method, provider: provider, pressedEnter: false,
                             at: insertedAt)
                    return outcome
                }
                due = max(due, read + Self.enterAfterRead)
            }
            await sleepIgnoringCancellation(max(0, due - ProcessInfo.processInfo.systemUptime))
            await SyntheticKeys.pressReturn()
        }
        remember(target, request, fit: fit, method: method, provider: provider, pressedEnter: request.pressEnter,
                 at: insertedAt)
        return outcome
    }

    /// Returns `systemUptime` at the V key-down and the provider that reports the target's read (nil without a
    /// restore), or nil when no event could be posted.
    private func paste(_ text: String, restore: Bool,
                       traits: TargetTraits) async -> (at: TimeInterval, provider: TransientTextProvider?)? {
        let pasteboard = NSPasteboard.general
        var provider: TransientTextProvider?
        if restore {
            provider = ClipboardRestore.writeTransient(text, restoring: ClipboardRestore.baseline(pasteboard),
                                                       to: pasteboard)
        } else {
            // The text is meant to stay, so clipboard managers may record it.
            writePlain(text)
        }

        await SyntheticKeys.waitForModifiersToClear()
        await sleepIgnoringCancellation(Self.prePasteDelay)
        guard let pastedAt = await SyntheticKeys.paste() else { return nil }
        if provider != nil {
            ClipboardRestore.scheduleRestore(minimum: Self.minimumRestoreDelay(traits), cap: Self.readCap)
        }
        return (pastedAt, provider)
    }

    /// Callers hold `PasteboardGate`.
    private func writePlain(_ text: String) {
        ClipboardRestore.cancel()
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        lastPlainCopyUptime = ProcessInfo.processInfo.systemUptime
    }

    private func copyFallback(_ request: InsertionRequest, _ outcome: InsertionOutcome) -> InsertionOutcome {
        guard !request.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .failed }
        writePlain(request.text)
        return outcome
    }

    private func markPasted(since start: TimeInterval, at uptime: TimeInterval) {
        lastPasteUptime = uptime
        lastInsertMs = (uptime - start) * 1_000
    }

    // MARK: - Smart spacing

    private func fitted(_ text: String, for target: InsertTarget) -> SpacingFit {
        var before = target.caret?.textBefore
        var after = target.caret?.textAfter
        // A context captured before the previous insertion into the same window has not seen that text yet
        // (a take started while the last one was still processing). After a Return the field may have been
        // submitted and cleared, so its old caret text means nothing.
        if let last = lastInsertion, let capturedAt = target.capturedAt, capturedAt < last.at,
           last.pid == target.pid, last.windowTitle == target.windowTitle {
            if last.pressedEnter {
                before = nil
                after = nil
            } else if let captured = before {
                before = captured + last.text
            }
        }
        let assume = assumePrecedingWord(target)
        return SpacingFit(text: SmartSpacing.fit(text, before: before, after: after, protectedTerms: protectedTerms(),
                                                 assumePrecedingWord: assume),
                          before: before, after: after, assumePrecedingWord: assume, fitted: true)
    }

    /// The previous insertion went to the same window, ended in a word, and no key or click happened since.
    private func assumePrecedingWord(_ target: InsertTarget) -> Bool {
        guard let last = lastInsertion, last.pid == target.pid, last.windowTitle == target.windowTitle,
              !last.pressedEnter, last.text.last.map({ !$0.isWhitespace }) == true
        else { return false }
        return activityCount() == last.activity
    }

    private func remember(_ target: InsertTarget, _ request: InsertionRequest, fit: SpacingFit,
                          method: InsertionRecord.Method, provider: TransientTextProvider?, pressedEnter: Bool,
                          at date: Date) {
        insertionCount += 1
        lastInsertion = InsertionRecord(serial: insertionCount, takeID: request.takeID, pid: target.pid,
                                        windowTitle: target.windowTitle, bundleID: target.bundleID,
                                        traits: target.traits, text: fit.text, caretBefore: fit.before,
                                        caretAfter: fit.after, assumedPrecedingWord: fit.assumePrecedingWord,
                                        fitted: fit.fitted, method: method, provider: provider,
                                        pressedEnter: pressedEnter, activity: activityCount(), at: date,
                                        uptime: ProcessInfo.processInfo.systemUptime)
    }
}

/// Yapnip's own last insertion, in memory only: where it went, what it put there, the caret text the spacing was
/// fitted to, and the activity count at that moment. Nothing the user typed is kept beyond that caret text.
struct InsertionRecord {
    enum Method { case paste, accessibility, returnOnly }

    /// Grows with every insertion, so a later one is always told apart from this one.
    let serial: Int
    let takeID: TakeID?
    let pid: pid_t
    let windowTitle: String?
    let bundleID: String?
    let traits: TargetTraits
    /// What went into the field, after smart spacing.
    let text: String
    let caretBefore: String?
    let caretAfter: String?
    let assumedPrecedingWord: Bool
    /// False when the text went in as given (Command Mode, a replacement).
    let fitted: Bool
    let method: Method
    /// Reports whether the target read the pasted text; nil for AX insertions and Return alone.
    let provider: TransientTextProvider?
    let pressedEnter: Bool
    let activity: Int
    let at: Date
    let uptime: TimeInterval

    /// The target asked the pasteboard for the text, so the paste happened.
    var targetRead: Bool { provider?.readUptime != nil }
}

/// Text after smart spacing and the caret context it was fitted to.
private struct SpacingFit {
    var text: String
    var before: String?
    var after: String?
    var assumePrecedingWord = false
    var fitted = false
}

/// Where the text goes now. When focus moved to another app since key-down, the key-down caret no longer applies.
private struct InsertTarget {
    var pid: pid_t
    var bundleID: String?
    var traits: TargetTraits
    var windowTitle: String?
    var caret: CaretContext?
    var capturedAt: Date?

    @MainActor
    init(_ context: DictationContext?) {
        let front = NSWorkspace.shared.frontmostApplication
        let frontPID = front?.processIdentifier ?? 0
        if let context, context.target.pid > 0, frontPID == 0 || frontPID == context.target.pid {
            pid = context.target.pid
            bundleID = context.target.bundleID
            traits = context.target.traits
            windowTitle = context.target.windowTitle
            caret = context.caret
            capturedAt = context.capturedAt
        } else {
            pid = frontPID
            bundleID = front?.bundleIdentifier
            traits = RunningAppTraits.traits(front)
        }
    }
}
