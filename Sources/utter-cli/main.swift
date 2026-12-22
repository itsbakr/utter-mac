import Foundation
import Synchronization
import UtterCore

// Runs the app's TranscriptionSession and DictationPipeline on files and text (SPEC 11.3).
// Exit codes: 0 success, 2 usage, 3 missing key, 4 API failure. The key is never printed.

let usage = """
    usage: yapnip-cli transcribe <file>... [--style general|code|aiChat|chat|email|raw] [--styles S1,S2,...]
                                          [--bundle-id ID] [--domain D]
                                          [--model turbo|v3] [--format flac|wav] [--no-llm] [--dictionary path.json]
                                          [--snippets path.json] [--runs N] [--json]
                                          [--realtime [--progressive on|off|both] [--max-token-ratio R]]
           yapnip-cli clean "<text>" [--style S] [--bundle-id ID] [--dictionary path.json] [--snippets path.json]
                                    [--no-llm] [--json]
           yapnip-cli command --selection "<text>" "<instruction>" [--bundle-id ID] [--json]
           yapnip-cli command "<instruction>" [--json]
           yapnip-cli prompt-size [--style S] [--dictionary path.json]
           (transcribe, clean, command and prompt-size also take --prompts DIR: prompt files there replace the bundled ones)
           yapnip-cli test-key
           yapnip-cli version
    """ + MeetingCliCommand.usage.map { "\n       " + $0 }.joined()

struct Failure: Error {
    let code: Int32
    let message: String
}

struct Options {
    var positional: [String] = []
    var style: AppStyle?
    /// `transcribe` only: one Whisper call per file, then the pipeline once per style.
    var styles: [AppStyle]?
    var bundleID: String?
    var domain: String?
    var model = WhisperModel.turbo
    var format = AudioUploadFormat.flac
    var noLLM = false
    /// `--dictionary` may repeat; files merge in order (a later file adds heard-as variants to earlier terms).
    var dictionaries: [String] = []
    var snippets: String?
    var runs = 1
    var json = false
    var selection: String?
    /// Prompt files in this directory (Resources/Prompts layout) replace the bundled ones.
    var prompts: String?
    /// `transcribe` only: replay at 1x with chunk cuts as while recording, and time from release.
    var realtime = false
    var progressive = ProgressiveMode.on
    /// Progressive token cap for measurements; the app uses 1.8.
    var maxTokenRatio: Double?

    init(_ arguments: [String]) throws {
        var queue = arguments[...]
        func value(_ flag: String) throws -> String {
            guard let next = queue.popFirst() else { throw Failure(code: 2, message: "\(flag) needs a value") }
            return next
        }
        while let argument = queue.popFirst() {
            switch argument {
            case "--style":
                let raw = try value(argument)
                guard let style = AppStyle(rawValue: raw) else { throw Failure(code: 2, message: "unknown style \(raw)") }
                self.style = style
            case "--styles":
                let list = try value(argument).split(separator: ",").map(String.init)
                styles = try list.map { raw in
                    guard let style = AppStyle(rawValue: raw) else { throw Failure(code: 2, message: "unknown style \(raw)") }
                    return style
                }
            case "--bundle-id": bundleID = try value(argument)
            case "--domain": domain = try value(argument)
            case "--model":
                switch try value(argument) {
                case "turbo": model = .turbo
                case "v3": model = .v3
                default: throw Failure(code: 2, message: "--model is turbo or v3")
                }
            case "--format":
                let raw = try value(argument)
                guard let format = AudioUploadFormat(rawValue: raw) else { throw Failure(code: 2, message: "--format is flac or wav") }
                self.format = format
            case "--no-llm": noLLM = true
            case "--dictionary": dictionaries.append(try value(argument))
            case "--snippets": snippets = try value(argument)
            case "--runs":
                guard let n = Int(try value(argument)), n > 0 else { throw Failure(code: 2, message: "--runs needs a number") }
                runs = n
            case "--json": json = true
            case "--selection": selection = try value(argument)
            case "--prompts": prompts = try value(argument)
            case "--realtime": realtime = true
            case "--progressive":
                let raw = try value(argument)
                guard let mode = ProgressiveMode(rawValue: raw) else {
                    throw Failure(code: 2, message: "--progressive is on, off or both")
                }
                progressive = mode
            case "--max-token-ratio":
                guard let ratio = Double(try value(argument)), ratio >= 1 else {
                    throw Failure(code: 2, message: "--max-token-ratio needs a number of at least 1")
                }
                maxTokenRatio = ratio
            default:
                if argument.hasPrefix("--") { throw Failure(code: 2, message: "unknown option \(argument)") }
                positional.append(argument)
            }
        }
    }

