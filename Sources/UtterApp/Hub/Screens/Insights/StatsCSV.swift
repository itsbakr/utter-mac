import Foundation
import UtterCore

/// Timings and counts per take. Never includes transcript, cleanup or selection text.
enum StatsCSV {
    static let header = [
        "created_at", "status", "mode", "style", "app_bundle_id", "audio_seconds", "voiced_seconds", "uploaded_seconds",
        "words", "whisper_model", "cleanup_model", "whisper_requests", "finalize_ms", "encode_ms", "whisper_ms",
        "rules_ms", "cleanup_ms", "guard_ms", "insert_ms", "total_ms", "prompt_tokens", "completion_tokens",
        "skip_reason", "fallback_reason", "failure_reason", "insertion", "dictionary_uses", "snippet_uses", "retry_count",
    ]

    static func make(_ records: [HistoryRecord]) -> String {
        let formatter = ISO8601DateFormatter()
        var lines = [header.joined(separator: ",")]
        for record in records {
            let t = record.timings
            let words = record.finalWordCount
            let fields: [String?] = [
                formatter.string(from: record.createdAt), record.status.rawValue, record.mode.rawValue,
                record.style.rawValue, record.appBundleID, number(record.audioSeconds), number(record.voicedSeconds),
                number(record.uploadedSeconds), words.map(String.init), record.whisperModel?.rawValue,
                record.cleanupModel, String(t.whisperRequests), number(t.finalizeMs), number(t.encodeMs),
                number(t.whisperMs), number(t.rulesMs), number(t.cleanupMs), number(t.guardMs), number(t.insertMs),
                number(t.totalMs), record.usage.map { String($0.promptTokens) },
                record.usage.map { String($0.completionTokens) }, record.skipReason?.rawValue,
                record.fallbackReason?.rawValue, record.failureReason?.rawValue, record.insertion?.rawValue,
                String(record.dictionaryUses), String(record.snippetUses), String(record.retryCount),
            ]
            lines.append(fields.map { escape($0 ?? "") }.joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func number(_ value: Double?) -> String? {
        value.map { String(format: "%.1f", $0) }
    }

    private static func escape(_ field: String) -> String {
        guard field.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) else { return field }
        return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
