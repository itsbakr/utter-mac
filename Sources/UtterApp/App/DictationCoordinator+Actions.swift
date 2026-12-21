import AppKit
import UtterCore

enum RerunOutcome {
    /// The updated record (not saved yet) and the text to deliver; nil text means no speech.
    case done(HistoryRecord, String?)
    case failed(FailureReason)
}

/// What the menu, pill, History and Settings ask for (SPEC 7.5, 10.3).
extension DictationCoordinator: AppActions {
    func stopFromPill() { hotkey.send(.externalStop) }
    func cancelFromPill() { hotkey.send(.externalCancel) }

    func undoCancel(_ id: TakeID) {
        Task {
            guard let record = await history.record(id: id) else { return }
            await insertStored(record)
        }
    }

    /// The newest take that has (or can get) text: inserted, copied, cancelled or failed, with text or audio.
    func pasteLast() {
        Task {
            let recent = await history.query(HistoryQuery(statuses: [.inserted, .copied, .cancelled, .failed], limit: 10))
            let lastID = model.lastResultID
            guard let record = recent.first(where: {
                $0.id == lastID || $0.canDeliverText(hasAudio: Self.audioURL(for: $0) != nil)
            }) else {
                showIfIdle(Notice(kind: .copied, message: "Nothing to paste yet"))
                return
            }
            await insertStored(record)
        }
    }

    func copyLast() {
        Task {
            let record = await history.latest(statuses: [.inserted, .copied])
            guard let text = record?.finalText ?? model.lastResultText, !text.isEmpty else {
                showIfIdle(Notice(kind: .copied, message: "Nothing to copy yet"))
                return
            }
            await inserter.copy(text)
            showIfIdle(Notice(kind: .copied, message: "Copied"))
        }
    }

    func undoCleanup(activityAtOpen: Int?) { performUndoCleanup(activityAtOpen: activityAtOpen) }

    func activityCount() -> Int { hotkey.activityCount() }

    func refreshInputDevices() { recorder.refreshInputDevices() }

    // MARK: - Undo cleanup (SPEC 7.7)

    /// The chord, the bar's chip and the menu items. The tap counted what asked for the undo too: the chord's
    /// key-down, the chip's click, or the click that opened a menu, whose count is `activityAtOpen` (later
    /// clicks and keys went to the menu). That one event is allowed for.
    func performUndoCleanup(activityAtOpen: Int? = nil) {
        guard !undoCleanupRunning else { return }
        guard let cleaned = lastCleaned else {
            showIfIdle(Notice(kind: .copied, message: "Nothing to undo", duration: 2))
            return
        }
        undoCleanupRunning = true
        Task {
            let outcome = await UndoCleanup.run(cleaned, inserter: inserter,
                                                activityCount: activityAtOpen ?? hotkey.activityCount(),
                                                activityAllowance: 1)
            undoCleanupRunning = false
            switch outcome {
            case .replaced:
                markCleanupUndone(cleaned)
                showIfIdle(Notice(kind: .cleanupUndone, message: "Using raw text", duration: 1.5))
            case .copied(.sent):
                showIfIdle(Notice(kind: .rawCopied, message: "Already sent. Raw text copied"))
            case .copied(.unverified):
                showIfIdle(Notice(kind: .rawCopied, message: "Raw text copied. Select the cleaned text and press Cmd+V",
                                  duration: 5))
            case .unavailable(.alreadyUndone):
                showIfIdle(Notice(kind: .copied, message: "Already using raw text", duration: 2))
            case .unavailable:
                showIfIdle(Notice(kind: .copied, message: "Nothing to undo", duration: 2))
            }
        }
    }

