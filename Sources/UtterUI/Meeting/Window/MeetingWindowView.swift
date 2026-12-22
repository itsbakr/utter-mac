import SwiftUI
import UtterCore

/// The meeting window's content (NOTETAKER.md 7.2, SPEC 14.16). The toolbar row holds the live controls (the red
/// dot, the timer, the You and Them meters, mic mute, Pause, Stop) or, after Stop, the length, the status chip, Copy,
/// Export and the overflow menu. Below it: the editable title and meta line, the most urgent banner, the tabs (My
/// thoughts, Transcript, Summary) in one tactile card, the Ask bar with its answers sheet, and the footer.
///
/// `editor` is My thoughts' text view, supplied by the app (a plain AppKit text view, so dictation pastes into it
/// like any app, autosaved by the app). It stays in place, hidden, on the other tabs, so its undo history and cursor
/// survive and Insert can put an answer at that cursor. Renders pass a drawn stand-in, and draw the toolbar row and
/// traffic lights themselves. Only the toolbar status reads `meter`, so the 15 Hz levels redraw nothing else.
/// Closing the window never stops the recording; the app hosts it like the note editor, with the toolbar bridged
/// into the window's unified toolbar.
public struct MeetingWindowView<Editor: View>: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubRenderMode) private var renderMode
    let state: MeetingWindowState
    let actions: MeetingWindowActions
    let meter: MeetingLiveMeter
    let editor: Editor
    @State private var summaryDraft: String?
    @State private var askDraft = ""
    @State private var skillIndex = 0
    @State private var answersOpened: String?
    @State private var answersClosed: String?
    @FocusState private var askFocused: Bool

    public init(state: MeetingWindowState, actions: MeetingWindowActions = .init(), meter: MeetingLiveMeter,
                @ViewBuilder editor: () -> Editor) {
        self.state = state
        self.actions = actions
        self.meter = meter
        self.editor = editor()
    }

    public var body: some View {
        if renderMode {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    TrafficLights().padding(.trailing, 10)
                    MeetingWindowToolbarLeading(header: state.header, meter: meter)
                    Spacer(minLength: 8)
                    MeetingWindowToolbarTrailing(header: state.header, actions: actions)
                }
                .padding(.leading, 16)
                .padding(.trailing, 14)
                .frame(height: MeetingWindowLayout.toolbarHeight)
                content
            }
        } else {
            content
                .toolbar {
                    ToolbarItem(placement: .navigation) {
                        MeetingWindowToolbarLeading(header: state.header, meter: meter)
                    }
                    .sharedBackgroundVisibility(.hidden)
                    ToolbarItem(placement: .primaryAction) {
                        MeetingWindowToolbarTrailing(header: state.header, actions: actions)
                    }
                    .sharedBackgroundVisibility(.hidden)
                }
                .navigationTitle(state.header.title)
                .background(HubCanvas().ignoresSafeArea())
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            MeetingWindowTitleBlock(header: state.header, now: state.now, rename: actions.rename)
                .padding(.horizontal, 10)
            if let banner = MeetingWindowText.shownBanner(state.banners) {
                MeetingWindowBannerView(banner: banner, action: actions.banner)
                    .padding(.top, 12)
                    .transition(.opacity)
                    .id(banner.id)
            }
            if state.thoughts.saveFailed {
                Label("My thoughts couldn’t be saved. \(AppIdentity.name) will try again.", systemImage: "exclamationmark.triangle.fill")
                    .font(HubFont.callout)
                    .foregroundStyle(p.warn)
                    .padding(.top, 8)
            }
            tabsRow.padding(.top, 12)
            tabCard.padding(.top, 10)
            MeetingWindowAskBar(ask: state.ask, actions: actions, draft: $askDraft, skillIndex: $skillIndex,
                                focused: $askFocused, answersClosed: answersClosedButPresent,
                                openAnswers: openAnswers)
                .padding(.top, 10)
            footer.padding(.top, 8)
        }
        .padding(.horizontal, MeetingWindowLayout.inset)
        .padding(.top, renderMode ? 0 : 4)
        .padding(.bottom, 10)
        .animation(.easeOut(duration: 0.2), value: state.banners.first?.id)
    }

    // MARK: Tabs

    private var tabsRow: some View {
        ViewThatFits(in: .horizontal) {
            tabsRow(symbols: true, behind: MeetingWindowText.behind(seconds: state.header.transcriptBehindSeconds))
            tabsRow(symbols: false, behind: MeetingWindowText.behind(seconds: state.header.transcriptBehindSeconds, short: true))
            tabsRow(symbols: false, behind: nil)
        }
    }

    private func tabsRow(symbols: Bool, behind: String?) -> some View {
        HStack(spacing: 10) {
            HubSegmented("Meeting view", selection: Binding(get: { state.tab }, set: { actions.selectTab($0) }),
                         segments: MeetingTab.allCases.map {
                             HubSegment($0, $0.title, symbol: symbols ? MeetingWindowText.tabSymbol($0) : nil)
                         })
            Spacer(minLength: 8)
            if let behind {
                HStack(spacing: 5) {
                    Image(systemName: "clock.arrow.circlepath").font(.system(size: 10, weight: .semibold))
                        .accessibilityHidden(true)
                    Text(behind).monospacedDigit()
                }
                .font(HubFont.subheadlineMedium)
                .foregroundStyle(p.text3)
                .fixedSize()
                .help("Seconds of speech not in the transcript yet; it catches up on its own")
            }
            tabControls
        }
        .padding(.horizontal, 2)
    }

    @ViewBuilder
    private var tabControls: some View {
        switch state.tab {
        case .thoughts:
            if state.thoughts.enhancing {
                HStack(spacing: 6) {
                    MeetingWindowSpinner(size: 11)
                    Text("Filling in your notes").font(HubFont.subheadlineMedium).foregroundStyle(p.text3)
                }
                .fixedSize()
                .accessibilityElement(children: .combine)
            }
            if state.thoughts.canShowEnhanced {
                HStack(spacing: 7) {
                    Text("Enhanced").font(HubFont.calloutMedium).foregroundStyle(p.text2)
                    HubSwitch("Enhanced", isOn: Binding(get: { state.thoughts.showEnhanced },
                                                        set: { actions.setShowEnhanced($0) }))
                }
                .fixedSize()
                .help("Shows \(AppIdentity.name)'s additions under your lines, each with the time it comes from")
            }
        case .transcript:
            EmptyView()
        case .summary:
            if case .ready = state.summary.phase, summaryDraft == nil {
                Button { summaryDraft = MeetingWindowText.editableSummary(state.summary) } label: {
                    HubButtonLabel("Edit", symbol: "pencil")
                }
                .buttonStyle(.hub(.bordered, compact: true))
                .help("Edit the summary as Markdown; your edit is never replaced by automatic updates")
                Button(action: actions.regenerateSummary) { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.hubIcon(size: 26))
                    .help("Regenerate the summary; the current one stays until the new one is ready")
                    .accessibilityLabel("Regenerate summary")
            }
        }
    }

    // MARK: The tab card

    /// My thoughts' editor shows on its tab unless Enhanced is on; elsewhere it stays in place, hidden.
    private var editorShown: Bool {
        state.tab == .thoughts && !(state.thoughts.canShowEnhanced && state.thoughts.showEnhanced)
    }

    private var tabCard: some View {
        ZStack(alignment: .topLeading) {
            editor
                .padding(.horizontal, 24)
                .padding(.top, 18)
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .opacity(editorShown ? 1 : 0)
                .allowsHitTesting(editorShown)
                .disabled(!editorShown)
                .accessibilityHidden(!editorShown)
            switch state.tab {
            case .thoughts:
                if !editorShown {
                    MeetingWindowThoughtsEnhanced(thoughts: state.thoughts, audioKept: state.header.audioKept,
                                                  actions: actions)
                }
            case .transcript:
                MeetingWindowTranscriptTab(transcript: state.transcript, jump: state.jump,
                                           audioKept: state.header.audioKept, actions: actions)
            case .summary:
                MeetingWindowSummaryTab(summary: state.summary, live: state.header.phase.isLive,
                                        audioKept: state.header.audioKept, actions: actions, draft: $summaryDraft)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: HubRadius.card, style: .continuous))
        .background(CardBackground())
        .overlay(alignment: .bottom) { sheet }
    }

    // MARK: Over the bottom of the tab: the skills menu, else the answers

    private var skillMatches: [MeetingSkillItem] {
        askFocused ? MeetingWindowText.skillMatches(askDraft, skills: state.ask.skills) : []
    }

    private var answersShown: Bool {
        MeetingWindowText.showsAnswers(newest: state.ask.cards.last, suggestions: state.ask.suggestions, now: state.now,
                                       opened: answersOpened, closed: answersClosed)
    }

    private var answersClosedButPresent: Bool {
        !answersShown && MeetingWindowText.answersKey(newest: state.ask.cards.last, suggestions: state.ask.suggestions) != nil
    }

    @ViewBuilder
    private var sheet: some View {
        let matches = skillMatches
        if !matches.isEmpty {
            MeetingWindowSkillsMenu(skills: matches, highlighted: min(skillIndex, matches.count - 1)) { skill in
                askDraft = MeetingWindowText.lineAfterPicking(skill)
                askFocused = true
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .transition(.opacity)
        } else if answersShown {
            MeetingWindowAnswersSheet(ask: state.ask, audioKept: state.header.audioKept, actions: actions,
                                      close: closeAnswers)
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
                .transition(.opacity)
        }
    }

    private func openAnswers() {
        let key = MeetingWindowText.answersKey(newest: state.ask.cards.last, suggestions: state.ask.suggestions)
        answersOpened = key
        answersClosed = nil
    }

    private func closeAnswers() {
        answersClosed = MeetingWindowText.answersKey(newest: state.ask.cards.last, suggestions: state.ask.suggestions)
        answersOpened = nil
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "lock.fill").font(.system(size: 8.5, weight: .semibold)).accessibilityHidden(true)
                Text(MeetingWindowText.footer(state.footer))
            }
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine)
            if state.playingAudio {
                Button(action: actions.stopPlaying) { HubButtonLabel("Stop playing", symbol: "stop.fill") }
                    .buttonStyle(.hub(.bordered, compact: true))
                    .help("Stop playing meeting audio (Space)")
            }
        }
        .font(HubFont.subheadline)
        .foregroundStyle(p.text3)
        .lineLimit(1)
        .frame(maxWidth: .infinity)
    }
}
