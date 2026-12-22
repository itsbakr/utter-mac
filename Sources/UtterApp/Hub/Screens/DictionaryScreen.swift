import AppKit
import SwiftUI
import UtterCore
import UtterUI

/// Dictionary: binds `LexiconStore`, `LearnedStore` and the Teach Yapnip miner to the Dictionary page, and owns the
/// file panels. Reloads on the Hub's refresh token (after takes and dictionary changes) and when a window becomes
/// key, so an edit to dictionary.json in a text editor shows up.
struct DictionaryScreen: View {
    let context: HubContext
    @State private var model = DictionaryScreenModel()

    var body: some View {
        @Bindable var model = model
        DictionaryPage(data: model.data, actions: actions,
                       search: HubPageSearch(text: context.hub.searchText(for: .dictionary), prompt: "Search words"),
                       importReview: $model.importReview)
            .task(id: context.hub.refreshToken) { await model.reload(context) }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
                model.reloadEntries(context)
            }
            .fileImporter(isPresented: Binding(get: { model.fileImport != nil }, set: { if !$0 { model.fileImport = nil } }),
                          allowedContentTypes: model.fileImport?.contentTypes ?? [.commaSeparatedText, .json, .plainText]) { result in
                model.fileImport = nil
                if case .success(let url) = result { model.importFile(at: url, context: context) }
            }
            .fileExporter(isPresented: Binding(get: { model.export != nil }, set: { if !$0 { model.export = nil } }),
                          document: model.export?.document,
                          contentType: model.export?.kind.contentType ?? .json,
                          defaultFilename: model.export.map { DictionaryExport.fileName($0.kind, appName: AppIdentity.name) }) { result in
                model.exportFinished(result)
            }
    }

    private var actions: DictionaryActions {
        let model = model
        let context = context
        return DictionaryActions(
            save: { model.save($0, context: context) },
            setStarred: { model.setStarred($0, $1, context: context) },
            delete: { model.delete($0, context: context) },
            acceptSuggestion: { model.accept($0, context: context) },
            dismissSuggestion: { model.dismiss($0, context: context) },
            showDismissedAgain: { model.showDismissedAgain(context: context) },
            importWisprFlow: { model.importWisprFlow(context: context) },
            importFile: { model.fileImport = DictionaryScreenModel.FileImportRequest(kind: $0) },
            applyImport: { model.applyImport($0, entries: $1, snippets: $2, context: context) },
            export: { model.export($0, context: context) },
            revealInFinder: { model.revealInFinder(context: context) },
            copyWords: { model.copy($0) },
            open: { context.hub.open($0) })
    }
}
