import Foundation

// The arguments of `yapnip-cli meeting` (SPEC 11.3, 14): replay two recorded tracks through the meeting pipeline,
// print the Whisper budget tables, or summarize a saved transcript. Parsing lives here so it can be tested; the
// command line tool runs the commands.

/// A `yapnip-cli meeting` command line that cannot run: the message says why.
public struct MeetingCliUsageError: Error, Sendable, Equatable, CustomStringConvertible {
    public var message: String

    public init(_ message: String) {
        self.message = message
    }

    public var description: String { message }
}

/// `meeting replay`: both tracks through the chunker, the Whisper budget, the transcriber and the assembler, and
/// with `summarize` the summary, printing every Groq call.
public struct MeetingCliReplayOptions: Sendable, Equatable {
    /// The You track (the microphone), any audio file Core Audio reads.
    public var me: String
    /// The Them track (the call's audio), aligned with `me`: both start at meeting time 0.
    public var them: String
    /// Feed the audio at 1x, closing chunks when the recorder would, and time each line from when it was said.
    public var realtime = false
    public var json = false
    public var summarize = false
    /// Groq calls (Whisper and chat together) the run may make; the next one is refused and the run stops.
    public var maxCalls = MeetingCliCommand.defaultMaxCalls
    /// Expected turn times (`scripts/make-synthetic-meeting.sh` writes them): each turn is checked for a line on its
    /// track that starts within a second of it.
    public var expect: String?
    /// Writes the transcript's segments, hidden ones included, as a JSON array that `meeting summarize` reads.
    public var save: String?
    /// Writes Whisper's answer for each chunk (segments and word times, with the chunk's trim map) as JSON
    /// (`MeetingCliAnswers`), so the lines can be built again offline from what Groq said.
    public var answers: String?

    public init(me: String, them: String, realtime: Bool = false, json: Bool = false, summarize: Bool = false,
                maxCalls: Int = MeetingCliCommand.defaultMaxCalls, expect: String? = nil, save: String? = nil,
                answers: String? = nil) {
        self.me = me
        self.them = them
        self.realtime = realtime
        self.json = json
        self.summarize = summarize
        self.maxCalls = maxCalls
        self.expect = expect
        self.save = save
        self.answers = answers
    }
}

/// `meeting budget`: NOTETAKER.md 3.3's tables for one meeting length, offline.
public struct MeetingCliBudgetOptions: Sendable, Equatable {
    public var minutes: Int
    /// Uploaded share of the meeting on each track after trimming, typical case.
    public var meShare = MeetingCliBudget.typicalMeShare
    public var themShare = MeetingCliBudget.typicalThemShare
    /// Billed seconds of turbo a heavy dictation hour takes.
    public var dictationHourSeconds = MeetingCliBudget.heavyDictationHourSeconds

    public init(minutes: Int, meShare: Double = MeetingCliBudget.typicalMeShare,
                themShare: Double = MeetingCliBudget.typicalThemShare,
                dictationHourSeconds: Double = MeetingCliBudget.heavyDictationHourSeconds) {
        self.minutes = minutes
        self.meShare = meShare
        self.themShare = themShare
        self.dictationHourSeconds = dictationHourSeconds
    }
}

/// `meeting summarize`: the summary and action items of a saved transcript.
public struct MeetingCliSummarizeOptions: Sendable, Equatable {
    /// A JSON array of segments (`meeting replay --save`), or an object whose `segments` is one.
    public var transcript: String
    /// Meeting prompt files that replace the bundled ones, for prompt work.
    public var prompts: String?
    public var json = false
    public var maxCalls = MeetingCliCommand.defaultMaxCalls

    public init(transcript: String, prompts: String? = nil, json: Bool = false,
                maxCalls: Int = MeetingCliCommand.defaultMaxCalls) {
        self.transcript = transcript
        self.prompts = prompts
        self.json = json
        self.maxCalls = maxCalls
    }
}

public enum MeetingCliCommand: Sendable, Equatable {
    case replay(MeetingCliReplayOptions)
    case budget(MeetingCliBudgetOptions)
    case summarize(MeetingCliSummarizeOptions)

    /// Groq calls a replay or a summary may make unless `--max-calls` says otherwise.
    public static let defaultMaxCalls = 20
    /// The longest meeting `budget` takes, a full day.
    static let longestMinutes = 24 * 60

    /// The meeting lines of `yapnip-cli`'s usage.
    public static let usage = [
        "yapnip-cli meeting replay --me <wav> --them <wav> [--realtime] [--json] [--summarize] [--max-calls N]",
        "                         [--expect turns.json] [--save transcript.json] [--answers answers.json]",
        "yapnip-cli meeting budget --minutes N [--me 0.4] [--them 0.55] [--dictation-hour 1400]",
        "yapnip-cli meeting summarize <transcript.json> [--prompts DIR] [--json] [--max-calls N]",
        "(replay and summarize send at most --max-calls Groq calls, \(defaultMaxCalls) by default; budget is offline)",
    ]

