import SwiftUI
import UtterCore

/// The state line under the brand: a dot and a word (DESIGN 8.6).
public struct HubStatus: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case ready, busy, paused, attention }

    public var kind: Kind
    public var label: String

    public init(_ kind: Kind, _ label: String) {
        self.kind = kind
        self.label = label
    }

    public static let ready = HubStatus(.ready, "Ready")
}

/// A problem the talk card shows instead of the talk hint: a missing permission or Groq key.
public struct HubProblem: Sendable, Equatable {
    public var title: String
    public var detail: String
    public var route: HubRoute

    public init(_ title: String, detail: String, route: HubRoute) {
        self.title = title
        self.detail = detail
        self.route = route
    }
}

/// Everything the sidebar shows, as plain values (DESIGN 8.6).
public struct HubSidebarData: Sendable, Equatable {
    public var status: HubStatus
    /// Takes on the local day; History shows "4 today", nothing at zero.
    public var historyToday: Int
    public var dictionaryWords: Int
    /// Teach Yapnip suggestions waiting; shown with the dictionary size.
    public var dictionarySuggestions: Int
    public var snippets: Int
    public var scratchpadNotes: Int
    /// The trigger keycap: "⌥" with "right", "left" or nothing for either side.
    public var triggerKey: String
    public var triggerSide: String?
    public var microphoneName: String
    /// The larger share of the Groq day's limits used, 0 to 1.
    public var groqShare: Double
    public var problem: HubProblem?
    /// Notes are being taken: the Notetaker row shows a red dot.
    public var meetingRecording: Bool
    /// Meetings whose transcript is still coming; Notetaker shows "2 transcribing".
    public var meetingsTranscribing: Int

    public init(status: HubStatus = .ready, historyToday: Int = 0, dictionaryWords: Int = 0, dictionarySuggestions: Int = 0,
                snippets: Int = 0, scratchpadNotes: Int = 0, triggerKey: String = "⌥", triggerSide: String? = "right",
                microphoneName: String = "System microphone", groqShare: Double = 0, problem: HubProblem? = nil,
                meetingRecording: Bool = false, meetingsTranscribing: Int = 0) {
        self.status = status
        self.historyToday = historyToday
        self.dictionaryWords = dictionaryWords
        self.dictionarySuggestions = dictionarySuggestions
        self.snippets = snippets
        self.scratchpadNotes = scratchpadNotes
        self.triggerKey = triggerKey
        self.triggerSide = triggerSide
        self.microphoneName = microphoneName
        self.groqShare = groqShare
        self.problem = problem
        self.meetingRecording = meetingRecording
        self.meetingsTranscribing = meetingsTranscribing
    }

    /// The trailing badge of a sidebar row; nil shows none (a zero count shows no badge).
    public func badge(for section: HubSection) -> String? {
        switch section {
        case .history: historyToday > 0 ? "\(historyToday.formatted()) today" : nil
        case .notetaker: meetingsTranscribing > 0 ? "\(meetingsTranscribing.formatted()) transcribing" : nil
        case .dictionary:
            switch (dictionaryWords, dictionarySuggestions) {
            case (_, 1...): "\(dictionarySuggestions.formatted()) new · \(dictionaryWords.formatted())"
            case (1..., _): dictionaryWords.formatted()
            default: nil
            }
        case .snippets: snippets > 0 ? snippets.formatted() : nil
        case .scratchpad: scratchpadNotes > 0 ? scratchpadNotes.formatted() : nil
        default: nil
        }
    }

    /// The badge for a row short of room, so the page name keeps its line: the count alone ("1" for
    /// "1 transcribing", "4" for "4 today", "2 new" for the dictionary). VoiceOver still reads the whole badge.
    public func compactBadge(for section: HubSection) -> String? {
        switch section {
        case .history: historyToday > 0 ? historyToday.formatted() : nil
        case .notetaker: meetingsTranscribing > 0 ? meetingsTranscribing.formatted() : nil
        case .dictionary where dictionarySuggestions > 0: "\(dictionarySuggestions.formatted()) new"
        default: badge(for: section)
        }
    }

    /// The red recording dot, on the Notetaker row while notes are being taken.
    public func showsRecordingDot(for section: HubSection) -> Bool {
        section == .notetaker && meetingRecording
    }

    /// "Groq 6% used": never 0% once anything was used.
    public var groqUsedText: String {
        let percent = groqShare <= 0 ? 0 : max(1, Int((groqShare * 100).rounded()))
        return "Groq \(percent)% used"
    }
}