    /// After every insertion of a take: a cleaned dictation becomes the one Undo cleanup can replace for
    /// 10 minutes; any other insertion ends that.
    func noteInsertion(of id: TakeID, lightText: String?, finalText: String, outcome: InsertionOutcome?) {
        guard let light = lightText, outcome == .pasted || outcome == .insertedAX,
              !UndoCleanupPlanner.isIdentical(light, finalText),
              let inserted = inserter.lastInsertion, inserted.takeID == id else {
            refreshUndoCleanup()
            return
        }
        lastCleaned = CleanedInsertion(takeID: id, lightText: light, serial: inserted.serial)
        model.undoCleanupTakeID = id
        let serial = inserted.serial
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(UndoCleanupPlanner.window))
            guard let self, self.lastCleaned?.serial == serial else { return }
            self.model.undoCleanupTakeID = nil
        }
    }

    /// Ends Undo cleanup for the last cleaned take once something else was inserted after it.
    func refreshUndoCleanup() {
        guard let cleaned = lastCleaned, inserter.lastInsertion?.serial != cleaned.serial else { return }
        lastCleaned = nil
        model.undoCleanupTakeID = nil
    }

    /// The row keeps the light text as its final text and is measured again; Paste last now pastes it.
    private func markCleanupUndone(_ cleaned: CleanedInsertion) {
        // The replacement is now the last insertion: another undo says "Already using raw text" until a newer one.
        lastCleaned = CleanedInsertion(takeID: cleaned.takeID, lightText: cleaned.lightText,
                                       serial: inserter.lastInsertion?.serial ?? cleaned.serial, undone: true)
        model.undoCleanupTakeID = nil
        setLastResult(cleaned.lightText, id: cleaned.takeID)
        let id = cleaned.takeID
        let light = cleaned.lightText
        let retention = settingsStore.settings.textRetention
        writeHistory { store in
            guard let record = await store.record(id: id) else { return }
            try await store.upsert(UndoCleanupPlanner.undone(record, lightText: light), textRetention: retention)
        }
    }

    /// History: `model` nil re-cleans the stored raw text (no Whisper call); `style` nil keeps the take's style.
    func retry(_ id: TakeID, model whisper: WhisperModel?, style: AppStyle?) {
        Task {
            guard let record = await history.record(id: id) else { return }
            let target = TargetApp(bundleID: record.appBundleID, name: record.appName, pid: 0, domain: record.domain,
                                   traits: StyleResolver.traits(bundleID: record.appBundleID))
            let context = DictationContext(takeID: id, mode: record.mode, target: target, style: style ?? record.style)
            showIfIdle(.transcribing(record.mode))
            switch await rerun(record, whisper: whisper, context: context) {
            case .done(var updated, let text):
                let wasDelivered = record.status == .inserted || record.status == .copied
                if let text, !wasDelivered {
                    await inserter.copy(text)
                    updated.status = .copied
                    updated.insertion = .copiedOnly
                    setLastResult(text, id: updated.id)
                }
                save(updated)
                showIfIdle(Notice(kind: .recovered, message: text == nil ? "No speech heard"
                                  : wasDelivered ? "Updated in History" : "Retried text copied", takeID: id))
            case .failed(let reason):
                showIfIdle(Self.failureNotice(reason, takeID: id))
            }
        }
    }

    func insertAtCaret(_ id: TakeID) {
        Task {
            guard let record = await history.record(id: id) else { return }
            await insertStored(record)
        }
    }

    func setPaused(_ paused: Bool) { settingsStore.settings.paused = paused }

    func hidePill(for interval: TimeInterval) { settingsStore.settings.pillHiddenUntil = Date().addingTimeInterval(interval) }

    func addSelectionToDictionary() {
        Task {
            guard let text = await contextProvider.selectedText() else {
                showIfIdle(Notice(kind: .copied, message: "Select a word or name first"))
                return
            }
            do {
                try lexiconStore.teach(term: text, heardAs: nil, source: .selection)
                showIfIdle(Notice(kind: .copied, message: "Added \u{201C}\(text.prefix(40))\u{201D} to the dictionary"))
            } catch LexiconStoreError.termTooLong {
                showIfIdle(Notice(kind: .copied, message: "Too long for the dictionary"))
            } catch LexiconStoreError.dictionaryUnreadable {
                showIfIdle(Notice(kind: .copied, message: "Fix dictionary.json first"))
            } catch {
                showIfIdle(Notice(kind: .copied, message: "Could not save the dictionary"))
            }
        }
    }

    func saveGroqKey(_ key: String) -> Bool {
        let saved = KeychainStore.saveGroqKey(key)
        refreshKeyState()
        return saved
    }

    func deleteGroqKey() {
        KeychainStore.deleteGroqKey()
        refreshKeyState()
    }

    private func refreshKeyState() {
        model.hasGroqKey = KeychainStore.hasGroqKey()
        model.keychainDenied = KeychainStore.isUnavailable
    }

    func testGroqKey(_ key: String?) async -> Bool {
        await groq.testKey(key)
    }

    func importDevKeyFromEnv() -> Bool {
        #if DEBUG
        let imported = KeychainStore.importDevKeyFromEnv()
        refreshKeyState()
        return imported
        #else
        return false
        #endif
    }

    /// "Check again": asks for the microphone when undetermined, re-checks everything and starts the tap if allowed.
    func requestPermissions() {
        refreshPermissions()
        if model.hotkeyStatus != .running { startHotkey() }
        guard Permissions.microphoneStatus == .notDetermined else { return }
        Task {
            _ = await Permissions.requestMicrophone()
            refreshPermissions()
        }
    }

    // MARK: - Stored takes

    /// Paste last, Undo and Insert at caret: the stored final text, or a re-run from raw text or audio first,
    /// inserted through the normal paste path with a fresh context.
    func insertStored(_ record: HistoryRecord) async {
        let context = await contextProvider.capture(takeID: record.id, mode: .dictation, settings: settingsStore.settings)
        if let blocked = context.blockedReason {
            showIfIdle(blockedNotice(blocked, context))
            return
        }
        var updated = record
        // "Don't keep text" leaves the row empty; the last result is still in memory.
        var text = record.finalText ?? (record.id == model.lastResultID ? model.lastResultText : nil)
        if text?.isEmpty ?? true {
            showIfIdle(.transcribing(record.mode))
            switch await rerun(record, whisper: nil, context: context) {
            case .done(let rerun, let rerunText):
                updated = rerun
                text = rerunText
            case .failed(let reason):
                showIfIdle(Self.failureNotice(reason, takeID: record.id))
                return
            }
        }
        guard let text, !text.isEmpty else {
            showIfIdle(Notice(kind: .noSpeech, message: "No speech heard"))
            return
        }
        showIfIdle(.inserting)
        var outcome = await inserter.insert(InsertionRequest(text: text, context: context, takeID: record.id))
        refreshUndoCleanup()
        if outcome == .failed {
            await inserter.copy(text)
            outcome = .copiedOnly
        }
        updated.status = Self.status(for: outcome)
        updated.insertion = outcome
        setLastResult(text, id: updated.id)
        save(updated)
        if let notice = insertionNotice(outcome, context: context) {
            showIfIdle(notice)
        } else if recordingID == nil, processingOrder.isEmpty {
            model.phase = .idle
        }
    }

    /// Re-runs a stored take: from its raw text when there is one and no Whisper model was asked for,
    /// otherwise from its audio. Returns the updated record (not yet saved) and the text to deliver.
    func rerun(_ record: HistoryRecord, whisper: WhisperModel?,
               context: DictationContext) async -> RerunOutcome {
        let settings = settingsStore.settings
        var config = settings.pipelineConfig
        if let whisper { config.whisperModel = whisper }
        let lexicon = lexiconStore.snapshot
        var updated = record
        let assembly: TranscriptAssembly
        if whisper == nil, let raw = record.rawText, !raw.isEmpty {
            assembly = TranscriptAssembly(text: raw, chunkTexts: record.chunkTexts,
                                          model: record.whisperModel ?? config.whisperModel, requests: 0,
                                          uploadedSeconds: 0, postReleaseMs: 0, whisperPrompt: record.whisperPrompt,
                                          usedFallbackModel: false)
        } else {
            guard let url = Self.audioURL(for: record) else { return .failed(.audio) }
            let decoded = await Task.detached(priority: .userInitiated) { () -> PCMAudio? in
                url.pathExtension == "pcm" ? try? AudioCodec.readRawPCM(url) : try? AudioCodec.decode(contentsOf: url)
            }.value
            guard let pcm = decoded, !pcm.samples.isEmpty else { return .failed(.audio) }
            do {
                assembly = try await TranscriptionSession.transcribe(pcm, transcriber: groq, quota: quota, config: config,
                                                                     glossaryPrompt: lexicon.whisperPrompt())
            } catch {
                return .failed(FailureReason(error: error) ?? .server)
            }
            updated.uploadedSeconds = assembly.uploadedSeconds
            updated.whisperPrompt = assembly.whisperPrompt
            updated.chunkTexts = assembly.chunkTexts
            updated.whisperModel = assembly.model
        }
        updated.rawText = assembly.text
        updated.style = context.style
        guard !assembly.text.isEmpty else {
            updated.status = .noSpeech
            return .done(updated, nil)
        }
        if model.phase.isProcessing { showIfIdle(.cleaning(record.mode)) }
        let result = record.mode == .command
            ? await pipeline.command(instruction: assembly, selection: record.selectionOriginal, context: context,
                                     lexicon: lexicon, config: config)
            : await pipeline.finish(transcript: assembly, context: context, lexicon: lexicon, config: config)
        if case .failed(let reason) = result.outcome { return .failed(reason) }
        updated.rulesText = result.rulesText.isEmpty ? nil : result.rulesText
        updated.llmOutput = result.llmOutput
        updated.finalText = result.finalText.isEmpty ? nil : result.finalText
        updated.pressEnter = result.pressEnter
        updated.skipReason = result.skipReason
        updated.fallbackReason = result.fallbackReason
        updated.failureReason = nil
        updated.retryAfter = nil
        updated.usage = result.usage
        updated.cleanupModel = result.cleanupModel
        updated.dictionaryUses = result.dictionaryEntriesUsed.count
        updated.snippetUses = result.snippetsUsed.count
        updated.snippetWords = result.snippetWords
        lexiconStore.recordUse(entries: result.dictionaryEntriesUsed, snippets: result.snippetsUsed)
        if case .noSpeech = result.outcome { updated.status = .noSpeech }
        return .done(updated, updated.finalText)
    }

    /// The row's audio file, or one still being archived (a Cancelled Undo can come before the row is updated).
    static func audioURL(for record: HistoryRecord) -> URL? {
        let names = [record.audioFile].compactMap { $0 }
            + ["flac", "m4a", "pcm"].map { "\(record.id.uuidString).\($0)" }
        return names.lazy.compactMap { AppPaths.audioFile(named: $0) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Automatic retries (SPEC 4.4): failed takes of the last 24 hours, re-run from audio. The newest recovered
    /// text is copied, never pasted, because focus has moved on.
    func runAutomaticRetries() async {
        deliverDeferredRecovery()
        guard model.hasGroqKey, recordingID == nil, processingOrder.isEmpty else { return }
        let startedAt = ProcessInfo.processInfo.systemUptime
        let pending = await history.pendingRetries()
        var newest: (date: Date, text: String, id: TakeID)?
        for record in pending.reversed() where record.mode == .dictation && record.failureReason != .unauthorized {
            guard recordingID == nil, processingOrder.isEmpty else { break }
            var updated = record
            updated.retryCount += 1
            if Self.audioURL(for: record) == nil {
                updated.retryCount = 3
                save(updated)
                continue
            }
            let target = TargetApp(bundleID: record.appBundleID, name: record.appName, pid: 0, domain: record.domain,
                                   traits: StyleResolver.traits(bundleID: record.appBundleID))
            let context = DictationContext(takeID: record.id, mode: .dictation, target: target, style: record.style)
            var limited = false
            switch await rerun(record, whisper: nil, context: context) {
            case .done(let rerun, let text):
                updated = rerun
                updated.retryCount = record.retryCount + 1
                if let text {
                    updated.status = .copied
                    updated.insertion = .copiedOnly
                    if newest.map({ record.createdAt > $0.date }) ?? true { newest = (record.createdAt, text, record.id) }
                }
            case .failed(let reason):
                updated.failureReason = reason
                updated.retryAfter = Date().addingTimeInterval(reason == .speechRateLimited ? 300 : 60)
                limited = reason == .speechRateLimited || reason == .offline
            }
            save(updated)
            if limited { break }
        }
        guard let newest else { return }
        if recordingID == nil, processingOrder.isEmpty {
            await inserter.copy(newest.text)
            setLastResult(newest.text, id: newest.id)
            showIfIdle(Notice(kind: .recovered, message: "Recovered text copied", takeID: newest.id))
        } else {
            // A take started during the re-run: its paste owns the pasteboard now, so copy once it is done.
            deferredRecovery = (newest.text, startedAt)
        }
    }

    /// Copies recovered text held back while a take ran, once nothing records or processes. When a take put its
    /// own text on the clipboard since the retry began, that newer text stays and the recovered one waits in History.
    func deliverDeferredRecovery() {
        guard let recovery = deferredRecovery, recordingID == nil, processingOrder.isEmpty else { return }
        deferredRecovery = nil
        if let copied = inserter.lastPlainCopyUptime, copied > recovery.since {
            showIfIdle(Notice(kind: .recovered, message: "Recovered a failed take, see History"))
            return
        }
        Task {
            await inserter.copy(recovery.text)
            showIfIdle(Notice(kind: .recovered, message: "Recovered text copied"))
        }
    }

    func setLastResult(_ text: String, id: TakeID) {
        model.lastResultText = text
        model.lastResultID = id
    }

    /// Notices and phases from actions outside a take never cover a recording or a take in the pipeline.
    private func showIfIdle(_ notice: Notice) {
        guard recordingID == nil, processingOrder.isEmpty else { return }
        model.phase = .notice(notice)
    }

    private func showIfIdle(_ phase: DictationPhase) {
        guard recordingID == nil, processingOrder.isEmpty else { return }
        model.phase = phase
    }
}

extension DictationCoordinator: HandsFreeStarter {
    /// A click on the resting bar: a hands-free take into the app in front; the panel never takes focus.
    func startHandsFree() { hotkey.send(.externalLock(.dictation)) }
}