    /// Parses the arguments after `meeting`. Flags may come in any order; a flag given twice keeps the last value.
    public static func parse(_ arguments: [String]) throws(MeetingCliUsageError) -> MeetingCliCommand {
        guard let verb = arguments.first else {
            throw MeetingCliUsageError("usage: " + usage.joined(separator: "\n       "))
        }
        var reader = Reader(Array(arguments.dropFirst()))
        switch verb {
        case "replay": return .replay(try replay(&reader))
        case "budget": return .budget(try budget(&reader))
        case "summarize": return .summarize(try summarize(&reader))
        default: throw MeetingCliUsageError("unknown meeting command \(verb): use replay, budget or summarize")
        }
    }

    private static func replay(_ reader: inout Reader) throws(MeetingCliUsageError) -> MeetingCliReplayOptions {
        var me: String?
        var them: String?
        var options = MeetingCliReplayOptions(me: "", them: "")
        while let argument = reader.next() {
            switch argument {
            case "--me": me = try reader.value(for: argument)
            case "--them": them = try reader.value(for: argument)
            case "--realtime": options.realtime = true
            case "--json": options.json = true
            case "--summarize": options.summarize = true
            case "--max-calls": options.maxCalls = try reader.count(for: argument)
            case "--expect": options.expect = try reader.value(for: argument)
            case "--save": options.save = try reader.value(for: argument)
            case "--answers": options.answers = try reader.value(for: argument)
            default: throw unexpected(argument, command: "replay")
            }
        }
        guard let me, let them else { throw MeetingCliUsageError("meeting replay needs --me <file> and --them <file>") }
        options.me = me
        options.them = them
        return options
    }

    private static func budget(_ reader: inout Reader) throws(MeetingCliUsageError) -> MeetingCliBudgetOptions {
        var minutes: Int?
        var options = MeetingCliBudgetOptions(minutes: 0)
        while let argument = reader.next() {
            switch argument {
            case "--minutes":
                let value = try reader.count(for: argument)
                guard (1...longestMinutes).contains(value) else {
                    throw MeetingCliUsageError("--minutes is a meeting length from 1 to \(longestMinutes)")
                }
                minutes = value
            case "--me": options.meShare = try reader.share(for: argument)
            case "--them": options.themShare = try reader.share(for: argument)
            case "--dictation-hour":
                let limit = Double(QuotaLimits.freePlan.whisperAudioSecondsPerHour)
                guard let seconds = Double(try reader.value(for: argument)), seconds.isFinite, (0...limit).contains(seconds)
                else { throw MeetingCliUsageError("--dictation-hour is billed seconds from 0 to \(Int(limit))") }
                options.dictationHourSeconds = seconds
            default: throw unexpected(argument, command: "budget")
            }
        }
        guard let minutes else { throw MeetingCliUsageError("meeting budget needs --minutes, for example --minutes 60") }
        options.minutes = minutes
        return options
    }

    private static func summarize(_ reader: inout Reader) throws(MeetingCliUsageError) -> MeetingCliSummarizeOptions {
        var transcript: String?
        var options = MeetingCliSummarizeOptions(transcript: "")
        while let argument = reader.next() {
            switch argument {
            case "--prompts": options.prompts = try reader.value(for: argument)
            case "--json": options.json = true
            case "--max-calls": options.maxCalls = try reader.count(for: argument)
            default:
                guard !argument.hasPrefix("--"), transcript == nil else { throw unexpected(argument, command: "summarize") }
                transcript = argument
            }
        }
        guard let transcript else { throw MeetingCliUsageError("meeting summarize needs a transcript file") }
        options.transcript = transcript
        return options
    }

    private static func unexpected(_ argument: String, command: String) -> MeetingCliUsageError {
        argument.hasPrefix("--") ? MeetingCliUsageError("unknown option \(argument) for meeting \(command)")
            : MeetingCliUsageError("unexpected argument \(argument) for meeting \(command)")
    }

    /// The arguments one at a time, with the value checks the flags share.
    private struct Reader {
        private var queue: ArraySlice<String>

        init(_ arguments: [String]) {
            queue = arguments[...]
        }

        mutating func next() -> String? { queue.popFirst() }

        /// The next argument as the flag's value; a missing value or another flag is an error.
        mutating func value(for flag: String) throws(MeetingCliUsageError) -> String {
            guard let value = queue.first, !value.hasPrefix("--") else {
                throw MeetingCliUsageError("\(flag) needs a value")
            }
            queue.removeFirst()
            return value
        }

        /// A whole number, zero or more.
        mutating func count(for flag: String) throws(MeetingCliUsageError) -> Int {
            guard let count = Int(try value(for: flag)), count >= 0 else {
                throw MeetingCliUsageError("\(flag) needs a whole number")
            }
            return count
        }

        /// A share of the meeting above 0 and at most 1.
        mutating func share(for flag: String) throws(MeetingCliUsageError) -> Double {
            guard let share = Double(try value(for: flag)), share.isFinite, share > 0, share <= 1 else {
                throw MeetingCliUsageError("\(flag) is a share of the meeting above 0 and at most 1, such as 0.4")
            }
            return share
        }
    }
}