    var resolvedStyle: AppStyle {
        style ?? StyleResolver.resolve(bundleID: bundleID, domain: domain, windowTitle: nil, overrides: [])
    }

    var target: TargetApp {
        TargetApp(bundleID: bundleID, name: nil, pid: 0, domain: domain, traits: StyleResolver.traits(bundleID: bundleID))
    }

    var config: PipelineConfig {
        PipelineConfig(whisperModel: model, uploadFormat: format, cleanupEnabled: !noLLM,
                       progressiveCleanup: progressive != .off)
    }
}

/// Counts Groq calls so every run reports what it spent from the free plan.
final class CountingGroq: TranscriptionService, CleanupService, Sendable {
    let client: GroqClient
    let calls = Mutex((whisper: 0, chat: 0))

    init(client: GroqClient) { self.client = client }

    func transcribe(_ request: TranscriptionRequest) async throws -> TranscriptionResponse {
        calls.withLock { $0.whisper += 1 }
        return try await client.transcribe(request)
    }

    func complete(_ request: ChatRequest) async throws -> ChatResponse {
        calls.withLock { $0.chat += 1 }
        return try await client.complete(request)
    }
}

struct DictionaryFile: Decodable { var entries: [DictionaryEntry] }
struct SnippetsFile: Decodable { var snippets: [Snippet] }

/// `--dictionary` files (dictionary.json, "term,heard as" CSV or one term per line), else the user's
/// dictionary.json and snippets.json, else the bundled seed. `--snippets` (snippets.json format) replaces the snippets.
func loadLexicon(_ options: Options) throws -> Lexicon {
    var lexicon = try loadEntries(options.dictionaries)
    if let path = options.snippets {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        lexicon.snippets = try decoder.decode(SnippetsFile.self, from: Data(contentsOf: URL(fileURLWithPath: path))).snippets
    }
    return lexicon
}

func loadEntries(_ paths: [String]) throws -> Lexicon {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    if !paths.isEmpty {
        var entries: [DictionaryEntry] = []
        for path in paths {
            do {
                entries = LexiconImport.merge(try LexiconImport.file(at: URL(fileURLWithPath: path)), into: entries)
            } catch {
                throw Failure(code: 2, message: "cannot read dictionary \(path)")
            }
        }
        return Lexicon(entries: entries)
    }
    guard let data = try? Data(contentsOf: AppPaths.dictionary),
          let file = try? decoder.decode(DictionaryFile.self, from: data) else { return .bundledSeed() }
    let snippets = (try? Data(contentsOf: AppPaths.snippets)).flatMap { try? decoder.decode(SnippetsFile.self, from: $0) }
    return Lexicon(entries: file.entries, snippets: snippets?.snippets ?? [])
}

/// The bundled prompts, with the files of `--prompts DIR` in their place.
func loadPrompts(_ options: Options) throws -> PromptLibrary {
    let bundled = try PromptLibrary.load()
    guard let path = options.prompts else { return bundled }
    do {
        return try bundled.overridden(by: URL(fileURLWithPath: path, isDirectory: true))
    } catch {
        throw Failure(code: 2, message: "cannot read prompts in \(path): \(error)")
    }
}

func groqKey() -> String? {
    EnvFile.groqKey(searchingUpFrom: URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true))
}