/// App icon 40, "Yapnip" and the status dot with its word.
public struct SidebarBrandRow: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubBrandIcon) private var brandIcon
    let status: HubStatus

    public init(status: HubStatus) {
        self.status = status
    }

    public var body: some View {
        HStack(spacing: 10) {
            Group {
                if let brandIcon {
                    Image(nsImage: brandIcon).resizable().interpolation(.high)
                } else {
                    PlateMark(size: 32)
                }
            }
            .frame(width: 40, height: 40)
            .padding(-4)
            .shadow(color: HubBrand.plateShadow.opacity(0.25), radius: 4, y: 2)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(AppIdentity.name).font(.system(size: 15, weight: .bold)).foregroundStyle(p.text)
                HStack(spacing: 5) {
                    Circle().fill(dotColor).frame(width: 6, height: 6)
                        .overlay(Circle().stroke(dotColor.opacity(0.25), lineWidth: 3))
                    Text(status.label).font(HubFont.subheadlineMedium).foregroundStyle(p.text2).lineLimit(1)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(AppIdentity.name), \(status.label)")
    }

    private var dotColor: Color {
        switch status.kind {
        case .ready: p.good
        case .busy: p.accent
        case .paused: p.seriesOther
        case .attention: p.warn
        }
    }
}

/// The label of a sidebar row: icon tile 22 and the page name, 13 medium (semibold when selected).
public struct SidebarRowLabel: View {
    @Environment(\.hubPalette) private var p
    let section: HubSection
    let selected: Bool

    public init(_ section: HubSection, selected: Bool) {
        self.section = section
        self.selected = selected
    }

    public var body: some View {
        Label {
            Text(section.title)
                .font(.system(size: 13, weight: selected ? .semibold : .medium))
                .foregroundStyle(p.text)
        } icon: {
            IconTile(section.symbol, tile: section.tile, size: 22, glyph: 11)
        }
        .labelStyle(SidebarLabelStyle())
    }
}

private struct SidebarLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 10) {
            configuration.icon
            configuration.title
        }
    }
}

/// The sidebar footer: how to talk and the live status, the microphone and Groq use (DESIGN 8.6). With a
/// problem it turns into a warning that opens the fix.
public struct TalkCard: View {
    @Environment(\.hubPalette) private var p
    let data: HubSidebarData
    let onProblem: (HubRoute) -> Void

    public init(data: HubSidebarData, onProblem: @escaping (HubRoute) -> Void = { _ in }) {
        self.data = data
        self.onProblem = onProblem
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let problem = data.problem {
                Button { onProblem(problem.route) } label: {
                    HStack(spacing: 10) {
                        IconTile("exclamationmark.triangle.fill", tile: .amber, size: 34, glyph: 15)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(problem.title).font(HubFont.subheadlineSemibold).foregroundStyle(p.text)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(problem.detail).font(HubFont.subheadline).foregroundStyle(p.warnText)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(problem.detail)
            } else {
                HStack(spacing: 10) {
                    PlateMark(size: 34)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 4) {
                            Text("Hold").font(HubFont.subheadlineMedium).foregroundStyle(p.text)
                            KeyCap(data.triggerKey, detail: data.triggerSide, compact: true)
                            Text("to talk").font(HubFont.subheadlineMedium).foregroundStyle(p.text)
                        }
                        Text("Release to paste").font(HubFont.subheadline).foregroundStyle(p.text3)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Hold \(KeyNames.spoken(data.triggerKey)) \(data.triggerSide ?? "") to talk, release to paste")
            }
            HubDivider().padding(.vertical, 10)
            HStack(spacing: 5) {
                Image(systemName: "mic.fill").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(p.text3)
                    .accessibilityHidden(true)
                Text(data.microphoneName).font(HubFont.subheadline).foregroundStyle(p.text2).lineLimit(1)
                Spacer(minLength: 4)
                Text(data.groqUsedText).font(HubFont.subheadline).monospacedDigit().foregroundStyle(p.text2).lineLimit(1)
                    .layoutPriority(1)
            }
            .accessibilityElement(children: .combine)
            HubMeter(data.groqShare, height: 4, color: p.good, minFill: 8)
                .padding(.top, 6)
                .accessibilityHidden(true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: HubRadius.well, style: .continuous)
                .fill(p.isDark ? Color(hex: 0x2A2432) : Color.white.opacity(0.78))
                .shadow(color: p.isDark ? .clear : Color(hex: 0x6A4426, alpha: 0.06), radius: 6, y: 2)
        )
        .overlay(RoundedRectangle(cornerRadius: HubRadius.well, style: .continuous).strokeBorder(p.hairline, lineWidth: 1))
    }
}

/// The app sidebar (DESIGN 8.6, 7): the brand on top, the page rows with the raised selection, Settings and the
/// talk card pinned to the bottom. The split view gives it its floating panel and the window buttons; the rows
/// are the same views the renders draw.
public struct HubSidebarList: View {
    @Binding var selection: HubSection
    let data: HubSidebarData
    let onProblem: (HubRoute) -> Void

    public init(selection: Binding<HubSection>, data: HubSidebarData, onProblem: @escaping (HubRoute) -> Void) {
        _selection = selection
        self.data = data
        self.onProblem = onProblem
    }

    public var body: some View {
        SidebarContent(selection: $selection, data: data, onProblem: onProblem, brandTop: 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(SidebarPanelBackground(floating: false).ignoresSafeArea())
    }
}

/// The sidebar drawn as a static panel, for renders: the app's sidebar content with the floating panel and
/// traffic lights drawn in.
public struct HubSidebarStatic: View {
    let selection: HubSection
    let data: HubSidebarData

