import CoreGraphics
import Foundation
import UtterCore

/// The meeting window's words and the decisions behind them, as pure functions (NOTETAKER.md 7.2, SPEC 14.16):
/// which banner shows and in what order, the tab a window opens on, the timer and status chips, the footer, the
/// transcript rows and where a citation jumps, the answer card states and the Ask line. The views draw what these
/// return; MeetingWindowTests checks them.
public enum MeetingWindowText {

    // MARK: - Tabs

    /// The tab a meeting window opens on, and the one Stop switches to: My thoughts while recording, then the
    /// Summary, which shows its progress until it is ready (NOTETAKER.md 7.2). The app sets
    /// `MeetingWindowState.tab` from it when the window opens and when the meeting stops, and follows `selectTab`
    /// otherwise, so a summary that becomes ready never pulls the user off another tab.
    public static func defaultTab(_ phase: MeetingPhase) -> MeetingTab {
        phase.isLive ? .thoughts : .summary
    }

    static func tabSymbol(_ tab: MeetingTab) -> String {
        switch tab {
        case .thoughts: "pencil.line"
        case .transcript: "text.bubble"
        case .summary: "sparkles"
        }
    }

    public static func summaryUpdateMessage(_ summary: MeetingSummaryState) -> String? {
        if let failure = summary.updateFailure {
            let coverage = summary.partial ? "This summary covers only part of the call. " : ""
            return "\(coverage)Couldn’t update the summary. \(failure)"
        }
        if summary.partial { return "This summary covers only part of the call." }
        if summary.outdated { return "Your notes or the transcript changed after this summary was written." }
        return nil
    }

    // MARK: - Banners

    /// Most urgent first (SPEC 14.16): the call's audio arriving silent, the consent reminder, a Groq key problem,
    /// Groq's limits, no network, the length cap, mic only, a recovery, on-device parts, then the speakers hint.
    public static func rank(_ banner: MeetingBanner) -> Int {
        switch banner {
        case .captureStorage(.filesRemoved): -4
        case .captureStorage(.writeFailing), .captureStorage(.finalSizeFailed), .captureStorage(.syncFailed): -3
        case .captureMicrophone: -2
        case .captureStorage(.low): -1
        case .systemAudioSilent: 0
        case .captureFilesRestored: 0
        case .consent: 1
        case .groqKeyProblem: 2
        case .quotaPaused: 3
        case .offline: 4
        case .capWarning: 5
        case .micOnly: 6
        case .recovered: 7
        case .onDeviceQuality: 8
        case .captureDropouts: 8
        case .speakers: 9
        }
    }

    /// The banners in the order the window wants them, one of each kind (the first given wins). The app builds
    /// `MeetingWindowState.banners` with it; the window shows the first.
    public static func ordered(_ banners: [MeetingBanner]) -> [MeetingBanner] {
        var seen: Set<String> = []
        return banners.filter { seen.insert($0.id).inserted }
            .enumerated()
            .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
            .map(\.element)
    }

    /// The one banner the window shows: the first of the list, so the app's order decides.
    static func shownBanner(_ banners: [MeetingBanner]) -> MeetingBanner? { banners.first }

