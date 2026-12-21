import SwiftUI

/// What left the Mac for one take: uploaded audio, requests, models, tokens and the Whisper prompt (SPEC 10.3).
struct HistorySentSheet: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.dismiss) private var dismiss
    let detail: HistoryDetailData

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                IconTile("arrow.up.forward.app.fill", tile: .indigo, size: 32, glyph: 15)
                VStack(alignment: .leading, spacing: 2) {
                    Eyebrow("This take")
                    Text("What was sent to Groq").font(HubFont.title3).foregroundStyle(p.text)
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                ForEach(detail.sent) { fact in
                    GridRow {
                        Text(fact.label).font(HubFont.callout).foregroundStyle(p.text3)
                        Text(fact.value).font(HubFont.calloutSemibold).monospacedDigit().foregroundStyle(p.text)
                            .textSelection(.enabled)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(WellBackground())
            if let prompt = detail.whisperPrompt {
                VStack(alignment: .leading, spacing: 6) {
                    Eyebrow("Whisper prompt")
                    ScrollView {
                        Text(prompt).font(HubFont.callout).foregroundStyle(p.text2).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 120)
                    .padding(12)
                    .background(WellBackground())
                }
            }
            Text("Only the take\u{2019}s audio, its text for cleanup and your dictionary words go to Groq. Text around the cursor, window titles and the rest of your history stay on this Mac.")
                .font(HubFont.subheadline).foregroundStyle(p.text3).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.hub(.prominent))
            }
        }
        .padding(22)
        .frame(width: 460)
        .background(p.card)
        .hubTheme()
    }
}
