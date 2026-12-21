import SwiftUI
import UtterCore
import UtterUI

/// Notetaker: binds the meeting store and the meeting coordinator to the Notetaker page. Reloads when a meeting
/// changes (`MeetingModel.listToken`) and on the Hub's refresh token, follows the toolbar search, polls the
/// permissions while the setup card shows, and passes the live meter while notes are taken or the test runs.
struct NotetakerScreen: View {
    let context: HubContext
    @State private var model = NotetakerScreenModel()

    /// What a reload follows.
    private struct ReloadKey: Equatable {
        var refresh: Int
        var list: Int
        var available: Bool?
    }

    var body: some View {
        let meeting = context.model.meeting
        NotetakerPage(state: model.state(context), actions: model.actions(context),
                      search: HubPageSearch(text: context.hub.searchText(for: .notetaker),
                                            prompt: HubSection.notetaker.searchPrompt ?? "Search meetings"),
                      meter: model.meter(context))
            .task(id: ReloadKey(refresh: context.hub.refreshToken, list: meeting.listToken,
                                available: meeting.available)) {
                model.attach(context)
                await model.reload(refresh: context.hub.refreshToken)
            }
            .task {
                model.attach(context)
                await model.pollSetup(context)
            }
            .onChange(of: context.hub.searchTexts[.notetaker] ?? "", initial: true) { _, text in model.setQuery(text) }
            .onDisappear { model.commitDelete() }
    }
}