    public init(selection: HubSection, data: HubSidebarData) {
        self.selection = selection
        self.data = data
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TrafficLights()
                .padding(.leading, 14)
                .padding(.top, 14)
            SidebarContent(selection: .constant(selection), data: data, onProblem: { _ in }, brandTop: 20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(SidebarPanelBackground())
    }
}

/// Brand, Home, Insights, History, Notetaker, "Library" with its four pages, Settings at the bottom, then the talk
/// card.
/// The rows are buttons on the raised selection (DESIGN 6), so the app and the renders look the same. While the
/// rows have keyboard focus (a click or Tab gives it), the up and down arrows move the selection and the
/// selected row's edge turns accent.
struct SidebarContent: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var selection: HubSection
    let data: HubSidebarData
    let onProblem: (HubRoute) -> Void
    let brandTop: CGFloat
    @FocusState private var focused: Bool
    @Namespace private var selectionSpace

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SidebarBrandRow(status: data.status)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, brandTop)
                .padding(.bottom, 16)
            VStack(alignment: .leading, spacing: 0) {
                VStack(spacing: 2) {
                    ForEach(HubSection.main) { row($0) }
                }
                Eyebrow("Library")
                    .padding(.leading, 18)
                    .padding(.top, 18)
                    .padding(.bottom, 6)
                    .accessibilityAddTraits(.isHeader)
                VStack(spacing: 2) {
                    ForEach(HubSection.library) { row($0) }
                }
                Spacer(minLength: 8)
                row(.settings).padding(.bottom, 10)
            }
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
            .onMoveCommand(perform: move)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Pages")
            TalkCard(data: data, onProblem: onProblem)
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
        }
    }

    private func row(_ section: HubSection) -> some View {
        SidebarRow(section: section, badge: data.badge(for: section), compactBadge: data.compactBadge(for: section),
                   recording: data.showsRecordingDot(for: section), selected: section == selection, focused: focused,
                   selectionSpace: selectionSpace) {
            focused = true
            select(section)
        }
    }

    private func move(_ direction: MoveCommandDirection) {
        let order = HubSection.allCases
        guard let at = order.firstIndex(of: selection) else { return }
        let next = direction == .up ? at - 1 : direction == .down ? at + 1 : at
        if next != at, order.indices.contains(next) { select(order[next]) }
    }

    /// The selection background slides to the new row (DESIGN 11), or jumps under Reduce Motion.
    private func select(_ section: HubSection) {
        guard section != selection else { return }
        withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.85)) { selection = section }
    }
}

/// A sidebar row: icon tile 22, the page name and its trailing count in 11 medium `text3`, 34 high, on the raised
/// selection when selected; a red dot while notes are being taken. The name always keeps one line: a badge that does
/// not fit beside it gives way to its compact form. VoiceOver reads the name, the count as its value and the selected
/// state.
private struct SidebarRow: View {
    @Environment(\.hubPalette) private var p
    let section: HubSection
    let badge: String?
    let compactBadge: String?
    let recording: Bool
    let selected: Bool
    let focused: Bool
    let selectionSpace: Namespace.ID
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                SidebarRowLabel(section, selected: selected)
                    .lineLimit(1)
                    .fixedSize()
                    .layoutPriority(1)
                Spacer(minLength: 4)
                if recording {
                    Circle().fill(Color.red).frame(width: 7, height: 7).accessibilityHidden(true)
                }
                if let badge {
                    ViewThatFits(in: .horizontal) {
                        badgeText(badge)
                        if let compactBadge, compactBadge != badge { badgeText(compactBadge) }
                    }
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 34)
            .background {
                if selected {
                    RaisedSelectionBackground()
                        .overlay {
                            if focused {
                                RoundedRectangle(cornerRadius: HubRadius.row, style: .continuous)
                                    .strokeBorder(p.accent.opacity(0.6), lineWidth: 1.5)
                            }
                        }
                        .matchedGeometryEffect(id: "selection", in: selectionSpace)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(section.title)
        .accessibilityValue([recording ? "Taking notes" : nil, badge].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private func badgeText(_ text: String) -> some View {
        Text(text).font(HubFont.subheadlineMedium).monospacedDigit().foregroundStyle(p.text3).lineLimit(1)
    }
}

/// Window buttons, drawn only in renders; the app gets them from the system.
struct TrafficLights: View {
    var body: some View {
        HStack(spacing: 8) {
            light(0xFF5F57, 0xE0443E)
            light(0xFEBC2E, 0xDEA123)
            light(0x28C840, 0x1AAB29)
        }
        .accessibilityHidden(true)
    }

    private func light(_ fill: UInt32, _ edge: UInt32) -> some View {
        Circle().fill(Color(hex: fill))
            .overlay(Circle().strokeBorder(Color(hex: edge), lineWidth: 0.5))
            .frame(width: 12, height: 12)
    }
}
