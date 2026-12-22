import SwiftUI
import UtterCore
import UtterUI

extension RenderFixture {
    /// Dictionary: Synthetic words (the sidebar's count), two Teach Yapnip suggestions, the fix count read from
    /// the fixture history through `HistoryStore.insights`, as the app does. One word is selected.
    func dictionaryPage() async -> AnyView {
        AnyView(DictionaryPage(data: await dictionaryData(), search: HubPageSearch(text: .constant(""), prompt: "Search words"),
                               selectedWordID: DictionaryFixtureWords.selectedID))
    }

    func dictionaryData(entries: [DictionaryEntry]? = nil, suggestions: [LearnSuggestion]? = nil,
                        teachState: TeachUtterState = .ready, problem: String? = nil) async -> DictionaryPageData {
        let fixes = await store.insights(range: .allTime, typingWPM: Self.typingWPM, now: now).dictionaryFixes
        return DictionaryPageData(now: now, entries: entries ?? DictionaryFixtureWords.entries(now: now, calendar: calendar),
                                  suggestions: suggestions ?? DictionaryFixtureWords.suggestions(now: now),
                                  teachState: teachState, dismissedSuggestions: 1, dictionaryFixes: fixes, problem: problem,
                                  wisprFlowFound: true)
    }

    /// Proofs: the minimum window, the first run with no words, a search with no match, an unreadable file with
    /// text retention off, and the two sheets drawn over the page.
    func dictionaryProofJobs(sidebar: HubSidebarData) async -> [RenderJob] {
        var jobs: [RenderJob] = []
        for name in ["proof-dictionary-min", "proof-dictionary-empty", "proof-dictionary-search", "proof-dictionary-problem",
                     "proof-dictionary-editor", "proof-dictionary-import"] {
            guard let view = await dictionaryProof(name) else { continue }
            let size = name == "proof-dictionary-min" ? HubLayout.minimumWindow : HubLayout.defaultWindow
            var sidebar = sidebar
            // The sidebar badge agrees with the page: the first run has no words, and with text retention off
            // nothing is suggested
            if name == "proof-dictionary-empty" { sidebar.dictionaryWords = 0 }
            if name == "proof-dictionary-empty" || name == "proof-dictionary-problem" { sidebar.dictionarySuggestions = 0 }
            jobs.append(RenderJob(name: name, size: size, section: .dictionary, sidebar: sidebar, view: view))
        }
        return jobs
    }

    func dictionaryProof(_ name: String) async -> AnyView? {
        let search = HubPageSearch(text: .constant(""), prompt: "Search words")
        switch name {
        case "proof-dictionary-min":
            return AnyView(DictionaryPage(data: await dictionaryData(), search: search,
                                          selectedWordID: DictionaryFixtureWords.selectedID))
        case "proof-dictionary-empty":
            return AnyView(DictionaryPage(data: await dictionaryData(entries: [], suggestions: []), search: search))
        case "proof-dictionary-search":
            return AnyView(DictionaryPage(data: await dictionaryData(),
                                          search: HubPageSearch(text: .constant("sunbreak"), prompt: "Search words")))
        case "proof-dictionary-problem":
            return AnyView(DictionaryPage(data: await dictionaryData(suggestions: [], teachState: .needsSavedText,
                                                                     problem: "dictionary.json: missing \"term\" at entries[12]"),
                                          search: search, filter: .heardAs))
        case "proof-dictionary-editor":
            let entries = DictionaryFixtureWords.entries(now: now, calendar: calendar)
            let draft = DictionaryWordDraft(term: "Sunprint", heardAs: "sun print, sun prints", starred: true)
            return AnyView(SheetOverPage(page: DictionaryPage(data: await dictionaryData(), search: search)) {
                DictionarySheetPreview.editor(draft: draft, entries: entries, now: now)
            })
        case "proof-dictionary-import":
            let entries = DictionaryFixtureWords.entries(now: now, calendar: calendar)
            let review = DictionaryImportReview(source: .wisprFlow, imported: DictionaryFixtureWords.imported(now: now),
                                                existing: entries, snippets: [
                                                    Snippet(trigger: "print checklist", expansion: "Check the size and margins before printing."),
                                                    Snippet(trigger: "club inbox", expansion: "studio@example.org"),
                                                ])
            return AnyView(SheetOverPage(page: DictionaryPage(data: await dictionaryData(), search: search)) {
                DictionarySheetPreview.importReview(review)
            })
        default:
            return nil
        }
    }
}

/// A sheet as macOS draws it: the page dimmed behind, the sheet hanging from the top edge with a shadow.
private struct SheetOverPage<Page: View, Sheet: View>: View {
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

/// Fictional photo club names and photography terms with example mishearings.
/// None of them come from a real dictionary.
@MainActor
enum DictionaryFixtureWords {
    static let selectedID = id(3)

    static func id(_ n: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-4000-9000-%012d", n)) ?? UUID()
    }