    /// A banner's symbol, colour, words and buttons.
    static func bannerCopy(_ banner: MeetingBanner) -> MeetingWindowBannerCopy {
        switch banner {
        case .captureStorage(.filesRemoved):
            return MeetingWindowBannerCopy(symbol: "externaldrive.badge.exclamationmark", tone: .danger,
                title: "Meeting files are missing", detail: "\(AppIdentity.name) can’t save new audio to this meeting.")
        case .captureStorage(.writeFailing(let lostMs)):
            let detail = lostMs > 0 ? "About \(lostMs / 1_000) seconds of audio couldn’t be saved. Check free disk space."
                : "Check free disk space to keep the recording going."
            return MeetingWindowBannerCopy(symbol: "externaldrive.badge.exclamationmark", tone: .danger,
                title: "\(AppIdentity.name) can’t save meeting audio", detail: detail)
        case .captureStorage(.syncFailed):
            return MeetingWindowBannerCopy(symbol: "externaldrive.badge.exclamationmark", tone: .danger,
                title: "Audio may not be safely saved", detail: "\(AppIdentity.name) couldn’t confirm that the audio reached your disk.")
        case .captureStorage(.finalSizeFailed):
            return MeetingWindowBannerCopy(symbol: "externaldrive.badge.exclamationmark", tone: .danger,
                title: "The audio files couldn’t be finished", detail: "The end of this recording may be incomplete.")
        case .captureStorage(.low(let minutes)):
            let detail = minutes > 0 ? "About \(HubFormat.count(minutes, "minute", "minutes")) of recording can still fit."
                : "Less than a minute of recording can still fit."
            return MeetingWindowBannerCopy(symbol: "externaldrive.badge.exclamationmark", tone: .warn,
                title: "Disk space is low", detail: detail)
        case .captureMicrophone(let problem):
            let detail: String
            let choice: MeetingWindowBannerCopy.Choice
            switch problem {
            case .notAllowed:
                detail = "Allow microphone access to include your side of the call."
                choice = .init(.fixMicrophone, "Turn on")
            case .notRunning:
                detail = "Check the connection or choose a different microphone."
                choice = .init(.openRecordingSettings, "Recording settings")
            case .silent:
                detail = "Check your microphone’s mute switch and input level."
                choice = .init(.openRecordingSettings, "Recording settings")
            }
            return MeetingWindowBannerCopy(symbol: "mic.slash.fill", tone: .warn,
                title: "\(AppIdentity.name) can’t hear your microphone", detail: detail, choices: [choice])
        case .captureDropouts:
            return MeetingWindowBannerCopy(symbol: "waveform.slash", tone: .warn,
                title: "Some meeting audio was missed", detail: "Gaps are marked in the transcript.", dismissable: true)
        case .captureFilesRestored:
            return MeetingWindowBannerCopy(symbol: "externaldrive.badge.exclamationmark", tone: .warn,
                title: "Meeting files were restored", detail: "New audio is being saved. Earlier audio may be missing.",
                dismissable: true)
        case .consent(let message):
            let quoted = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return MeetingWindowBannerCopy(
                symbol: "megaphone.fill", tone: .peach, title: "Let everyone know you're taking notes.",
                detail: quoted.isEmpty ? nil : "\u{201C}\(quoted)\u{201D}",
                choices: [.init(.copyMessage, "Copy message"), .init(.gotIt, "Got it")])
        case .systemAudioSilent:
            return MeetingWindowBannerCopy(
                symbol: "speaker.slash.fill", tone: .warn, title: "\(AppIdentity.name) can't hear the call",
                detail: "Other apps are playing sound, but the call's audio arrives silent. Your mic is still recorded.",
                choices: [.init(.fix, "Fix")], dismissable: true)
        case .micOnly:
            return MeetingWindowBannerCopy(
                symbol: "mic.fill", tone: .warn, title: "You're recording your mic only",
                detail: "Turn on System Audio Recording so the notes include the other side.",
                choices: [.init(.fix, "Turn on")], dismissable: true)
        case .quotaPaused(let daily, let resumesAt):
            let detail: String = switch (daily, resumesAt) {
            case (false, let at?): "Recording continues, and the rest will be transcribed by about \(HubFormat.time(at))."
            case (true, let at?): "Recording continues, and the transcript resumes when the limit resets at \(HubFormat.time(at))."
            case (_, nil): "Recording continues, and the transcript catches up once the limit allows."
            }
            return MeetingWindowBannerCopy(
                symbol: "gauge.with.dots.needle.67percent", tone: .warn,
                title: daily ? "Transcript paused: Groq's daily speech limit" : "Transcript paused: Groq's hourly speech limit",
                detail: detail)
        case .offline:
            return MeetingWindowBannerCopy(
                symbol: "wifi.slash", tone: .neutral, title: "Offline",
                detail: "Recording continues, and the transcript catches up when you're back online.",
                choices: [.init(.retryNow, "Retry now")])
        case .groqKeyProblem:
            return MeetingWindowBannerCopy(
                symbol: "key.fill", tone: .warn, title: "The transcript needs a working Groq key",
                detail: "Recording continues. Add or check the key in Settings, and the transcript catches up.",
                choices: [.init(.openSettings, "Open Settings")])
        case .speakers:
            return MeetingWindowBannerCopy(
                symbol: "headphones", tone: .neutral, title: "Using speakers? Headphones give a cleaner transcript.",
                detail: nil, dismissable: true)
        case .capWarning(let minutes):
            let title = minutes < 1 ? "Notes stop in less than a minute." : "Notes stop in \(minutes) min."
            return MeetingWindowBannerCopy(
                symbol: "timer", tone: .warn, title: title,
                detail: "The meeting reached the length limit set in Settings. Keep going adds an hour.",
                choices: [.init(.keepGoing, "Keep going")], dismissable: true)
        case .recovered:
            return MeetingWindowBannerCopy(
                symbol: "checkmark.circle.fill", tone: .good, title: "Recovered after \(AppIdentity.name) quit or the Mac slept",
                detail: "Everything recorded before then is kept.", dismissable: true)
        case .onDeviceQuality:
            return MeetingWindowBannerCopy(
                symbol: "laptopcomputer", tone: .neutral, title: "Part of the transcript is on-device quality",
                detail: "Groq can transcribe those parts again for a cleaner transcript.",
                choices: [.init(.improveTranscript, "Improve transcript")], dismissable: true)
        }
    }

