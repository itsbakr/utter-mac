import Foundation
import Testing
@testable import UtterCore

@Suite struct ActionItemCheckerTests {
    private let id = MeetingID()

    private func line(_ track: Track, _ second: Int, _ text: String, speaker: String? = nil,
                      hidden: SegmentHidden? = nil) -> TranscriptSegment {
        var line = MeetingSamples.segment(id, track, second * 1_000, second * 1_000 + 3_500, text)
        line.speaker = speaker
        line.hidden = hidden
        return line
    }

    /// You and Ana (a renamed speaker) on a garden call, with someone else on the call side left unnamed.
    private var lines: [TranscriptSegment] {
        [
            line(.them, 10, "Hi everyone, shall we start with the planting dates?", speaker: "Ana"),
            line(.me, 20, "Sure. I'll order the seed trays from the garden shop"),
            line(.me, 24, "by Friday at the latest."),
            line(.them, 40, "I'll ask the council about the water tap within a week.", speaker: "Ana"),
            line(.them, 55, "Someone should fix the gate before the open day."),
            line(.me, 70, "Ben, can you bring the wheelbarrow on Saturday?"),
            line(.them, 90, "I can take the compost run this time."),
            line(.me, 300, "Let me draw a map of the beds for everyone."),
            line(.me, 320, "We will repaint the shed in May.", hidden: .echo),
        ]
    }

    private func check(_ candidate: ActionCandidate) -> ActionItem? {
        ActionItemChecker.check([candidate], segments: lines, meetingID: id).first
    }

    // MARK: - Quotes

