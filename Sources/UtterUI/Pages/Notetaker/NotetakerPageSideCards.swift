import SwiftUI
import UtterCore

/// Each model has a separate budget. Show the retry time while any transcript is waiting.
struct NotetakerPageBudgetCard: View {
    @Environment(\.hubPalette) private var p
    let budget: MeetingBudgetState
    let now: Date
    let speechStatus: MeetingSpeechStatus?
    let openSettings: @MainActor () -> Void

    var body: some View {
        let waiting = NotetakerPageText.isWaiting(budget, now: now)
        VStack(alignment: .leading, spacing: 0) {
            CardHeader(waiting ? "Groq budget" : "Groq budget for meetings",
                       symbol: "gauge.with.dots.needle.33percent", tile: .mint) {
                if waiting { HubChip("Waiting", symbol: "hourglass", tone: .warn) }
            }
            if budget.lines.isEmpty {
                Text("Nothing used yet. Meetings share your Groq free plan with dictation.")
                    .font(HubFont.callout)
                    .foregroundStyle(p.text2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 12)
            } else {
                VStack(spacing: 11) {
                    ForEach(budget.lines) { line in
                        ModelBudgetRow(line: line)
                    }
                }
                .padding(.top, 14)
            }
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Image(systemName: waiting ? "hourglass" : "arrow.clockwise").font(.system(size: 9.5, weight: .bold))
                    .accessibilityHidden(true)
                Text(NotetakerPageText.budgetFooter(budget, now: now)).font(HubFont.subheadlineMedium)
                    .lineSpacing(1)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(waiting ? p.warnText : p.text3)
            .padding(.top, 14)
            CardLink(NotetakerPageText.speechLink(speechStatus)) { openSettings() }
                .help("Open Notetaker settings")
                .padding(.top, 10)
        }
        .padding(HubSpace.card)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            let shape = RoundedRectangle(cornerRadius: HubRadius.card, style: .continuous)
            CardBackground()
            if waiting {
                shape.fill(p.warnWash).overlay(shape.strokeBorder(p.warn.opacity(0.35), lineWidth: 1))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Groq budget for meetings")
    }
}

/// Up next, from the calendar (SPEC 14.17): Connect calendar until it is connected, then the next events with
/// Start notes on the one under way. Not shown while the calendar is unavailable.
struct NotetakerPageCalendarCard: View {
    @Environment(\.hubPalette) private var p
    let calendar: NotetakerCalendarState
    let now: Date
    /// Start notes is offered on the current event (setup complete, nothing being recorded).
    let canStart: Bool
    let actions: NotetakerActions

    var body: some View {
        switch calendar {
        case .unavailable:
            EmptyView()
        case .notConnected:
            card {
                Text("See what's next, and name notes after the event with the people invited.")
                    .font(HubFont.callout)
                    .foregroundStyle(p.text2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 10)
                Button(action: actions.connectCalendar) { HubButtonLabel("Connect calendar", symbol: "calendar.badge.plus") }
                    .buttonStyle(.hub(.bordered, compact: true))
                    .padding(.top, 12)
            }
        case .events(let events):
            let upcoming = NotetakerPageText.upcoming(events, now: now)
            card {
                if upcoming.isEmpty {
                    Text("Nothing else on your calendar today.")
                        .font(HubFont.callout)
                        .foregroundStyle(p.text2)
                        .padding(.top, 10)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(upcoming.enumerated()), id: \.element.id) { index, event in
                            eventRow(event)
                            if index < upcoming.count - 1 { RowSeparator(leadingInset: 64) }
                        }
                    }
                    .padding(.top, 6)
                }
            }
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            CardHeader("Up next", symbol: "calendar", tile: .coral)
            content()
        }
        .hubCard()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Up next")
    }

    private func eventRow(_ event: NotetakerCalendarEvent) -> some View {
        let live = event.start <= now
        return HStack(alignment: .center, spacing: 10) {
            Text(NotetakerPageText.eventTime(event, now: now))
                .font(HubFont.subheadlineSemibold)
                .monospacedDigit()
                .foregroundStyle(live ? p.accentStrong : p.text2)
                .frame(width: 54, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(event.title).font(HubFont.calloutSemibold).foregroundStyle(p.text).lineLimit(1)
                Text(NotetakerPageText.eventDetail(event)).font(HubFont.subheadline).foregroundStyle(p.text3).lineLimit(1)
            }
            Spacer(minLength: 6)
            if canStart, NotetakerPageText.isStartable(event, now: now) {
                Button("Start notes", action: actions.startNotes)
                    .buttonStyle(.hub(.bordered, compact: true))
                    .accessibilityLabel("Start notes for \(event.title)")
            }
        }
        .padding(.vertical, 9)
        .accessibilityElement(children: .contain)
    }
}

/// The deleted meeting with Undo (Command-Z), at the bottom of the page while the app keeps it restorable.
struct NotetakerPageUndoBar: View {
    let meeting: MeetingListRow
    let actions: NotetakerActions

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "trash").font(.system(size: 12, weight: .semibold)).foregroundStyle(HubPillInk.text2)
                .accessibilityHidden(true)
            Text("Deleted \u{201C}\(meeting.title)\u{201D}")
                .font(HubFont.calloutMedium)
                .foregroundStyle(HubPillInk.text)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 360, alignment: .leading)
                .fixedSize(horizontal: true, vertical: false)
            Button("Undo", action: actions.undoDelete)
                .buttonStyle(.plain)
                .font(HubFont.calloutSemibold)
                .foregroundStyle(HubPillInk.text)
                .padding(.horizontal, 10)
                .frame(height: 22)
                .background(Capsule().fill(Color.white.opacity(0.14)))
                .keyboardShortcut("z", modifiers: .command)
                .accessibilityLabel("Undo delete")
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .frame(height: 36)
        .hubPill()
        .accessibilityElement(children: .contain)
    }
}
