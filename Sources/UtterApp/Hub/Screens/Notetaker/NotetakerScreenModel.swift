import AppKit
import Observation
import os
import UtterCore
import UtterUI

/// The Notetaker page's data and actions (SPEC 14.16): meetings newest first with their chips and action item
/// counts, the Groq budget, search across meetings (200 ms after typing stops, through `MeetingStore.search`),
/// delete with a 5 s Undo that only hides the row until it ends, and the setup card's actions with permission
/// polling while the card shows. The meeting coordinator does the work. Main actor only.
@MainActor
@Observable
final class NotetakerScreenModel {
    private(set) var meetings: [MeetingRecord] = []
    private(set) var actionItems: [MeetingID: Int] = [:]
    private(set) var budget = MeetingBudgetState.empty
    private(set) var loaded = false
    private(set) var search: NotetakerSearchState?
    private(set) var deleted: MeetingListRow?
    private var committingDeletes: Set<MeetingID> = []
    private(set) var now = Date()

    @ObservationIgnored private var deleteTask: Task<Void, Never>?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private let log = Logger(subsystem: AppIdentity.bundleID, category: "meeting.hub")
    @ObservationIgnored private var context: HubContext?
    @ObservationIgnored private var loadedTokens: [MeetingID: Int] = [:]
    @ObservationIgnored private var loadedListReset: Int?
    @ObservationIgnored private var loadedRefresh: Int?

    private static let limit = 500

    private var coordinator: MeetingCoordinator? { context?.meetings }

    func attach(_ context: HubContext) {
        self.context = context
    }

    // MARK: Loading

    /// The list, the counts and the budget; on appear, on the Hub's refresh token and whenever a meeting changes.
    /// After the first load a burst of changes (a transcript arriving) reloads once, 0.4 s after the last.
    func reload(refresh: Int) async {
        if loaded {
            try? await Task.sleep(for: .seconds(MeetingAppTiming.windowReload))
            guard !Task.isCancelled else { return }
        }
        guard let coordinator else { return }
        guard let store = coordinator.store else {
            if coordinator.model.available == false { loaded = true }
            return
        }
        let tokens = coordinator.model.tokens
        let reset = coordinator.model.listResetToken
        let generation = coordinator.model.listToken
        do {
            var records = meetings
            var counts = actionItems
            let changed = tokens.compactMap { id, token in loadedTokens[id] == token ? nil : id }
            var needsFullList = loadedListReset != reset || loadedRefresh != refresh
            if !needsFullList, !changed.isEmpty {
                var rows = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
                for id in changed {
                    guard !Task.isCancelled else { return }
                    if let record = try await store.meeting(id) {
                        rows[id] = record
                        counts[id] = try await store.actionItems(meetingID: id).filter { !$0.stale }.count
                    } else if rows.removeValue(forKey: id) != nil {
                        counts[id] = nil
                        needsFullList = needsFullList || records.count == Self.limit
                    }
                }
                records = Array(rows.values.sorted { lhs, rhs in
                    if lhs.startedAt != rhs.startedAt { return lhs.startedAt > rhs.startedAt }
                    return lhs.id.uuidString > rhs.id.uuidString
                }.prefix(Self.limit))
            }
            if needsFullList {
                records = try await store.meetings(limit: Self.limit)
                counts = try await store.actionItemCounts()
            }
            guard !Task.isCancelled, coordinator.model.listToken == generation else { return }
            meetings = records
            actionItems = counts
            loadedTokens = tokens
            loadedListReset = reset
            loadedRefresh = refresh
        } catch {
            log.error("meetings not listed: \(MeetingPipeline.code(error), privacy: .public)")
        }
        let budget = await coordinator.budget()
        guard !Task.isCancelled, coordinator.model.listToken == generation else { return }
        self.budget = budget
        now = Date()
        loaded = true
        if let search, !search.query.isEmpty { setQuery(search.query) }
    }

