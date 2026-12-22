import Foundation
import Testing
@testable import UtterCore

/// The arguments of `yapnip-cli meeting` (replay, budget, summarize): flags, defaults and the usage errors.
@Suite struct MeetingCliArgumentsTests {
    private func parse(_ line: String) throws(MeetingCliUsageError) -> MeetingCliCommand {
        try MeetingCliCommand.parse(line.split(separator: " ").map(String.init))
    }

    /// The message of the usage error `line` throws; nil when it parses.
    private func failure(_ line: String) -> String? {
        do {
            _ = try parse(line)
            return nil
        } catch {
            return error.message
        }
    }

    // MARK: replay

    @Test func replayTakesBothTracksAndDefaults() throws {
        let command = try parse("replay --me me.wav --them them.wav")
        #expect(command == .replay(MeetingCliReplayOptions(me: "me.wav", them: "them.wav")))
        guard case .replay(let options) = command else { return }
        #expect(options.maxCalls == 20 && !options.realtime && !options.json && !options.summarize)
        #expect(options.expect == nil && options.save == nil && options.answers == nil)
    }

    @Test func replayReadsEveryFlagInAnyOrder() throws {
        let command = try parse("replay --summarize --them b.wav --max-calls 14 --json --realtime --me a.wav "
            + "--expect turns.json --answers answers.json --save out.json")
        #expect(command == .replay(MeetingCliReplayOptions(me: "a.wav", them: "b.wav", realtime: true, json: true,
                                                           summarize: true, maxCalls: 14, expect: "turns.json",
                                                           save: "out.json", answers: "answers.json")))
        #expect(failure("replay --me a.wav --them b.wav --answers") == "--answers needs a value")
    }

    @Test func aFlagGivenTwiceKeepsTheLastValue() throws {
        let command = try parse("replay --me a.wav --them b.wav --max-calls 3 --max-calls 0")
        guard case .replay(let options) = command else {
            Issue.record("not a replay")
            return
        }
        #expect(options.maxCalls == 0)
    }

    @Test func replayNeedsBothTracks() {
        #expect(failure("replay --me a.wav") == "meeting replay needs --me <file> and --them <file>")
        #expect(failure("replay --them b.wav") == "meeting replay needs --me <file> and --them <file>")
    }

    @Test func replayRejectsWhatItDoesNotKnow() {
        #expect(failure("replay --me a.wav --them b.wav --window") == "unknown option --window for meeting replay")
        #expect(failure("replay --me a.wav --them b.wav extra.wav")
            == "unexpected argument extra.wav for meeting replay")
    }

    @Test func valuesMustBeThereAndBeNumbersWhereNeeded() {
        #expect(failure("replay --me") == "--me needs a value")
        #expect(failure("replay --me --them b.wav") == "--me needs a value")
        #expect(failure("replay --me a.wav --them b.wav --max-calls") == "--max-calls needs a value")
        #expect(failure("replay --me a.wav --them b.wav --max-calls ten") == "--max-calls needs a whole number")
        #expect(failure("replay --me a.wav --them b.wav --max-calls -1") == "--max-calls needs a whole number")
        #expect(failure("replay --me a.wav --them b.wav --max-calls 2.5") == "--max-calls needs a whole number")
    }

    // MARK: budget

    @Test func budgetDefaultsToTheDesignsShares() throws {
        let command = try parse("budget --minutes 60")
        #expect(command == .budget(MeetingCliBudgetOptions(minutes: 60)))
        guard case .budget(let options) = command else { return }
        #expect(options.meShare == 0.4 && options.themShare == 0.55 && options.dictationHourSeconds == 1_400)
    }

    @Test func budgetTakesSharesAndADictationHour() throws {
        let command = try parse("budget --them 0.7 --minutes 45 --me 1 --dictation-hour 0")
        #expect(command == .budget(MeetingCliBudgetOptions(minutes: 45, meShare: 1, themShare: 0.7,
                                                           dictationHourSeconds: 0)))
    }

    @Test func budgetChecksItsNumbers() {
        #expect(failure("budget") == "meeting budget needs --minutes, for example --minutes 60")
        #expect(failure("budget --minutes 0") == "--minutes is a meeting length from 1 to 1440")
        #expect(failure("budget --minutes 1441") == "--minutes is a meeting length from 1 to 1440")
        #expect(failure("budget --minutes 60 --me 0")
            == "--me is a share of the meeting above 0 and at most 1, such as 0.4")
        #expect(failure("budget --minutes 60 --them 1.2")
            == "--them is a share of the meeting above 0 and at most 1, such as 0.4")
        #expect(failure("budget --minutes 60 --me nan")
            == "--me is a share of the meeting above 0 and at most 1, such as 0.4")
        #expect(failure("budget --minutes 60 --dictation-hour 1801") == "--dictation-hour is billed seconds from 0 to 1800")
        #expect(failure("budget --minutes 60 --summarize") == "unknown option --summarize for meeting budget")
        #expect(failure("budget 60") == "unexpected argument 60 for meeting budget")
    }

    // MARK: summarize

    @Test func summarizeTakesOneTranscriptAndItsFlags() throws {
        #expect(try parse("summarize saved.json") == .summarize(MeetingCliSummarizeOptions(transcript: "saved.json")))
        #expect(try parse("summarize --prompts drafts --json saved.json --max-calls 4")
            == .summarize(MeetingCliSummarizeOptions(transcript: "saved.json", prompts: "drafts", json: true,
                                                     maxCalls: 4)))
    }

    @Test func summarizeNeedsExactlyOneTranscript() {
        #expect(failure("summarize") == "meeting summarize needs a transcript file")
        #expect(failure("summarize --json") == "meeting summarize needs a transcript file")
        #expect(failure("summarize a.json b.json") == "unexpected argument b.json for meeting summarize")
        #expect(failure("summarize a.json --realtime") == "unknown option --realtime for meeting summarize")
    }

    // MARK: The command

    @Test func noCommandShowsTheMeetingUsage() throws {
        let message = try #require(failure(""))
        #expect(message.hasPrefix("usage: yapnip-cli meeting replay --me <wav> --them <wav>"))
        #expect(message.contains("\n       yapnip-cli meeting budget --minutes N"))
        #expect(message.contains("\n       yapnip-cli meeting summarize <transcript.json>"))
        #expect(message.contains("20 by default"))
        #expect(MeetingCliCommand.usage.count == 5)
    }

    @Test func anUnknownCommandIsNamed() {
        #expect(failure("record --me a.wav") == "unknown meeting command record: use replay, budget or summarize")
    }
}
