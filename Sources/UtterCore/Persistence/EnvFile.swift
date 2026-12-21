import Foundation

public enum EnvFile {
    /// Variable names checked for the Groq key, in order.
    public static let groqKeyNames = ["GROQ_API_KEY", "Groq_API_KEY"]

    /// Parses KEY=value lines (quotes stripped, # comments ignored). Never logs values.
    /// Accepts an optional `export ` prefix; unquoted values end at a ` #` comment; later keys win.
    public static func parse(_ text: String) -> [String: String] {
        var out: [String: String] = [:]
        for rawLine in text.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline) {
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") { continue }
            if line.hasPrefix("export ") { line = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            guard isValidKey(key) else { continue }
            out[key] = value(String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces))
        }
        return out
    }

    /// GROQ_API_KEY or Groq_API_KEY from the environment, else from the nearest .env at or above `start`.
    /// `start` may be a file or a directory; nil searches no files. A .env without the key is skipped.
    public static func groqKey(environment: [String: String] = ProcessInfo.processInfo.environment,
                               searchingUpFrom start: URL? = nil) -> String? {
        if let key = firstKey(in: environment) { return key }
        guard let start else { return nil }
        for envURL in candidateFiles(from: start) {
            guard let text = try? String(contentsOf: envURL, encoding: .utf8),
                  let key = firstKey(in: parse(text)) else { continue }
            return key
        }
        return nil
    }

    /// `.env` paths from `start` (or its directory, when `start` is a file) up to the file system root.
    static func candidateFiles(from start: URL) -> [URL] {
        // String paths: URL.deletingLastPathComponent() turns "/" into "/..", which never reaches a fixed point.
        var dir = start.standardizedFileURL.path
        var isDir: ObjCBool = false
        if !FileManager.default.fileExists(atPath: dir, isDirectory: &isDir) || !isDir.boolValue {
            dir = (dir as NSString).deletingLastPathComponent
        }
        var out: [URL] = []
        while !dir.isEmpty {
            let candidate = (dir as NSString).appendingPathComponent(".env")
            if FileManager.default.isReadableFile(atPath: candidate) { out.append(URL(fileURLWithPath: candidate)) }
            let parent = (dir as NSString).deletingLastPathComponent
            if parent == dir { break }
            dir = parent
        }
        return out
    }

    private static func firstKey(in values: [String: String]) -> String? {
        for name in groqKeyNames {
            if let value = values[name]?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                return value
            }
        }
        return nil
    }

    /// `[A-Za-z_][A-Za-z0-9_.-]*`
    private static func isValidKey(_ key: String) -> Bool {
        guard let first = key.utf8.first, first == UInt8(ascii: "_") || isASCIILetter(first) else { return false }
        return key.utf8.allSatisfy { byte in
            isASCIILetter(byte) || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
                || byte == UInt8(ascii: "_") || byte == UInt8(ascii: ".") || byte == UInt8(ascii: "-")
        }
    }

    private static func isASCIILetter(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte) || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
    }

    private static func value(_ raw: String) -> String {
        if let quote = raw.first, quote == "\"" || quote == "'" {
            let body = raw.dropFirst()
            if let end = body.firstIndex(of: quote) { return String(body[..<end]) }
            return String(body)
        }
        if let comment = raw.range(of: " #") ?? raw.range(of: "\t#") {
            return String(raw[..<comment.lowerBound]).trimmingCharacters(in: .whitespaces)
        }
        return raw
    }
}