    /// Refresh once on entry; while setup is incomplete, poll so changes in System Settings show promptly.
    func pollSetup(_ context: HubContext) async {
        coordinator?.refreshPermissions()
        await coordinator?.refreshSpeechStatus()
        var lastBudgetRefresh = Date()
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(MeetingAppTiming.permissionPoll))
            guard !Task.isCancelled else { return }
            if let coordinator, !coordinator.model.setupComplete(context.settings.settings.notetaker) {
                coordinator.refreshPermissions()
            }
            // A rolling window can expire even when no meeting has changed.
            if let coordinator, Date().timeIntervalSince(lastBudgetRefresh) >= 15 {
                await coordinator.refreshSpeechStatus()
                let updated = await coordinator.budget()
                guard !Task.isCancelled else { return }
                budget = updated
                lastBudgetRefresh = Date()
            }
        }
    }

    // MARK: State

    func state(_ context: HubContext) -> NotetakerPageState {
        let meeting = context.model.meeting
        let settings = context.settings.settings.notetaker
        let now = max(self.now, Date())
        let setup = meeting.setupState(settings)
        let waitingUntil = meeting.limitWaitUntil(now: now)
        let hidden = committingDeletes.union(deleted.map { [$0.id] } ?? [])
        let rows = meetings.filter { !hidden.contains($0.id) }.map { record -> MeetingListRow in
            var record = record
            if let live = meeting.live, live.id == record.id {
                record.state = live.paused ? .paused : .recording
                record.recordedMs = meeting.liveMinutes * 60_000
                record.title = live.title
                record.app = live.app
            }
            let pending = (meeting.backlogs[record.id] ?? 0) > 0
            return MeetingAppStatus.row(record, actionItems: actionItems[record.id] ?? 0,
                                        waitingUntil: pending ? waitingUntil : nil, now: now)
        }
        var visibleSearch = search
        visibleSearch?.hits.removeAll { hidden.contains($0.hit.meetingID) }
        return NotetakerPageState(now: now, setup: setup.isComplete ? nil : setup, hero: meeting.hero(settings),
                                  meetings: rows, budget: budget, search: visibleSearch, calendar: .unavailable,
                                  loaded: loaded, deletedMeeting: deleted, reveal: context.hub.meetingReveal,
                                  speechStatus: settings.preferOnDevice ? meeting.speechStatus : nil)
    }

    /// The live meter while notes are taken or the setup test listens.
    func meter(_ context: HubContext) -> MeetingLiveMeter? {
        let meeting = context.model.meeting
        if meeting.testing { return meeting.setupMeter }
        return meeting.live != nil ? meeting.meter : nil
    }

    // MARK: Search

    func setQuery(_ text: String) {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        searchTask?.cancel()
        guard !query.isEmpty else {
            search = nil
            return
        }
        search = NotetakerSearchState(query: query, hits: search?.hits ?? [], searching: true)
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(MeetingAppTiming.searchDebounce))
            guard !Task.isCancelled, let self, let store = self.coordinator?.store else { return }
            let hits: [MeetingSearchHit]
            do {
                hits = try await store.search(query)
            } catch {
                self.log.error("meeting search failed: \(MeetingPipeline.code(error), privacy: .public)")
                hits = []
            }
            guard !Task.isCancelled else { return }
            var known = Dictionary(self.meetings.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var rows: [NotetakerSearchHit] = []
            for hit in hits {
                if known[hit.meetingID] == nil, let meeting = try? await store.meeting(hit.meetingID) {
                    known[hit.meetingID] = meeting
                }
                guard let meeting = known[hit.meetingID] else { continue }
                rows.append(NotetakerSearchHit(hit: hit, title: meeting.title, startedAt: meeting.startedAt,
                                               app: meeting.app))
            }
            guard !Task.isCancelled else { return }
            self.search = NotetakerSearchState(query: query, hits: rows, searching: false)
        }
    }

    // MARK: Actions

    func actions(_ context: HubContext) -> NotetakerActions {
        NotetakerActions(
            startNotes: { [weak self] in self?.coordinator?.start(source: .hub, app: nil) },
            stopNotes: { [weak self] in self?.coordinator?.stopNotes() },
            stopMeeting: { [weak self] id in
                guard let coordinator = self?.coordinator, coordinator.model.live?.id == id else { return }
                coordinator.stopNotes()
            },
            openMeeting: { WindowRouter.shared?.openMeeting($0) },
            copyMeeting: { [weak self] id in self?.copy(id, context) },
            deleteMeeting: { [weak self] id in self?.delete(id) },
            undoDelete: { [weak self] in self?.undoDelete() },
            setOfferWhenCallStarts: { on in context.settings.settings.notetaker.offerWhenCallStarts = on },
            setupAction: { [weak self] step in self?.coordinator?.setupAction(step) },
            openSearchHit: { WindowRouter.shared?.openMeeting($0.hit.meetingID, jump: $0.hit.ms) },
            connectCalendar: {},
            revealHandled: { _ = context.hub.consumeMeetingReveal() },
            open: { context.hub.open($0) },
            openGroqDataControls: { NSWorkspace.shared.open(URL(string: "https://console.groq.com/docs/your-data")!) })
    }

    private func copy(_ id: MeetingID, _ context: HubContext) {
        guard let coordinator, let store = coordinator.store else { return NSSound.beep() }
        let footer = context.settings.settings.notetaker.exportFooter
        Task {
            do {
                if let window = coordinator.windows[id], !(await window.model.saveNotesNow()) { return NSSound.beep() }
                let input = try await store.exportInput(id, footer: footer)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(MeetingExport.markdown(input), forType: .string)
            } catch {
                NSSound.beep()
            }
        }
    }

    /// The row hides at once; the meeting is deleted when the Undo bar goes (5 s), or at once when another delete
    /// follows. A meeting being recorded must be stopped first from its separate action.
    private func delete(_ id: MeetingID) {
        guard let coordinator, !coordinator.quitting, coordinator.model.live?.id != id,
              deleted?.id != id, !committingDeletes.contains(id),
              let record = meetings.first(where: { $0.id == id }), !record.state.isLive else { return }
        commitDelete()
        deleted = MeetingAppStatus.row(record, actionItems: actionItems[id] ?? 0, now: Date())
        coordinator.pendingHubDelete = id
        deleteTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(MeetingAppTiming.deleteUndo))
            guard !Task.isCancelled else { return }
            self?.commitDelete()
        }
    }

    private func undoDelete() {
        deleteTask?.cancel()
        deleteTask = nil
        if coordinator?.pendingHubDelete == deleted?.id { coordinator?.pendingHubDelete = nil }
        deleted = nil
    }

    /// Deletes the meeting the Undo bar holds, if any; also when the page goes away.
    func commitDelete() {
        deleteTask?.cancel()
        deleteTask = nil
        guard let row = deleted, let coordinator else { return }
        deleted = nil
        meetings.removeAll { $0.id == row.id }
        search?.hits.removeAll { $0.hit.meetingID == row.id }
        guard let task = coordinator.commitHubDelete(row.id) else { return }
        committingDeletes.insert(row.id)
        Task { [weak self] in
            await task.value
            guard let self else { return }
            if self.coordinator?.model.token(row.id) != self.loadedTokens[row.id] {
                self.meetings.removeAll { $0.id == row.id }
            }
            self.search?.hits.removeAll { $0.hit.meetingID == row.id }
            self.committingDeletes.remove(row.id)
            if let query = self.search?.query { self.setQuery(query) }
        }
    }
}
