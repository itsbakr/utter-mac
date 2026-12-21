import SwiftUI
import UtterCore
import UtterUI

/// History: binds `HistoryStore`, the dictionary, the player and the coordinator's actions to the History page.
/// Reloads when a take settles (`refreshToken`), follows the toolbar search, and acts on deep links.
struct HistoryScreen: View {
    let context: HubContext
    @State private var model = HistoryScreenModel()

    var body: some View {
        Group {
            if model.loaded {
                HistoryPage(data: model.data, selection: $model.selection, filter: $model.filter,
                            playback: model.player.state, actions: actions, search: search)
            } else {
                Color.clear.hubPage("History", subtitle: "Loading takes", search: search, scrolls: false)
            }
        }
        .task(id: context.hub.refreshToken) {
            model.attach(context)
            await model.reload()
            if let reveal = context.hub.consumeHistoryReveal() { await model.reveal(reveal.takeID) }
        }
        .onChange(of: context.hub.historyReveal) { _, reveal in
            guard reveal != nil, model.loaded, let request = context.hub.consumeHistoryReveal() else { return }
            Task { await model.reveal(request.takeID) }
        }
        .onChange(of: context.hub.searchTexts[.history] ?? "", initial: true) { _, text in model.setQuery(text) }
        .onDisappear { model.player.stop() }
    }

    private var search: HubPageSearch {
        HubPageSearch(text: context.hub.searchText(for: .history), prompt: HubSection.history.searchPrompt ?? "Search")
    }

    private var actions: HistoryActions {
        HistoryActions(
            copy: { context.copyTake($0) },
            copySpoken: { model.copySpoken($0) },
            insertAgain: { context.insertAtCaret($0) },
            cleanAgain: { model.cleanAgain($0, style: $1) },
            retryFromAudio: { model.retryFromAudio($0, model: $1) },
            teach: { model.teach(term: $0, heardAs: $1) },
            delete: { model.delete($0) },
            showInFinder: { model.showInFinder($0) },
            loadMore: { model.loadMore() },
            togglePlay: { model.player.toggle() },
            seek: { model.player.seek($0) },
            setRate: { model.player.setRate($0) },
            open: { context.hub.open($0) },
            revealHandled: { model.revealHandled() },
            clearSearch: { model.clearSearch() })
    }
}
