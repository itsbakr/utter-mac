import SwiftUI
import UtterCore

// The pill and the resting bar in the Warm style (DESIGN 2.8, 8.19, 8.20). Value driven: the app's pill panel feeds
// them live levels and the elapsed time; Settings and the render tool draw them from fixed values.

/// What the pill is busy with after key up.
public enum PillWork: Sendable, Equatable {
    case transcribing, cleaning, inserting
}

/// The colour of a notice symbol: done, problem, neutral (DESIGN 2.8).
public enum PillNoticeTone: Sendable, Equatable {
    case good, warn, info, danger

    var color: Color {
        switch self {
        case .good: HubPillInk.good
        case .warn: HubPillInk.warn
        case .info: HubPillInk.info
        case .danger: Color(hex: 0xFF9C8F)
        }
    }
}

/// One state of the pill (DESIGN 8.19).
public enum PillLook: Sendable, Equatable {
    case listening(quotaWarning: Bool)
    /// Command Mode while held: the selection size when there is one.
    case command(selection: Int?, quotaWarning: Bool)
    /// Hands-free: bars, the elapsed time, stop and cancel.
    case locked(command: Bool, quotaWarning: Bool)
    case working(PillWork, command: Bool)
    /// One line; `undo` adds the Undo capsule, `opens` a chevron (a click opens something), `problem` the amber edge.
    case notice(symbol: String, tone: PillNoticeTone, message: String, undo: Bool, opens: Bool, problem: Bool)

    var isCommand: Bool {
        switch self {
        case .command: true
        case .locked(let command, _), .working(_, let command): command
        default: false
        }
    }
}

/// The pill: a 34 high ink capsule (the plate for Command Mode) holding the state's content. `levels` are the
/// recent input levels, newest first, 0 to 1; `elapsed` is the hands-free time in seconds.
public struct PillCapsule: View {
    let look: PillLook
    let levels: [Float]
    let elapsed: Double
    let onStop: () -> Void
    let onCancel: () -> Void
    let onUndo: () -> Void

    public init(_ look: PillLook, levels: [Float] = PillLevelBars.sample, elapsed: Double = 0,
                onStop: @escaping () -> Void = {}, onCancel: @escaping () -> Void = {}, onUndo: @escaping () -> Void = {}) {
        self.look = look
        self.levels = levels
        self.elapsed = elapsed
        self.onStop = onStop
        self.onCancel = onCancel
        self.onUndo = onUndo
    }

    public var body: some View {
        content
            .frame(height: 34)
            .hubPill(warning: isProblem, command: look.isCommand)
            .fixedSize()
    }

    private var isProblem: Bool {
        if case .notice(_, _, _, _, _, let problem) = look { return problem }
        return false
    }

    @ViewBuilder private var content: some View {
        switch look {
        case .listening(let quotaWarning):
            HStack(spacing: 8) {
                PillLevelBars(levels: levels)
                if quotaWarning { QuotaGlyph() }
            }
            .padding(.horizontal, 16)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(quotaWarning ? "Listening. Groq quota is low" : "Listening")
        case let .command(selection, quotaWarning):
            HStack(spacing: 8) {
                Image(systemName: "wand.and.stars").font(.system(size: 11, weight: .bold))
                Text("Command").font(.system(size: 12, weight: .semibold))
                if let selection, selection > 0 {
                    Text(HubFormat.count(selection, "character", "characters"))
                        .font(.system(size: 11, weight: .medium)).monospacedDigit()
                        .foregroundStyle(Color.white.opacity(0.92))
                }
                PillLevelBars(levels: levels, count: 7, height: 16)
                if quotaWarning { QuotaGlyph() }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(selection.map { "Command Mode, \(HubFormat.count($0, "character", "characters")) selected" }
                                ?? "Command Mode, listening")
        case let .locked(command, quotaWarning):
            HStack(spacing: 9) {
                Image(systemName: "lock.fill").font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(command ? Color.white.opacity(0.85) : HubPillInk.text2)
                if command {
                    Text("Command").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                }
                PillLevelBars(levels: levels, count: command ? 7 : 9, height: command ? 16 : 18)
                Text(Self.clock(elapsed)).font(.system(size: 12, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(HubPillInk.text)
                    .accessibilityLabel(Self.spoken(elapsed))
                if quotaWarning { QuotaGlyph() }
                HStack(spacing: 5) {
                    PillRoundButton(kind: .stop, help: "Stop and insert", action: onStop)
                    PillRoundButton(kind: .cancel, help: "Cancel", action: onCancel)
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, 6)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(command ? "Command Mode, hands-free" : "Recording hands-free")
        case let .working(work, command):
            HStack(spacing: 7) {
                switch work {
                case .transcribing:
                    Image(systemName: "waveform").font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(command ? Color.white : HubPillInk.info)
                        .modifier(SymbolMotion(variable: true))
                case .cleaning, .inserting:
                    Image(systemName: "sparkles").font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(command ? Color.white : HubBrand.peach)
                        .modifier(SymbolMotion(variable: false))
                }
                PillSheenText(text: Self.workTitle(work, command: command))
            }
            .padding(.horizontal, 15)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Self.workTitle(work, command: command))
        case let .notice(symbol, tone, message, undo, opens, _):
            HStack(spacing: 8) {
                Image(systemName: symbol).font(.system(size: 12, weight: .bold)).foregroundStyle(tone.color)
                    .accessibilityHidden(true)
                Text(message).font(.system(size: 12, weight: .medium)).foregroundStyle(HubPillInk.text)
                    .lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: 380, alignment: .leading)
                if opens {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(HubPillInk.text2)
                        .accessibilityHidden(true)
                }
                if undo {
                    Button(action: onUndo) {
                        Text("Undo").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 10).frame(height: 22)
                            .background(Capsule().fill(Color.white.opacity(0.14)))
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.75))
                            .frame(minHeight: 28)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Undo")
                }
            }
            .padding(.leading, 13)
            .padding(.trailing, undo ? 6 : 14)
        }
    }

