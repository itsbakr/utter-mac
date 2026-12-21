import Foundation
import SwiftUI
import UtterCore
import UtterUI

extension RenderFixture {
    /// Snippets: nine synthetic photo club shortcuts with their uses, "print checklist" selected. The
    /// month's uses are the fixture snippets' own (the fixture history records no snippet uses).
    /// `UTTER_RENDER_SNIPPETS` draws one proof instead: empty, min, search, dismissed, problem, editor, editor-new,
    /// sentence or import.
    func snippetsPage() async -> AnyView {
        if let proof = ProcessInfo.processInfo.environment["UTTER_RENDER_SNIPPETS"],
           let view = snippetsProof("proof-snippets-\(proof)") {
            return view
        }
        return AnyView(SnippetsPage(data: snippetsData(), search: snippetsSearch(""),
                                    selectedSnippetID: SnippetsFixtureRows.selectedID))
    }

    func snippetsData(snippets: [Snippet]? = nil, heroDismissed: Bool = false, problem: String? = nil) -> SnippetsPageData {
        let rows = snippets ?? SnippetsFixtureRows.snippets(now: now, calendar: calendar)
        return SnippetsPageData(now: now, snippets: rows, usesThisMonth: rows.reduce(0) { $0 + $1.useCount },
                                heroDismissed: heroDismissed, wisprFlowFound: true, problem: problem)
    }

    func snippetsSearch(_ text: String) -> HubPageSearch {
        HubPageSearch(text: .constant(text), prompt: "Search snippets")
    }

    /// Proofs: the minimum window, the first run, a search with no match, the hero closed, an unreadable file, the
    /// editor (editing, adding, a sentence) and the import review, each drawn over the page.
    func snippetsProofJobs(sidebar: HubSidebarData) -> [RenderJob] {
        var jobs: [RenderJob] = []
        for name in ["proof-snippets-min", "proof-snippets-empty", "proof-snippets-search", "proof-snippets-dismissed",
                     "proof-snippets-problem", "proof-snippets-editor", "proof-snippets-editor-new",
                     "proof-snippets-sentence", "proof-snippets-import"] {
            guard let view = snippetsProof(name) else { continue }
            var sidebar = sidebar
            if name == "proof-snippets-empty" { sidebar.snippets = 0 }
            let size = name == "proof-snippets-min" ? HubLayout.minimumWindow : HubLayout.defaultWindow
            jobs.append(RenderJob(name: name, size: size, section: .snippets, sidebar: sidebar, view: view))
        }
        return jobs
    }

    func snippetsProof(_ name: String) -> AnyView? {
        let search = snippetsSearch("")
        let rows = SnippetsFixtureRows.snippets(now: now, calendar: calendar)
        let page = SnippetsPage(data: snippetsData(), search: search, selectedSnippetID: SnippetsFixtureRows.selectedID)
        switch name {
        case "proof-snippets-min":
            // Run through the render job at the minimum size, or drawn in the top-left of the default window
            return AnyView(page)
        case "proof-snippets-min-frame":
            let size = CGSize(width: HubLayout.minimumWindow.width - HubLayout.sidebarWidth, height: HubLayout.minimumWindow.height)
            return AnyView(page.frame(width: size.width, height: size.height)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading))
        case "proof-snippets-empty":
            return AnyView(SnippetsPage(data: snippetsData(snippets: []), search: search))
        case "proof-snippets-search":
            return AnyView(SnippetsPage(data: snippetsData(), search: snippetsSearch("deploy")))
        case "proof-snippets-dismissed":
            return AnyView(SnippetsPage(data: snippetsData(heroDismissed: true), search: search,
                                        selectedSnippetID: SnippetsFixtureRows.selectedID))
        case "proof-snippets-problem":
            return AnyView(SnippetsPage(data: snippetsData(problem: "snippets.json: wrong value at snippets[4].expansion"),
                                        search: search))
        case "proof-snippets-editor":
            let session = rows.first { $0.trigger == "session notes" } ?? rows[0]
            return AnyView(SnippetSheetOverPage(page: page) {
                SnippetSheetPreview.editor(draft: SnippetEditorDraft(session), snippets: rows, now: now)
            })
        case "proof-snippets-editor-new":
            let draft = SnippetEditorDraft(trigger: "inbox", expansion: "Thanks for your entry. The gallery opens at {time}.")
            return AnyView(SnippetSheetOverPage(page: page) {
                SnippetSheetPreview.editor(draft: draft, snippets: rows, now: now)
            })
        case "proof-snippets-sentence":
            let paste = rows.first { $0.trigger == "share a photo" } ?? rows[0]
            return AnyView(SnippetSheetOverPage(page: page) {
                SnippetSheetPreview.editor(draft: SnippetEditorDraft(paste), snippets: rows, now: now, tryMode: .custom,
                                           tryText: "please share a photo before the next class")
            })
        case "proof-snippets-import":
            let batch = SnippetImport.Batch(snippets: SnippetsFixtureRows.imported, skipped: 1)
            let plan = SnippetImport.plan(batch, into: rows)
            let review = SnippetImportReview(source: .wisprFlow, plan: plan)
            return AnyView(SnippetSheetOverPage(page: page) {
                SnippetSheetPreview.importReview(review)
            })
        default:
            return nil
        }
    }
}

