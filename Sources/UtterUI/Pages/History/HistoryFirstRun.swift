import SwiftUI

/// History before the first take (DESIGN 10.6): the shared empty-state pattern with ghost take cards, the
/// listening pill and the held trigger key; two actions; three ways to talk.
struct HistoryFirstRun: View {
    @Environment(\.hubViewport) private var viewport
    let data: HistoryPageData
    let actions: HistoryActions

    var body: some View {
        HubEmptyState(
            "Your takes will land here",
            message: "Hold the \(keyName) in any app, say what you want to type, and let go. Each take keeps what you said and the cleaned text, so you can insert it again or fix a word.",
            primary: EmptyStateAction("Try it in Scratchpad", symbol: "waveform") { actions.open(.scratchpad) },
            secondary: EmptyStateAction("Change the trigger key", symbol: "option") { actions.open(.settings(.shortcuts)) },
            startersTitle: "Three ways to talk",
            starters: [
                EmptyStateStarter("Hold to talk", detail: "speak, let go", symbol: "hand.tap.fill", tile: .violet,
                                  keys: [data.triggerKey]),
                EmptyStateStarter("Go hands-free", detail: "for long prompts", symbol: "lock.fill", tile: .coral,
                                  keys: [data.triggerKey, data.triggerKey]),
                EmptyStateStarter("Paste the last take", detail: "anywhere", symbol: "doc.on.clipboard.fill", tile: .mint,
                                  keys: data.pasteLastKeys),
            ]
        ) {
            TakeStackArt(triggerKey: data.triggerKey, triggerSide: data.triggerSide)
        }
        .frame(height: max(520, viewport.height))
    }

    private var keyName: String {
        switch data.triggerSide {
        case "right": "right Option key"
        case "left": "left Option key"
        default: "Option key"
        }
    }
}

/// Ghost take cards fanned behind the listening pill and the held trigger keycap: what a take will look like.
struct TakeStackArt: View {
    @Environment(\.hubPalette) private var p
    let triggerKey: String
    let triggerSide: String?

    var body: some View {
        ZStack {
            ghost(width: 230, lines: [0.9, 0.6]).rotationEffect(.degrees(-7)).offset(x: -46, y: -30).opacity(0.75)
            ghost(width: 240, lines: [0.95, 0.8, 0.5]).rotationEffect(.degrees(5)).offset(x: 40, y: -8)
            HStack(spacing: 9) {
                VoiceBars([0.35, 0.6, 0.85, 1.0, 0.7, 0.9, 0.5, 0.3], barWidth: 2.6, gap: 2.4, height: 18)
                Text("0:07").font(.system(size: 12, weight: .semibold)).monospacedDigit().foregroundStyle(HubPillInk.text)
            }
            .padding(.horizontal, 15)
            .frame(height: 36)
            .hubPill()
            .offset(x: -10, y: 62)
            VStack(spacing: 2) {
                Text(triggerKey).font(.system(size: 20, weight: .semibold))
                if let triggerSide { Text(triggerSide).font(.system(size: 10, weight: .semibold)).opacity(0.7) }
            }
            .foregroundStyle(p.text)
            .frame(width: 58, height: 54)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(p.control)
                    .shadow(color: p.isDark ? .black.opacity(0.6) : Color(hex: 0x16122E, alpha: 0.18), radius: 0, y: 3)
                    .shadow(color: p.shadowFar, radius: 10, y: 6)
            )
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(p.hairline, lineWidth: 1))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(p.accent.opacity(0.35), lineWidth: 2)
                .padding(-6))
            .rotationEffect(.degrees(-6))
            .offset(x: 150, y: 50)
            Image(systemName: "sparkle").font(.system(size: 13, weight: .bold)).foregroundStyle(p.peachMark).offset(x: 152, y: -62)
            Image(systemName: "sparkle").font(.system(size: 9, weight: .bold)).foregroundStyle(p.accent.opacity(0.7))
                .offset(x: -160, y: 40)
        }
        .accessibilityHidden(true)
    }

    private func ghost(width: CGFloat, lines: [Double]) -> some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(p.isDark ? Color.white.opacity(0.10) : Color(hex: 0x16122E, alpha: 0.08))
                .frame(width: 26, height: 26)
            VStack(alignment: .leading, spacing: 7) {
                Capsule().fill(p.text3.opacity(0.35)).frame(width: 48, height: 6)
                ForEach(Array(lines.enumerated()), id: \.offset) { _, fraction in
                    Capsule().fill(p.text3.opacity(0.2)).frame(width: (width - 66) * fraction, height: 5)
                }
            }
            .padding(.top, 2)
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(width: width, alignment: .leading)
        .background(CardBackground(radius: 14))
    }
}