func requireKey() throws -> String {
    guard let key = groqKey() else {
        throw Failure(code: 3, message: "no Groq key: set GROQ_API_KEY or run from the repo with a .env")
    }
    return key
}

func ms(_ value: Double?) -> String { value.map { String(format: "%.0f", $0) } ?? "-" }

func keyUpEquivalent(_ t: StageTimings, encodeMs: Double?) -> Double {
    [encodeMs, t.whisperMs, t.rulesMs, t.cleanupMs, t.guardMs].compactMap { $0 }.reduce(0, +)
}

/// One report per file or text, as text lines or one JSON object.
struct Report {
    var fields: [(String, Any)] = []
    mutating func add(_ key: String, _ value: Any?) { fields.append((key, value ?? NSNull())) }

    func print(json: Bool) {
        if json {
            let object = Dictionary(fields, uniquingKeysWith: { a, _ in a })
            if let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) {
                Swift.print(String(decoding: data, as: UTF8.self))
            }
            return
        }
        for (key, value) in fields {
            let text = value is NSNull ? "-" : "\(value)"
            Swift.print(key.padding(toLength: 18, withPad: " ", startingAt: 0) + text)
        }
        Swift.print("")
    }
}

func describe(_ result: DictationResult, into report: inout Report) {
    report.add("rules text", result.rulesText)
    report.add("skip", result.skipReason.map { "skip (\($0.rawValue))" } ?? (result.cleanupModel == nil ? "skip" : "call"))
    report.add("llm output", result.llmOutput)
    report.add("fallback", result.fallbackReason?.rawValue)
    report.add("final", result.finalText)
    report.add("outcome", "\(result.outcome)")
    report.add("press enter", result.pressEnter)
    if let usage = result.usage {
        report.add("prompt tokens", usage.promptTokens)
        report.add("completion tokens", usage.completionTokens)
        // Measured prompt minus the estimated transcript part: the prompt overhead to keep under 800.
        let transcript = PromptBuilder.estimateTokens("<transcript>" + result.rulesText + "</transcript>")
        report.add("prompt overhead", usage.promptTokens - transcript)
    }
    if let notice = result.notice { report.add("notice", notice.message) }
}

func timingsLine(_ t: StageTimings, encodeMs: Double?) -> String {
    "encode \(ms(encodeMs)), whisper \(ms(t.whisperMs)) (\(t.whisperRequests) req), rules \(String(format: "%.1f", t.rulesMs ?? 0)),"
        + " cleanup \(ms(t.cleanupMs)), guard \(String(format: "%.1f", t.guardMs ?? 0))"
}

