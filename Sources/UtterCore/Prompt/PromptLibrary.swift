import Foundation

public enum PromptLibraryError: Error, Sendable { case missing(String) }

public struct PromptLibrary: Sendable, Equatable {
    public var base: String
    public var styles: [AppStyle: String]
    public var command: String
    public var commandWrite: String
    /// `cleanup_previous.md`: explains the read-only `<previous>` context of a progressive cleanup part
    /// (SPEC 5.11). Optional: without it progressive cleanup stays off.
    public var previousContext: String

    public init(base: String, styles: [AppStyle: String], command: String, commandWrite: String,
                previousContext: String = "") {
        self.base = base
        self.styles = styles
        self.command = command
        self.commandWrite = commandWrite
        self.previousContext = previousContext
    }

    /// No prompts: the pipeline then skips cleanup (rules text only) and Command Mode fails quietly.
    public static let empty = PromptLibrary(base: "", styles: [:], command: "", commandWrite: "")

    /// Loads Resources/Prompts from the UtterCore resource bundle (works in the app, yapnip-cli and tests).
    /// An overload instead of `from bundle: Bundle = .module`: a public default argument
    /// cannot reference the internal, SwiftPM-generated `Bundle.module`.
    public static func load() throws -> PromptLibrary { try load(from: .module) }

    public static func load(from bundle: Bundle) throws -> PromptLibrary {
        guard let root = bundle.url(forResource: "Prompts", withExtension: nil) else {
            throw PromptLibraryError.missing("Prompts")
        }
        return try load(directory: root)
    }

    /// Reads every prompt file from a Prompts directory, trimming surrounding whitespace.
    public static func load(directory: URL) throws -> PromptLibrary {
        let read = { (path: String) in try readPrompt(path, in: directory) }
        var styles: [AppStyle: String] = [:]
        for style in AppStyle.allCases {
            if let file = style.promptFile { styles[style] = try read(file) }
        }
        return PromptLibrary(base: try read("cleanup_base.md"), styles: styles,
                             command: try read("command_mode.md"), commandWrite: try read("command_write.md"),
                             previousContext: (try? read("cleanup_previous.md")) ?? "")
    }

    /// This library with every prompt file found in `directory` (same layout as Resources/Prompts) read in its
    /// place; files the directory lacks keep their current text. For trying prompt revisions (yapnip-cli --prompts).
    public func overridden(by directory: URL) throws -> PromptLibrary {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw PromptLibraryError.missing(directory.path)
        }
        func read(_ path: String) throws -> String? {
            guard FileManager.default.fileExists(atPath: directory.appending(path: path).path) else { return nil }
            return try Self.readPrompt(path, in: directory)
        }
        var library = self
        if let text = try read("cleanup_base.md") { library.base = text }
        for style in AppStyle.allCases {
            if let file = style.promptFile, let text = try read(file) { library.styles[style] = text }
        }
        if let text = try read("command_mode.md") { library.command = text }
        if let text = try read("command_write.md") { library.commandWrite = text }
        if let text = try read("cleanup_previous.md") { library.previousContext = text }
        return library
    }

    /// One prompt file, trimmed; a missing, unreadable or blank file throws.
    private static func readPrompt(_ path: String, in directory: URL) throws -> String {
        let url = directory.appending(path: path)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { throw PromptLibraryError.missing(path) }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw PromptLibraryError.missing(path) }
        return trimmed
    }

    /// True when dictation cleanup can run.
    public var isUsable: Bool { !base.isEmpty }

    /// True when long takes can be cleaned in parts while recording (SPEC 5.11).
    public var supportsProgressive: Bool { isUsable && !previousContext.isEmpty }
}
