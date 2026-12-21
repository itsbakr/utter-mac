import AppKit
import UniformTypeIdentifiers
import UtterCore
import UtterUI

/// A meeting window's questions and its copy, export and delete. A question shows at once and its stored answer
/// replaces it; a failure gets the one sentence `MeetingAppFailure` gives it. A meeting deleted meanwhile closes the
/// window without a word.
extension MeetingWindowModel {
    // MARK: - Ask (SPEC 14.13)

    func ask(_ question: String, skill: String?) {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || skill != nil else { return }
        let engine = services.ask
        let id = id
        let isLive = live != nil
        send(MeetingAnswerCard(question: text, skill: skill, createdAt: Date())) {
            try await engine.ask(text, skill: skill, meetingID: id, live: isLive)
        }
    }

    func askChip(_ chip: MeetingAskChip) {
        let engine = services.ask
        let id = id
        switch chip {
        case .whatDidIMiss:
            send(MeetingAnswerCard(question: chip.title, createdAt: Date())) { try await engine.whatDidIMiss(id) }
        case .suggestQuestions:
            Task {
                do {
                    suggestions = try await engine.suggestQuestions(id)
                    if suggestions.isEmpty { NSSound.beep() }
                } catch {
                    if let sentence = MeetingAppFailure.ask(error) {
                        localFailures.append(MeetingAnswerCard(question: chip.title, failure: sentence, createdAt: Date()))
                    }
                    coordinator.log.error("suggestions failed: \(MeetingAppFailure.code(error), privacy: .public)")
                }
            }
        }
    }

    /// Shows the question at once, then the stored answer; a failure gets its one sentence.
    private func send(_ card: MeetingAnswerCard, _ call: @escaping @MainActor () async throws -> AskRecord) {
        let started = Date()
        inFlight[card.id] = InFlightAsk(card: card, startedAt: started)
        suggestions = []
        Task {
            do {
                _ = try await call()
                inFlight[card.id] = nil
                await reload()
            } catch {
                inFlight[card.id] = nil
                await reload()
                guard let sentence = MeetingAppFailure.ask(error) else { return }
                coordinator.log.error("ask failed: \(MeetingAppFailure.code(error), privacy: .public)")
                let stored = asks.last { $0.answer == nil && $0.createdAt >= started.addingTimeInterval(-2) }
                if let stored {
                    askFailures[stored.id] = sentence
                } else {
                    var failed = card
                    failed.failure = sentence
                    localFailures.append(failed)
                }
            }
        }
    }

    private func answerMarkdown(_ cardID: UUID) -> String? {
        answerCards().first { $0.id == cardID }?.markdown
    }

    func copyAnswer(_ cardID: UUID) {
        guard let markdown = answerMarkdown(cardID) else { return NSSound.beep() }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(markdown, forType: .string)
    }

    /// Insert: the answer goes into My thoughts at the cursor, as one edit Undo takes back.
    func insertAnswer(_ cardID: UUID) {
        guard let markdown = answerMarkdown(cardID), notesText.insert(markdown) else { return NSSound.beep() }
        tab = .thoughts
        showEnhanced = false
    }

    // MARK: - Copy, export, delete (SPEC 14.15)

    func copy(summaryOnly: Bool) {
        let store = services.store
        let footer = coordinator.notetaker.exportFooter
        let id = id
        Task {
            do {
                if !summaryOnly, !(await saveNotesNow()) { return NSSound.beep() }
                let input = try await store.exportInput(id, includeNotes: !summaryOnly, includeTranscript: !summaryOnly,
                                                        footer: footer, frontMatter: !summaryOnly)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(MeetingExport.markdown(input), forType: .string)
            } catch {
                if MeetingCoordinator.isGone(error) { return gone() }
                NSSound.beep()
            }
        }
    }

    func export() {
        guard let record else { return }
        let store = services.store
        let footer = coordinator.notetaker.exportFooter
        let id = id
        let panel = NSSavePanel()
        panel.nameFieldStringValue = MeetingExport.fileName(record)
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                guard await saveNotesNow() else { return NSSound.beep() }
                let input = try await store.exportInput(id, footer: footer)
                try Data(MeetingExport.markdown(input).utf8).write(to: url, options: .atomic)
            } catch {
                if MeetingCoordinator.isGone(error) { return gone() }
                NSSound.beep()
                coordinator.log.error("meeting export failed: \(String(describing: type(of: error)), privacy: .public)")
            }
        }
    }

    /// Delete meeting (the window confirmed first): the row, its lines and the folder go at once.
    func delete() {
        let id = id
        if coordinator.model.live?.id == id {
            Task {
                guard coordinator.live?.id == id else { return }
                await coordinator.stop(reason: .undo)
            }
        } else {
            Task { await coordinator.discard(id) }
        }
    }

    func showAudioInFinder() {
        let files = services.store.files
        let urls = Track.allCases.flatMap { [files.m4a(id, $0), files.pcm(id, $0)] }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !urls.isEmpty else { return NSSound.beep() }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }
}
