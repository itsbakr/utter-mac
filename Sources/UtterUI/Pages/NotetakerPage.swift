import SwiftUI
import UtterCore

/// Notetaker (NOTETAKER.md 7.1): the plate hero with Start notes, the meeting chord and the offer switch (or the
/// meeting being recorded with Stop), replaced by the setup card until both sides were heard once; meetings by
/// day with their status; the Groq budget for meetings; Up next when a calendar is available; search across
/// meetings from the toolbar; and Undo after a delete.
///
/// Value driven like every Hub page: `state` comes from the store and the recorder, everything with a side effect
/// goes out through `actions`, and `meter` carries the live levels and time while notes are taken or the setup
/// test runs (only the bars, meters and timer read it).
public struct NotetakerPage: View {
    let state: NotetakerPageState
    let actions: NotetakerActions
    let search: HubPageSearch?
    let meter: MeetingLiveMeter?

    public init(state: NotetakerPageState, actions: NotetakerActions = .init(), search: HubPageSearch? = nil,
                meter: MeetingLiveMeter? = nil) {
        self.state = state
        self.actions = actions
        self.search = search
        self.meter = meter
    }

    public var body: some View {
        NotetakerPageLayout(state: state, actions: actions, meter: meter)
            .hubPage(NotetakerPageText.title, subtitle: NotetakerPageText.subtitle, search: search)
            // Outside the page's scroll view, so the bar stays at the bottom of the window
            .overlay(alignment: .bottom) {
                if let deleted = state.deletedMeeting {
                    NotetakerPageUndoBar(meeting: deleted, actions: actions)
                        .padding(.bottom, 14)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .id(deleted.id)
                }
            }
            .animation(.easeOut(duration: 0.25), value: state.deletedMeeting?.id)
    }
}

/// Two columns (DESIGN 4): the hero (188 high) or the setup card above the meetings, beside a 330 column (300 on
/// narrow windows) with the Groq budget and Up next. Search results take the whole left column. The page fills
/// the window and the meetings and the results scroll inside their cards; the page itself scrolls only when a
/// short window cannot fit the setup card above the meetings.
struct NotetakerPageLayout: View {
    @Environment(\.hubViewport) private var viewport
    let state: NotetakerPageState
    let actions: NotetakerActions
    let meter: MeetingLiveMeter?
    /// The setup card's height, measured, for the page height.
    @State private var setupHeight: CGFloat = 0

    /// The meetings card never gets shorter than this under the setup card.
    static let minimumListHeight: CGFloat = 150

    var body: some View {
        let setup = NotetakerPageText.showsSetup(state) ? state.setup : nil
        let canStart = NotetakerPageText.canStartNotes(state)
        let needed = setup != nil && state.search == nil ? setupHeight + HubSpace.cardGap + Self.minimumListHeight : 0
        HStack(alignment: .top, spacing: HubSpace.cardGap) {
            VStack(spacing: HubSpace.cardGap) {
                if let search = state.search {
                    NotetakerPageSearchResults(search: search, now: state.now, actions: actions)
                } else {
                    if let setup {
                        NotetakerPageSetupCard(setup: setup, actions: actions, meter: meter)
                            .fixedSize(horizontal: false, vertical: true)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { setupHeight = $0 }
                    } else {
                        NotetakerPageHero(hero: state.hero, canStart: canStart, now: state.now, actions: actions, meter: meter)
                            .frame(height: NotetakerPageHero.height)
                    }
                    NotetakerPageMeetingsCard(state: state, actions: actions)
                        .frame(minHeight: Self.minimumListHeight, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            VStack(spacing: HubSpace.cardGap) {
                NotetakerPageBudgetCard(budget: state.budget, now: state.now, speechStatus: state.speechStatus) {
                    actions.open(.settings(.notetaker))
                }
                NotetakerPageCalendarCard(calendar: state.calendar, now: state.now, canStart: canStart, actions: actions)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: viewport.isNarrow ? 300 : 330)
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(height: max(viewport.height, needed), alignment: .top)
    }
}
