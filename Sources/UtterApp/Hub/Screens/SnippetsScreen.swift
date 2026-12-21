import AppKit
import SwiftUI
import UtterCore
import UtterUI

/// Snippets: binds `LexiconStore` and the month's uses from `HistoryStore` to the Snippets page, and owns the file
/// panels. Reloads on the Hub's refresh token (after takes and snippet changes) and when a window becomes key, so
/// an edit to snippets.json in a text editor shows up.
struct SnippetsScreen: View {
    let context: HubContext
    @State private var model = SnippetsScreenModel()

    var body: some View {
        @Bindable var model = model
        SnippetsPage(data: model.data, actions: actions,
                     search: HubPageSearch(text: context.hub.searchText(for: .snippets), prompt: "Search snippets"),
                     importReview: $model.importReview)
            .task(id: context.hub.refreshToken) { await model.reload(context) }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
                model.reloadSnippets(context)
            }
            .fileImporter(isPresented: Binding(get: { model.fileImport != nil }, set: { if !$0 { model.fileImport = nil } }),
                          allowedContentTypes: model.fileImport?.contentTypes ?? [.commaSeparatedText, .json]) { result in
                model.fileImport = nil
                if case .success(let url) = result { model.importFile(at: url, context: context) }
            }
            .fileExporter(isPresented: Binding(get: { model.export != nil }, set: { if !$0 { model.export = nil } }),
                          document: model.export, contentType: .json,
                          defaultFilename: "\(AppIdentity.name) snippets.json") { result in
                model.exportFinished(result)
            }
    }

    private var actions: SnippetsActions {
        let model = model
        let context = context
        return SnippetsActions(
            save: { model.save($0, context: context) },
            add: { model.add($0, context: context) },
            delete: { model.delete($0, context: context) },
            copyText: { model.copy($0) },
            importWisprFlow: { model.importWisprFlow(context: context) },
            importFile: { model.fileImport = SnippetsScreenModel.FileImportRequest(kind: $0) },
            importDropped: { model.importFile(at: $0, context: context) },
            applyImport: { model.applyImport($0, choice: $1, context: context) },
            exportJSON: { model.exportJSON(context: context) },
            revealInFinder: { model.revealInFinder(context: context) },
            setHeroDismissed: { model.setHeroDismissed($0) })
    }
}