    private struct Named {
        var term: String
        var heardAs: [String]
        var starred: Bool
        var uses: Int
        /// Days before the fixture's today; nil was never used.
        var lastUsedDaysAgo: Int?
        var source: DictionaryEntry.Source
        var addedDaysAgo: Int
    }

    private static let named: [Named] = [
        Named(term: "Harborlight", heardAs: ["harbor light"], starred: true, uses: 17, lastUsedDaysAgo: 0, source: .historyFix, addedDaysAgo: 14),
        Named(term: "Lightroom", heardAs: ["light room"], starred: true, uses: 12, lastUsedDaysAgo: 1, source: .csvImport, addedDaysAgo: 31),
        Named(term: "Cyanotype", heardAs: ["cyan type", "cyan o type"], starred: true, uses: 8, lastUsedDaysAgo: 3, source: .manual, addedDaysAgo: 11),
        Named(term: "Bokeh", heardAs: ["bow kay"], starred: false, uses: 6, lastUsedDaysAgo: 0, source: .historyFix, addedDaysAgo: 10),
        Named(term: "Viewfinder", heardAs: ["view finder"], starred: false, uses: 5, lastUsedDaysAgo: 1, source: .csvImport, addedDaysAgo: 31),
        Named(term: "Fujifilm", heardAs: ["fuji film"], starred: false, uses: 4, lastUsedDaysAgo: 2, source: .manual, addedDaysAgo: 15),
        Named(term: "Monochrome", heardAs: [], starred: false, uses: 4, lastUsedDaysAgo: 4, source: .manual, addedDaysAgo: 8),
        Named(term: "Polaroid", heardAs: [], starred: false, uses: 3, lastUsedDaysAgo: 5, source: .wisprImport, addedDaysAgo: 12),
        Named(term: "Pinhole", heardAs: ["pin hole"], starred: false, uses: 2, lastUsedDaysAgo: 6, source: .historyFix, addedDaysAgo: 8),
        Named(term: "JPEG", heardAs: ["jay peg"], starred: false, uses: 2, lastUsedDaysAgo: 7, source: .manual, addedDaysAgo: 16),
        Named(term: "EXIF", heardAs: ["ex if"], starred: false, uses: 1, lastUsedDaysAgo: 8, source: .manual, addedDaysAgo: 18),
        Named(term: "Timelapse", heardAs: ["time lapse"], starred: false, uses: 0, lastUsedDaysAgo: nil, source: .manual, addedDaysAgo: 1),
    ]

    static var count: Int { named.count }

    static func entries(now: Date, calendar: Calendar) -> [DictionaryEntry] {
        let today = calendar.startOfDay(for: now)
        func day(_ ago: Int, hour: Int = 10) -> Date {
            let date = calendar.date(byAdding: .day, value: -ago, to: today) ?? today
            return calendar.date(bySettingHour: hour, minute: 0, second: 0, of: date) ?? date
        }
        return named.enumerated().map { index, word in
            DictionaryEntry(id: id(index + 1), term: word.term, heardAs: word.heardAs, starred: word.starred,
                            useCount: word.uses, lastUsed: word.lastUsedDaysAgo.map { day($0, hour: 9 + index % 6) },
                            source: word.source, createdAt: day(word.addedDaysAgo))
        }
    }

    static func suggestions(now: Date) -> [LearnSuggestion] {
        [
            LearnSuggestion(id: CorrectionMiner.key(heardAs: "bow key", term: "Bokeh"), heardAs: "bow key", term: "Bokeh",
                            kind: .newVariant, evidence: .cleanupFixed, count: 3, fixedCount: 3,
                            lastSeen: now.addingTimeInterval(-3_600), exampleTakeIDs: []),
            LearnSuggestion(id: CorrectionMiner.key(heardAs: "photo walk", term: "Photowalk"), heardAs: "photo walk",
                            term: "Photowalk", kind: .newTerm, evidence: .cleanupFixed, count: 2, fixedCount: 2,
                            lastSeen: now.addingTimeInterval(-86_400), exampleTakeIDs: []),
        ]
    }

    /// A simulated import containing new words, existing entries and alternate spellings.
    static func imported(now: Date) -> [DictionaryEntry] {
        [
            DictionaryEntry(term: "Photowalk", heardAs: ["photo walk"], useCount: 6, source: .wisprImport, createdAt: now),
            DictionaryEntry(term: "Bokeh", heardAs: ["bow kay", "bow key"], useCount: 11, source: .wisprImport, createdAt: now),
            DictionaryEntry(term: "Wide-angle", heardAs: ["wide angle"], useCount: 3, source: .wisprImport, createdAt: now),
            DictionaryEntry(term: "Cyanotype", heardAs: ["cyan type"], useCount: 4, source: .wisprImport, createdAt: now),
            DictionaryEntry(term: "Print checklist", useCount: 1, source: .wisprImport, createdAt: now),
            DictionaryEntry(term: "Lens hood", useCount: 1, source: .wisprImport, createdAt: now),
        ]
    }
}
