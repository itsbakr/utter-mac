import AppKit
import UtterCore

/// The take task after `stop` (SPEC 4.3 steps 1 to 7). Every exit returns the notice to show, or nil.
extension DictationCoordinator {
    func process(_ take: LiveTake) async -> Notice? {
        let id = take.id

        // 1. Close the take; a silent hold never reaches Groq.
        let recorded: RecordedTake
        do {
            recorded = try await recorder.finish()
        } catch {
            deleteRow(id)
            if let failure = error as? AudioCaptureError, case .microphone(let message) = failure, take.micFailure == nil {
                return Notice(kind: .needsPermission, message: message)
            }
            return nil
        }
        let finalizeMs = (ProcessInfo.processInfo.systemUptime - take.keyUpUptime) * 1_000
        take.record.audioSeconds = recorded.duration
        take.record.voicedSeconds = recorded.voicedDuration
        var context = await take.contextTask?.value
            ?? DictationContext(takeID: id, mode: take.mode, target: .unknown, style: .general)
        take.apply(context)
        if let blocked = context.blockedReason {
            Self.deletePCM(recorded.pcmURL)
            deleteRow(id)
            return blockedNotice(blocked, context)
        }
        guard recorded.longestVoicedRun >= 0.25 else {
            Self.deletePCM(recorded.pcmURL)
            deleteRow(id)
            return recorded.duration > 1.5 ? Notice(kind: .noSpeech, message: "No speech heard") : nil
        }
        if take.mode == .command, (context.caret?.selectionLength ?? 0) > DictationPipeline.maxSelectionCharacters {
            Self.deletePCM(recorded.pcmURL)
            deleteRow(id)
            return Notice(kind: .selectionTooLong, message: "Selection too long")
        }

        // 2. In parallel with Whisper: a locked take re-reads the context (focus may have moved), and
        //    Command Mode without an AX selection tries Cmd+C.
        let preparation = prepareTarget(for: take, keyDown: context)

        // 3. Whisper: wait for chunk uploads still on their way, then the tail.
        await waitForChunks(take, emitted: recorded.chunksEmitted)
        let assembly: TranscriptAssembly
        do {
            assembly = try await take.session.finish(tail: recorded.tail, voicedSeconds: recorded.voicedDuration)
        } catch {
            preparation.cancel()
            guard !take.cancelledByUser, let reason = FailureReason(error: error) else {
                let partial = await take.session.partialAssembly()
                return cancelledWhileProcessing(take, recorded: recorded, rawText: partial?.text)
            }
            return failed(take, recorded: recorded, reason: reason, error: error)
        }
        let encodeMs = await take.session.tailEncodeMs
        take.record.uploadedSeconds = assembly.uploadedSeconds
        take.record.whisperPrompt = assembly.whisperPrompt
        take.record.chunkTexts = assembly.chunkTexts
        take.record.rawText = assembly.text
        take.record.whisperModel = assembly.model
        if take.cancelledByUser { return cancelledWhileProcessing(take, recorded: recorded, rawText: assembly.text) }

        // Voice commands (SPEC 14.1), in dictation and Command Mode: "Yapnip, start notes" inserts nothing, makes no
        // cleanup call and leaves no history row, as a blocked take.
        if let meeting, let command = VoiceCommand.match(assembly.text) {
            preparation.cancel()
            await take.progressive?.cancel()
            Self.deletePCM(recorded.pcmURL)
            deleteRow(id)
            meeting.voiceCommand(command)
            return nil
        }

        let (fresh, selection) = await preparation.value
        if take.mode == .command, let fresh, let blocked = fresh.blockedReason {
            // Focus moved to a password field or a blocked app: its selection is never read or sent.
            Self.deletePCM(recorded.pcmURL)
            deleteRow(id)
            return blockedNotice(blocked, fresh)
        }
        if take.mode == .command { take.record.selectionOriginal = selection }
        var insertBlocked: NoticeKind?
        if let fresh {
            context = fresh
            take.apply(fresh)
            insertBlocked = fresh.blockedReason
        }

        // 4. Rules, skip check, cleanup and guards.
        let result: DictationResult
        if take.mode == .command {
            await take.progressive?.cancel()
            setStage(.cleaning(.command), for: take)
            result = await pipeline.command(instruction: assembly, selection: selection, context: context,
                                            lexicon: take.lexicon, config: take.config)
        } else {
            result = await pipeline.finish(transcript: assembly, context: context, lexicon: take.lexicon,
                                           config: take.config, progressive: take.progressive) { [weak self] _ in
                Task { @MainActor in self?.setStage(.cleaning(.dictation), for: take) }
            }
        }
        if take.cancelledByUser {
            take.record.rulesText = result.rulesText
            return cancelledWhileProcessing(take, recorded: recorded, rawText: assembly.text)
        }

        // 5. Insert, one take at a time in take order.
        setStage(.inserting, for: take)
        await waitForInsertTurn(id)
        if take.cancelledByUser {
            take.record.rulesText = result.rulesText
            return cancelledWhileProcessing(take, recorded: recorded, rawText: assembly.text)
        }
        let replace = take.mode == .command && selection != nil
        var outcome: InsertionOutcome?
        var status = TakeStatus.inserted
        var blockedNotice: Notice?
        switch result.outcome {
        case .text(let text) where insertBlocked != nil:
            // Focus moved to a password field or a blocked app during a hands-free take: never paste there.
            await inserter.copy(text)
            outcome = .copiedOnly
            blockedNotice = Notice(kind: .copied, message: insertBlocked == .passwordField
                                   ? "Password field, text copied" : "\(AppIdentity.name) is off there, text copied")
        case .text(let text):
            var done = await inserter.insert(InsertionRequest(text: text, pressEnter: result.pressEnter, context: context,
                                                              replaceSelection: replace, takeID: id))
            if done == .failed {
                await inserter.copy(text)
                done = .copiedOnly
            }
            outcome = done
        case .pressEnterOnly:
            outcome = await inserter.insert(InsertionRequest(text: "", pressEnter: true, context: context, takeID: id))
        case .noSpeech:
            status = .noSpeech
        case .failed(let reason):
            status = .failed
            take.record.failureReason = reason
        }
        leaveInsertQueue(id)
        if let outcome { status = Self.status(for: outcome) }
        take.record.insertion = outcome

        // 6. History row, use counts, notice.
        record(result, into: take, recorded: recorded, finalizeMs: finalizeMs, encodeMs: encodeMs, status: status)
        lexiconStore.recordUse(entries: result.dictionaryEntriesUsed, snippets: result.snippetsUsed)
        if !result.finalText.isEmpty { setLastResult(result.finalText, id: id) }
        // After the row is queued, so an undo's row update always lands after it.
        noteInsertion(of: id, lightText: result.lightText, finalText: result.finalText, outcome: outcome)

        // 7. Audio for History, off the critical path.
        archiveAudio(of: take, pcmURL: recorded.pcmURL, as: status == .failed ? .flac : .aac)

        if let blockedNotice { return blockedNotice }
        if let outcome, let notice = insertionNotice(outcome, context: context) { return notice }
        switch result.outcome {
        case .noSpeech: return Notice(kind: .noSpeech, message: "No speech heard")
        case .failed: return result.notice ?? Notice(kind: .commandFailed, message: "Command failed, selection unchanged")
        default: return result.notice
        }
    }