func transcribe(_ options: Options) async throws {
    guard !options.positional.isEmpty else { throw Failure(code: 2, message: usage) }
    let key = try requireKey()
    let groq = CountingGroq(client: GroqClient(apiKey: { key }))
    let quota = QuotaTracker()
    let prompts = try loadPrompts(options)
    let lexicon = try loadLexicon(options)
    let pipeline = DictationPipeline(cleaner: groq, quota: quota, prompts: prompts)
    let styles = options.styles ?? [options.resolvedStyle]
    var failed = false
    if options.realtime {
        try await replayRealtime(options, groq: groq, quota: quota, pipeline: pipeline, lexicon: lexicon,
                                 style: styles[0])
        return
    }

    for path in options.positional {
        let url = URL(fileURLWithPath: path)
        let pcm: PCMAudio
        do { pcm = try AudioCodec.decode(contentsOf: url) } catch {
            throw Failure(code: 2, message: "cannot read \(path)")
        }
        let frames = VoiceActivityDetector.analyze(pcm)
        let voiced = frames.isEmpty ? pcm.duration : VoiceActivityDetector.voicedDuration(frames)
        let longest = frames.isEmpty ? pcm.duration : VoiceActivityDetector.longestVoicedRun(frames)

        for run in 1...options.runs {
            var report = Report()
            report.add("file", url.lastPathComponent)
            if options.runs > 1 { report.add("run", run) }
            report.add("audio s", String(format: "%.1f", pcm.duration))
            report.add("voiced s", String(format: "%.1f", voiced))
            guard longest >= 0.25 else {
                report.add("result", "no speech (longest voiced run under 0.25 s), no API call")
                report.print(json: options.json)
                continue
            }
            let chunks = TranscriptionSession.split(pcm)
            let session = TranscriptionSession(takeID: TakeID(), transcriber: groq, quota: quota, config: options.config,
                                               glossaryPrompt: lexicon.whisperPrompt())
            for chunk in chunks.dropLast() { await session.submit(chunk) }
            await session.drain()   // in the app these finish while the user is still talking
            let assembly: TranscriptAssembly
            do {
                assembly = try await session.finish(tail: chunks[chunks.count - 1], voicedSeconds: voiced)
            } catch {
                report.add("error", "\(error)")
                report.print(json: options.json)
                failed = true
                continue
            }
            let encodeMs = await session.tailEncodeMs
            report.add("uploaded s", String(format: "%.1f", assembly.uploadedSeconds))
            report.add("chunks", chunks.count)
            report.add("requests", assembly.requests)
            report.add("raw", assembly.text)
            let shared = report
            for style in styles {
                var report = shared
                let context = DictationContext(takeID: TakeID(), mode: .dictation, target: options.target, style: style)
                let result = await pipeline.finish(transcript: assembly, context: context, lexicon: lexicon,
                                                   config: options.config)
                report.add("style", style.rawValue)
                report.add("models", [assembly.model.rawValue, result.cleanupModel].compactMap { $0 }.joined(separator: " + "))
                describe(result, into: &report)
                report.add("timings ms", timingsLine(result.timings, encodeMs: encodeMs))
                report.add("key-up equiv ms", ms(keyUpEquivalent(result.timings, encodeMs: encodeMs)))
                if options.json {
                    let t = result.timings
                    report.add("ms", ["encode": encodeMs ?? 0, "whisper": t.whisperMs ?? 0, "rules": t.rulesMs ?? 0,
                                      "cleanup": t.cleanupMs ?? 0, "guard": t.guardMs ?? 0,
                                      "keyup": keyUpEquivalent(t, encodeMs: encodeMs)])
                }
                report.print(json: options.json)
            }
        }
    }
    let calls = groq.calls.withLock { $0 }
    let line = "Groq calls: \(calls.whisper) Whisper, \(calls.chat) chat"
    if options.json { FileHandle.standardError.write(Data((line + "\n").utf8)) } else { print(line) }
    if failed { throw Failure(code: 4, message: "transcription failed") }
}

func clean(_ options: Options) async throws {
    guard let text = options.positional.first else { throw Failure(code: 2, message: usage) }
    let key = options.noLLM ? groqKey() : try requireKey()
    let groq = CountingGroq(client: GroqClient(apiKey: { key }))
    let prompts = try loadPrompts(options)
    let pipeline = DictationPipeline(cleaner: groq, quota: QuotaTracker(), prompts: prompts)
    let style = options.resolvedStyle
    let assembly = TranscriptAssembly(text: text, chunkTexts: [text], model: options.model, requests: 0,
                                      uploadedSeconds: 0, postReleaseMs: 0, whisperPrompt: nil, usedFallbackModel: false)
    let context = DictationContext(takeID: TakeID(), mode: .dictation, target: options.target, style: style)
    let result = await pipeline.finish(transcript: assembly, context: context, lexicon: try loadLexicon(options),
                                       config: options.config)
    var report = Report()
    report.add("style", style.rawValue)
    report.add("raw", text)
    describe(result, into: &report)
    report.add("timings ms", timingsLine(result.timings, encodeMs: nil))
    report.print(json: options.json)
    if !options.json { print("Groq calls: \(groq.calls.withLock { $0.chat }) chat") }
}

