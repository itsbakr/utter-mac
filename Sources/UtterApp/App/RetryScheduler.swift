import Foundation
import Network
import os
import UtterCore

/// Crash recovery at launch, automatic retries of failed takes (every 60 s and when the network comes back)
/// and the retention purge (at launch, every hour and when a retention setting changes). SPEC 4.4 and 9.5.
@MainActor
final class RetryScheduler {
    private weak var coordinator: DictationCoordinator?
    private let monitor = NWPathMonitor()
    private var online = true
    private var loops: [Task<Void, Never>] = []
    private var retrying = false
    private let log = Logger(subsystem: AppIdentity.bundleID, category: "retry")

    init(coordinator: DictationCoordinator) {
        self.coordinator = coordinator
    }

    /// `orphans` are the `.pcm` files found before the hotkey started, so none belongs to a live take.
    func start(orphans: [(id: TakeID, url: URL)]) {
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor in self?.networkChanged(online: online) }
        }
        monitor.start(queue: DispatchQueue(label: "utter.net", qos: .utility))
        loops.append(Task { [weak self] in
            await self?.recover(orphans)
            await self?.purge()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                await self?.retryNow()
            }
        })
        loops.append(Task { [weak self] in
            while !Task.isCancelled {
                // Hourly, so "1 day" audio is gone within about 25 hours, not 48.
                try? await Task.sleep(for: .seconds(3_600))
                await self?.purge()
            }
        })
    }

    func stop() {
        monitor.cancel()
        for loop in loops { loop.cancel() }
        loops.removeAll()
    }

    private func networkChanged(online now: Bool) {
        let cameBack = now && !online
        online = now
        guard cameBack else { return }
        Task { await retryNow() }
        // Meeting transcripts and summaries waiting for the network go on too (SPEC 14.9).
        coordinator?.meeting?.networkBack()
    }

    private func retryNow() async {
        guard online, !retrying, let coordinator else { return }
        retrying = true
        defer { retrying = false }
        await coordinator.runAutomaticRetries()
    }

    func purgeNow() {
        Task { await purge() }
    }

    private func purge() async {
        guard let coordinator else { return }
        let settings = coordinator.settingsStore.settings
        let removed = await AppPaths.purgeRetention(history: coordinator.history, audio: settings.audioRetention,
                                                    text: settings.textRetention)
        if removed > 0 { log.info("retention purge removed \(removed, privacy: .public) audio files") }
    }

    /// Each leftover `.pcm` is archived (AAC when its take had already succeeded, FLAC otherwise) and gets a
    /// failed(interrupted) row when it has none. The coordinator marks stuck rows interrupted before this runs.
    private func recover(_ orphans: [(id: TakeID, url: URL)]) async {
        guard let coordinator else { return }
        await coordinator.historySettled()
        let history = coordinator.history
        for (id, url) in orphans {
            let existing = await history.record(id: id)
            let delivered = existing.map { [.inserted, .copied, .noSpeech].contains($0.status) } ?? false
            let seconds = Self.pcmSeconds(url)
            guard existing != nil || seconds >= 0.25 else {
                try? FileManager.default.removeItem(at: url)
                continue
            }
            let format: AudioArchiveFormat = delivered ? .aac : .flac
            let archived = await Task.detached(priority: .utility) {
                (try? AudioCodec.archive(pcmAt: url, as: format))?.lastPathComponent
            }.value
            var record = existing ?? HistoryRecord(id: id, createdAt: Self.creationDate(url) ?? Date(), status: .failed,
                                                   mode: .dictation, style: .general, audioSeconds: seconds,
                                                   failureReason: .interrupted)
            if let archived { record.audioFile = archived }
            try? await history.upsert(record)
        }
    }

    private nonisolated static func pcmSeconds(_ url: URL) -> Double {
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return Double(bytes / 2) / PCMAudio.sampleRate
    }

    private nonisolated static func creationDate(_ url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.creationDateKey]).creationDate
    }
}
