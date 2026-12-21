import Foundation
import Testing
@testable import UtterCore

/// Line IDs and first-typed times of My thoughts (NOTETAKER.md 4.1) across edits, inserts, moves and deletes.
@Suite struct NoteLineStampsTests {
    private let meetingID = MeetingID()
    private let at = Date(timeIntervalSince1970: 1_796_000_000)

    private func save(_ previous: MeetingNotes?, _ body: String, at ms: Int?) -> MeetingNotes {
        NoteLineStamps.update(previous, body: body, meetingID: meetingID, nowMs: ms, at: at)
    }

    /// Notes typed one line at a time, the n-th line at `n` minutes.
    private func typed(_ lines: [String]) -> MeetingNotes? {
        var notes: MeetingNotes?
        for count in 1...lines.count {
            notes = save(notes, lines.prefix(count).joined(separator: "\n"), at: count * 60_000)
        }
        return notes
    }

    private func ids(_ notes: MeetingNotes) -> [String] { notes.lineStamps.map(\.id) }
    private func times(_ notes: MeetingNotes) -> [Int?] { notes.lineStamps.map(\.ms) }

    @Test func firstSaveNumbersTheNonEmptyLines() {
        let body = "# Pricing\n\nAna wants tiers\n  \nBen owns onboarding copy\n"
        let notes = save(nil, body, at: 61_000)
        #expect(notes.body == body && notes.meetingID == meetingID && notes.updatedAt == at)
        #expect(ids(notes) == ["L1", "L2", "L3"] && times(notes) == [61_000, 61_000, 61_000])
        #expect(notes.lineStamps[1].hash == MeetingTextMatch.lineHash("Ana wants tiers"))
        #expect(NoteLineStamps.lines(body) == ["# Pricing", "Ana wants tiers", "Ben owns onboarding copy"])
        #expect(NoteLineStamps.stamped(notes).map(\.text) == NoteLineStamps.lines(body))
    }