func command(_ options: Options) async throws {
    guard let instruction = options.positional.first else { throw Failure(code: 2, message: usage) }
    let key = try requireKey()
    let groq = CountingGroq(client: GroqClient(apiKey: { key }))
    let prompts = try loadPrompts(options)
    let pipeline = DictationPipeline(cleaner: groq, quota: QuotaTracker(), prompts: prompts)
    let assembly = TranscriptAssembly(text: instruction, chunkTexts: [instruction], model: options.model, requests: 0,
                                      uploadedSeconds: 0, postReleaseMs: 0, whisperPrompt: nil, usedFallbackModel: false)
    let context = DictationContext(takeID: TakeID(), mode: .command, target: options.target, style: .general)
    let result = await pipeline.command(instruction: assembly, selection: options.selection, context: context,
                                        lexicon: try loadLexicon(options), config: options.config)
    var report = Report()
    report.add("selection", options.selection)
    report.add("instruction", result.rulesText)
    report.add("llm output", result.llmOutput)
    report.add("final", result.finalText)
    report.add("outcome", "\(result.outcome)")
    report.add("cleanup ms", ms(result.timings.cleanupMs))
    if let usage = result.usage { report.add("tokens", "\(usage.promptTokens) + \(usage.completionTokens)") }
    report.print(json: options.json)
    if case .failed = result.outcome { throw Failure(code: 4, message: result.notice?.message ?? "command failed") }
}

func promptSize(_ options: Options) throws {
    let prompts = try loadPrompts(options)
    let lexicon = try loadLexicon(options)
    let allTerms = lexicon.entries.map(\.term).joined(separator: ", ")
    let glossary = lexicon.glossary(for: allTerms)
    print("dictionary: \(lexicon.entries.count) terms; glossary \(glossary.count) terms, "
          + "\(PromptBuilder.estimateTokens(glossary.joined(separator: ", "))) estimated tokens")
    print("whisper prompt: \(lexicon.whisperPrompt()?.unicodeScalars.count ?? 0) of \(GroqEndpoint.whisperGlossaryMaxCharacters) characters")
    let styles = options.style.map { [$0] } ?? AppStyle.allCases.filter { $0 != .raw }
    for style in styles {
        let built = PromptBuilder.cleanup(rulesText: "", style: style, glossary: glossary, library: prompts)
        let bare = PromptBuilder.cleanup(rulesText: "", style: style, glossary: [], library: prompts)
        print("\(style.rawValue.padding(toLength: 8, withPad: " ", startingAt: 0)) overhead \(built.overheadTokens) "
              + "(system \(bare.overheadTokens), dictionary line \(built.overheadTokens - bare.overheadTokens)); budget 1100 estimated, 880 measured")
    }
    let write = PromptBuilder.command(selection: nil, instruction: "", glossary: glossary, traits: [], library: prompts)
    let edit = PromptBuilder.command(selection: "x", instruction: "", glossary: glossary, traits: [], library: prompts)
    print("command  overhead \(edit.overheadTokens) with a selection, \(write.overheadTokens) without")
}

func testKey() async throws {
    let key = try requireKey()
    let valid = await GroqClient(apiKey: { key }).testKey()
    print(valid ? "valid" : "invalid")
    if !valid { throw Failure(code: 4, message: "key rejected or Groq unreachable") }
}

let arguments = Array(CommandLine.arguments.dropFirst())
do {
    guard let verb = arguments.first else { throw Failure(code: 2, message: usage) }
    let options = try Options(verb == "meeting" ? [] : Array(arguments.dropFirst()))
    switch verb {
    case "transcribe": try await transcribe(options)
    case "clean": try await clean(options)
    case "command": try await command(options)
    case "prompt-size": try promptSize(options)
    case "meeting": try await meeting(Array(arguments.dropFirst()))
    case "test-key": try await testKey()
    case "version": print(AppIdentity.userAgent)
    default: throw Failure(code: 2, message: usage)
    }
} catch let failure as Failure {
    FileHandle.standardError.write(Data((failure.message + "\n").utf8))
    exit(failure.code)
} catch {
    FileHandle.standardError.write(Data(("error: \(error)\n").utf8))
    exit(4)
}
