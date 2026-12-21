import AppKit
import Observation
import UtterCore
import UtterUI

/// One meeting window's data and actions (SPEC 14.16): what the store holds for the meeting, reloaded 0.4 s after
/// the coordinator says it changed, plus what lives only in the window (the tab, Enhanced, hidden lines, closed
/// banners, a citation's jump, questions on their way). `state()` builds `MeetingWindowState` from both and from
/// `MeetingModel`'s live meeting. My thoughts autosave 1 s after typing stops. A meeting deleted meanwhile closes
/// the window without a word. Main actor only.
@MainActor
@Observable
final class MeetingWindowModel {
    /// A question sent from this window and not answered yet.
    struct InFlightAsk {
        var card: MeetingAnswerCard
        var startedAt: Date
    }

    let id: MeetingID
    @ObservationIgnored unowned let coordinator: MeetingCoordinator
    @ObservationIgnored let services: MeetingServices
    @ObservationIgnored let notesText = MeetingNotesText()
    /// Closes the window when the meeting is gone.
    @ObservationIgnored var onGone: () -> Void = {}

    private(set) var loaded = false
    private(set) var record: MeetingRecord?
    private var segments: [TranscriptSegment] = []
    private var marks: [MeetingMark] = []
    private var chunks: [ChunkJob] = []
    private var notes: MeetingNotes?
    private var enhancements: [(NoteEnhancement, stale: Bool)] = []
    private var summary: Artifact?
    private var summaryDoc: MeetingSummaryDoc?
    private var actionItems: [ActionItem] = []
    private(set) var asks: [AskRecord] = []
    private var outdated = false
    private var behindSeconds: Int?
    /// My thoughts as the editor opens with; later edits live in the text view.
    private(set) var initialNotes = ""

    var tab: MeetingTab = .thoughts
    var showEnhanced = false
    var showHidden = false
    private var dismissed: Set<String> = []
    private var jump: Int?
    var inFlight: [UUID: InFlightAsk] = [:]
    /// Questions that failed before the store kept them (no transcript yet).
    var localFailures: [MeetingAnswerCard] = []
    var askFailures: [UUID: String] = [:]
    var suggestions: [String] = []
    private(set) var now = Date()

    @ObservationIgnored private var observing = false
    @ObservationIgnored private var reloadGeneration = 0
    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var writeTask: Task<Bool, Never>?
    @ObservationIgnored private var draftNotes: String?
    /// After Stop, My thoughts' changes are enhanced once typing has paused for a while, not at every save.
    @ObservationIgnored private var enhanceTask: Task<Void, Never>?
    @ObservationIgnored private var savedNotes: MeetingNotes?
    @ObservationIgnored private var saveRetryDelay = 2.0
    private var notesSaveFailed = false
    @ObservationIgnored private var tabChosen = false
    @ObservationIgnored private var clock: Task<Void, Never>?

    init(id: MeetingID, coordinator: MeetingCoordinator, services: MeetingServices) {
        self.id = id
        self.coordinator = coordinator
        self.services = services
        notesText.onChange = { [weak self] text in self?.notesChanged(text) }
    }

    // MARK: - Loading

    /// The first load, before the window shows; then a reload whenever the meeting's token moves.
    func start() async {
        await reload()
        guard loaded, !Task.isCancelled else { return }
        observing = true
        observe()
        clock = Task { [weak self] in
            // The date line and the answers sheet's two minutes follow the clock.
            while true {
                try? await Task.sleep(for: .seconds(20))
                guard let self, !Task.isCancelled else { return }
                self.now = Date()
            }
        }
    }

    func stop() {
        observing = false
        reloadGeneration &+= 1
        clock?.cancel()
        clock = nil
        reloadTask?.cancel()
        reloadTask = nil
        flushNotes()
    }

