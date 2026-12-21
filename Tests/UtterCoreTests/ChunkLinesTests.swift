import Foundation
import Testing
@testable import UtterCore

/// A chunk's Whisper answer as meeting lines (`ChunkLines`, `MeetingTranscriber.lines`): word times split a segment
/// where one track's turns ran together in the trimmed upload, each line starts at its first word inside its island,
/// answers without words keep their segments with starts that never land in the island before, and the guards keep
/// working on the shorter lines. Every voice and topic is made up.
@Suite struct ChunkLinesTests {
    private let meetingID = MeetingID()

    // Ana's turns 1, 3 and 5 of a made-up planning call, as the You track's upload holds them with Ben's turns cut out.
    private let first = "Morning Ben, thanks for making time."
    private let second = "Right, so this time I think we should move it indoors."
    private let third = "Great. Let's go with Saturday the twentieth."

    // MARK: - Word times

    /// The probe's shape on Groq: three turns joined with 300 ms gaps (islands at 0 to 3.42 s, 3.72 to 7.32 s and
    /// 7.62 to 9.65 s of the upload), one segment over all three, word times as Groq gave them (each turn's words
    /// start inside their island and the last one runs past it).
    @Test func threeTurnsInOneSegmentBecomeThreeLinesAtTheirTurns() {
        let shape = Shape([(1.0, 3.42), (13.0, 3.6), (26.0, 2.03)])
        let segment = WhisperSegment(start: 0, end: 9.9, text: " " + [first, second, third].joined(separator: " "))
        for punctuated in [false, true] {
            let words = words(first, 0, 3.5, punctuated: punctuated) + words(second, 3.74, 7.44, punctuated: punctuated)
                + words(third, 7.62, 9.9, punctuated: punctuated)
            let lines = ChunkLines.lines(segments: [segment], words: words, trimMap: shape.map, frames: shape.frames)
            #expect(lines.map(\.text) == [first, second, third], "punctuated: \(punctuated)")
            #expect(zip(lines.map(\.startMs), [1_000, 13_000, 26_000]).allSatisfy { abs($0 - $1) <= 100 })
            #expect(lines.map(\.startMs) == [1_000, 13_020, 26_000])
            // Each line ends inside its own island, though the last word's time runs into the gap after it.
            #expect(lines.map(\.endMs) == [4_420, 16_600, 28_030])
        }
        // Without the words the segment is one line: the defect the word times fix.
        let coarse = ChunkLines.lines(segments: [segment], words: nil, trimMap: shape.map, frames: shape.frames)
        #expect(coarse.count == 1 && coarse.first?.startMs == 1_000)
    }

    /// One You segment over four of Ana's turns, Ben's turns on Them between them: the transcript alternates.
    @Test func fourTurnsOfOneTrackInterleaveWithTheOtherTrack() {
        let fourth = "Perfect, so you book the hall."
        let shape = Shape([(1.0, 3.42), (13.0, 3.6), (26.0, 2.03), (40.0, 2.5)])
        let segment = WhisperSegment(start: 0, end: 12.6,
                                     text: " " + [first, second, third, fourth].joined(separator: " "))
        let words = words(first, 0, 3.4, punctuated: true) + words(second, 3.74, 7.3, punctuated: true)
            + words(third, 7.62, 9.6) + words(fourth, 9.97, 12.4)
        let chunk = ChunkJob(meetingID: meetingID, track: .me, startSample: 0, endSample: 45 * 16_000,
                             trimMap: shape.map, voicedMs: 11_550)
        let mine = saved(MeetingTranscriber.lines([segment], words: words, chunk: chunk, frames: shape.frames,
                                                  guardGlossary: nil, context: nil, tail: nil, speaker: nil), from: 1)
        #expect(mine.map(\.text) == [first, second, third, fourth])
        #expect(mine.map(\.startMs) == [1_000, 13_020, 26_000, 40_020])
        #expect(mine.allSatisfy { $0.track == .me && $0.chunkID == chunk.id && $0.hidden == nil })
        let theirs = [
            line(11, .them, 5_200, 11_800, "Morning Ana, happy to. Last spring we held it in the park."),
            line(12, .them, 17_400, 24_900, "The community hall works for me."),
            line(13, .them, 29_100, 37_600, "Ten to two sounds good. I can call the hall tomorrow."),
            line(14, .them, 43_200, 47_900, "How many flyers are you thinking?"),
        ]
        let items = TranscriptAssembler.items(segments: mine + theirs, marks: [], chunks: [], showHidden: false)
        #expect(turns(items) == ["You", "Them", "You", "Them", "You", "Them", "You", "Them"])

        // The same answer without words: one You line, then all of Ben's turns in one block.
        let coarse = saved(MeetingTranscriber.lines([segment], words: nil, chunk: chunk, frames: shape.frames,
                                                    guardGlossary: nil, context: nil, tail: nil, speaker: nil), from: 1)
        let joined = TranscriptAssembler.items(segments: coarse + theirs, marks: [], chunks: [], showHidden: false)
        #expect(turns(joined) == ["You", "Them"])
    }

