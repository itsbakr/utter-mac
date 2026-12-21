import Foundation
@testable import UtterCore

/// Opt-in live tests: `UTTER_LIVE_TESTS=1 swift test ...`. The key comes from the environment or the repo
/// .env and is never printed, logged or put in test output.
enum LiveKey {
    static var enabled: Bool { ProcessInfo.processInfo.environment["UTTER_LIVE_TESTS"] == "1" }

    static func groq() -> String? {
        EnvFile.groqKey(searchingUpFrom: URL(fileURLWithPath: #filePath)) ?? readRepoEnv()
    }

    /// Fallback reader for the repo .env, used only if EnvFile cannot find it.
    private static func readRepoEnv() -> String? {
        var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<6 {
            let file = dir.appending(path: ".env")
            if let text = try? String(contentsOf: file, encoding: .utf8) {
                for line in text.split(whereSeparator: \.isNewline) {
                    let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                    if parts.count == 2, ["GROQ_API_KEY", "Groq_API_KEY"].contains(parts[0]) {
                        return parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                    }
                }
            }
            dir = dir.deletingLastPathComponent()
        }
        return nil
    }

    /// Only a clip explicitly selected for upload to Groq can be used by the live Whisper test.
    static func sampleWAV(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        guard environment["UTTER_LIVE_TESTS"] == "1",
              let path = environment["UTTER_TEST_AUDIO_FILE"], !path.isEmpty else { return nil }
        let url = URL(fileURLWithPath: path)
        guard url.pathExtension.lowercased() == "wav",
              FileManager.default.isReadableFile(atPath: url.path),
              (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return nil }
        return url
    }
}
