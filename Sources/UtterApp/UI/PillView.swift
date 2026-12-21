import SwiftUI
import UtterCore
import UtterUI

/// What the pill shows. `PillController` derives it from `AppModel.phase` and sizes the panel to fit it.
enum PillContent: Equatable {
    /// The resting bar (SPEC 10.1): collapsed, or hovered with its actions.
    case resting(RestingBarState)
    case listening(command: Bool, selectionLength: Int?, quotaWarning: Bool)
    case locked(command: Bool, quotaWarning: Bool)
    case processing(PipelineStage, command: Bool)
    case notice(Notice)
    /// Notes are being taken and no take runs (SPEC 14.16).
    case meeting(MeetingPillState)
    /// A Notetaker notice: a voice command's answer, the cap warning, the one-time dictation hint.
    case meetingNotice(MeetingPillNotice)

    var isResting: Bool {
        if case .resting = self { return true }
        return false
    }
}

/// Callbacks from the pill to its controller.
struct PillHandlers {
    var stop: () -> Void
    var cancel: () -> Void
    var undo: (TakeID) -> Void
    var openNotice: (Notice) -> Void
    var dragChanged: () -> Void
    var dragEnded: () -> Void
    var startHandsFree: () -> Void
    var newNote: () -> Void
    var undoCleanup: () -> Void
    var resume: () -> Void
    /// The meeting pill's click (open the notes) and its Pause, Mute and Stop.
    var meeting: MeetingPillActions
    var openMeetingNotice: (MeetingPillNotice) -> Void
}

/// The pill in the Warm style (DESIGN 8.19, 8.20): one ink in both appearances, white-to-peach level bars, the
/// plate for Command Mode, and the resting bar. The visuals live in UtterUI (`PillCapsule`, `RestingBar`) so
/// Settings and the render tool draw the same pill; this view feeds them the live level and timer.
struct PillView: View {
    /// Transparent margin around the capsule so its two shadows are not clipped by the panel.
    static let margin: CGFloat = 16

    let content: PillContent
    let model: AppModel
    let handlers: PillHandlers

    var body: some View {
        Group {
            switch content {
            case .resting(let state):
                RestingBar(state, onDictate: handlers.startHandsFree, onNewNote: handlers.newNote,
                           onUndoCleanup: handlers.undoCleanup, onResume: handlers.resume)
                    .frame(height: state.hovered ? 34 : 8)
            case let .listening(command, selectionLength, quotaWarning):
                LivePill(look: command ? .command(selection: selectionLength, quotaWarning: quotaWarning)
                                       : .listening(quotaWarning: quotaWarning),
                         model: model, timed: false, handlers: handlers)
            case let .locked(command, quotaWarning):
                LivePill(look: .locked(command: command, quotaWarning: quotaWarning), model: model, timed: true,
                         handlers: handlers)
            case let .processing(stage, command):
                PillCapsule(.working(Self.work(stage), command: command))
            case let .notice(notice):
                PillCapsule(.notice(symbol: notice.kind.symbol, tone: notice.kind.pillTone, message: notice.message,
                                    undo: notice.undoTakeID != nil, opens: notice.kind.opensWindow, problem: notice.kind.isProblem),
                            onUndo: { if let id = notice.undoTakeID { handlers.undo(id) } })
                    .contentShape(Capsule())
                    .onTapGesture { handlers.openNotice(notice) }
                    .help(notice.kind.opensWindow ? "Click to open \(AppIdentity.name)" : "")
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(notice.message)
            case let .meeting(state):
                MeetingPillView(state: state, meter: model.meeting.meter, actions: handlers.meeting)
            case let .meetingNotice(notice):
                PillCapsule(.notice(symbol: notice.symbol, tone: notice.tone, message: notice.message, undo: false,
                                    opens: notice.action != .none, problem: notice.problem))
                    .contentShape(Capsule())
                    .onTapGesture { handlers.openMeetingNotice(notice) }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(notice.message)
                    .accessibilityAddTraits(notice.action != .none ? .isButton : [])
            }
        }
        .padding(Self.margin)
        .fixedSize()
        .hubTheme()
        .gesture(
            DragGesture(minimumDistance: 3)
                .onChanged { _ in handlers.dragChanged() }
                .onEnded { _ in handlers.dragEnded() }
        )
    }

    private static func work(_ stage: PipelineStage) -> PillWork {
        switch stage {
        case .transcribing: .transcribing
        case .cleaning: .cleaning
        case .inserting: .inserting
        }
    }
}

/// The pill while recording: keeps the five newest input levels (newest first) for the bars, and the elapsed
/// time while hands-free. The timer only runs in the locked state.
private struct LivePill: View {
    let look: PillLook
    let model: AppModel
    let timed: Bool
    let handlers: PillHandlers
    @State private var recent = [Float](repeating: 0, count: 5)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if timed {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    capsule(elapsed: context.date.timeIntervalSince(model.recordingStartedAt ?? context.date))
                }
            } else {
                capsule(elapsed: 0)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.09), value: recent)
        .onChange(of: model.level) { _, level in
            recent.insert(level, at: 0)
            recent.removeLast()
        }
    }

    private func capsule(elapsed: Double) -> some View {
        PillCapsule(look, levels: recent, elapsed: elapsed, onStop: handlers.stop, onCancel: handlers.cancel)
            .help(model.inputDeviceName.map { "Recording from \($0)" } ?? "")
    }
}

extension NoticeKind {
    /// Problems get the amber edge; everything else is informational.
    var isProblem: Bool {
        switch self {
        case .cleanupFallback, .speechRateLimited, .offlineSaved, .failed, .missingKey, .needsPermission,
             .commandFailed, .noAudioInput, .secureInputCopied, .micSwitched:
            true
        default:
            false
        }
    }

    /// Notices whose click opens Settings or History.
    var opensWindow: Bool {
        switch self {
        case .missingKey, .needsPermission, .failed, .offlineSaved, .speechRateLimited, .recovered: true
        default: false
        }
    }

    var symbol: String {
        switch self {
        case .cancelled: "xmark.circle.fill"
        case .noSpeech: "mic.slash"
        case .noAudioInput, .micSwitched: "mic.badge.xmark"
        case .cleanupFallback: "gauge.with.dots.needle.67percent"
        case .speechRateLimited: "hourglass"
        case .noTextField, .copied, .recovered: "doc.on.clipboard"
        case .secureInputCopied: "lock.shield"
        case .passwordField: "lock.fill"
        case .appDenylisted: "hand.raised.fill"
        case .offlineSaved: "wifi.slash"
        case .failed, .commandFailed: "exclamationmark.triangle.fill"
        case .selectionTooLong: "text.badge.xmark"
        case .capWarning: "timer"
        case .missingKey: "key.fill"
        case .needsPermission: "hand.raised.circle"
        case .cleanupUndone: "arrow.uturn.backward"
        case .rawCopied: "doc.on.clipboard"
        }
    }

    /// The symbol colour (DESIGN 2.8): done in green, problems in amber, the rest in lilac.
    var pillTone: PillNoticeTone {
        switch self {
        case .copied, .recovered, .cleanupUndone, .rawCopied: .good
        case .failed, .commandFailed, .missingKey, .needsPermission: .danger
        case .cleanupFallback, .speechRateLimited, .offlineSaved, .noAudioInput, .micSwitched, .secureInputCopied,
             .capWarning: .warn
        default: .info
        }
    }
}