    private func observe() {
        withObservationTracking {
            _ = coordinator.model.token(id)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.observing else { return }
                self.scheduleReload()
                self.observe()
            }
        }
    }

    private func scheduleReload() {
        guard reloadTask == nil else { return }
        reloadTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(MeetingAppTiming.windowReload))
            guard let self, !Task.isCancelled else { return }
            self.reloadTask = nil
            await self.reload()
        }
    }

    func reload() async {
        let store = services.store
        reloadGeneration &+= 1
        let generation = reloadGeneration
        do {
            guard let record = try await store.meeting(id) else { return gone() }
            let segments = try await store.segments(meetingID: id, includeHidden: true)
            let marks = try await store.marks(meetingID: id)
            let chunks = try await store.chunks(meetingID: id)
            let notes = try await store.notes(meetingID: id)
            let summary = try await store.artifacts(meetingID: id, kind: .summary).last
            let items = try await store.actionItems(meetingID: id)
            let asks = try await store.asks(meetingID: id)
            let enhancements = (try? await services.enhancer.enhancements(id)) ?? []
            let outdated = summary == nil || record.state.isLive ? false
                : ((try? await services.summary.outdated(id)) ?? false)
            let behind: Int? = record.state.isLive
                ? (try? await services.transcriber.backlog(meetingID: id)).map { Int($0.uploadSeconds.rounded()) }
                : nil
            guard !Task.isCancelled, reloadGeneration == generation else { return }
            self.record = record
            self.segments = segments
            self.marks = marks
            self.chunks = chunks
            if !loaded {
                initialNotes = notes?.body ?? ""
                savedNotes = notes
            }
            if (savedNotes?.updatedAt ?? .distantPast) <= (notes?.updatedAt ?? .distantPast) {
                self.notes = notes
            }
            self.summary = summary
            summaryDoc = summary.flatMap(Self.doc)
            actionItems = items
            self.asks = asks
            self.enhancements = enhancements
            self.outdated = outdated
            behindSeconds = behind
            now = Date()
            if !tabChosen {
                tabChosen = true
                tab = MeetingWindowText.defaultTab(record.state.isLive ? .recording(paused: false, micMuted: false) : .stopped)
            }
            loaded = true
        } catch {
            if MeetingCoordinator.isGone(error) { return gone() }
            coordinator.log.error("meeting window not loaded: \(MeetingPipeline.code(error), privacy: .public)")
        }
    }

    func gone() {
        saveTask?.cancel()
        saveTask = nil
        draftNotes = nil
        onGone()
    }

    /// The summary an artifact holds, from its JSON.
    private static func doc(_ artifact: Artifact) -> MeetingSummaryDoc? {
        guard let data = artifact.json?.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(MeetingSummaryDoc.self, from: data)
    }

    /// The Summary tab after Stop.
    func meetingStopped() {
        tab = .summary
        tabChosen = true
    }

    // MARK: - State

    var live: MeetingModel.Live? {
        coordinator.model.live?.id == id ? coordinator.model.live : nil
    }

    var isPlaying: Bool { coordinator.player.playing == id }

    private var hasLines: Bool { segments.contains { $0.hidden == nil } }

    func state() -> MeetingWindowState? {
        guard let record else { return nil }
        let meetings = coordinator.model
        let settings = coordinator.notetaker
        let live = live
        let now = max(now, Date())
        let pending = meetings.backlogs[id] ?? 0
        let header = MeetingAppWindow.header(record, live: live.map { ($0.paused, $0.micMuted) },
                                             behindSeconds: behindSeconds,
                                             waitingUntil: pending > 0 ? meetings.limitWaitUntil(now: now) : nil, now: now)
        let transcriptComing = live != nil || pending > 0
        let wait = transcriptComing ? meetings.transcriptWait : nil
        let app = coordinator.appModel
        let input = MeetingAppBannerInput(
            live: live != nil, systemAudio: live?.systemAudio ?? record.systemAudio,
            consentMessage: (live?.consentBannerUntil).map { $0 > now } == true ? settings.consentMessage : nil,
            keyProblem: transcriptComing && (!app.hasGroqKey || app.keychainDenied),
            wait: wait?.reason, waitUntil: wait?.until, capWarningMinutes: live?.capWarningMinutes,
            recovered: meetings.recovered.contains(id), speakers: live?.headphones == false, dismissed: dismissed,
            storage: live?.captureHealth?.storage ?? coordinator.model.captureProblems[id], microphone: live?.captureHealth?.mic,
            dropouts: live?.captureHealth?.dropouts ?? 0, restoredFiles: live?.captureHealth?.restoredFiles ?? 0)
        let running = meetings.llmRunning
        let enhancing = running.contains { $0.hasPrefix("\(id.uuidString)/enhance/") }
        var thoughts = MeetingAppWindow.thoughts(notes: notes, enhancements: enhancements, showEnhanced: showEnhanced,
                                                 enhancing: enhancing)
        thoughts.saveFailed = notesSaveFailed
        let transcript = MeetingTranscriptState(
            items: TranscriptAssembler.items(segments: segments, marks: marks, chunks: chunks, showHidden: showHidden),
            hiddenCount: TranscriptAssembler.hiddenCount(segments), showHidden: showHidden, live: live != nil,
            pending: pending > 0)
        let notesStep = !(notes.map { NoteLineStamps.lines($0.body).isEmpty } ?? true)
        let phase = MeetingAppWindow.summaryPhase(state: record.state, stage: meetings.stages[id],
                                                  partsTotal: meetings.partsTotal[id], hasSummary: summary != nil,
                                                  failure: meetings.summaryFailures[id], hasLines: hasLines,
                                                  notesStep: notesStep, now: now)
        let summaryState = MeetingSummaryState(phase: phase, doc: summaryDoc, markdown: summary?.markdown,
                                               editedMarkdown: summary?.edited == true ? summary?.markdown : nil,
                                               actionItems: actionItems.filter { !$0.stale }, outdated: outdated,
                                               partial: summary.map(SummaryEngine.isPartial) ?? false,
                                               updateFailure: summary == nil ? nil : meetings.summaryFailures[id])
        let ask = MeetingAskState(cards: answerCards(), skills: MeetingAppWindow.skills(services.ask.skills),
                                  chips: live != nil ? MeetingAskChip.allCases : [], suggestions: suggestions,
                                  enabled: hasLines)
        let gaps = chunks.count { $0.status == .failed }
        let gapAudioDeadline = record.state.isLive ? nil : MeetingRetention.gapAudioDeadline(record, gaps: gaps, settings: settings)
        let footer = MeetingFooterState(audioRetention: settings.audioRetention,
                                        audioDeleted: record.audioState == .deleted, gapAudioDeadline: gapAudioDeadline)
        return MeetingWindowState(id: id, now: now, header: header, banners: MeetingAppWindow.banners(input, now: now),
                                  tab: tab, thoughts: thoughts, transcript: transcript, summary: summaryState, ask: ask,
                                  footer: footer, jump: jump, playingAudio: isPlaying)
    }

    /// Stored questions, the ones on their way, and the ones that failed before they were stored, oldest first. A
    /// stored question without an answer is still on its way while one sent from here started before it.
    func answerCards() -> [MeetingAnswerCard] {
        let earliest = inFlight.values.map(\.startedAt).min()
        var cards: [MeetingAnswerCard] = []
        for ask in asks {
            if ask.answer == nil, let earliest, ask.createdAt >= earliest.addingTimeInterval(-2) { continue }
            var card = MeetingAppWindow.answerCard(ask, running: false)
            if let failure = askFailures[ask.id], ask.answer == nil { card.failure = failure }
            cards.append(card)
        }
        cards += inFlight.values.map(\.card)
        cards += localFailures
        return cards.sorted { $0.createdAt < $1.createdAt }
    }

    // MARK: - Actions

    @ObservationIgnored lazy var actions = MeetingWindowActions(
        rename: { [weak self] in self?.rename($0) },
        selectTab: { [weak self] in self?.tab = $0 },
        pause: { [weak self] paused in self?.liveAction { $0.setPaused(paused) } },
        muteMicrophone: { [weak self] muted in self?.liveAction { $0.setMicMuted(muted) } },
        stop: { [weak self] in self?.liveAction { $0.stopNotes() } },
        banner: { [weak self] banner, action in self?.banner(banner, action) },
        setShowEnhanced: { [weak self] in self?.showEnhanced = $0 },
        setShowHidden: { [weak self] in self?.showHidden = $0 },
        renameSpeaker: { [weak self] track, name in self?.renameSpeaker(track, name) },
        copyLine: { [weak self] in self?.copyLine($0) },
        playFrom: { [weak self] in self?.play(from: $0) },
        stopPlaying: { [weak self] in
            guard let self else { return }
            self.coordinator.player.stop(self.id)
        },
        deleteLine: { [weak self] in self?.deleteLine($0) },
        retryGap: { [weak self] in self?.retry([$0]) },
        jumpTo: { [weak self] ms in
            self?.tab = .transcript
            self?.jump = ms
        },
        jumpHandled: { [weak self] in self?.jump = nil },
        setActionItemDone: { [weak self] item, done in self?.setDone(item, done) },
        editSummary: { [weak self] in self?.editSummary($0) },
        regenerateSummary: { [weak self] in
            guard let self else { return }
            self.coordinator.regenerate(self.id)
        },
        summarizeNow: { [weak self] in
            guard let self else { return }
            self.coordinator.finish(self.id, force: true)
        },
        ask: { [weak self] question, skill in self?.ask(question, skill: skill) },
        askChip: { [weak self] in self?.askChip($0) },
        copyAnswer: { [weak self] in self?.copyAnswer($0) },
        insertAnswer: { [weak self] in self?.insertAnswer($0) },
        copyMeeting: { [weak self] in self?.copy(summaryOnly: $0) },
        exportMeeting: { [weak self] in self?.export() },
        deleteMeeting: { [weak self] in self?.delete() },
        showAudioInFinder: { [weak self] in self?.showAudioInFinder() },
        improveTranscript: { [weak self] in self?.improveTranscript() })

    /// Recording controls act only while this meeting is the one recording.
    private func liveAction(_ act: (MeetingCoordinator) -> Void) {
        guard live != nil else { return }
        act(coordinator)
    }

    private func touch() { coordinator.model.touch(id) }

    /// Runs a store change; a meeting deleted meanwhile closes the window, other failures beep.
    private func change(_ work: @escaping @MainActor (MeetingStore) async throws -> Void) {
        let store = services.store
        Task {
            do {
                try await work(store)
                touch()
            } catch {
                if MeetingCoordinator.isGone(error) { return gone() }
                NSSound.beep()
                coordinator.log.error("meeting change not saved: \(MeetingPipeline.code(error), privacy: .public)")
            }
        }
    }

    private func rename(_ title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title != record?.title else { return }
        let id = id
        if coordinator.model.live?.id == id { coordinator.model.live?.title = title }
        change { [weak self] store in
            try await store.setTitle(title, source: .user, meetingID: id)
            self?.coordinator.refreshContext(id)
        }
    }

    private func renameSpeaker(_ track: Track, _ name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = id
        change { [weak self] store in
            try await store.renameSpeaker(name.isEmpty ? nil : name, track: track, meetingID: id)
            self?.coordinator.refreshContext(id)
        }
    }

    private func banner(_ banner: MeetingBanner, _ action: MeetingBannerAction) {
        switch action {
        case .copyMessage:
            coordinator.copyConsentMessage()
        case .gotIt, .dismiss:
            dismissed.insert(banner.id)
            if case .recovered = banner { coordinator.model.recovered.remove(id) }
            if case .consent = banner, coordinator.model.live?.id == id { coordinator.model.live?.consentBannerUntil = nil }
        case .fix:
            if case .systemAudioSilent = banner { AudioCapturePermission.openSettings() } else { coordinator.setupAction(.systemAudio) }
        case .fixMicrophone:
            coordinator.setupAction(.microphone)
        case .openRecordingSettings:
            WindowRouter.shared?.open(.settings(.notetaker))
        case .openSettings:
            WindowRouter.shared?.open(.settings(.models))
        case .retryNow:
            coordinator.networkBack()
        case .keepGoing:
            coordinator.keepGoingPastCap()
        case .improveTranscript:
            improveTranscript()
        }
    }

    private func copyLine(_ segmentID: Int64) {
        guard let line = segments.first(where: { $0.id == segmentID }) else { return NSSound.beep() }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(line.text, forType: .string)
    }

    private func play(from ms: Int) {
        guard let record, record.audioState != .deleted else { return NSSound.beep() }
        let coordinator = coordinator
        let id = id
        coordinator.player.play(record, fromMs: ms, files: services.store.files, reader: services.reader) {
            try await coordinator.playbackSnapshot(id)
        }
    }

    private func deleteLine(_ segmentID: Int64) {
        let id = id
        change { store in try await store.deleteSegment(segmentID, meetingID: id) }
    }

    /// Retry on a gap line, and Improve transcript for every gap: only while the meeting's PCM is kept.
    private func retry(_ chunkIDs: [ChunkID]) {
        guard record?.audioState == .pcm, !chunkIDs.isEmpty else { return NSSound.beep() }
        let transcriber = services.transcriber
        let id = id
        change { [weak self] _ in
            for chunk in chunkIDs { try await transcriber.retry(chunk, meetingID: id) }
            self?.coordinator.refreshBacklogs()
        }
    }

    private func improveTranscript() {
        retry(chunks.filter { $0.status == .failed }.map(\.id))
    }

    private func setDone(_ itemID: UUID, _ done: Bool) {
        guard var item = actionItems.first(where: { $0.id == itemID }) else { return }
        item.done = done
        if let index = actionItems.firstIndex(where: { $0.id == itemID }) { actionItems[index] = item }
        change { store in try await store.setActionItem(item) }
    }

    private func editSummary(_ markdown: String) {
        let id = id
        change { store in try await store.editSummary(markdown, meetingID: id) }
    }

    // MARK: - My thoughts (SPEC 14.11)

    /// The lines changed after Stop, enhanced 5 s after the last save; it runs on when the window closes meanwhile.
    private func enhanceAfterStop() {
        enhanceTask?.cancel()
        let enhancer = services.enhancer
        let model = coordinator.model
        let id = id
        enhanceTask = Task {
            try? await Task.sleep(for: .seconds(MeetingAppTiming.summaryCoalesce))
            guard !Task.isCancelled else { return }
            try? await enhancer.finish(id)
            model.touch(id)
        }
    }

    /// Each change waits 1 s for typing to stop, then saves.
    private func notesChanged(_ text: String) {
        draftNotes = text
        scheduleNotesSave(after: MeetingAppTiming.notesAutosave)
    }

    private func scheduleNotesSave(after delay: TimeInterval) {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled else { return }
            self.saveTask = nil
            _ = await self.saveNotesNow()
        }
    }

    var hasUnsavedNotes: Bool {
        writeTask != nil || draftNotes.map { $0 != (savedNotes?.body ?? "") } == true
    }

    /// Finish any pending write even when the editor is about to unmount.
    func flushNotes() {
        guard hasUnsavedNotes else { return }
        Task { _ = await saveNotesNow() }
    }

    /// Copy, export and close wait here for the current draft to reach the store.
    func saveNotesNow() async -> Bool {
        saveTask?.cancel()
        saveTask = nil
        while true {
            if let writeTask {
                guard await writeTask.value else { return false }
                continue
            }
            guard let body = draftNotes, body != (savedNotes?.body ?? "") else {
                draftNotes = nil
                notesSaveFailed = false
                saveRetryDelay = 2
                return true
            }
            let task = Task { await writeNotes(body) }
            writeTask = task
            guard await task.value else { return false }
        }
    }

    private func writeNotes(_ body: String) async -> Bool {
        defer { writeTask = nil }
        let nowMs: Int? = live != nil ? Int((coordinator.model.meter.elapsed * 1_000).rounded()) : nil
        let notes = NoteLineStamps.update(savedNotes, body: body, meetingID: id, nowMs: nowMs, at: Date())
        do {
            try await services.store.saveNotes(notes)
            savedNotes = notes
            if draftNotes == body { draftNotes = nil }
            self.notes = notes
            notesSaveFailed = false
            saveRetryDelay = 2
            touch()
            if live == nil {
                enhanceAfterStop()
            } else {
                coordinator.notesUpdated(id)
            }
            return true
        } catch {
            if MeetingCoordinator.isGone(error) {
                gone()
                return false
            }
            coordinator.log.error("notes not saved: \(MeetingPipeline.code(error), privacy: .public)")
            notesSaveFailed = true
            if observing, saveTask == nil {
                scheduleNotesSave(after: saveRetryDelay)
                saveRetryDelay = min(30, saveRetryDelay * 2)
            }
            return false
        }
    }
}