    // MARK: - Header and pill

    /// The recorded time as the header and the pill show it: "0:48", "12:31", "1:02:05".
    static func timer(seconds: Double) -> String {
        MeetingTimeline.stamp(ms: Int((seconds.isFinite ? max(0, seconds) : 0) * 1_000))
    }

    /// The recorded time for VoiceOver: "12 minutes, 31 seconds".
    static func spoken(seconds: Double) -> String {
        let whole = seconds.isFinite ? max(0, Int(seconds)) : 0
        return Duration.seconds(whole).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))
    }

    /// "Transcript 30 s behind", "Transcript 4 min behind" (`short` drops "Transcript"); nil when caught up.
    static func behind(seconds: Int?, short: Bool = false) -> String? {
        guard let seconds, seconds > 0 else { return nil }
        let amount = seconds < 90 ? "\(seconds) s" : "\(Int((Double(seconds) / 60).rounded())) min"
        return short ? "\(amount) behind" : "Transcript \(amount) behind"
    }

    /// The symbol and colour of a meeting's status chip; every status carries a symbol and a word (DESIGN 12).
    static func statusStyle(_ status: MeetingStatusChip) -> (symbol: String, tone: ChipTone) {
        switch status {
        case .recording: ("record.circle", .danger)
        case .paused: ("pause.fill", .warn)
        case .transcribing: ("waveform", .accent)
        case .summarizing: ("sparkles", .accent)
        case .summaryReady: ("checkmark.circle.fill", .good)
        case .transcriptPaused: ("gauge.with.dots.needle.67percent", .warn)
        case .micOnly: ("mic.fill", .warn)
        case .interrupted: ("exclamationmark.triangle.fill", .warn)
        case .failed: ("xmark.octagon.fill", .danger)
        }
    }

    /// The live status in the toolbar for VoiceOver: "Recording, 12 minutes, 31 seconds, your mic is muted".
    static func liveStatusLabel(paused: Bool, micMuted: Bool, elapsed: Double) -> String {
        var parts = [paused ? "Paused" : "Recording", spoken(seconds: elapsed)]
        if micMuted { parts.append("your mic is muted") }
        return parts.joined(separator: ", ")
    }

    /// How many of a meter's `count` bars light for a level (0 to 1, `MeetingLevelScale`): none at the noise floor,
    /// at least one for any sound, all at full level.
    static func litBars(level: Float, count: Int) -> Int {
        guard count > 0, level.isFinite, level > 0.03 else { return 0 }
        return min(count, max(1, Int((min(level, 1) * Float(count)).rounded(.up))))
    }

    // MARK: - Footer

    /// "Saved on this Mac · Audio kept 7 days · Yapnip can make mistakes." (NOTETAKER.md 7.2), the audio part
    /// following Settings > Notetaker, and saying so once the audio is gone.
    public static func footer(_ footer: MeetingFooterState) -> String {
        let audio: String = if footer.audioDeleted {
            "Audio deleted"
        } else if let deadline = footer.gapAudioDeadline {
            "Audio for transcript retries kept through \(HubFormat.shortDay(deadline))"
        } else {
            switch footer.audioRetention.days {
            case 0?: "Audio deleted once transcribed"
            case let days?: "Audio kept \(HubFormat.days(days))"
            case nil: "Audio kept until you delete it"
            }
        }
        return "Saved on this Mac · \(audio) · \(AppIdentity.name) can make mistakes."
    }

    // MARK: - My thoughts

    /// The empty editor's placeholder (SPEC 14.11). The app's editor draws it; renders draw it in the stand-in.
    public static let thoughtsPlaceholder = "Jot rough notes. \(AppIdentity.name) fills them in from the transcript after the call."

    /// Topics the notes never mention ("Topics you didn't note", SPEC 14.11): lines marked `uncovered`, which the app
    /// passes after the user's lines. A line with blank text and an addition is one too, since no typed line is
    /// blank.
    static func isUncoveredTopic(_ line: MeetingThoughtLine) -> Bool {
        guard line.enhancement != nil else { return false }
        return line.uncovered || line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - Citations

    /// A citation chip's text: the cited time, "12:31" or "1:02:05" (SPEC 14.12).
    static func citationText(_ citation: Citation) -> String { citation.stamp }

    static func citationLabel(_ citation: Citation) -> String { "Transcript at \(citation.stamp)" }

    // MARK: - Transcript

    /// The transcript as list rows: each turn's lines, the first opening the turn with the speaker and time, then
    /// marks and gap lines where they fall. Deleted lines never show, echo and hallucination lines only with Show
    /// (SPEC 14.8). A search keeps the lines that contain it (case and accents ignored), each still under its
    /// speaker, and leaves out marks and gaps.
    static func transcriptRows(_ items: [TranscriptItem], showHidden: Bool,
                               query: String = "") -> [MeetingWindowTranscriptRow] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var rows: [MeetingWindowTranscriptRow] = []
        var used: Set<String> = []
        func add(_ id: String, _ kind: MeetingWindowTranscriptRow.Kind, _ startMs: Int) {
            var unique = id
            var suffix = 2
            while !used.insert(unique).inserted {
                unique = "\(id)-\(suffix)"
                suffix += 1
            }
            rows.append(MeetingWindowTranscriptRow(id: unique, kind: kind, startMs: startMs))
        }
        for item in items {
            switch item {
            case .turn(let turn):
                var opens = true
                for line in turn.lines where line.hidden == nil || (showHidden && line.hidden != .deleted) {
                    guard needle.isEmpty || line.text.localizedStandardContains(needle) else { continue }
                    add("line-\(line.segmentID)", .line(line, track: turn.track, speaker: turn.speaker, opensTurn: opens),
                        line.startMs)
                    opens = false
                }
            case .mark(let mark):
                if needle.isEmpty { add(item.id, .mark(mark), mark.startMs) }
            case .gap(let chunkID, let track, let start, let end):
                if needle.isEmpty { add(item.id, .gap(chunkID: chunkID, track: track, startMs: start, endMs: end), start) }
            }
        }
        return rows
    }

    /// The row a jump to `ms` scrolls to and flashes: the first line spoken in that second (citations name whole
    /// seconds), else the last line that started before it, else the first row.
    static func jumpRowID(_ ms: Int, in rows: [MeetingWindowTranscriptRow]) -> String? {
        let lines = rows.filter(\.isLine)
        if let same = lines.first(where: { $0.startMs >= ms && $0.startMs < ms + 1_000 }) { return same.id }
        if let before = lines.last(where: { $0.startMs <= ms }) { return before.id }
        return lines.first?.id ?? rows.first?.id
    }

    /// You in the violet hue, Them (or the name they were given) in the peach hue (NOTETAKER.md 7).
    static func speakerTone(_ track: Track) -> ChipTone { track == .me ? .accent : .peach }

    /// A mark's symbol, word and colour.
    static func markStyle(_ kind: MeetingMarkKind) -> (symbol: String, title: String, tone: ChipTone) {
        switch kind {
        case .dictated: ("mic.fill", "Dictated", .accent)
        case .paused: ("pause.fill", "Paused", .neutral)
        case .resumed: ("play.fill", "Resumed", .neutral)
        case .gap: ("waveform.slash", "Not recorded", .warn)
        case .systemSilent: ("speaker.slash.fill", "Call audio silent", .warn)
        case .micMuted: ("mic.slash.fill", "Mic muted", .neutral)
        case .notSaved: ("externaldrive.badge.exclamationmark", "Audio not saved", .warn)
        case .micSilent: ("mic.badge.xmark", "Mic silent", .warn)
        }
    }

    /// "Dictated · 1:35 to 1:44", "Paused · 12:31", with the mark's label when it has one.
    static func markText(_ mark: MeetingMark) -> String {
        var parts = [markStyle(mark.kind).title]
        if let label = mark.label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty { parts.append(label) }
        parts.append(span(startMs: mark.startMs, endMs: mark.endMs))
        return parts.joined(separator: " · ")
    }

    /// "1:02 to 1:31", or one time for a point or a span under a second.
    static func span(startMs: Int, endMs: Int?) -> String {
        guard let endMs, endMs >= startMs + 1_000 else { return MeetingTimeline.stamp(ms: startMs) }
        return "\(MeetingTimeline.stamp(ms: startMs)) to \(MeetingTimeline.stamp(ms: endMs))"
    }

    /// A chunk that failed five times (SPEC 14.9): "Couldn't transcribe 1:02 to 1:31."
    static func gapText(startMs: Int, endMs: Int) -> String {
        "Couldn't transcribe \(span(startMs: startMs, endMs: endMs))."
    }

    /// "2 echo lines hidden"; with Show on, "Showing 2 hidden lines" (SPEC 14.8).
    static func hiddenText(count: Int, showing: Bool) -> String {
        showing ? "Showing \(HubFormat.count(count, "hidden line", "hidden lines"))"
            : "\(HubFormat.count(count, "echo line", "echo lines")) hidden"
    }

    /// The tag on a hidden line shown with Show: echo of the other track, or words Whisper heard in silence.
    static func hiddenTag(_ hidden: SegmentHidden?) -> String? {
        switch hidden {
        case .echo?: "Echo"
        case .hallucination?: "Not speech"
        case .deleted?, nil: nil
        }
    }

    // MARK: - Summary

    /// "2 of 4 done", counting the items of the current summary (stale ones left out).
    static func actionProgress(_ items: [ActionItem]) -> String {
        let current = items.filter { !$0.stale }
        return "\(current.filter(\.done).count) of \(current.count) done"
    }

    /// An owner chip: You in the violet hue, anyone else in the peach hue.
    static func ownerTone(_ owner: String) -> ChipTone {
        owner.caseInsensitiveCompare(Track.me.label) == .orderedSame ? .accent : .peach
    }

    /// The summary as Markdown, to edit in place when it was never edited: TL;DR, Topics, Decisions and Open
    /// questions, each bullet ending in its cited times. Action items stay a checklist under the summary (their
    /// checkmarks are stored apart), so they are not part of the text.
    static func summaryMarkdown(_ doc: MeetingSummaryDoc) -> String {
        func bullet(_ text: CitedText) -> String {
            let stamps = text.cites.map(\.stamp)
            return "- \(text.text)" + (stamps.isEmpty ? "" : " (\(stamps.joined(separator: ", ")))")
        }
        var blocks: [String] = []
        let tldr = doc.tldr.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tldr.isEmpty { blocks.append("## TL;DR\n\(tldr)") }
        if !doc.topics.isEmpty {
            blocks.append("## Topics\n" + doc.topics.map { topic in
                (["### \(topic.title)"] + topic.bullets.map(bullet)).joined(separator: "\n")
            }.joined(separator: "\n\n"))
        }
        if !doc.decisions.isEmpty { blocks.append((["## Decisions"] + doc.decisions.map(bullet)).joined(separator: "\n")) }
        if !doc.openQuestions.isEmpty {
            blocks.append((["## Open questions"] + doc.openQuestions.map(bullet)).joined(separator: "\n"))
        }
        return blocks.isEmpty ? "" : blocks.joined(separator: "\n\n") + "\n"
    }

    /// The text Edit starts from: the user's edit, else the summary as stored, else the summary rebuilt as Markdown.
    static func editableSummary(_ summary: MeetingSummaryState) -> String {
        summary.editedMarkdown ?? summary.markdown ?? summary.doc.map(summaryMarkdown) ?? ""
    }

    /// An edited summary around the live action items checklist (SPEC 14.12): the blocks before the place the
    /// checklist goes and the blocks after it. The place is the text's own Action items section, which the checklist
    /// replaces (up to the next heading of the same or a higher level), else the Open questions heading, else the end,
    /// so the sections keep the order TL;DR, Topics, Decisions, Action items, Open questions.
    static func editedSummaryParts(_ markdown: String) -> (before: [MeetingWindowMarkdownBlock],
                                                          after: [MeetingWindowMarkdownBlock]) {
        let blocks = markdownBlocks(markdown)
        func headingIndex(_ title: String) -> (index: Int, level: Int)? {
            for (index, block) in blocks.enumerated() {
                if case let .heading(level, text) = block, text.caseInsensitiveCompare(title) == .orderedSame {
                    return (index, level)
                }
            }
            return nil
        }
        if let section = headingIndex("Action items") {
            let end = blocks[(section.index + 1)...].firstIndex { block in
                if case let .heading(level, _) = block { return level <= section.level }
                return false
            } ?? blocks.endIndex
            return (Array(blocks[..<section.index]), Array(blocks[end...]))
        }
        if let questions = headingIndex("Open questions") {
            return (Array(blocks[..<questions.index]), Array(blocks[questions.index...]))
        }
        return (blocks, [])
    }

    /// Markdown as blocks for drawing: headings, checkbox and plain bullets, numbered items and paragraphs
    /// (consecutive lines join).
    static func markdownBlocks(_ markdown: String) -> [MeetingWindowMarkdownBlock] {
        var blocks: [MeetingWindowMarkdownBlock] = []
        var paragraph: [String] = []
        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: " "))) }
            paragraph = []
        }
        for raw in markdown.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let heading = heading(line) {
                flush()
                blocks.append(.heading(level: heading.level, text: heading.text))
                continue
            }
            if line.isEmpty {
                flush()
            } else if let item = listItem(line) {
                flush()
                blocks.append(item)
            } else {
                paragraph.append(line)
            }
        }
        flush()
        return blocks
    }

    private static func heading(_ line: String) -> (level: Int, text: String)? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes), line.dropFirst(hashes).first == " " else { return nil }
        let text = line.dropFirst(hashes).trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : (hashes, text)
    }

    private static func listItem(_ line: String) -> MeetingWindowMarkdownBlock? {
        for marker in ["- ", "* ", "+ "] where line.hasPrefix(marker) {
            let rest = String(line.dropFirst(2))
            for (box, checked) in [("[ ] ", false), ("[x] ", true), ("[X] ", true)] where rest.hasPrefix(box) {
                return .bullet(text: String(rest.dropFirst(4)), checked: checked)
            }
            return .bullet(text: rest, checked: nil)
        }
        let digits = line.prefix { $0.isASCII && $0.isNumber }
        let after = line.dropFirst(digits.count)
        if !digits.isEmpty, digits.count <= 3, let mark = after.first, mark == "." || mark == ")", after.dropFirst().first == " " {
            return .numbered(number: "\(digits).", text: String(after.dropFirst(2)))
        }
        return nil
    }

    /// Inline Markdown (bold, italics, code, links) for one block; plain text when it does not parse.
    static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }

    // MARK: - Ask

    /// What an answer card shows (SPEC 14.13): a failure wins, then a pending answer; an answer the meeting did
    /// not cover, then one whose citations could not be checked, keep their text with a chip saying so.
    static func answerState(_ card: MeetingAnswerCard) -> MeetingWindowAnswerState {
        if let failure = card.failure {
            let reason = failure.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failed(reason.isEmpty ? "Couldn't get an answer. Try again in a moment." : reason)
        }
        if card.markdown == nil { return .pending }
        if card.notEnough { return .notEnough }
        if card.sourcesUnchecked { return .sourcesUnchecked }
        return .answered
    }

    /// The Ask line as a request: a skill when the line starts with "/" and a known slash name, with the rest of
    /// the line; otherwise the question as typed. Nil for an empty line or a lone "/" (that opens the menu).
    static func askRequest(_ text: String, skills: [MeetingSkillItem]) -> MeetingWindowAskRequest? {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, line != "/" else { return nil }
        if line.hasPrefix("/") {
            let body = line.dropFirst()
            let word = String(body.prefix { !$0.isWhitespace })
            if let skill = skills.first(where: { $0.slash.caseInsensitiveCompare(word) == .orderedSame }) {
                let rest = body.dropFirst(word.count).trimmingCharacters(in: .whitespacesAndNewlines)
                return MeetingWindowAskRequest(question: rest, skill: skill.slash)
            }
        }
        return MeetingWindowAskRequest(question: line, skill: nil)
    }

    /// The skills the "/" menu lists for the Ask line: all after a lone "/", then those whose slash name or title
    /// starts with what follows it; none once a space follows the name, or when the line does not start with "/".
    static func skillMatches(_ text: String, skills: [MeetingSkillItem]) -> [MeetingSkillItem] {
        guard text.hasPrefix("/") else { return [] }
        let word = text.dropFirst()
        guard !word.contains(where: \.isWhitespace) else { return [] }
        guard !word.isEmpty else { return skills }
        return skills.filter {
            $0.slash.lowercased().hasPrefix(word.lowercased()) || $0.title.lowercased().hasPrefix(word.lowercased())
        }
    }

    /// The Ask line after picking a skill in the menu: "/email ", ready for the rest of the request.
    static func lineAfterPicking(_ skill: MeetingSkillItem) -> String { "/\(skill.slash) " }

    /// What the answers sheet holds: the newest answer and the suggested questions. Nil when there is neither.
    static func answersKey(newest: MeetingAnswerCard?, suggestions: [String]) -> String? {
        guard newest != nil || !suggestions.isEmpty else { return nil }
        return ([newest?.id.uuidString ?? ""] + suggestions).joined(separator: "\n")
    }

    /// The answers sheet shows over the bottom of the tab when there is something new in it (a pending answer, one
    /// from the last two minutes, or suggestions) or the user opened it, and stays closed once the user closed
    /// that content, until something new arrives.
    static func showsAnswers(newest: MeetingAnswerCard?, suggestions: [String], now: Date, opened: String?,
                             closed: String?) -> Bool {
        guard let key = answersKey(newest: newest, suggestions: suggestions), key != closed else { return false }
        if key == opened || !suggestions.isEmpty { return true }
        guard let newest else { return false }
        return newest.isPending || now.timeIntervalSince(newest.createdAt) < 120
    }

    /// "1 earlier question", "3 earlier questions".
    static func earlierQuestions(_ count: Int) -> String { HubFormat.count(count, "earlier question", "earlier questions") }
}