    /// Islands keep 300 ms of padding around the voice. A word starting in the padding within 0.25 s of an island's
    /// voice goes with it; word times running into the removed gap are held inside their island.
    @Test func wordsStraddlingThePaddingStayWithTheirVoice() {
        // Islands at 10 s (4 s, voice 10.3 to 13.7 s) and 20 s (3 s, voice 20.3 to 22.7 s): upload 0 to 4 s and
        // 4.3 to 7.3 s.
        let shape = Shape([(10.0, 4.0), (20.0, 3.0)], pad: 0.3)
        let segment = WhisperSegment(start: 0.2, end: 7.2,
                                     text: " Let's print three hundred, then. Good idea, the cafe owner asked.")
        let words = [
            WhisperWord(text: "Let's", start: 0.3, end: 0.9), WhisperWord(text: "print", start: 0.9, end: 1.5),
            WhisperWord(text: "three", start: 1.5, end: 2.3), WhisperWord(text: "hundred", start: 2.3, end: 3.4),
            // 0.1 s after the first island's voice, ending in the gap.
            WhisperWord(text: "then", start: 3.8, end: 4.1),
            // 0.15 s before the second island's voice, in its padding.
            WhisperWord(text: "Good", start: 4.45, end: 4.9), WhisperWord(text: "idea", start: 4.9, end: 5.4),
            WhisperWord(text: "the", start: 5.4, end: 5.6), WhisperWord(text: "cafe", start: 5.6, end: 6.0),
            WhisperWord(text: "owner", start: 6.0, end: 6.4), WhisperWord(text: "asked", start: 6.4, end: 7.0),
        ]
        let lines = ChunkLines.lines(segments: [segment], words: words, trimMap: shape.map, frames: shape.frames)
        #expect(lines.map(\.text) == ["Let's print three hundred, then.", "Good idea, the cafe owner asked."])
        #expect(lines.map(\.startMs) == [10_300, 20_150])
        #expect(lines.map(\.endMs) == [14_000, 22_700])

        // Further than 0.25 s from the voice before it, a word in the padding goes to the next island.
        let late = WhisperSegment(start: 0.2, end: 7.2, text: " Okay, so we agree. Sure, Friday works.")
        let lateWords = [
            WhisperWord(text: "Okay", start: 0.3, end: 0.8), WhisperWord(text: "so", start: 0.8, end: 1.2),
            WhisperWord(text: "we", start: 1.2, end: 1.6), WhisperWord(text: "agree", start: 1.6, end: 3.6),
            WhisperWord(text: "Sure", start: 3.98, end: 4.9), WhisperWord(text: "Friday", start: 4.9, end: 5.6),
            WhisperWord(text: "works", start: 5.6, end: 6.5),
        ]
        let split = ChunkLines.lines(segments: [late], words: lateWords, trimMap: shape.map, frames: shape.frames)
        #expect(split.map(\.text) == ["Okay, so we agree.", "Sure, Friday works."])
        // Whisper timed it before the island, so the line starts with the island's voice.
        #expect(split.map(\.startMs) == [10_300, 20_300])
    }