    nonisolated static func workTitle(_ work: PillWork, command: Bool) -> String {
        switch work {
        case .transcribing: "Transcribing"
        case .cleaning: command ? "Working" : "Cleaning"
        case .inserting: "Inserting"
        }
    }

    /// "1:24".
    nonisolated static func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    /// "1 minute 24 seconds".
    nonisolated static func spoken(_ seconds: Double) -> String {
        Duration.seconds(max(0, Int(seconds))).formatted(.units(allowed: [.minutes, .seconds], width: .wide))
    }
}

/// Nine level bars (seven in Command Mode), 3 wide with 2.5 gaps, in the white-to-peach voice gradient. The newest
/// level sits in the middle and older ones ripple outward.
public struct PillLevelBars: View {
    /// A still frame for previews: a voice mid-word.
    public static let sample: [Float] = [1.0, 0.82, 0.62, 0.45, 0.28]

    let levels: [Float]
    let count: Int
    let height: CGFloat

    public init(levels: [Float], count: Int = 9, height: CGFloat = 18) {
        self.levels = levels
        self.count = count
        self.height = height
    }

    public var body: some View {
        HStack(spacing: 2.5) {
            ForEach(0..<count, id: \.self) { index in
                Capsule()
                    .fill(LinearGradient(colors: HubBrand.voiceBar, startPoint: .top, endPoint: .bottom))
                    .frame(width: 3, height: barHeight(index))
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }

    private func barHeight(_ index: Int) -> CGFloat {
        let middle = count / 2
        let distance = abs(index - middle)
        let level = distance < levels.count ? CGFloat(min(max(levels[distance], 0), 1)) : 0
        return max(3, 3 + (height - 3) * level * (1 - 0.12 * CGFloat(distance)))
    }
}

/// The amber gauge shown while Groq's quota is low or cooling down.
private struct QuotaGlyph: View {
    var body: some View {
        Image(systemName: "gauge.with.dots.needle.67percent")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(HubPillInk.warn)
            .help("Groq quota is low or cooling down: cleanup runs only when needed")
            .accessibilityLabel("Quota warning")
    }
}

/// The 22 pt round buttons inside the pill, drawn inside a 28 pt hit area. Stop is the one warm control.
private struct PillRoundButton: View {
    enum Kind { case stop, cancel }

    let kind: Kind
    let help: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            ZStack {
                switch kind {
                case .stop:
                    Circle().fill(LinearGradient(colors: [HubPillInk.stopTop, HubBrand.peach], startPoint: .top, endPoint: .bottom))
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous).fill(HubPillInk.stopSquare).frame(width: 7.5, height: 7.5)
                case .cancel:
                    Circle().fill(Color.white.opacity(hovered ? 0.2 : 0.12))
                    Image(systemName: "xmark").font(.system(size: 9.5, weight: .bold)).foregroundStyle(Color.white.opacity(0.82))
                }
            }
            .overlay(Circle().strokeBorder(Color.white.opacity(kind == .stop ? 0.45 : 0.10), lineWidth: 0.75))
            .frame(width: 22, height: 22)
            .frame(width: 28, height: 28)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// A label being worked on: a white-to-lilac sheen that sweeps left to right every 1.2 s in the app; still in renders
/// and with Reduce Motion.
struct PillSheenText: View {
    @Environment(\.hubRenderMode) private var renderMode
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let text: String
    @State private var phase: CGFloat = 0

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(LinearGradient(colors: [Color.white.opacity(0.95), Color(hex: 0xD9CFFF), Color.white.opacity(0.65)],
                                            startPoint: .leading, endPoint: .trailing))
            .overlay {
                if !renderMode && !reduceMotion {
                    GeometryReader { proxy in
                        LinearGradient(colors: [.clear, .white.opacity(0.75), .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: proxy.size.width * 0.6)
                            .offset(x: (phase * 1.6 - 0.6) * proxy.size.width)
                    }
                    .mask(Text(text).font(.system(size: 12, weight: .semibold)))
                    .allowsHitTesting(false)
                }
            }
            .onAppear {
                guard !renderMode && !reduceMotion else { return }
                withAnimation(.linear(duration: 1.2).repeatForever(autoreverses: false)) { phase = 1 }
            }
    }
}

/// `.variableColor` on the waveform and `.pulse` on the sparkles while the app runs; none in renders or with
/// Reduce Motion.
private struct SymbolMotion: ViewModifier {
    @Environment(\.hubRenderMode) private var renderMode
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let variable: Bool

    func body(content: Content) -> some View {
        if renderMode || reduceMotion {
            content
        } else if variable {
            content.symbolEffect(.variableColor.iterative)
        } else {
            content.symbolEffect(.pulse)
        }
    }
}

// MARK: - Resting bar

/// The resting bar's state (DESIGN 8.20).
public struct RestingBarState: Sendable, Equatable {
    public var hovered: Bool
    /// A click starts a hands-free take; otherwise the bar points at the trigger key only.
    public var clickToDictate: Bool
    public var paused: Bool
    /// "Add to resting bar" (Scratchpad) is on: the hovered bar has a New note button.
    public var newNote: Bool
    /// A cleaned take can be put back as said: the hovered bar offers Undo cleanup in place of the key hint.
    public var undoCleanup: Bool
    public var triggerKey: String
    public var triggerSide: String?
    /// Inside Hub cards: no key hint, so the bar never overflows its preview.
    public var compact: Bool

    public init(hovered: Bool = false, clickToDictate: Bool = true, paused: Bool = false, newNote: Bool = false,
                undoCleanup: Bool = false, triggerKey: String = "⌥", triggerSide: String? = "right", compact: Bool = false) {
        self.hovered = hovered
        self.clickToDictate = clickToDictate
        self.paused = paused
        self.newNote = newNote
        self.undoCleanup = undoCleanup
        self.triggerKey = triggerKey
        self.triggerSide = triggerSide
        self.compact = compact
    }

    /// The bar as VoiceOver reads it.
    public var accessibilityLabel: String {
        if paused { return "\(AppIdentity.name) is paused" }
        return clickToDictate ? "\(AppIdentity.name). Click to dictate hands-free" : "\(AppIdentity.name). Hold the trigger key to dictate"
    }
}

/// The resting bar: at rest a 40 x 8 ink capsule with the icon's bars as a short white-to-peach line; hovered a
/// 34 high pill with Click to dictate, the key hint or Undo cleanup, and the New note button.
public struct RestingBar: View {
    @Environment(\.hubPalette) private var p
    let state: RestingBarState
    let onDictate: () -> Void
    let onNewNote: () -> Void
    let onUndoCleanup: () -> Void
    let onResume: () -> Void

    public init(_ state: RestingBarState, onDictate: @escaping () -> Void = {}, onNewNote: @escaping () -> Void = {},
                onUndoCleanup: @escaping () -> Void = {}, onResume: @escaping () -> Void = {}) {
        self.state = state
        self.onDictate = onDictate
        self.onNewNote = onNewNote
        self.onUndoCleanup = onUndoCleanup
        self.onResume = onResume
    }

    public var body: some View {
        if state.hovered {
            expanded
                .frame(height: 34)
                .hubPill()
                .fixedSize()
                .accessibilityElement(children: .contain)
                .accessibilityLabel(state.accessibilityLabel)
        } else {
            Capsule()
                .fill(LinearGradient(colors: [HubPillInk.top, HubPillInk.base], startPoint: .top, endPoint: .bottom))
                .overlay(
                    Capsule().fill(LinearGradient(colors: [.white.opacity(0.9), HubBrand.peach], startPoint: .leading, endPoint: .trailing))
                        .frame(width: 14, height: 2)
                )
                .overlay(Capsule().strokeBorder(HubPillInk.stroke.opacity(p.isDark ? 0.6 : 0.35), lineWidth: 0.75))
                .frame(width: 40, height: 8)
                .opacity(0.78)
                .shadow(color: Color(hex: 0x120E22, alpha: p.isDark ? 0.5 : 0.25), radius: 4, y: 2)
                .accessibilityElement()
                .accessibilityLabel(state.accessibilityLabel)
        }
    }

    @ViewBuilder private var expanded: some View {
        if state.paused {
            HStack(spacing: 8) {
                Image(systemName: "pause.fill").font(.system(size: 10, weight: .bold)).foregroundStyle(HubPillInk.warn)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.white.opacity(0.10)))
                Text("\(AppIdentity.name) is paused").font(.system(size: 12, weight: .semibold)).foregroundStyle(HubPillInk.text)
                Button(action: onResume) {
                    Text("Resume").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 10).frame(height: 22)
                        .background(Capsule().fill(Color.white.opacity(0.14)))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.75))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.leading, 5)
            .padding(.trailing, 6)
        } else {
            HStack(spacing: 8) {
                if state.clickToDictate {
                    Button(action: onDictate) { dictateLabel }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Start dictating")
                } else {
                    dictateLabel
                }
                if !state.compact && !state.undoCleanup {
                    HStack(spacing: 4) {
                        if state.clickToDictate {
                            Text("or hold").font(.system(size: 11, weight: .medium)).foregroundStyle(HubPillInk.text2)
                        }
                        KeyCap(state.triggerKey, detail: state.triggerSide, compact: true, onPlate: true)
                    }
                    .accessibilityElement(children: .combine)
                }
                if state.undoCleanup || state.newNote {
                    Rectangle().fill(Color.white.opacity(0.16)).frame(width: 1, height: 16)
                }
                if state.undoCleanup {
                    Button(action: onUndoCleanup) {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.uturn.backward").font(.system(size: 9.5, weight: .bold))
                            Text("Undo cleanup").font(.system(size: 11.5, weight: .semibold))
                        }
                        .foregroundStyle(Color(hex: 0xFFC9B8))
                        .padding(.horizontal, 9).frame(height: 22)
                        .background(Capsule().fill(HubBrand.peach.opacity(0.16)))
                        .overlay(Capsule().strokeBorder(HubBrand.peach.opacity(0.30), lineWidth: 0.75))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Put back what you said in place of the cleaned text")
                    .accessibilityLabel("Undo cleanup")
                }
                if state.newNote {
                    RestingBarNoteButton(action: onNewNote)
                }
            }
            .padding(.leading, 5)
            .padding(.trailing, state.newNote || state.undoCleanup ? 6 : 12)
        }
    }

    private var dictateLabel: some View {
        HStack(spacing: 8) {
            ZStack {
                Circle().fill(LinearGradient(colors: [HubPillInk.commandTop, HubPillInk.commandBase], startPoint: .top, endPoint: .bottom))
                Circle().strokeBorder(Color.white.opacity(0.35), lineWidth: 0.75)
                Image(systemName: "mic.fill").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
            }
            .frame(width: 24, height: 24)
            Text(state.clickToDictate ? "Click to dictate" : "Hold to dictate")
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(HubPillInk.text)
                .fixedSize()
        }
        .contentShape(Capsule())
    }
}

