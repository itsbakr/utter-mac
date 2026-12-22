import SwiftUI
import UtterCore

/// My thoughts with Enhanced on (NOTETAKER.md 4.2, SPEC 14.11): the user's lines in ink, as typed, each followed
/// by Yapnip's addition in secondary ink with the times it cites; an addition whose line changed since is faded
/// with "Line changed". Topics the notes never mention follow under "Topics you didn't note". The user's text is
/// never rewritten: with Enhanced off the window shows the app's editor instead.
struct MeetingWindowThoughtsEnhanced: View {
    @Environment(\.hubPalette) private var p
    let thoughts: MeetingThoughtsState
    let audioKept: Bool
    let actions: MeetingWindowActions

    var body: some View {
        let topics = thoughts.lines.filter(MeetingWindowText.isUncoveredTopic)
        let lines = thoughts.lines.filter {
            !MeetingWindowText.isUncoveredTopic($0) && !$0.text.trimmingCharacters(in: .whitespaces).isEmpty
        }
        MeetingWindowScrollColumn(fade: p.card) {
            VStack(alignment: .leading, spacing: 14) {
                legend
                ForEach(lines) { line in lineView(line) }
                if !topics.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Eyebrow("Topics you didn't note", symbol: "sparkles", color: p.peachText)
                        ForEach(topics) { topic in
                            if let enhancement = topic.enhancement { addition(enhancement) }
                        }
                    }
                    .padding(.top, 8)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 16)
            .padding(.bottom, 24)
        }
    }

    private var legend: some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkles").font(.system(size: 10, weight: .bold)).foregroundStyle(p.peachMark)
                .accessibilityHidden(true)
            Text("Your notes stay as you wrote them. \(AppIdentity.name)'s additions are in grey, each with the time it comes from.")
                .font(HubFont.subheadline)
                .foregroundStyle(p.text3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 2)
    }

    private func lineView(_ line: MeetingThoughtLine) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            userText(line.text)
            if let enhancement = line.enhancement, !enhancement.addition.isEmpty {
                addition(enhancement)
                    .padding(.leading, 18)
            }
        }
        .accessibilityElement(children: .contain)
    }

    /// The line as typed, a list marker drawn as a bullet and a heading in semibold.
    @ViewBuilder
    private func userText(_ text: String) -> some View {
        switch MeetingWindowText.markdownBlocks(text).first {
        case let .heading(_, title)?:
            Text(MeetingWindowText.inline(title)).font(.system(size: 14, weight: .semibold)).foregroundStyle(p.text)
                .fixedSize(horizontal: false, vertical: true)
        case let .bullet(item, checked)?:
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let checked {
                    Image(systemName: checked ? "checkmark.square.fill" : "square")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(checked ? p.accent : p.text3)
                        .frame(width: 10)
                } else {
                    Text("\u{2022}").font(.system(size: 14, weight: .semibold)).foregroundStyle(p.text2).frame(width: 10)
                }
                noteText(item)
            }
        case let .numbered(number, item)?:
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(number).font(.system(size: 14)).monospacedDigit().foregroundStyle(p.text2)
                noteText(item)
            }
        default:
            noteText(text)
        }
    }

    private func noteText(_ text: String) -> some View {
        Text(MeetingWindowText.inline(text))
            .font(.system(size: 14))
            .foregroundStyle(p.text)
            .lineSpacing(5)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func addition(_ enhancement: EnhancedNoteLine) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            MeetingWindowCitedLine(AttributedString(enhancement.addition), cites: enhancement.cites, font: HubFont.body,
                                   color: p.text2, audioKept: audioKept, actions: actions) {
                Image(systemName: "sparkle")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(p.peachMark)
                    .accessibilityHidden(true)
            }
            if enhancement.stale {
                HubTag("Line changed", symbol: "pencil", tone: .neutral)
                    .padding(.leading, 17)
                    .help("You edited this line after \(AppIdentity.name) filled it in; the next update writes the addition again")
            }
        }
        .opacity(enhancement.stale ? 0.6 : 1)
    }
}
