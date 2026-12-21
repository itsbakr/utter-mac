import SwiftUI
import UtterCore
import UtterUI

/// Scratchpad from the fixture: six made-up notes written to a real `ScratchpadStore` in the fixture's temporary
/// folder, so titles, previews, word counts and order come from the same code the app uses. Every note is
/// a fictional photo club draft; "Polished" and "Sent to Slack" are what the app remembers about two of them.
extension RenderFixture {
    func scratchpadPage() async -> AnyView {
        AnyView(ScratchpadPage(data: scratchpadData(),
                               search: HubPageSearch(text: .constant(""), prompt: "Search notes")))
    }

    /// The Scratchpad proofs and the note editor window, for RenderPages.
    func scratchpadJobs(sidebar: HubSidebarData) async -> [RenderJob] {
        var empty = sidebar
        empty.scratchpadNotes = 0
        let editor = CGSize(width: 720, height: 520)
        return [
            RenderJob(name: "proof-scratchpad-min", size: HubLayout.minimumWindow, section: .scratchpad, sidebar: sidebar,
                      view: await scratchpadPage()),
            RenderJob(name: "proof-scratchpad-empty", size: HubLayout.defaultWindow, section: .scratchpad, sidebar: empty,
                      view: AnyView(ScratchpadPage(data: ScratchpadPageData(now: now, notes: []),
                                                   search: HubPageSearch(text: .constant(""), prompt: "Search notes")))),
            RenderJob(name: "note-editor", size: editor, section: nil, sidebar: sidebar, view: noteEditor(polish: .idle)),
            RenderJob(name: "note-polish", size: editor, section: nil, sidebar: sidebar,
                      view: noteEditor(polish: .review(ScratchpadSamples.review))),
        ]
    }

    private func scratchpadData() -> ScratchpadPageData {
        let notes = scratchpadNotes()
        let rows = notes.map { note in
            ScratchpadNoteRow(note: note, polished: ScratchpadSamples.polished.contains(note.title),
                              sentTo: note.title == ScratchpadSamples.sentTitle ? "Slack" : nil)
        }
        return ScratchpadPageData(now: now, notes: rows, selectedID: notes.first?.id, lastNoteID: notes.first?.id,
                                  inRestingBar: true, restingBarShown: true)
    }

    /// The notes, written once to `Scratchpad/` in the fixture folder.
    private func scratchpadNotes() -> [ScratchNote] {
        let store = ScratchpadStore(directory: folder.appendingPathComponent("Scratchpad", isDirectory: true))
        let loaded = store.load()
        guard loaded.isEmpty else { return loaded }
        for sample in ScratchpadSamples.notes {
            let day = calendar.date(byAdding: .day, value: sample.day, to: calendar.startOfDay(for: now)) ?? now
            let at = calendar.date(bySettingHour: sample.hour, minute: sample.minute, second: 0, of: day) ?? day
            _ = try? store.create(body: sample.body, title: sample.title, source: sample.dictated ? .dictated : .typed, now: at)
        }
        return store.notes
    }

    private func noteEditor(polish: NotePolishState) -> AnyView {
        let created = calendar.date(bySettingHour: 15, minute: 12, second: 0, of: now) ?? now
        let body = ScratchpadSamples.reply
        return AnyView(NoteEditorRenderWindow {
            NoteEditorView(title: .constant("Invitation to the photo walk"),
                           data: NoteEditorData(titlePlaceholder: "New note", created: created, now: now,
                                                words: ScratchpadText.words(body), dictatedStyle: "Email",
                                                target: NoteInsertTarget(name: "Mail", bundleID: "com.apple.mail"),
                                                polish: polish)) {
                NoteBodyStandIn(text: body)
            }
        })
    }
}

/// Sample drafts from the fictional photo club.
enum ScratchpadSamples {
    struct Note {
        var title: String?
        var body: String
        var day: Int
        var hour: Int
        var minute: Int
        var dictated = true
    }

    static let reply = """
        Would you like to come along on our first photo walk this Saturday? We were thinking we could meet outside \
        the library at ten and then walk down to the old harbor together.
        Bring any camera you like, even a phone. We'll try a few different ways of catching reflections in the \
        shop windows, and if we have time
        """

    static let replyFinished = reply + " we'll stop at the bakery for lunch."

    static let replyPolished = """
        Join our first photo walk this Saturday! Meet outside the library at ten for a walk down to the old harbor.
        Bring any camera you like, even a phone. We'll practice catching reflections in shop windows and stop at \
        the bakery for lunch if we have time.
        """

    static let review = NotePolishReview(original: replyFinished, polished: replyPolished, seconds: 0.8, tokens: 450)

    static let polished: Set<String> = ["Gallery introduction", "Volunteer update"]
    static let sentTitle = "Volunteer update"

    static let notes: [Note] = [
        Note(title: sentTitle, body: """
            The frames have arrived. We could use two more pairs of hands to unpack them on Friday afternoon.
            """, day: -4, hour: 10, minute: 30),
        Note(title: nil, body: """
            Questions for the printer
            Which paper brings out the shadows in the night shots? Can we see a small sample before we order?
            """, day: -3, hour: 16, minute: 10, dictated: false),
        Note(title: "Workshop ideas", body: """
            Ask everyone to photograph the same corner of the room, then compare the results. Try it again with \
            one change. Move closer, look up or wait for someone to walk through the frame.
            """, day: -2, hour: 9, minute: 45),
        Note(title: "Gallery introduction", body: """
            What does the harbor look like before the first ferry leaves? Over the past month our photographers \
            have been waking up early to find out. Here are twelve views of a familiar place in a different light.
            """, day: -1, hour: 17, minute: 20),
        Note(title: nil, body: """
            Things to try this week
            - Frame the sunset prints.
            - Collect the gallery keys.
            - Set up the guest book.
            """, day: 0, hour: 11, minute: 15, dictated: false),
        Note(title: "Invitation to the photo walk", body: reply, day: 0, hour: 15, minute: 12),
    ]
}