/// A sheet as macOS draws it: the page dimmed behind, the sheet hanging from the top edge with a shadow.
private struct SnippetSheetOverPage<Page: View, Sheet: View>: View {
    @Environment(\.hubPalette) private var p
    let page: Page
    let sheet: Sheet

    init(page: Page, @ViewBuilder sheet: () -> Sheet) {
        self.page = page
        self.sheet = sheet()
    }

    var body: some View {
        ZStack(alignment: .top) {
            page
            Color.black.opacity(p.isDark ? 0.30 : 0.12).allowsHitTesting(false)
            sheet
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(p.isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.12), lineWidth: 1))
                .shadow(color: .black.opacity(p.isDark ? 0.5 : 0.22), radius: 24, y: 12)
                .padding(.top, 36)
        }
    }
}

/// Synthetic snippets: photo show tasks and example.org addresses. None are the user's.
enum SnippetsFixtureRows {
    static let selectedID = id(3)

    static func id(_ n: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-4000-a000-%012d", n)) ?? UUID()
    }

    private struct Row {
        var trigger: String
        var expansion: String
        var uses: Int
        /// Days before the fixture's today and the hour; nil was never used.
        var lastUsed: (days: Int, hour: Int)?
    }

    /// In the order they were added.
    private static let rows: [Row] = [
        Row(trigger: "club inbox", expansion: "studio@example.org", uses: 2, lastUsed: (2, 10)),
        Row(trigger: "gallery link", expansion: "https://example.org/gallery", uses: 15, lastUsed: (0, 14)),
        Row(trigger: "print checklist",
            expansion: "Check the size and margins, then print one copy on matte paper. Label the back with the title and date.",
            uses: 9, lastUsed: (0, 13)),
        Row(trigger: "photo walk", expansion: "Meet at the library entrance at 10 on Saturday. Any camera will do, including a phone.",
            uses: 6, lastUsed: (1, 15)),
        Row(trigger: "session notes", expansion: "{date} at {time}\nLocation\nLight\nCamera settings", uses: 5, lastUsed: (1, 9)),
        Row(trigger: "share a photo", expansion: "Upload your favorite shot here: {clipboard}", uses: 3, lastUsed: (2, 11)),
        Row(trigger: "club sign off", expansion: "See you at the next show!\nHarborlight Photo Club", uses: 2, lastUsed: (3, 17)),
        Row(trigger: "studio hours", expansion: "The studio is open from noon to six on weekends.", uses: 1, lastUsed: (5, 16)),
        Row(trigger: "class reminder", expansion: "Bring your camera, a charged battery and a blank memory card.", uses: 0, lastUsed: nil),
    ]

    static func snippets(now: Date, calendar: Calendar) -> [Snippet] {
        let today = calendar.startOfDay(for: now)
        return rows.enumerated().map { index, row in
            let lastUsed = row.lastUsed.flatMap { used in
                calendar.date(byAdding: .day, value: -used.days, to: today)
                    .flatMap { calendar.date(bySettingHour: used.hour, minute: 20, second: 0, of: $0) }
            }
            return Snippet(id: id(index + 1), trigger: row.trigger, expansion: row.expansion, useCount: row.uses, lastUsed: lastUsed)
        }
    }

    /// What a Wispr Flow import might hold: new prompts, one trigger the user has with other text, one exact match.
    static let imported: [Snippet] = [
        Snippet(trigger: "ask for feedback", expansion: "Which picture would you put on the cover?"),
        Snippet(trigger: "print order", expansion: "Two copies on glossy paper, please."),
        Snippet(trigger: "gallery link", expansion: "https://example.org/exhibit"),
        Snippet(trigger: "club inbox", expansion: "studio@example.org"),
    ]
}