    /// A word that starts in the 300 ms of silence between two islands goes to the nearer island within 0.25 s (the
    /// later one on a tie), and from a longer gap to the next island; its line starts inside that island.
    @Test func aWordStartingInARemovedGapGoesToItsIsland() {
        let text = " Thanks, Ben, really. Talk soon."
        func lines(_ shape: Shape, really: Double, talk: Double) -> [ChunkLines.Line] {
            let words = [
                WhisperWord(text: "Thanks", start: 0.1, end: 1.0), WhisperWord(text: "Ben", start: 1.0, end: 2.0),
                WhisperWord(text: "really", start: really, end: really + 0.2),
                WhisperWord(text: "Talk", start: talk, end: talk + 0.5),
                WhisperWord(text: "soon", start: talk + 0.5, end: talk + 1.2),
            ]
            return ChunkLines.lines(segments: [WhisperSegment(start: 0, end: 6, text: text)], words: words,
                                    trimMap: shape.map, frames: shape.frames)
        }
        // Voice fills both islands: 5 to 8 s and 12 to 14.7 s, upload 0 to 3 s and 3.3 to 6 s.
        let tight = Shape([(5.0, 3.0), (12.0, 2.7)])
        let near = lines(tight, really: 3.05, talk: 3.2)
        #expect(near.map(\.text) == ["Thanks, Ben, really.", "Talk soon."])
        #expect(near.map(\.startMs) == [5_100, 12_000])
        let tie = lines(tight, really: 2.2, talk: 3.15)
        #expect(tie.map(\.text) == ["Thanks, Ben, really.", "Talk soon."] && tie.last?.startMs == 12_000)
        // A second of silence between the islands: half a second from each, so the next island.
        let wide = Shape([(5.0, 3.0), (12.0, 2.7)], gapSeconds: 1)
        let far = lines(wide, really: 2.2, talk: 3.5)
        #expect(far.map(\.text) == ["Thanks, Ben, really.", "Talk soon."] && far.last?.startMs == 12_000)
    }

    /// Across a cut Whisper stretches one of the two words next to it over the silence there. Turbo times the first
    /// word after the cut from where the word before it ended, in the turn before: it goes with the voice it runs
    /// into. V3 runs the last word before the cut on to the next word's start: it stays where it starts.
    @Test func aWordStretchedAcrossACutGoesWhereItsVoiceIs() {
        // Voice at 0.3 to 3.7 s and 4.6 to 7.0 s of the upload: 10.3 s and 20.3 s of the meeting.
        let shape = Shape([(10.0, 4.0), (20.0, 3.0)], pad: 0.3)
        let turbo = WhisperSegment(start: 0.2, end: 6.4,
                                   text: " The hall on Elm Street has the space. Great, Saturday it is.")
        let backward = [
            WhisperWord(text: "The", start: 0.3, end: 0.5), WhisperWord(text: "hall", start: 0.5, end: 0.9),
            WhisperWord(text: "on", start: 0.9, end: 1.1), WhisperWord(text: "Elm", start: 1.1, end: 1.5),
            WhisperWord(text: "Street", start: 1.5, end: 2.0), WhisperWord(text: "has", start: 2.0, end: 2.4),
            WhisperWord(text: "the", start: 2.4, end: 2.6), WhisperWord(text: "space.", start: 2.6, end: 3.2),
            WhisperWord(text: "Great,", start: 3.2, end: 4.9),      // 0.3 s into the second island's voice
            WhisperWord(text: "Saturday", start: 4.9, end: 5.6), WhisperWord(text: "it", start: 5.6, end: 5.8),
            WhisperWord(text: "is.", start: 5.8, end: 6.2),
        ]
        let lines = ChunkLines.lines(segments: [turbo], words: backward, trimMap: shape.map, frames: shape.frames)
        #expect(lines.map(\.text) == ["The hall on Elm Street has the space.", "Great, Saturday it is."])
        #expect(lines.map(\.startMs) == [10_300, 20_300] && lines.map(\.endMs) == [13_200, 21_900])

        let v3 = WhisperSegment(start: 0.2, end: 6.4, text: " Ten to two sounds good. How many flyers?")
        let forward = [
            WhisperWord(text: "Ten", start: 0.3, end: 0.6), WhisperWord(text: "to", start: 0.6, end: 0.8),
            WhisperWord(text: "two", start: 0.8, end: 1.2), WhisperWord(text: "sounds", start: 1.2, end: 1.7),
            WhisperWord(text: "good.", start: 1.7, end: 4.64),       // 0.04 s into the second island's voice
            WhisperWord(text: "How", start: 4.64, end: 4.9), WhisperWord(text: "many", start: 4.9, end: 5.3),
            WhisperWord(text: "flyers?", start: 5.3, end: 6.0),
        ]
        let kept = ChunkLines.lines(segments: [v3], words: forward, trimMap: shape.map, frames: shape.frames)
        #expect(kept.map(\.text) == ["Ten to two sounds good.", "How many flyers?"])
        #expect(kept.map(\.startMs) == [10_300, 20_340] && kept.map(\.endMs) == [14_000, 21_700])
    }