    @Test func editsKeepTheIDAndTheFirstTypedTime() throws {
        var notes = try #require(typed(["Ana wants tiers", "Ben"]))
        notes = save(notes, "Ana wants three tiers\nBen owns the onboarding copy", at: 300_000)
        #expect(ids(notes) == ["L1", "L2"] && times(notes) == [60_000, 120_000])
        #expect(notes.lineStamps.map(\.hash) == ["Ana wants three tiers", "Ben owns the onboarding copy"]
            .map(MeetingTextMatch.lineHash))
        // Bullets, punctuation and a fixed typo keep the line.
        notes = save(notes, "- Ana wants three tiers.\n- Ben ownz the onboarding copy!", at: 360_000)
        #expect(ids(notes) == ["L1", "L2"] && times(notes) == [60_000, 120_000])
        // Cutting the end of a line, or rewording half of it, keeps it too.
        notes = save(notes, "- Ana wants\n- Ben owns the onboarding copy and the help page", at: 420_000)
        #expect(ids(notes) == ["L1", "L2"] && times(notes) == [60_000, 120_000])
    }

    @Test func insertsTakeTheNextIDAndKeepTheOthers() throws {
        let notes = try #require(typed(["Ana wants tiers", "Ben owns copy"]))
        let inserted = save(notes, "Kickoff\nAna wants tiers\nLaunch moved to March 14\nBen owns copy", at: 600_000)
        #expect(ids(inserted) == ["L3", "L1", "L4", "L2"])
        #expect(times(inserted) == [600_000, 60_000, 600_000, 120_000])
    }

    @Test func movesKeepTheLine() throws {
        let notes = try #require(typed(["Ana wants tiers", "Ben owns copy", "Launch moved to March 14"]))
        let moved = save(notes, "Launch moved to March 14\nAna wants tiers\nBen owns copy", at: 600_000)
        #expect(ids(moved) == ["L3", "L1", "L2"] && times(moved) == [180_000, 60_000, 120_000])
        // Moved with a blank line between, and back again.
        let back = save(moved, "Ana wants tiers\n\nBen owns copy\n\n\nLaunch moved to March 14", at: 700_000)
        #expect(ids(back) == ["L1", "L2", "L3"] && times(back) == [60_000, 120_000, 180_000])
    }

    @Test func deletesDropTheLineAndKeepTheRest() throws {
        let notes = try #require(typed(["Ana wants tiers", "Ben owns copy", "Launch moved to March 14"]))
        let deleted = save(notes, "Ana wants tiers\nLaunch moved to March 14", at: 600_000)
        #expect(ids(deleted) == ["L1", "L3"] && times(deleted) == [60_000, 180_000])
        let added = save(deleted, "Ana wants tiers\nLaunch moved to March 14\nPricing page draft", at: 660_000)
        #expect(ids(added) == ["L1", "L3", "L4"] && times(added) == [60_000, 180_000, 660_000])
        // Everything deleted, then typed again: new lines, with IDs no line had before.
        let cleared = save(added, "  \n", at: 700_000)
        #expect(cleared.lineStamps.isEmpty && cleared.body == "  \n" && cleared.nextLineNumber == 5)
        #expect(ids(save(cleared, "Fresh start", at: 720_000)) == ["L5"])
    }

    @Test func theNewestLineDeletedNeverGivesItsIDAgain() throws {
        let notes = try #require(typed(["Ana wants tiers", "Ben owns copy", "Launch moved to March 14"]))
        #expect(notes.nextLineNumber == 4)
        // The newest line goes, so the highest ID left is L2; the next line still takes L4, not L3.
        let deleted = save(notes, "Ana wants tiers\nBen owns copy", at: 600_000)
        #expect(ids(deleted) == ["L1", "L2"] && deleted.nextLineNumber == 4)
        let typedAgain = save(deleted, "Ana wants tiers\nBen owns copy\nHiring plan for the spring", at: 660_000)
        #expect(ids(typedAgain) == ["L1", "L2", "L4"] && typedAgain.nextLineNumber == 5)
        // Saves that add no line leave the number alone.
        let edited = save(typedAgain, "Ana wants three tiers\nBen owns copy\nHiring plan for the spring", at: 700_000)
        #expect(ids(edited) == ["L1", "L2", "L4"] && edited.nextLineNumber == 5)
    }

    @Test func notesSavedWithoutTheNumberStillNumberPastTheirLines() throws {
        let notes = try #require(typed(["Ana wants tiers", "Ben owns copy"]))
        var object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(notes)) as? [String: Any])
        #expect(object["nextLineNumber"] as? Int == 3)
        object["nextLineNumber"] = nil
        let older = try JSONDecoder().decode(MeetingNotes.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(older.nextLineNumber == 1 && older.lineStamps == notes.lineStamps && older.body == notes.body)
        let next = save(older, "Ana wants tiers\nBen owns copy\nBudget is twelve thousand", at: 600_000)
        #expect(ids(next) == ["L1", "L2", "L3"] && next.nextLineNumber == 4)
        // A number above the lines present wins.
        var ahead = older
        ahead.nextLineNumber = 9
        #expect(ids(save(ahead, "Ana wants tiers\nBen owns copy\nBudget is twelve thousand", at: 600_000))
            == ["L1", "L2", "L9"])
    }

    @Test func aReplacedLineIsANewLine() throws {
        let notes = try #require(typed(["Ana wants tiers", "Ben owns copy", "Launch moved to March 14"]))
        let replaced = save(notes, "Ana wants tiers\nBudget is twelve thousand\nLaunch moved to March 14", at: 600_000)
        #expect(ids(replaced) == ["L1", "L4", "L3"] && times(replaced) == [60_000, 600_000, 180_000])
    }

    @Test func linesTypedAfterStopHaveNoTime() throws {
        let notes = try #require(typed(["Ana wants tiers"]))
        let after = save(notes, "Ana wants three tiers\nSend Ben the deck", at: nil)
        #expect(ids(after) == ["L1", "L2"] && times(after) == [60_000, nil])
        #expect(times(save(nil, "Written after the call", at: nil)) == [nil])
    }

    @Test func repeatedLinesKeepTheirOwnIDs() throws {
        let notes = try #require(typed(["Follow up", "Follow up"]))
        let inserted = save(notes, "Follow up\nCheck the budget\nFollow up", at: 600_000)
        #expect(ids(inserted) == ["L1", "L3", "L2"] && Set(ids(inserted)).count == 3)
        let swapped = save(inserted, "Follow up\nFollow up\nCheck the budget", at: 700_000)
        #expect(Set(ids(swapped)).count == 3 && times(swapped).compactMap { $0 }.count == 3)
    }

    @Test func everyKindOfLineBreakEndsALine() {
        let body = "One line\r\nTwo lines\rThree lines\u{2029}Four lines\u{85}Five lines\n"
        let notes = save(nil, body, at: 1_000)
        #expect(NoteLineStamps.lines(body) == ["One line", "Two lines", "Three lines", "Four lines", "Five lines"])
        #expect(ids(notes) == ["L1", "L2", "L3", "L4", "L5"] && notes.body == body)
    }

    @Test func manyLinesStayFastAndStable() {
        let lines = (1...600).map { "Point \($0) about the launch plan for region \($0 % 7)" }
        let first = save(nil, lines.joined(separator: "\n"), at: 1_000)
        var edited = lines
        edited.remove(at: 10)
        edited.insert("A brand new thought", at: 300)
        edited[500] += " and its owner"
        let second = save(first, edited.joined(separator: "\n"), at: 2_000)
        #expect(second.lineStamps.count == 600 && Set(ids(second)).count == 600)
        #expect(second.lineStamps[300].id == "L601" && second.lineStamps[500].id == "L501")
        #expect(second.lineStamps[500].ms == 1_000 && second.lineStamps[300].ms == 2_000)
    }
}