// MARK: - Desktop previews

/// The desktop behind pill previews (DESIGN 2.9): lilac to peach in light, plum to rose in dark, one step lighter
/// than the canvas so the ink pill still separates.
public enum PillWallpaper {
    public static func gradient(dark: Bool) -> LinearGradient {
        LinearGradient(colors: dark ? [Color(hex: 0x3A3163), Color(hex: 0x272038), Color(hex: 0x3D2934)]
                                    : [Color(hex: 0xDCD3FF), Color(hex: 0xF3E9F6), Color(hex: 0xFFE1D4)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// A sliver of desktop: wallpaper and a window of text lines, with the space above the Dock where the pill floats.
struct PillDesktopSlice: View {
    @Environment(\.hubPalette) private var p
    var lineWidth: CGFloat = 180
    var bottomSpace: CGFloat = 60

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: HubRadius.well, style: .continuous)
        ZStack(alignment: .top) {
            shape.fill(PillWallpaper.gradient(dark: p.isDark))
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(p.isDark ? Color(hex: 0x2E2A3A) : Color.white.opacity(0.92))
                .overlay(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 4) {
                            ForEach([0xFF5F57, 0xFEBC2E, 0x28C840] as [UInt32], id: \.self) { c in
                                Circle().fill(Color(hex: c)).frame(width: 5, height: 5)
                            }
                        }
                        ForEach([0.85, 0.65, 0.75], id: \.self) { w in
                            Capsule().fill(p.isDark ? Color.white.opacity(0.16) : Color(hex: 0x16122E, alpha: 0.12))
                                .frame(width: lineWidth * w, height: 4)
                        }
                    }
                    .padding(9)
                }
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(p.isDark ? Color.white.opacity(0.08) : Color(hex: 0x6B4A2B, alpha: 0.08), lineWidth: 1))
                .padding(.horizontal, 18)
                .padding(.top, 12)
                .padding(.bottom, bottomSpace)
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(p.hairline, lineWidth: 1))
        .accessibilityHidden(true)
    }
}