    /// Islands closer than `splitGapMs` stay one line; the trim's own cuts are never that close.
    @Test func islandsCloserThanTheSplitGapStayOneLine() {
        let shape = Shape([(10.0, 2.0), (12.6, 2.0)])    // 600 ms cut between them
        let segment = WhisperSegment(start: 0, end: 4.3, text: " Twelve is enough. Sort them by genre.")
        let words = words("Twelve is enough.", 0.1, 1.9) + words("Sort them by genre.", 2.4, 4.2)
        #expect(ChunkLines.lines(segments: [segment], words: words, trimMap: shape.map, frames: shape.frames).count == 1)
        let split = ChunkLines.lines(segments: [segment], words: words, trimMap: shape.map, frames: shape.frames,
                                     splitGapMs: 500)
        #expect(split.map(\.text) == ["Twelve is enough.", "Sort them by genre."])
        #expect(ChunkLines.splitGapMs <= 1_200)
    }

    /// Words are matched on letters and digits: a word the text writes another way, or one the words miss, does not
    /// move the rest. Words that do not match the text at all leave the segment whole.
    @Test func wordsAreMatchedToTheTextTheWayWhisperWroteIt() {
        let shape = Shape([(1.0, 3.42), (13.0, 3.6)])
        let segment = WhisperSegment(start: 0, end: 7.3, text: " Let's print three hundred flyers, then. Good idea.")
        let words = [
            WhisperWord(text: "Let's", start: 0.1, end: 0.5), WhisperWord(text: "print", start: 0.5, end: 1.0),
            WhisperWord(text: "300", start: 1.0, end: 2.0), WhisperWord(text: "flyers", start: 2.0, end: 2.6),
            WhisperWord(text: "-", start: 2.6, end: 2.7), WhisperWord(text: "Good", start: 3.8, end: 4.3),
            WhisperWord(text: "idea", start: 4.3, end: 5.0),
        ]
        let lines = ChunkLines.lines(segments: [segment], words: words, trimMap: shape.map, frames: shape.frames)
        #expect(lines.map(\.text) == ["Let's print three hundred flyers, then.", "Good idea."])
        #expect(lines.map(\.startMs) == [1_100, 13_080])

        let other = [WhisperWord(text: "Magazines", start: 0.1, end: 1.0), WhisperWord(text: "pile", start: 3.8, end: 4.2)]
        let whole = ChunkLines.lines(segments: [segment], words: other, trimMap: shape.map, frames: shape.frames)
        #expect(whole.map(\.text) == ["Let's print three hundred flyers, then. Good idea."])

        let positions = WordAligner.align([WhisperWord(text: " Good,", start: 0, end: 1),
                                           WhisperWord(text: "IDEA", start: 1, end: 2)], to: [Array("Good idea.")])
        #expect(positions == [WordAligner.Position(segment: 0, offset: 0), WordAligner.Position(segment: 0, offset: 5)])
    }

