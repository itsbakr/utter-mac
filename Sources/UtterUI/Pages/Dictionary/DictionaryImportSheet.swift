import SwiftUI
import UtterCore

/// The import review (SPEC 9.6): every word read from Wispr Flow or a file with a checkbox. New words and words
/// that bring new spellings start checked; words already there start unchecked. Nothing is added before the click.
struct DictionaryImportSheet: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubRenderMode) private var renderMode
    @Environment(\.dismiss) private var dismiss
    let review: DictionaryImportReview
    let onAdd: ([DictionaryEntry], [Snippet]) -> Void
    @State private var chosen: Set<DictionaryEntry.ID>
    @State private var includeSnippets = true

    static let size = CGSize(width: 560, height: 540)

    init(review: DictionaryImportReview, onAdd: @escaping ([DictionaryEntry], [Snippet]) -> Void) {
        self.review = review
        self.onAdd = onAdd
        _chosen = State(initialValue: review.defaultSelection)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            list.padding(.top, 14)
            if !review.snippets.isEmpty {
                Toggle(isOn: $includeSnippets) {
                    Text("Also add \(HubFormat.count(review.snippets.count, "snippet", "snippets")) from \(review.sourceName)")
                        .font(HubFont.callout).foregroundStyle(p.text)
                }
                .toggleStyle(DictionaryCheckboxStyle())
                .padding(.top, 12)
                .padding(.horizontal, 4)
            }
            if review.replacesStarterWords {
                DictionaryIssueLine(text: "Your dictionary has only the starter words, so these take their place in this order. Starter words they don't include stay at the end.",
                          warning: false)
                    .padding(.top, 10)
                    .padding(.horizontal, 4)
            }
            footer.padding(.top, 16)
        }
        .padding(20)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(HubCanvas())
    }

    private var header: some View {
        HStack(spacing: 12) {
            Group {
                switch review.source {
                case .wisprFlow:
                    if AppIconCache.name(bundleID: DictionaryImportSourcesCard.wisprFlowBundleID) != nil {
                        AppIconView(bundleID: DictionaryImportSourcesCard.wisprFlowBundleID, size: 34)
                    } else {
                        IconTile("waveform", tile: .slate, size: 32, glyph: 15)
                    }
                case .file(_, .csv): IconTile("tablecells.fill", tile: .mint, size: 32, glyph: 15)
                case .file(_, .json): IconTile("curlybraces", tile: .indigo, size: 32, glyph: 15)
                case .file(_, .text): IconTile("doc.plaintext.fill", tile: .slate, size: 32, glyph: 15)
                }
            }
            .frame(width: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text("Import from \(review.sourceName)").font(HubFont.title2).foregroundStyle(p.text).lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Text(review.summary).font(HubFont.subheadlineMedium).foregroundStyle(p.text3).lineLimit(1)
            }
            Spacer(minLength: 8)
        }
    }

    private var list: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Pick the words to add. Your stars and use counts stay.")
                    .font(HubFont.subheadline).foregroundStyle(p.text3)
                Spacer(minLength: 8)
                Button("Select all") { chosen = Set(review.items.map(\.id)) }
                    .buttonStyle(.hubPlain).font(HubFont.calloutSemibold).foregroundStyle(p.accentStrong)
                Button("Select none") { chosen = [] }
                    .buttonStyle(.hubPlain).font(HubFont.calloutSemibold).foregroundStyle(p.accentStrong)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            HubDivider()
            if renderMode {
                OverflowFade { rows }
            } else {
                ScrollView { rows }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(CardBackground())
        .clipShape(RoundedRectangle(cornerRadius: HubRadius.card, style: .continuous))
    }

    private var rows: some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(review.items.enumerated()), id: \.element.id) { index, item in
                if index > 0 { RowSeparator(leadingInset: 44) }
                Toggle(isOn: Binding(get: { chosen.contains(item.id) },
                                     set: { if $0 { chosen.insert(item.id) } else { chosen.remove(item.id) } })) {
                    HStack(spacing: 10) {
                        Text(item.entry.term).font(HubFont.bodyMedium).foregroundStyle(p.text).lineLimit(1)
                            .frame(width: 150, alignment: .leading)
                        DictionaryHeardAsChips(variants: item.entry.heardAs)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        changeTag(item.change)
                    }
                }
                .toggleStyle(DictionaryCheckboxStyle())
                .padding(.horizontal, 14)
                .frame(height: 36)
            }
        }
    }

    @ViewBuilder
    private func changeTag(_ change: DictionaryImportReview.Change) -> some View {
        switch change {
        case .new: HubTag("New", tone: .accent)
        case .addsSpellings(let spellings):
            HubTag("+\(HubFormat.count(spellings.count, "spelling", "spellings"))", tone: .good)
        case .unchanged: HubTag("Already here", tone: .neutral)
        }
    }

    private var addTitle: String {
        let words = chosen.count
        let snippets = includeSnippets ? review.snippets.count : 0
        switch (words, snippets) {
        case (0, 0): return "Add"
        case (_, 0): return "Add \(HubFormat.words(words))"
        case (0, _): return "Add \(HubFormat.count(snippets, "snippet", "snippets"))"
        default: return "Add \(HubFormat.words(words)) and \(HubFormat.count(snippets, "snippet", "snippets"))"
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 8)
            Button { dismiss() } label: { HubButtonLabel("Cancel") }
                .buttonStyle(.hubBordered)
                .keyboardShortcut(.cancelAction)
            Button {
                let entries = review.items.filter { chosen.contains($0.id) }.map(\.entry)
                onAdd(entries, includeSnippets ? review.snippets : [])
                dismiss()
            } label: { HubButtonLabel(addTitle) }
                .buttonStyle(.hubProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(chosen.isEmpty && (!includeSnippets || review.snippets.isEmpty))
        }
    }
}

/// A checkbox drawn in the Hub's look: a 16 pt rounded square, the button gradient with a white check when on.
/// A real toggle for VoiceOver and the keyboard.
struct DictionaryCheckboxStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        CheckboxBody(configuration: configuration)
    }
}

private struct CheckboxBody: View {
    @Environment(\.hubPalette) private var p
    let configuration: ToggleStyleConfiguration

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4.5, style: .continuous)
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 12) {
                ZStack {
                    if configuration.isOn {
                        shape.fill(LinearGradient(colors: [HubBrand.buttonTop, HubBrand.buttonBase], startPoint: .top, endPoint: .bottom))
                        Image(systemName: "checkmark").font(.system(size: 9, weight: .heavy)).foregroundStyle(.white)
                    } else {
                        shape.fill(p.control).overlay(shape.strokeBorder(p.text3.opacity(0.45), lineWidth: 1))
                    }
                }
                .frame(width: 16, height: 16)
                .shadow(color: p.shadowNear, radius: 0.5, y: 0.5)
                configuration.label
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
        }
    }
}