    @Test func aQuoteSaidNearTheCitedTimeVerifiesTheItem() throws {
        let item = try #require(check(ActionCandidate(
            task: "Order the seed trays.", owner: "You", due: "by Friday", cite: Citation(ms: 20_000),
            quote: "\u{201C}I'll order the seed trays from the garden shop by Friday\u{201D}")))
        #expect(item.verified && item.citeMs == 20_000)
        #expect(item.quote == "I'll order the seed trays from the garden shop by Friday")
        #expect(item.text == "Order the seed trays" && item.owner == "You" && item.due == "by Friday")
        #expect(item.taskKey == "order the seed trays|you" && item.meetingID == id)
        #expect(!item.done && !item.manual && !item.stale)
    }

    @Test func aSentenceSplitOverTwoLinesOfOneSpeakerCounts() throws {
        let item = try #require(check(ActionCandidate(
            task: "Order the seed trays", cite: Citation(ms: 24_000),
            quote: "seed trays from the garden shop by Friday at the latest")))
        #expect(item.verified && item.citeMs == 20_000)
    }

    @Test func aQuoteSaidElsewhereMovesTheCitation() throws {
        let item = try #require(check(ActionCandidate(
            task: "Take the compost run", cite: Citation(ms: 300_000), quote: "I can take the compost run")))
        #expect(item.verified && item.citeMs == 90_000)
        // A two word quote is too common to look for across the meeting.
        let short = try #require(check(ActionCandidate(task: "Take the compost run", cite: Citation(ms: 300_000),
                                                         quote: "compost run")))
        #expect(!short.verified && short.citeMs == 300_000)
    }

    @Test func aQuoteNobodySaidLeavesTheItemUnverified() throws {
        let item = try #require(check(ActionCandidate(
            task: "Repaint the shed", owner: "Ana", due: "in May", cite: Citation(ms: 40_500),
            quote: "We will repaint the shed in May")))
        // Said only on a hidden echo line: no evidence, so no quote, no owner and no date.
        #expect(!item.verified && item.quote == nil && item.owner == nil && item.due == nil)
        #expect(item.citeMs == 40_000)
        let uncited = try #require(check(ActionCandidate(task: "Water the beds", cite: Citation(ms: 200_000))))
        #expect(!uncited.verified && uncited.citeMs == nil)
    }

    // MARK: - Owners

    @Test func firstPersonOnTheYouTrackMakesYouTheOwner() throws {
        let item = try #require(check(ActionCandidate(
            task: "Draw a map of the beds", owner: "Ana", cite: Citation(ms: 300_000),
            quote: "Let me draw a map of the beds")))
        #expect(item.owner == "You")
    }

    @Test(arguments: [nil, SegmentHidden.echo] as [SegmentHidden?])
    func aPossibleMicCopyUsesTheCallSideEvidence(hidden: SegmentHidden?) throws {
        var call = line(.them, 20, "I'll book the hall.", speaker: "Ben", hidden: hidden)
        call.startMs += 100
        let copy = line(.me, 20, "Yeah, I'll book the hall.")
        let candidate = ActionCandidate(task: "Book the hall", owner: "You", cite: Citation(ms: 20_000),
                                        quote: "I'll book the hall")
        let item = try #require(ActionItemChecker.check([candidate], segments: [copy, call], meetingID: id).first)
        #expect(item.verified && item.citeMs == 20_100 && item.owner == nil)
    }

    @Test func theProposedSpeakerWinsWhenBothLinesSupportTheQuote() throws {
        let segments = [line(.them, 30, "I'll order the chairs.", speaker: "Ana"),
                        line(.them, 32, "I'll order the chairs.", speaker: "Ben")]
        let candidate = ActionCandidate(task: "Order the chairs", owner: "Ben", cite: Citation(ms: 30_000),
                                        quote: "I'll order the chairs")
        let item = try #require(ActionItemChecker.check([candidate], segments: segments, meetingID: id).first)
        #expect(item.verified && item.citeMs == 32_000 && item.owner == "Ben")
    }

    @Test func firstPersonUnderARenamedSpeakerMakesThemTheOwner() throws {
        let item = try #require(check(ActionCandidate(
            task: "Ask the council about the water tap", owner: "You", cite: Citation(ms: 40_000),
            quote: "I'll ask the council about the water tap")))
        #expect(item.owner == "Ana")
    }

    @Test func themOwnsOnlyAFirstPersonLineOnTheCallSide() throws {
        // Someone nobody named took it on: Them, whether the model said Them, nothing or a name nothing supports.
        for proposed in ["Them", nil, "Sam"] {
            let them = try #require(check(ActionCandidate(
                task: "Take the compost run", owner: proposed, cite: Citation(ms: 90_000),
                quote: "I can take the compost run this time")))
            #expect(them.verified && them.owner == "Them")
        }
        // The model gave it to the note taker: no evidence either way.
        let mine = try #require(check(ActionCandidate(
            task: "Take the compost run", owner: "You", cite: Citation(ms: 90_000),
            quote: "I can take the compost run this time")))
        #expect(mine.owner == nil)
        // Not first person: Them is no owner, and neither is the team.
        for proposed in ["Them", "the team"] {
            let someone = try #require(check(ActionCandidate(
                task: "Fix the gate", owner: proposed, cite: Citation(ms: 55_000),
                quote: "Someone should fix the gate")))
            #expect(someone.owner == nil)
        }
    }

    @Test func aTaskTheOtherSideTookOnKeepsAnOwner() {
        // Ben is on the call side and nobody renamed it: his "I can" makes the task Them's, not ownerless.
        let lines = [
            line(.me, 10, "Morning Ben, thanks for making time."),
            line(.them, 40, "Ten to two sounds good. I can call the hall tomorrow morning and book it before anyone "
                + "else does."),
            line(.me, 50, "Perfect, so you book the hall. I will design the flyers and print them by Friday."),
        ]
        let items = ActionItemChecker.check([
            ActionCandidate(task: "Book the hall", owner: "Ben", due: "tomorrow morning", cite: Citation(ms: 40_000),
                            quote: "I can call the hall tomorrow morning and book it"),
            ActionCandidate(task: "Design and print the flyers", owner: "You", due: "by Friday",
                            cite: Citation(ms: 50_000), quote: "I will design the flyers and print them by Friday"),
        ], segments: lines, meetingID: id)
        #expect(items.map(\.owner) == ["Them", "You"])
        #expect(items.map(\.due) == ["tomorrow morning", "by Friday"])
        #expect(items.allSatisfy { $0.verified })
    }

    @Test func aNameNeedsEvidence() throws {
        // Named in the quote.
        let ben = try #require(check(ActionCandidate(
            task: "Bring the wheelbarrow", owner: "Ben", cite: Citation(ms: 70_000),
            quote: "Ben, can you bring the wheelbarrow on Saturday?")))
        #expect(ben.owner == "Ben")
        // You asked Ben: the model's You is wrong, and nobody else is named.
        let asked = try #require(check(ActionCandidate(
            task: "Bring the wheelbarrow", owner: "You", cite: Citation(ms: 70_000),
            quote: "can you bring the wheelbarrow on Saturday")))
        #expect(asked.owner == nil)
        // The renamed speaker of the quoted line.
        let ana = try #require(check(ActionCandidate(
            task: "Start with the planting dates", owner: "Ana", cite: Citation(ms: 10_000),
            quote: "shall we start with the planting dates")))
        #expect(ana.owner == "Ana")
        // A name nothing supports.
        let sam = try #require(check(ActionCandidate(
            task: "Fix the gate", owner: "Sam", cite: Citation(ms: 55_000), quote: "Someone should fix the gate")))
        #expect(sam.verified && sam.owner == nil)
    }

    @Test func aDueDateStaysOnlyAsSaid() throws {
        let said = try #require(check(ActionCandidate(
            task: "Ask the council", due: "within a week", cite: Citation(ms: 40_000),
            quote: "I'll ask the council about the water tap within a week")))
        #expect(said.due == "within a week")
        let invented = try #require(check(ActionCandidate(
            task: "Ask the council", due: "next Monday", cite: Citation(ms: 40_000),
            quote: "I'll ask the council about the water tap within a week")))
        #expect(invented.due == nil)
    }

    @Test func oneItemPerTaskAndOwner() {
        let items = ActionItemChecker.check([
            ActionCandidate(task: "Order the seed trays.", owner: "You", cite: Citation(ms: 20_000),
                            quote: "I'll order the seed trays"),
            ActionCandidate(task: "- order the SEED trays", owner: "you", cite: Citation(ms: 24_000),
                            quote: "I'll order the seed trays"),
            ActionCandidate(task: "   "),
            ActionCandidate(task: "Draw a map", cite: Citation(ms: 300_000), quote: "Let me draw a map"),
        ], segments: lines, meetingID: id)
        #expect(items.map(\.text) == ["Order the seed trays", "Draw a map"])
        #expect(items.map(\.owner) == ["You", "You"])
    }

    @Test func taskKeysIgnoreCaseAndPunctuation() {
        #expect(ActionItemChecker.taskKey(task: "Order the seed-trays!", owner: nil) == "order the seed trays|")
        #expect(ActionItemChecker.taskKey(task: "Order the seed trays", owner: "You")
            == ActionItemChecker.taskKey(task: "order  the seed trays.", owner: "you"))
        #expect(ActionItemChecker.taskKey(task: "Order the seed trays", owner: "Ana")
            != ActionItemChecker.taskKey(task: "Order the seed trays", owner: "You"))
    }

    // MARK: - Merge

    private func item(_ text: String, owner: String? = nil, done: Bool = false, manual: Bool = false,
                      stale: Bool = false) -> ActionItem {
        ActionItem(meetingID: id, taskKey: ActionItemChecker.taskKey(task: text, owner: owner), text: text, owner: owner,
                   done: done, verified: true, manual: manual, stale: stale)
    }

    @Test func mergeKeepsCheckmarksAndIDs() {
        let old = [item("order the seed trays", owner: "You", done: true), item("ask the council", owner: "Ana")]
        let new = [item("Order the seed trays.", owner: "You"), item("ask the council", owner: "Ana")]
        let merged = ActionItemChecker.merge(new: new, old: old)
        #expect(merged.map(\.id) == old.map(\.id))
        #expect(merged.map(\.done) == [true, false])
        #expect(merged[0].text == "Order the seed trays.")
        #expect(merged.allSatisfy { !$0.stale })
    }

    @Test func mergeMatchesARewordedTaskOfTheSameOwner() {
        let old = [item("ask the council about the water tap before our next meeting", owner: "Ana", done: true)]
        let reworded = [item("ask the council about the water tap before the next meeting", owner: "Ana")]
        let merged = ActionItemChecker.merge(new: reworded, old: old)
        #expect(merged.count == 1 && merged[0].id == old[0].id && merged[0].done)
        #expect(merged[0].text == "ask the council about the water tap before the next meeting")
        // Another owner makes it another task: the old one stays, stale, with its checkmark.
        let other = [item("ask the council about the water tap before our next meeting", owner: "Ben")]
        let split = ActionItemChecker.merge(new: other, old: old)
        #expect(split.map(\.owner) == ["Ben", "Ana"])
        #expect(split.map(\.stale) == [false, true] && split[1].done)
        // Too few words in common: a new item.
        let different = ActionItemChecker.merge(new: [item("ask the council about the gate", owner: "Ana")], old: old)
        #expect(different.count == 2 && different[1].stale)
    }

    @Test func theUsersOwnItemsStayAsTheyLeftThem() {
        let edited = item("order twenty four seed trays", owner: "You", manual: true)
        let added = item("bring gloves", owner: "You", manual: true)
        let gone = item("paint the sign", owner: "Ben")
        let merged = ActionItemChecker.merge(
            new: [item("order twenty four seed trays", owner: "You"), item("draw a map", owner: "You")],
            old: [edited, added, gone])
        #expect(merged.map(\.text) == ["order twenty four seed trays", "draw a map", "bring gloves", "paint the sign"])
        #expect(merged[0] == edited && merged[2] == added)
        #expect(merged.map(\.stale) == [false, false, false, true])
        // A stale item that comes back is current again.
        let back = ActionItemChecker.merge(new: [item("paint the sign", owner: "Ben")], old: [merged[3]])
        #expect(back.count == 1 && back[0].id == gone.id && !back[0].stale)
    }
}
