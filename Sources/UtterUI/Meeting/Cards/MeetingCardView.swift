import SwiftUI
import UtterCore

/// A Notetaker card (SPEC 14.2 to 14.5): the call app's icon with the Notetaker mark, or a Notetaker tile; the
/// title and the message; the buttons, primary first; and the countdown bar, on a tactile card. It floats over other
/// apps at the top right of the screen, so the view includes transparent room for its shadow (`panelInsets`) and
/// the panel is exactly its fitting size. The consent card shows the message Copy message puts on the pasteboard and
/// draws no bar: its only countdown is the close after Copy.
public struct MeetingCardView: View {
    @Environment(\.hubPalette) private var p
    let state: MeetingCardState
    let actions: MeetingCardActions

    /// The card's width; its height follows the content.
    public static let width: CGFloat = 360
    /// Transparent room around the card for its shadow. The panel puts the card itself 12 pt from the screen edges.
    public static let panelInsets = EdgeInsets(top: 10, leading: 18, bottom: 26, trailing: 18)

    public init(state: MeetingCardState, actions: MeetingCardActions) {
        self.state = state
        self.actions = actions
    }

    public var body: some View {
        let copy = MeetingCardCopy.copy(for: state.kind, countdown: state.countdown)
        let shape = RoundedRectangle(cornerRadius: HubRadius.card, style: .continuous)
        HStack(alignment: .top, spacing: HubSpace.s) {
            mark
            VStack(alignment: .leading, spacing: 0) {
                Text(copy.title)
                    .font(HubFont.headline)
                    .foregroundStyle(p.text)
                    .fixedSize(horizontal: false, vertical: true)
                Text(copy.message)
                    .font(HubFont.callout)
                    .foregroundStyle(p.text2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
                if case let .consent(message, _, _) = state.kind, !message.isEmpty {
                    consentMessage(message).padding(.top, HubSpace.xs)
                }
                buttons(copy.buttons).padding(.top, HubSpace.s)
                if let countdown = state.countdown, drawsCountdown {
                    MeetingCardCountdownBar(countdown: countdown).padding(.top, HubSpace.s)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(HubSpace.cardDense)
        .frame(width: Self.width, alignment: .leading)
        .background(CardBackground(radius: HubRadius.card))
        .contentShape(shape)
        .onHover { actions.perform(state.id, .hovering($0)) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(copy.title)
        .padding(Self.panelInsets)
    }

    /// The consent card's countdown is the close after Copy message, which needs no bar.
    private var drawsCountdown: Bool {
        if case .consent = state.kind { false } else { true }
    }

    // MARK: Parts

    /// The call app's icon with the Notetaker mark, so the card never reads as the app's own; a Notetaker tile for
    /// the cards about the notes themselves.
    @ViewBuilder private var mark: some View {
        switch state.kind {
        case let .offer(app, _), let .callEnded(app, _), let .callReturned(app):
            appMark(app.bundleID)
        case let .setupNudge(app):
            if let app { appMark(app.bundleID) } else { IconTile("person.2.wave.2.fill", tile: .indigo, size: 32) }
        case .consent:
            IconTile("person.2.wave.2.fill", tile: .indigo, size: 32)
        case .stillTakingNotes:
            IconTile("waveform", tile: .amber, size: 32)
        case .mistakenStart:
            IconTile("questionmark", tile: .coral, size: 32)
        case .sleptStopped:
            IconTile("moon.zzz.fill", tile: .indigo, size: 32)
        }
    }

    private func appMark(_ bundleID: String) -> some View {
        AppIconView(bundleID: bundleID, size: 34)
            .frame(width: 32, height: 32)
            .overlay(alignment: .bottomTrailing) {
                IconTile("person.2.wave.2.fill", tile: .indigo, size: 16, glyph: 7.5)
                    .padding(1.5)
                    .background(RoundedRectangle(cornerRadius: HubRadius.tile(19), style: .continuous).fill(p.cardTop))
                    .offset(x: 5, y: 5)
            }
            .accessibilityHidden(true)
    }

    private func consentMessage(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "quote.opening")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(p.text3)
                .accessibilityHidden(true)
            Text(message)
                .font(HubFont.callout)
                .foregroundStyle(p.text)
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WellBackground(radius: HubRadius.row))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Message: \(message)")
    }

    /// The primary button prominent, the next bordered, and any further one (Never offer for {App}, Undo) as a
    /// link: after the buttons when it fits, else on its own line below them.
    private func buttons(_ buttons: [MeetingCardCopy.Button]) -> some View {
        let main = Array(buttons.prefix(2))
        let links = Array(buttons.dropFirst(2))
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: HubSpace.xs) {
                mainButtons(main)
                if !links.isEmpty {
                    Spacer(minLength: HubSpace.xs)
                    linkButtons(links)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: HubSpace.xs) { mainButtons(main) }
                if !links.isEmpty { HStack(spacing: HubSpace.s) { linkButtons(links) } }
            }
        }
    }

    @ViewBuilder private func mainButtons(_ buttons: [MeetingCardCopy.Button]) -> some View {
        ForEach(Array(buttons.enumerated()), id: \.offset) { _, button in
            Button { actions.perform(state.id, button.action) } label: {
                if button.action == .copyMessage, case .consent(_, _, true) = state.kind {
                    HubButtonLabel(button.title, symbol: "checkmark")
                } else {
                    HubButtonLabel(button.title)
                }
            }
            .buttonStyle(.hub(kind(of: button), compact: true))
        }
    }

    @ViewBuilder private func linkButtons(_ buttons: [MeetingCardCopy.Button]) -> some View {
        ForEach(Array(buttons.enumerated()), id: \.offset) { _, button in
            Button { actions.perform(state.id, button.action) } label: {
                Text(button.title)
                    .font(HubFont.subheadlineSemibold)
                    .foregroundStyle(p.accentStrong)
                    .lineLimit(1)
                    .frame(minHeight: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.hubPlain)
            .fixedSize()
        }
    }

    /// Discard deletes the notes, so it reads as a danger button.
    private func kind(of button: MeetingCardCopy.Button) -> HubButtonStyle.Kind {
        if button.primary { return .prominent }
        return button.action == .discard ? .danger : .bordered
    }
}

/// The countdown: a thin bar that empties as the card's time runs out, grey while the pointer holds it.
private struct MeetingCardCountdownBar: View {
    @Environment(\.hubPalette) private var p
    let countdown: MeetingCountdown

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(p.track)
                Capsule()
                    .fill(countdown.paused ? p.text3.opacity(0.55) : p.accent)
                    .frame(width: geo.size.width * countdown.fraction)
            }
        }
        .frame(height: 3)
        .accessibilityElement()
        .accessibilityLabel(countdown.paused ? "Countdown paused" : "Closes in \(Int(countdown.remaining.rounded(.up))) seconds")
    }
}
