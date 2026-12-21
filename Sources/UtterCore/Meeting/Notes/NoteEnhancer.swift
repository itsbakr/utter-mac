import Foundation

/// Enhanced notes (NOTETAKER.md 4.2, SPEC 14.11): after each line of My thoughts, what the transcript adds to it,
/// on gpt-oss-120b. The user's notes are never modified: each addition is an `enhancement` artifact keyed by the
/// line's ID and hash, so an edited line shows its addition as stale until it is enhanced again.
///
/// Items are the lines that are not headings, with fewer than 40 words. Each gets at most 400 tokens of excerpts:
/// the transcript from 180 s before its stamp to 30 s after it (the lines nearest the stamp first), plus, when the
/// line has two or more content words, the best BM25 match elsewhere in the meeting widened by 30 s; a line typed
/// after stop has the match only. Once the whole transcript is final after stop, a line with no excerpts gets an empty
/// addition without a call. Batches hold at most 4 items and 2,000 input tokens, items that share excerpts together.
/// Then, once per meeting, up to 2 windows of the transcript that no item touches but that sound like decisions,
/// deadlines or next steps come back as topics the notes do not mention (line IDs "U1", "U2").
///
/// During the meeting a line waits until its excerpt window is final (every chunk up to stamp + 30 s settled on
/// each recorded track, and the chunker past that time) and it is 2 minutes old; ready lines go out four at a time,
/// or sooner once the oldest has waited 10 minutes. `nextWake` says when time alone makes the next lines ready.
/// `finish` takes every remaining line after stop, once the audio around it is transcribed; while the meeting still
/// records it is the pass during the meeting. Each addition records how far the meeting was recorded when it was
/// written, so a line whose window ran past that (the meeting stopped within 30 s of it, or a line typed after stop)
/// is enhanced again once the meeting resumes and has more. A malformed answer leaves its lines for the next pass, at
/// most twice. A meeting deleted meanwhile ends its pass quietly, and nothing more is sent or saved for it.
public actor NoteEnhancer {
    static let maxItemWords = 40
    static let beforeMs = 180_000
    static let afterMs = 30_000
    static let searchWidenMs = 30_000
    static let itemExcerptTokens = 400
    /// Of an item's 400 tokens, what the search window gets when the line also has a time window.
    static let searchExcerptTokens = 100
    static let batchItems = 4
    static let batchInputTokens = 2_000
    static let completionTokens = 800
    static let readyAgeMs = 120_000
    /// A ready line goes out without a full batch once it is this old.
    static let readyWaitMs = 600_000
    /// No chunk stays open longer than `MeetingChunkerConfig.longestOpenMs` (due after 180 s of wall time, then cut
    /// at a pause or at 75 s of island audio, NOTETAKER.md 3.2) past where its track's frames have reached the
    /// chunker: audio older than this, with a margin for the recorder's hold-back, is in a closed chunk or was
    /// silence.
    static let openChunkMs = MeetingChunkerConfig().longestOpenMs + 5_000
    static let maxUncovered = 2
    static let maxFailures = 2
    static let timeout: TimeInterval = 45
    /// `nextWake` never asks for a pass sooner than this.
    static let minimumWake: TimeInterval = 5

    /// Line IDs of topics the notes do not mention start with this ("U1"); the user's lines are "L1", "L2", ...
    public static let uncoveredPrefix = "U"

    public static func isUncovered(_ lineID: String) -> Bool { lineID.hasPrefix(uncoveredPrefix) }

    private let store: any NotesStore
    private let scheduler: any LLMScheduling
    private let clock: any MeetingClock
    private var prompt: MeetingPrompt?
    /// One pass per meeting at a time; later callers queue in order.
    private var running: Set<MeetingID> = []
    private var waiters: [MeetingID: [CheckedContinuation<Void, Never>]] = [:]
    /// Meetings with an `enhanceReady` already queued: one more would see the same notes.
    private var readyQueued: Set<MeetingID> = []
    /// Malformed answers per meeting, line and hash.
    private var failures: [String: Int] = [:]

    public init(store: any NotesStore, scheduler: any LLMScheduling, clock: any MeetingClock = SystemMeetingClock()) {
        self.store = store
        self.scheduler = scheduler
        self.clock = clock
    }

    /// During the meeting: enhances the lines that are ready. Errors leave the lines for a later pass.
    public func enhanceReady(_ meetingID: MeetingID) async {
        guard readyQueued.insert(meetingID).inserted else { return }
        await lock(meetingID)
        readyQueued.remove(meetingID)
        defer { unlock(meetingID) }
        try? await pass(meetingID, afterStop: false)
    }

    /// After stop: every remaining line, then the topics the notes do not mention (once). While chunks are still
    /// being transcribed, the lines whose windows hold them wait for the next call. While the meeting still records
    /// (Summarize now) this is the pass during the meeting: only lines whose window is final go out, and no empty
    /// addition or topic is saved. Throws the first error of a call; lines not reached stay for the next `finish`.
    /// Returns without an error once the meeting is gone.
    public func finish(_ meetingID: MeetingID) async throws {
        await lock(meetingID)
        defer { unlock(meetingID) }
        try await pass(meetingID, afterStop: true)
    }

    /// The current enhancements in line order, each with `stale` true when its line changed since; then the
    /// topics the notes do not mention that have an addition. Lines no longer in the notes are left out. An empty
    /// addition means the transcript adds nothing to that line.
    public func enhancements(_ meetingID: MeetingID) async throws -> [(NoteEnhancement, stale: Bool)] {
        let current = Self.current(try await store.artifacts(meetingID: meetingID, kind: .enhancement))
            .mapValues(\.enhancement)
        let lines = try await store.notes(meetingID: meetingID).map(NoteLineStamps.stamped) ?? []
        var result: [(NoteEnhancement, stale: Bool)] = []
        for line in lines {
            guard let enhancement = current[line.stamp.id] else { continue }
            result.append((enhancement, stale: enhancement.lineHash != MeetingTextMatch.lineHash(line.text)))
        }
        for id in current.keys.filter(Self.isUncovered).sorted() {
            if let topic = current[id], !topic.addition.isEmpty { result.append((topic, stale: false)) }
        }
        return result
    }

    /// When a pass during the meeting could next send lines that wait only for time: a line turning 2 minutes old,
    /// the audio of its window passing the longest a chunk stays open on a track not chunked past it (once the
    /// recorder lets a take's held frames go), or the oldest ready line reaching 10 minutes. Lines waiting for a chunk
    /// being transcribed are woken by the transcript, not by time. Nil when nothing waits for time or the meeting is
    /// not recording (a pause stops its time); never sooner than 5 s from now. The app calls `enhanceReady` then, as
    /// it does on every saved transcript line, and asks again after each pass and after the notes are saved.
    public func nextWake(_ meetingID: MeetingID) async -> Date? {
        guard let meeting = try? await store.meeting(meetingID), meeting.state == .recording,
              let notes = try? await store.notes(meetingID: meetingID),
              let artifacts = try? await store.artifacts(meetingID: meetingID, kind: .enhancement),
              let chunks = try? await store.chunks(meetingID: meetingID),
              let marks = try? await store.marks(meetingID: meetingID) else { return nil }
        let now = Self.recorded(meeting, chunks: chunks)
        let tracks = Self.tracks(meeting)
        let times = pending(NoteLineStamps.stamped(notes).compactMap(Self.item), current: Self.current(artifacts),
                            now: now, meetingID: meetingID)
            .compactMap { item -> (ms: Int, ready: Int)? in
                guard let ms = item.ms, let ready = Self.readyAt(item, chunks: chunks, tracks: tracks, marks: marks)
                else { return nil }
                return (ms, ready)
            }
        // A pass sends once four lines are ready, or once the oldest ready one has waited 10 minutes.
        let thresholds = Set(times.map(\.ready) + times.map { max($0.ready, $0.ms + Self.readyWaitMs) })
        let wake = thresholds.filter { $0 > now }.sorted().first { at in
            let ready = times.filter { $0.ready <= at }
            return ready.count >= Self.batchItems || ready.contains { $0.ms + Self.readyWaitMs <= at }
        }
        guard let wake else { return nil }
        return clock.now().addingTimeInterval(max(Self.minimumWake, Double(wake - now) / 1_000))
    }

    // MARK: - Passes

    private func lock(_ meetingID: MeetingID) async {
        guard running.insert(meetingID).inserted else {
            await withCheckedContinuation { waiters[meetingID, default: []].append($0) }
            return
        }
    }

    private func unlock(_ meetingID: MeetingID) {
        guard var queue = waiters[meetingID], !queue.isEmpty else {
            running.remove(meetingID)
            return
        }
        let next = queue.removeFirst()
        waiters[meetingID] = queue.isEmpty ? nil : queue
        next.resume()
    }

    /// One note line to fill in, or a topic the notes do not mention.
    private struct Item {
        var id: String
        /// The line as typed, outer spaces trimmed; empty for a topic.
        var text: String
        var ms: Int?
        var hash: String
        /// Excerpt lines (indexes of the meeting's visible transcript), in time order.
        var lines: [Int] = []
    }

    /// One pass; a meeting deleted meanwhile (its artifacts can no longer be saved) ends it quietly.
    private func pass(_ meetingID: MeetingID, afterStop: Bool) async throws {
        do {
            try await enhance(meetingID, afterStop: afterStop)
        } catch MeetingStoreError.notFound {
            dropFailures(of: meetingID)
        }
    }

    /// `afterStop` asks for the pass after stop, which a meeting still recording never gets.
    private func enhance(_ meetingID: MeetingID, afterStop requested: Bool) async throws {
        guard let notes = try await store.notes(meetingID: meetingID) else {
            // No notes, or no meeting any more: no line of it can have failed.
            dropFailures(of: meetingID)
            return
        }
        let all = NoteLineStamps.stamped(notes).compactMap(Self.item)
        guard !all.isEmpty else { return }
        let saved = Self.current(try await store.artifacts(meetingID: meetingID, kind: .enhancement))
        let current = saved.mapValues(\.enhancement)
        let meeting = try await store.meeting(meetingID)
        let afterStop = requested && meeting?.state.isLive != true
        let lines = AskEngineContext.lines(try await store.segments(meetingID: meetingID, includeHidden: false))
        let chunks = try await store.chunks(meetingID: meetingID)
        let now = Self.recorded(meeting, chunks: chunks)
        var items = pending(all, current: saved, now: now, meetingID: meetingID)
        let unsettled = chunks.filter { !$0.status.isSettled }
        if afterStop {
            // The transcript may still be catching up: a line whose window holds audio not yet transcribed waits,
            // and so does a line with no stamp, which searches the whole meeting.
            items = items.filter { item in
                guard let ms = item.ms else { return unsettled.isEmpty }
                return !unsettled.contains { $0.startMs < ms + Self.afterMs && $0.endMs > ms - Self.beforeMs }
            }
        } else {
            let tracks = Self.tracks(meeting)
            let marks = try await store.marks(meetingID: meetingID)
            items = items.filter { Self.ready($0, now: now, chunks: chunks, tracks: tracks, marks: marks) }
            let oldest = items.compactMap(\.ms).min()
            guard items.count >= Self.batchItems || oldest.map({ $0 + Self.readyWaitMs <= now }) == true else { return }
        }
        // Once the whole transcript is final: empty additions for lines nothing backs, and the topics (once).
        let settled = afterStop && unsettled.isEmpty
        let topics = settled && !lines.isEmpty && !current.keys.contains(where: Self.isUncovered)
        guard !items.isEmpty || topics else { return }
        let prompt = try loadPrompt()

        var work: [Item] = []
        for var item in items {
            item.lines = try await excerpts(for: item, lines: lines, meetingID: meetingID)
            if !item.lines.isEmpty {
                work.append(item)
            } else if settled {
                // Nothing in the transcript can back the line: an empty addition, without a call. Before that, a
                // later match may still come, so the line waits.
                try await save(item, addition: "", cites: [], meetingID: meetingID, meeting: meeting, lines: lines,
                               read: now, prompt: prompt, tokens: nil)
            }
        }
        if topics {
            // Every line's excerpts count as noted, enhanced earlier or not, so the topics do not depend on the pass.
            var reached = work
            for var item in all where !work.contains(where: { $0.id == item.id }) {
                item.lines = try await excerpts(for: item, lines: lines, meetingID: meetingID)
                reached.append(item)
            }
            work += Self.uncovered(lines, items: reached, enhanced: Array(current.values))
                .filter { !hasFailed($0, meetingID: meetingID) }
        }
        let header = Self.header(meeting, lines: lines)
        for batch in Self.batches(work, header: header, lines: lines, system: prompt.text) {
            try await run(batch, meetingID: meetingID, meeting: meeting, lines: lines, read: now, prompt: prompt,
                          header: header)
        }
    }

    /// The lines a pass has work for: no addition for the line as it reads now, or one read before the meeting was
    /// recorded to the end of the line's window (to its end for a line typed after stop) when more is recorded now,
    /// which only a resumed meeting has. Lines that failed twice are left out.
    private func pending(_ all: [Item], current: [String: Saved], now: Int, meetingID: MeetingID) -> [Item] {
        all.filter { item in
            guard !hasFailed(item, meetingID: meetingID) else { return false }
            guard let saved = current[item.id], saved.enhancement.lineHash == item.hash else { return true }
            guard let read = saved.read, read < now else { return false }
            return item.ms.map { read < $0 + Self.afterMs } ?? true
        }
    }

    /// How far the meeting is recorded: its recorded time, or its last chunk's end when that is further.
    private static func recorded(_ meeting: MeetingRecord?, chunks: [ChunkJob]) -> Int {
        max(meeting?.recordedMs ?? 0, chunks.map(\.endMs).max() ?? 0)
    }

    /// The tracks a window waits for: You alone when the call side was not recorded.
    private static func tracks(_ meeting: MeetingRecord?) -> [Track] {
        meeting?.systemAudio == .off || meeting?.systemAudio == .denied ? [.me] : [.me, .them]
    }

    private func loadPrompt() throws -> MeetingPrompt {
        if let prompt { return prompt }
        let loaded = try MeetingPrompts.load(MeetingPrompts.enhanceNotes)
        prompt = loaded
        return loaded
    }

    private func failureKey(_ meetingID: MeetingID, _ item: Item) -> String {
        "\(meetingID.uuidString)/\(item.id)/\(item.hash)"
    }

    private func hasFailed(_ item: Item, meetingID: MeetingID) -> Bool {
        failures[failureKey(meetingID, item), default: 0] >= Self.maxFailures
    }

    private func dropFailures(of meetingID: MeetingID) {
        let prefix = meetingID.uuidString + "/"
        failures = failures.filter { !$0.key.hasPrefix(prefix) }
    }

    /// A stored addition and how far the meeting was recorded when it was written (nil before that was kept).
    private struct Saved {
        var enhancement: NoteEnhancement
        var read: Int?
    }

    /// The current enhancement per line ID (later artifacts win).
    private static func current(_ artifacts: [Artifact]) -> [String: Saved] {
        var byLine: [String: Saved] = [:]
        for artifact in artifacts where artifact.kind == .enhancement {
            guard let json = artifact.json,
                  let enhancement = try? JSONDecoder().decode(NoteEnhancement.self, from: Data(json.utf8)) else { continue }
            let read = (try? JSONDecoder().decode(ReadMark.self, from: Data(json.utf8)))?.read
            byLine[enhancement.lineID] = Saved(enhancement: enhancement, read: read)
        }
        return byLine
    }

    // MARK: - Items and excerpts

    private static let heading = TextPattern(#"^#{1,6}(?:\s|$)"#)

    /// A line is an item unless it is a heading ("# Pricing", or a short label ending in a colon), has no words,
    /// or is long prose (40 words or more).
    private static func item(_ line: NoteLineStamps.Line) -> Item? {
        let text = line.text.trimmingCharacters(in: .whitespaces)
        let words = MeetingTextMatch.words(text).count
        guard words > 0, words < maxItemWords, !heading.contains(text), !(text.hasSuffix(":") && words <= 5)
        else { return nil }
        return Item(id: line.stamp.id, text: text, ms: line.stamp.ms, hash: MeetingTextMatch.lineHash(line.text))
    }

    /// The line is old enough and its excerpt window is final on every recorded track: every chunk that starts
    /// before stamp + 30 s is settled, and the track's chunks reach that time or its frames reached the chunker
    /// long after it (an open dictation take holds the mic's frames back).
    private static func ready(_ item: Item, now: Int, chunks: [ChunkJob], tracks: [Track], marks: [MeetingMark]) -> Bool {
        readyAt(item, chunks: chunks, tracks: tracks, marks: marks).map { $0 <= now } ?? false
    }

    /// The recorded time from which `ready` holds with the chunks as they are: the line's age, and on each track whose
    /// chunks end before the window does, its frames reaching the chunker `openChunkMs` after the window. Nil for a
    /// line with no stamp, or while a chunk in its window is being transcribed.
    private static func readyAt(_ item: Item, chunks: [ChunkJob], tracks: [Track], marks: [MeetingMark]) -> Int? {
        guard let ms = item.ms else { return nil }
        let end = ms + afterMs
        var at = ms + readyAgeMs
        for track in tracks {
            let own = chunks.filter { $0.track == track }
            guard own.filter({ $0.startMs < end }).allSatisfy(\.status.isSettled) else { return nil }
            if (own.map(\.endMs).max() ?? .min) >= end { continue }
            at = max(at, MeetingChunkerConfig.reachedAt(track, ms: end + openChunkMs, marks: marks))
        }
        return at
    }

    private func excerpts(for item: Item, lines: [AskEngineContext.Line], meetingID: MeetingID) async throws -> [Int] {
        let timeWindow = item.ms.map { ms in
            AskEngineContext.window(lines, from: ms - Self.beforeMs, to: ms + Self.afterMs)
        } ?? []
        var hit: Int?
        let words = AskEngineContext.contentWords(item.text)
        if words.count >= 2 {
            let inWindow = Set(timeWindow)
            hit = try await AskEngineContext.search(store, meetingID: meetingID, words: words, lines: lines, limit: 5)
                .first { !inWindow.contains($0) }
        }
        var chosen: [Int] = []
        if let ms = item.ms {
            let budget = Self.itemExcerptTokens - (hit == nil ? 0 : Self.searchExcerptTokens)
            chosen = AskEngineContext.nearest(timeWindow, in: lines, to: ms, budget: budget, laterWeight: 2)
        }
        if let hit {
            let line = lines[hit]
            let used = chosen.reduce(0) { $0 + lines[$1].tokens }
            let window = AskEngineContext.window(lines, from: line.startMs - Self.searchWidenMs,
                                                 to: line.endMs + Self.searchWidenMs).filter { !chosen.contains($0) }
            chosen += AskEngineContext.nearest(window, in: lines, to: line.startMs, budget: Self.itemExcerptTokens - used)
        }
        return chosen.sorted()
    }

    private static let topicWords = TextPattern(
        #"\b(?:decided|decide|agreed|agree|deadline|by (?:monday|tuesday|wednesday|thursday|friday)|action items?"#
            + #"|next steps?|follow[ -]?ups?|budget|launch|blockers?|risks?|approved|assigned)\b"#,
        .caseInsensitive)

    /// Up to 2 windows (30 s around matching lines, overlapping ones merged) that sound like decisions, deadlines or
    /// next steps and that no item's time window, excerpts or cited lines reach; most matches first, then earliest.
    private static func uncovered(_ lines: [AskEngineContext.Line], items: [Item],
                                  enhanced: [NoteEnhancement]) -> [Item] {
        var touched = Set<Int>()
        for item in items {
            if let ms = item.ms { touched.formUnion(AskEngineContext.window(lines, from: ms - beforeMs, to: ms + afterMs)) }
            touched.formUnion(item.lines)
        }
        for cite in enhanced.flatMap(\.cites) {
            touched.formUnion(AskEngineContext.window(lines, from: cite.ms - searchWidenMs, to: cite.ms + searchWidenMs))
        }
        var windows: [(lines: [Int], matches: Int, first: Int)] = []
        for line in lines where !touched.contains(line.index) && topicWords.contains(line.segment.text) {
            let window = AskEngineContext.window(lines, from: line.startMs - searchWidenMs, to: line.endMs + searchWidenMs)
            if let last = windows.last, let end = last.lines.last, let start = window.first, start <= end {
                windows[windows.count - 1].lines = Array(Set(last.lines + window)).sorted()
                windows[windows.count - 1].matches += 1
            } else {
                windows.append((window, 1, line.index))
            }
        }
        return windows.sorted { ($0.matches, -$0.first) > ($1.matches, -$1.first) }.prefix(maxUncovered)
            .sorted { $0.first < $1.first }
            .enumerated().map { number, window in
                let kept = AskEngineContext.nearest(window.lines, in: lines, to: lines[window.first].startMs,
                                                    budget: itemExcerptTokens)
                let text = kept.map { lines[$0].segment.text }.joined(separator: " ")
                return Item(id: uncoveredPrefix + String(number + 1), text: "", ms: lines[window.first].startMs,
                            hash: MeetingTextMatch.lineHash(text), lines: kept)
            }
    }

    // MARK: - Batches

    /// Batches of at most 4 items and 2,000 input tokens, system prompt included. Items whose excerpts overlap form
    /// a group and go out together (cut into pieces when a group does not fit one call), so shared lines are sent
    /// once; each piece then joins the first batch it fits. Items in time order: lines typed after stop, then the
    /// topics, last.
    private static func batches(_ items: [Item], header: String, lines: [AskEngineContext.Line],
                                system: String) -> [[Item]] {
        let ordered = items.enumerated().sorted { a, b in
            (isUncovered(a.element.id) ? 1 : 0, a.element.ms ?? .max, a.offset)
                < (isUncovered(b.element.id) ? 1 : 0, b.element.ms ?? .max, b.offset)
        }.map(\.element)
        let systemTokens = PromptBuilder.estimateTokens(system)
        func fits(_ batch: [Item]) -> Bool {
            batch.count <= batchItems
                && systemTokens + PromptBuilder.estimateTokens(user(batch, header: header, lines: lines)) <= batchInputTokens
        }

        var group = [Int](repeating: -1, count: ordered.count)
        var groups: [[Item]] = []
        for start in ordered.indices where group[start] < 0 {
            group[start] = groups.count
            var members: [Int] = []
            var stack = [start]
            while let member = stack.popLast() {
                members.append(member)
                let shared = Set(ordered[member].lines)
                for other in ordered.indices where group[other] < 0 && !shared.isDisjoint(with: ordered[other].lines) {
                    group[other] = groups.count
                    stack.append(other)
                }
            }
            groups.append(members.sorted().map { ordered[$0] })
        }

        var batches: [[Item]] = []
        for members in groups {
            var pieces: [[Item]] = []
            for item in members {
                if let last = pieces.last, fits(last + [item]) {
                    pieces[pieces.count - 1].append(item)
                } else {
                    pieces.append([item])
                }
            }
            for piece in pieces {
                if let index = batches.firstIndex(where: { fits($0 + piece) }) {
                    batches[index] += piece
                } else {
                    batches.append(piece)
                }
            }
        }
        return batches
    }

    private static func header(_ meeting: MeetingRecord?, lines: [AskEngineContext.Line]) -> String {
        var rows: [String] = []
        if let title = meeting?.title.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            rows.append("Title: " + String(title.prefix(200)))
        }
        let length = max(meeting?.recordedMs ?? 0, lines.map(\.endMs).max() ?? 0)
        rows.append("Length: " + MeetingTimeline.stamp(ms: length))
        return rows.joined(separator: "\n")
    }

    /// The user message: the meeting, the items, then their excerpts in time order, each run of neighbouring
    /// lines headed by the items it belongs to.
    private static func user(_ batch: [Item], header: String, lines: [AskEngineContext.Line]) -> String {
        let items = batch.map { item -> String in
            if isUncovered(item.id) { return "\(item.id) (a topic the notes do not mention)" }
            let when = item.ms.map { "typed at " + MeetingTimeline.stamp(ms: $0) } ?? "typed after the meeting"
            return "\(item.id) (\(when)): \(item.text)"
        }.joined(separator: "\n")
        var runs: [[Int]] = []
        for index in Set(batch.flatMap(\.lines)).sorted() {
            if let last = runs.last?.last, index == last + 1 {
                runs[runs.count - 1].append(index)
            } else {
                runs.append([index])
            }
        }
        let excerpts = runs.map { run -> String in
            let owners = batch.filter { !Set($0.lines).isDisjoint(with: run) }.map(\.id)
            return "For \(owners.joined(separator: ", ")):\n" + run.map { lines[$0].text }.joined(separator: "\n")
        }.joined(separator: "\n\n")
        return [MeetingPromptText.wrap("meeting", header), MeetingPromptText.wrap("items", items),
                MeetingPromptText.wrap("excerpts", excerpts)].joined(separator: "\n")
    }

    // MARK: - Calls

    private func run(_ batch: [Item], meetingID: MeetingID, meeting: MeetingRecord?, lines: [AskEngineContext.Line],
                     read: Int, prompt: MeetingPrompt, header: String) async throws {
        var request = ChatRequest.meeting(model: GroqEndpoint.meetingLargeModel, system: prompt.text,
                                          user: Self.user(batch, header: header, lines: lines),
                                          maxCompletionTokens: Self.completionTokens, timeout: Self.timeout)
        var retried = false
        while true {
            let response: ChatResponse
            do {
                response = try await scheduler.perform(LLMCall(
                    key: Self.key(meetingID, batch), meetingID: meetingID, priority: .enhance,
                    request: request,
                    estimatedInputTokens: PromptBuilder.estimateTokens(request.system)
                        + PromptBuilder.estimateTokens(request.user)))
            } catch let error as GroqError where AskEngineContext.isJSONFailure(error) {
                failed(batch, meetingID: meetingID)
                return
            }
            if let wire = EnhanceWire.parse(response.text) {
                let share = response.usage.map { $0.totalTokens / batch.count }
                let sent = Dictionary(grouping: batch.flatMap { $0.lines.map { lines[$0] } }) { $0.startMs / 1_000 }
                for item in batch {
                    let (addition, cites) = Self.checked(wire.entries[item.id], item: item, sent: sent)
                    try await save(item, addition: addition, cites: cites, meetingID: meetingID, meeting: meeting,
                                   lines: lines, read: read, prompt: prompt, tokens: share)
                }
                return
            }
            if response.finishReason == "length", !retried, let larger = AskEngineContext.largerCap(request) {
                retried = true
                request.maxCompletionTokens = larger
                continue
            }
            failed(batch, meetingID: meetingID)
            return
        }
    }

    /// "<meeting>/enhance/<n>", with n the batch's first line ID and the start of its hash ("L3-1f2e3d4c"): the same
    /// work keeps its key across passes, and an edited line is new work.
    private static func key(_ meetingID: MeetingID, _ batch: [Item]) -> String {
        "\(meetingID.uuidString)/enhance/\(batch[0].id)-\(batch[0].hash.prefix(8))"
    }

    private func failed(_ batch: [Item], meetingID: MeetingID) {
        for item in batch { failures[failureKey(meetingID, item), default: 0] += 1 }
    }

    /// An addition is kept only with at least one cited time that was a line of this batch, and only when it says
    /// more than the line it follows; otherwise the line gets an empty addition.
    private static func checked(_ entry: EnhanceWire.Entry?, item: Item,
                                sent: [Int: [AskEngineContext.Line]]) -> (String, [Citation]) {
        guard let entry else { return ("", []) }
        let addition = AskEngineContext.tidy(entry.addition)
        var seen = Set<Int>()
        let cites = entry.cites.compactMap { cite -> Citation? in
            guard let ms = AskEngineContext.stampMs(cite),
                  let line = sent[ms / 1_000]?.min(by: { $0.index < $1.index }),
                  seen.insert(line.startMs).inserted else { return nil }
            return Citation(ms: line.startMs)
        }.sorted { $0.ms < $1.ms }
        guard !addition.isEmpty, !cites.isEmpty,
              item.text.isEmpty || !MeetingTextMatch.supports(quote: addition, line: item.text) else { return ("", []) }
        return (addition, cites)
    }

    /// Saves the addition with `read`, how far the meeting was recorded, beside the enhancement's own keys.
    private func save(_ item: Item, addition: String, cites: [Citation], meetingID: MeetingID, meeting: MeetingRecord?,
                      lines: [AskEngineContext.Line], read: Int, prompt: MeetingPrompt, tokens: Int?) async throws {
        let enhancement = NoteEnhancement(lineID: item.id, lineHash: item.hash, addition: addition, cites: cites)
        let json = String(decoding: try JSONEncoder().encode(Stored(enhancement: enhancement, read: read)), as: UTF8.self)
        try await store.saveArtifact(Artifact(
            meetingID: meetingID, kind: .enhancement, lineID: item.id, json: json,
            markdown: addition.isEmpty ? nil : addition, inputRevision: meeting?.revision ?? 0,
            inputThroughMs: item.lines.map { lines[$0].endMs }.max(), model: GroqEndpoint.meetingLargeModel,
            promptVersion: prompt.version, tokens: tokens, createdAt: clock.now()))
    }
}