/// A banner's symbol, colour, words and buttons (SPEC 14.16).
struct MeetingWindowBannerCopy: Equatable {
    struct Choice: Equatable, Identifiable {
        var action: MeetingBannerAction
        var title: String

        init(_ action: MeetingBannerAction, _ title: String) {
            self.action = action
            self.title = title
        }

        var id: String { title }
    }

    var symbol: String
    var tone: ChipTone
    var title: String
    var detail: String?
    var choices: [Choice] = []
    /// An × that sends `.dismiss`; banners that describe a state the app clears (offline, Groq's limits) have none.
    var dismissable = false
}

/// What an answer card shows.
enum MeetingWindowAnswerState: Equatable {
    case pending
    /// One sentence; Try again asks the same question.
    case failed(String)
    /// The meeting did not cover the question: the answer says what it could, under a chip.
    case notEnough
    /// The answer stands, but none of its citations could be checked.
    case sourcesUnchecked
    case answered
}

/// A question, or a skill with the rest of the line, as `MeetingWindowActions.ask` takes it.
struct MeetingWindowAskRequest: Equatable {
    var question: String
    var skill: String?
}

/// One row of the Transcript tab.
struct MeetingWindowTranscriptRow: Identifiable, Equatable {
    enum Kind: Equatable {
        /// A line; `opensTurn` draws the speaker chip and the time above it.
        case line(TranscriptLine, track: Track, speaker: String, opensTurn: Bool)
        case mark(MeetingMark)
        case gap(chunkID: ChunkID, track: Track, startMs: Int, endMs: Int)
    }