    /// Several segments: each is split on its own, and the words find their segment by the text.
    @Test func eachSegmentIsSplitOnItsOwn() {
        let shape = Shape([(1.0, 3.42), (13.0, 3.6), (26.0, 2.03)])
        let segments = [
            WhisperSegment(start: 0, end: 3.72, text: " " + first),
            WhisperSegment(start: 3.72, end: 9.9, text: " " + second + " " + third),
        ]
        let words = words(first, 0, 3.5) + words(second, 3.74, 7.44) + words(third, 7.62, 9.9)
        let lines = ChunkLines.lines(segments: segments.reversed(), words: words, trimMap: shape.map, frames: shape.frames)
        #expect(lines.map(\.text) == [first, second, third])
        #expect(lines.map(\.startMs) == [1_000, 13_020, 26_000])
    }

    // MARK: - Without word times

    /// Segments only: a start in the padding, a removed gap or the tail of the speech before moves to the next
    /// island's voice; a segment whose own speech starts in its island keeps its start.
    @Test func withoutWordsStartsNeverLandInTheIslandBefore() {
        let shape = Shape([(10.0, 4.0), (20.0, 3.0)], pad: 0.3)
        func start(_ from: Double, _ to: Double) -> Int? {
            ChunkLines.lines(segments: [WhisperSegment(start: from, end: to, text: " Ten to two sounds good.")], words: nil,
                             trimMap: shape.map, frames: shape.frames).first?.startMs
        }
        // The old mapping put these at the end of the first island: 13.9 s, 14 s and 13.5 s.
        #expect(shape.map.meetingMs(uploadSeconds: 3.9) == 13_900 && shape.map.meetingMs(uploadSeconds: 4.1) == 14_000)
        #expect(start(3.9, 7.1) == 20_300)      // in the padding after the first island's voice
        #expect(start(4.1, 7.1) == 20_300)      // in the removed gap
        #expect(start(3.5, 7.1) == 20_300)      // in the last 0.2 s of the speech before
        #expect(start(4.4, 7.1) == 20_300)      // in the second island's padding: its first voiced frame
        #expect(start(0.5, 3.6) == 10_500)      // its own speech
        #expect(start(0.5, 7.0) == 10_500)      // a segment over both turns starts at the first
        #expect(start(5.0, 7.0) == 20_700)
    }

    // MARK: - Guards on short lines

    /// Short replies get lines of their own and are kept: they have voice under them. A thank-you Whisper wrote over
    /// the padding after the last word has none and is hidden.
    @Test func shortRepliesKeepTheirLinesAndSilentThanksAreHidden() {
        // Ana's "Yes.", "Sure." and "Okay." with Ben's turns cut out between them, then her plan.
        let shape = Shape([(5.0, 1.0), (9.0, 1.0), (13.0, 1.0), (17.0, 3.0)], pad: 0.3)
        let segments = [
            WhisperSegment(start: 0, end: 6.6, text: " Yes. Sure. Okay. Let's book the hall for Saturday."),
            WhisperSegment(start: 6.6, end: 6.9, text: " Thank you."),
        ]
        let words = [
            WhisperWord(text: "Yes", start: 0.3, end: 0.7), WhisperWord(text: "Sure", start: 1.6, end: 2.0),
            WhisperWord(text: "Okay", start: 2.9, end: 3.3), WhisperWord(text: "Let's", start: 4.2, end: 4.6),
            WhisperWord(text: "book", start: 4.6, end: 5.0), WhisperWord(text: "the", start: 5.0, end: 5.2),
            WhisperWord(text: "hall", start: 5.2, end: 5.6), WhisperWord(text: "for", start: 5.6, end: 5.9),
            WhisperWord(text: "Saturday", start: 5.9, end: 6.6),
            WhisperWord(text: "Thank", start: 6.62, end: 6.75), WhisperWord(text: "you", start: 6.75, end: 6.9),
        ]
        let chunk = ChunkJob(meetingID: meetingID, track: .me, startSample: 4 * 16_000, endSample: 21 * 16_000,
                             trimMap: shape.map, voicedMs: 3_600)
        let lines = MeetingTranscriber.lines(segments, words: words, chunk: chunk, frames: shape.frames,
                                             guardGlossary: "Riverside.", context: nil, tail: nil, speaker: nil)
        #expect(lines.map(\.text) == ["Yes.", "Sure.", "Okay.", "Let's book the hall for Saturday.", "Thank you."])
        #expect(lines.map(\.startMs) == [5_300, 9_300, 13_300, 17_300, 19_720])
        #expect(lines.map(\.hidden) == [nil, nil, nil, nil, .hallucination])

        // "Okay." is a phrase Whisper invents over silence: with too little voice under its own line it is hidden.
        let faint = Shape([(5.0, 1.0), (9.0, 1.0), (13.0, 1.0), (17.0, 3.0)], pad: 0.3, voiced: [true, true, false, true])
        let without = MeetingTranscriber.lines(segments, words: words, chunk: chunk, frames: faint.frames,
                                               guardGlossary: nil, context: nil, tail: nil, speaker: nil)
        #expect(without.map(\.hidden) == [nil, nil, .hallucination, nil, .hallucination])
    }