    // MARK: - Steps

    private func prepareTarget(for take: LiveTake, keyDown: DictationContext) -> Task<(DictationContext?, String?), Never> {
        let provider = contextProvider
        let id = take.id
        let mode = take.mode
        let locked = take.locked
        let settings = take.settings
        return Task {
            let fresh = locked ? await provider.capture(takeID: id, mode: mode, settings: settings) : nil
            guard mode == .command, fresh?.blockedReason == nil else { return (fresh, nil) }
            let caret = (fresh ?? keyDown).caret
            if let text = caret?.selectedText, !text.isEmpty { return (fresh, text) }
            if Self.trustsEmptySelection(caret) || Task.isCancelled { return (fresh, nil) }
            return (fresh, await provider.readSelectionWithCopy())
        }
    }

    /// AX said "editable, nothing selected": no Cmd+C, which in some editors copies the whole line.
    nonisolated static func trustsEmptySelection(_ caret: CaretContext?) -> Bool {
        guard let caret, caret.role != nil, caret.isEditable == true else { return false }
        return caret.selectionLength == 0
    }

    private func waitForChunks(_ take: LiveTake, emitted: Int) async {
        let deadline = ContinuousClock.now + .seconds(1)
        while take.chunksSubmitted < emitted, ContinuousClock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(5))
        }
        await take.submitChain?.value
    }

    private func record(_ result: DictationResult, into take: LiveTake, recorded: RecordedTake, finalizeMs: Double,
                        encodeMs: Double?, status: TakeStatus) {
        var timings = result.timings
        timings.recordSeconds = recorded.duration
        timings.finalizeMs = finalizeMs
        timings.encodeMs = encodeMs
        if take.record.insertion == .pasted || take.record.insertion == .insertedAX
            || take.record.insertion == .pressedReturnOnly {
            timings.insertMs = inserter.lastInsertMs
            if let pasted = inserter.lastPasteUptime { timings.totalMs = (pasted - take.keyUpUptime) * 1_000 }
        }
        var r = take.record
        r.status = status
        r.rulesText = result.rulesText.isEmpty ? nil : result.rulesText
        r.llmOutput = result.llmOutput
        r.finalText = result.finalText.isEmpty ? nil : result.finalText
        r.pressEnter = result.pressEnter
        r.skipReason = result.skipReason
        r.fallbackReason = result.fallbackReason
        r.timings = timings
        r.usage = result.usage
        r.whisperModel = result.whisperModel ?? r.whisperModel
        r.cleanupModel = result.cleanupModel
        r.dictionaryUses = result.dictionaryEntriesUsed.count
        r.snippetUses = result.snippetsUsed.count
        r.snippetWords = result.snippetWords
        take.record = r
        persist(take)
        let total = timings.totalMs.map { String(format: "%.0f", $0) } ?? "-"
        let progressive = result.progressive.map { $0.used ? "\($0.parts) parts" : ($0.fallback?.rawValue ?? "-") } ?? "-"
        log.info("take \(status.rawValue, privacy: .public): total \(total, privacy: .public) ms, whisper \(timings.whisperMs ?? 0, format: .fixed(precision: 0), privacy: .public) ms, cleanup \(timings.cleanupMs ?? 0, format: .fixed(precision: 0), privacy: .public) ms, skip \(result.skipReason?.rawValue ?? "-", privacy: .public), fallback \(result.fallbackReason?.rawValue ?? "-", privacy: .public), progressive \(progressive, privacy: .public)")
    }

    private func failed(_ take: LiveTake, recorded: RecordedTake, reason: FailureReason, error: Error) -> Notice {
        take.record.status = .failed
        take.record.failureReason = reason
        switch reason {
        case .speechRateLimited:
            var wait: TimeInterval = 60
            if case GroqError.rateLimited(let after?) = error { wait = max(after, 5) }
            take.record.retryAfter = Date().addingTimeInterval(wait)
        case .timeout, .server:
            take.record.retryAfter = Date().addingTimeInterval(60)
        default:
            break
        }
        persist(take)
        archiveAudio(of: take, pcmURL: recorded.pcmURL, as: .flac)
        log.error("speech failed: \(reason.rawValue, privacy: .public)")
        return Self.failureNotice(reason, takeID: take.id)
    }

    private func cancelledWhileProcessing(_ take: LiveTake, recorded: RecordedTake, rawText: String?) -> Notice {
        take.record.status = .cancelled
        if let rawText, !rawText.isEmpty { take.record.rawText = rawText }
        persist(take)
        archiveAudio(of: take, pcmURL: recorded.pcmURL, as: .flac)
        sounds?.play(.cancel)
        return Notice(kind: .cancelled, message: "Cancelled", undoTakeID: take.id, duration: 5)
    }

    /// `takeID` is the take a click on the notice opens in History.
    static func failureNotice(_ reason: FailureReason, takeID: TakeID? = nil) -> Notice {
        switch reason {
        case .missingKey where KeychainStore.isUnavailable:
            Notice(kind: .missingKey, message: "Keychain access denied: save the key again in Settings")
        case .missingKey: Notice(kind: .missingKey, message: "Add your Groq key in Settings")
        case .unauthorized: Notice(kind: .missingKey, message: "Groq key rejected, check Settings")
        case .offline: Notice(kind: .offlineSaved, message: "Offline, saved for retry", takeID: takeID)
        case .speechRateLimited:
            Notice(kind: .speechRateLimited, message: "Speech rate limited, saved for retry", takeID: takeID)
        case .timeout, .server, .interrupted, .audio:
            Notice(kind: .failed, message: "Could not transcribe, saved in History", takeID: takeID)
        }
    }

    static func status(for outcome: InsertionOutcome) -> TakeStatus {
        switch outcome {
        case .pasted, .insertedAX, .pressedReturnOnly: .inserted
        case .copiedNoField, .copiedSecureInput, .copiedNoPermission, .copiedOnly: .copied
        case .failed: .failed
        }
    }

    func insertionNotice(_ outcome: InsertionOutcome, context: DictationContext?) -> Notice? {
        switch outcome {
        case .copiedNoField:
            return Notice(kind: .noTextField, message: "No text field, copied")
        case .copiedSecureInput:
            let holder = context?.secureInputHolder ?? SecureInput.holderName() ?? context?.target.name ?? "another app"
            return Notice(kind: .secureInputCopied, message: "Secure input is on in \(holder), text copied. Press Cmd+V")
        case .copiedNoPermission:
            return Notice(kind: .needsPermission, message: "\(AppIdentity.name) needs Accessibility, text copied")
        case .copiedOnly:
            return Notice(kind: .copied, message: "Could not paste, text copied")
        case .pasted, .insertedAX, .pressedReturnOnly, .failed:
            return nil
        }
    }
}