/// Every pill state and the resting bar over a small desktop (DESIGN 10.15), for the render tool.
public struct PillStatesSheet: View {
    @Environment(\.hubPalette) private var p

    public static let size = CGSize(width: 1180, height: 780)

    public init() {}

    public var body: some View {
        ZStack(alignment: .topLeading) {
            HubCanvas()
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Pill and resting bar").font(HubFont.title).foregroundStyle(p.text)
                    Text("Bottom centre of the active screen, 12 pt above the Dock · never takes focus · the same ink in light and dark")
                        .font(HubFont.subheadlineMedium).foregroundStyle(p.text3)
                }
                .frame(height: 44)
                .padding(.top, 20)
                .padding(.horizontal, 28)

                VStack(spacing: 16) {
                    HStack(spacing: 16) {
                        scene("Listening", "Hold ⌥ right; the bars follow your voice") { PillCapsule(.listening(quotaWarning: false)) }
                        scene("Command Mode", "⇧ with ⌥ right; the plate tint and the selection size") {
                            PillCapsule(.command(selection: 212, quotaWarning: false))
                        }
                        scene("Hands-free", "Double-tap to lock; stop pastes, × cancels") {
                            PillCapsule(.locked(command: false, quotaWarning: false), elapsed: 84)
                        }
                    }
                    HStack(spacing: 16) {
                        scene("Transcribing", "After key up, while Whisper runs") { PillCapsule(.working(.transcribing, command: false)) }
                        scene("Cleaning", "While cleanup writes, under a second") { PillCapsule(.working(.cleaning, command: false)) }
                        scene("Notice with Undo", "A cancelled take keeps its audio for 5 s") {
                            PillCapsule(.notice(symbol: "xmark.circle.fill", tone: .info, message: "Cancelled", undo: true,
                                                opens: false, problem: false))
                        }
                        scene("Problem notice", "Amber edge; a click opens the take") {
                            PillCapsule(.notice(symbol: "wifi.slash", tone: .warn, message: "Offline, saved for retry",
                                                undo: false, opens: true, problem: true))
                        }
                    }
                    HStack(spacing: 16) {
                        scene("Resting bar", "Idle, only when the bar is on; no timers run") { RestingBar(RestingBarState()) }
                        scene("Resting bar, hovered", "Click for a hands-free take, or start a note") {
                            RestingBar(RestingBarState(hovered: true, newNote: true))
                        }
                        scene("After a cleaned take", "Undo cleanup for 30 s; the key hint gives way") {
                            RestingBar(RestingBarState(hovered: true, undoCleanup: true))
                        }
                    }
                }
                .padding(.top, 14)
                .padding(.horizontal, 28)
                .padding(.bottom, 24)
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }

    private func scene<Pill: View>(_ title: String, _ caption: String, @ViewBuilder pill: () -> Pill) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            PillDesktopSlice()
                .overlay(alignment: .bottom) { pill().padding(.bottom, 14) }
                .frame(maxWidth: .infinity)
                .frame(height: 132)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(HubFont.headline).foregroundStyle(p.text)
                Text(caption).font(HubFont.subheadline).foregroundStyle(p.text3).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 4)
            .padding(.top, 10)
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(CardBackground(radius: HubRadius.card))
    }
}