    /// Whisper reads its prompt back at the start of its answer, so only a chunk's first line is dropped for being
    /// mostly glossary words. Later lines with the same words were said in the call; a later line that is the whole
    /// prompt is still an echo.
    @Test func onlyTheFirstLineIsDroppedForAShareOfGlossaryWords() {
        // Islands at 5, 9, 13 and 17 s; "Ben?" has 0.8 s of voice. Upload: 0 to 2, 2.3 to 4.3, 4.6 to 5.4, 5.7 to 7.7 s.
        let shape = Shape([(5.0, 2.0), (9.0, 2.0), (13.0, 0.8), (17.0, 2.0)])
        let segment = WhisperSegment(start: 0, end: 7.7, text: " Ana and Ben. Ana and Ben. Ben? Ana, Ben, Cleo.")
        let words = words("Ana and Ben.", 0.1, 1.9) + words("Ana and Ben.", 2.4, 4.2) + words("Ben?", 4.7, 5.3)
            + words("Ana, Ben, Cleo.", 5.8, 7.6)
        let chunk = ChunkJob(meetingID: meetingID, track: .them, startSample: 5 * 16_000, endSample: 20 * 16_000,
                             trimMap: shape.map, voicedMs: 6_800)
        let lines = MeetingTranscriber.lines([segment], words: words, chunk: chunk, frames: shape.frames,
                                             guardGlossary: "Ana, Ben, Cleo.", context: nil, tail: nil, speaker: nil)
        #expect(lines.map(\.text) == ["Ana and Ben.", "Ana and Ben.", "Ben?", "Ana, Ben, Cleo."])
        #expect(lines.map(\.hidden) == [.hallucination, nil, nil, .hallucination])
    }

    // MARK: - Store