    var id: String
    var kind: Kind
    var startMs: Int

    var isLine: Bool {
        if case .line = kind { return true }
        return false
    }
}

/// A block of Markdown as the window draws answers and an edited summary.
enum MeetingWindowMarkdownBlock: Equatable {
    case heading(level: Int, text: String)
    /// `checked` is nil for a plain bullet.
    case bullet(text: String, checked: Bool?)
    case numbered(number: String, text: String)
    case paragraph(String)
}

/// The transcript list's scroll position, as `onScrollGeometryChange` reports it.
struct MeetingWindowScrollFacts: Equatable {
    var offsetY: CGFloat
    var contentHeight: CGFloat
    var containerHeight: CGFloat

    /// Within `MeetingWindowFollowState.slack` of the end, or everything fits.
    var nearEnd: Bool { offsetY + containerHeight >= contentHeight - MeetingWindowFollowState.slack }
}

/// Follow mode of the live transcript (NOTETAKER.md 7.2): new lines keep the end in view until the user scrolls
/// up (or a citation jumps back), then "Jump to now" shows until the list is back at the end.
struct MeetingWindowFollowState: Equatable {
    static let slack: CGFloat = 40

    var following = true

    /// Moving up (the user scrolled back, or a citation jumped) keeps following only while still at the end; moving
    /// down follows again once the end is reached, so the list's own animated scroll to a new line never stops
    /// following halfway. Content that grew or shrank under a still offset (a new line, Show hidden lines) keeps
    /// the mode.
    mutating func scrolled(from old: MeetingWindowScrollFacts, to new: MeetingWindowScrollFacts) {
        let moved = new.offsetY - old.offsetY
        if moved < -0.5 {
            following = new.nearEnd
        } else if moved > 0.5, new.nearEnd {
            following = true
        }
    }

    /// Jump to now, or the user scrolled back to the end.
    mutating func jumpedToNow() { following = true }

    func followsNewLines(live: Bool) -> Bool { live && following }

    func showsJumpToNow(live: Bool) -> Bool { live && !following }
}