/// An enhancement as its artifact keeps it: `NoteEnhancement`'s keys and "read".
private struct Stored: Encodable {
    var enhancement: NoteEnhancement
    var read: Int

    private enum Key: String, CodingKey { case read }

    func encode(to encoder: Encoder) throws {
        try enhancement.encode(to: encoder)
        var container = encoder.container(keyedBy: Key.self)
        try container.encode(read, forKey: .read)
    }
}

/// The "read" of a stored enhancement; nil in one saved before it was kept.
private struct ReadMark: Decodable {
    var read: Int?
}

/// `{"items": [{"id": "L3", "addition": "...", "cites": ["12:31"]}], "uncovered": [...]}`; an answer without an
/// "items" list is malformed. IDs are matched case-insensitively.
private struct EnhanceWire: Decodable {
    struct Entry {
        var addition: String
        var cites: [String]
    }

    var entries: [String: Entry] = [:]

    private enum Key: String, CodingKey { case items, uncovered }

    private struct Loose: Decodable {
        var id: String?
        var addition: String?
        var cites: [String]

        private enum Key: String, CodingKey { case id, addition, cites }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: Key.self)
            id = try? container.decode(String.self, forKey: .id)
            addition = try? container.decode(String.self, forKey: .addition)
            cites = ((try? container.decode([AskEngineContext.LooseCite].self, forKey: .cites)) ?? []).compactMap(\.stamp)
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        let items = try container.decode([Loose].self, forKey: .items)
        let topics = (try? container.decode([Loose].self, forKey: .uncovered)) ?? []
        for entry in items + topics {
            guard let id = entry.id?.trimmingCharacters(in: .whitespaces).uppercased(), !id.isEmpty,
                  entries[id] == nil else { continue }
            entries[id] = Entry(addition: entry.addition ?? "", cites: entry.cites)
        }
    }

    static func parse(_ content: String) -> EnhanceWire? {
        guard let data = MeetingLLMOutput.jsonObject(content) else { return nil }
        return try? JSONDecoder().decode(EnhanceWire.self, from: data)
    }
}