    /// Split lines go through the store like any other: same chunk and track, in time order, hidden flags kept.
    @Test func splitLinesRoundTripThroughTheStore() async throws {
        let files = MeetingSamples.temporaryFiles()
        defer { try? FileManager.default.removeItem(at: files.base) }
        let store = try MeetingStore(files: files, clock: ManualMeetingClock(start: MeetingSamples.start))
        try await store.insertMeeting(MeetingSamples.meeting("Book swap", id: meetingID))
        let shape = Shape([(1.0, 3.42), (13.0, 3.6), (26.0, 2.03)])
        var chunk = ChunkJob(meetingID: meetingID, track: .me, startSample: 0, endSample: 30 * 16_000,
                             trimMap: shape.map, voicedMs: 9_050)
        try await store.insertChunk(chunk)
        chunk.status = .done
        let segments = [
            WhisperSegment(start: 0, end: 9.65, text: " " + [first, second, third].joined(separator: " ")),
            WhisperSegment(start: 9.65, end: 9.9, text: " Thanks for watching."),
        ]
        let words = words(first, 0, 3.5) + words(second, 3.74, 7.44) + words(third, 7.62, 9.6)
            + words("Thanks for watching.", 9.62, 9.9)
        let lines = MeetingTranscriber.lines(segments, words: words, chunk: chunk, frames: shape.frames,
                                             guardGlossary: nil, context: nil, tail: nil, speaker: nil)
        #expect(lines.count == 4 && lines.last?.hidden == .hallucination)
        let stored = try await store.completeChunk(chunk, segments: lines)
        let read = try await store.segments(meetingID: meetingID, includeHidden: true)
        #expect(read == stored)
        #expect(read.map(\.text) == [first, second, third, "Thanks for watching."])
        #expect(read.map(\.startMs) == [1_000, 13_020, 26_000, 28_000])
        #expect(read.allSatisfy { $0.chunkID == chunk.id && $0.track == .me && $0.id != nil })
        let visible = try await store.segments(meetingID: meetingID, includeHidden: false)
        #expect(visible.map(\.text) == [first, second, third])
        #expect(try await store.chunks(meetingID: meetingID).first?.status == .done)
    }

    // MARK: - Helpers

    /// Lines as the store would save them, with row IDs from `from`.
    private func saved(_ lines: [TranscriptSegment], from: Int64) -> [TranscriptSegment] {
        lines.enumerated().map { index, line in
            var line = line
            line.id = from + Int64(index)
            return line
        }
    }

    private func line(_ id: Int64, _ track: Track, _ startMs: Int, _ endMs: Int, _ text: String) -> TranscriptSegment {
        TranscriptSegment(id: id, meetingID: meetingID, chunkID: ChunkID(), track: track, startMs: startMs, endMs: endMs,
                          text: text)
    }

    private func turns(_ items: [TranscriptItem]) -> [String] {
        items.compactMap { item in
            guard case .turn(let turn) = item else { return nil }
            return turn.speaker
        }
    }

    /// Whisper's words for `text`, spread evenly from `start` to `end` upload seconds: bare as Groq writes them, or
    /// with each word's leading space and punctuation.
    private func words(_ text: String, _ start: Double, _ end: Double, punctuated: Bool = false) -> [WhisperWord] {
        let tokens = text.split(separator: " ").map(String.init)
        let step = (end - start) / Double(tokens.count)
        return tokens.enumerated().map { index, token in
            WhisperWord(text: punctuated ? " " + token : token.filter { $0.isLetter || $0.isNumber || $0 == "'" },
                        start: start + Double(index) * step, end: start + Double(index + 1) * step)
        }
    }
}

/// A chunk's islands: each at `meeting` seconds for `seconds`, with `pad` seconds of padding at both ends and voice
/// in between (`voiced` false leaves an island with too little voice: 0.2 s), and `gapSeconds` of silence between
/// islands in the upload. The VAD frames cover the upload.
private struct Shape {
    let map: TrimMap
    let frames: [VADFrame]

    init(_ islands: [(meeting: Double, seconds: Double)], pad: Double = 0, gapSeconds: Double = 0.3,
         voiced: [Bool]? = nil) {
        func samples(_ seconds: Double) -> Int { Int((seconds * 16_000).rounded()) }
        func frame(_ seconds: Double) -> Int { Int((seconds / VoiceActivityDetector.frameDuration).rounded()) }
        map = TrimMap(pieces: islands.map { TrimMap.Piece(start: samples($0.meeting), count: samples($0.seconds)) },
                      gapSamples: samples(gapSeconds))
        var marks = [Bool](repeating: false, count: (map.trimmedCount + 319) / 320)
        var cursor = 0.0
        for (index, island) in islands.enumerated() {
            let from = frame(cursor + pad)
            let to = voiced?[index] == false ? from + 10 : frame(cursor + island.seconds - pad)
            for position in from..<min(to, marks.count) { marks[position] = true }
            cursor += island.seconds + gapSeconds
        }
        frames = marks.map { VADFrame(rmsDBFS: $0 ? -20 : -75, voiced: $0) }
    }
}
