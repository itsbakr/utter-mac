import SwiftUI
import UtterCore

/// The import review (SPEC 9.12): every snippet read from Wispr Flow or a file with a checkbox. New triggers start
/// checked. A trigger you already have with other text is listed with both texts and starts unchecked, so yours
/// stay unless you pick theirs. Snippets that match yours exactly are only counted. Nothing changes before the click.
struct SnippetImportSheet: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubRenderMode) private var renderMode
    @Environment(\.dismiss) private var dismiss
    let review: SnippetImportReview
    let onApply: (SnippetImportChoice) -> Void
    @State private var chosenNew: Set<Snippet.ID>
    @State private var chosenReplace: Set<Snippet.ID>

    static let size = CGSize(width: 580, height: 560)
    static let wisprFlowBundleID = "com.electron.wispr-flow"

    init(review: SnippetImportReview, chosenReplace: Set<Snippet.ID> = [], onApply: @escaping (SnippetImportChoice) -> Void) {
        self.review = review
        self.onApply = onApply
        _chosenNew = State(initialValue: review.defaultNew)
        _chosenReplace = State(initialValue: chosenReplace)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            listCard.padding(.top, 14)
            if let footnote = review.footnote {
                SnippetIssueLine(text: footnote, warning: false)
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
                    if AppIconCache.name(bundleID: Self.wisprFlowBundleID) != nil {
                        AppIconView(bundleID: Self.wisprFlowBundleID, size: 34)
                    } else {
                        IconTile("waveform", tile: .slate, size: 32, glyph: 15)
                    }
                case .file(_, .csv): IconTile("tablecells.fill", tile: .mint, size: 32, glyph: 15)
                case .file(_, .json): IconTile("curlybraces", tile: .indigo, size: 32, glyph: 15)
                }
            }
            .frame(width: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text("Import from \(review.sourceName)").font(HubFont.title2).foregroundStyle(p.text).lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityAddTraits(.isHeader)
                Text(review.summary).font(HubFont.subheadlineMedium).foregroundStyle(p.text3).lineLimit(1)
            }
            Spacer(minLength: 8)
        }
    }

    private var listCard: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Pick the snippets to add. Your use counts stay.")
                    .font(HubFont.subheadline).foregroundStyle(p.text3)
                Spacer(minLength: 8)
                if !review.plan.new.isEmpty {
                    Button(allNewChosen ? "Select none" : "Select all") {
                        chosenNew = allNewChosen ? [] : review.defaultNew
                    }
                    .buttonStyle(.plain)
                    .font(HubFont.subheadlineSemibold)
                    .foregroundStyle(p.accentStrong)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            HubDivider()
            if renderMode {
                OverflowFade { rows }
            } else {
                ScrollView(.vertical) { rows }
            }
        }
        .frame(maxHeight: .infinity)
        .background(CardBackground())
    }

    private var rows: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            if !review.plan.new.isEmpty {
                sectionTitle("New", count: review.plan.new.count)
                ForEach(Array(review.plan.new.enumerated()), id: \.element.id) { index, snippet in
                    if index > 0 { RowSeparator(leadingInset: 44) }
                    newRow(snippet)
                }
            }
            if !review.plan.conflicts.isEmpty {
                sectionTitle("Already a trigger, with other text", count: review.plan.conflicts.count)
                    .padding(.top, review.plan.new.isEmpty ? 0 : 6)
                ForEach(Array(review.plan.conflicts.enumerated()), id: \.element.id) { index, conflict in
                    if index > 0 { RowSeparator(leadingInset: 44) }
                    conflictRow(conflict)
                }
            }
        }
        .padding(.bottom, 6)
    }

    private func sectionTitle(_ title: String, count: Int) -> some View {
        HStack(spacing: 6) {
            Eyebrow(title)
            Text(count.formatted()).font(HubFont.footnoteSemibold).monospacedDigit().foregroundStyle(p.text3)
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 4)
    }

    private func newRow(_ snippet: Snippet) -> some View {
        Toggle(isOn: binding(snippet.id, in: $chosenNew)) {
            HStack(spacing: 10) {
                SnippetTriggerCapsule(trigger: snippet.trigger, maxWidth: 190)
                SnippetExpansionLine(expansion: snippet.expansion)
            }
        }
        .toggleStyle(SnippetCheckboxStyle())
        .padding(.horizontal, 14)
        .frame(height: 38)
        .accessibilityLabel("\(snippet.trigger), types: \(SnippetsText.plain(snippet.expansion, limit: 80))")
    }

    private func conflictRow(_ conflict: SnippetImport.Conflict) -> some View {
        Toggle(isOn: binding(conflict.id, in: $chosenReplace)) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    SnippetTriggerCapsule(trigger: conflict.existing.trigger, maxWidth: 260)
                    Spacer(minLength: 8)
                    if chosenReplace.contains(conflict.id) {
                        HubTag("Uses theirs", symbol: "arrow.triangle.2.circlepath", tone: .accent)
                    } else {
                        HubTag("Keeps yours", symbol: "checkmark")
                    }
                }
                version("Yours", conflict.existing.expansion, struck: chosenReplace.contains(conflict.id))
                version("Theirs", conflict.imported.expansion, struck: !chosenReplace.contains(conflict.id))
            }
            .padding(.vertical, 8)
        }
        .toggleStyle(SnippetCheckboxStyle(alignment: .top))
        .padding(.horizontal, 14)
        .accessibilityLabel("\(conflict.existing.trigger): replace your text with theirs")
    }

    private func version(_ label: String, _ text: String, struck: Bool) -> some View {
        HStack(spacing: 8) {
            Text(label).font(HubFont.footnoteSemibold).foregroundStyle(p.text3).frame(width: 40, alignment: .leading)
            Text(SnippetsText.plain(text, limit: 160))
                .font(HubFont.callout)
                .foregroundStyle(struck ? p.text3 : p.text2)
                .strikethrough(struck, color: p.text3.opacity(0.7))
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    private var footer: some View {
        let new = review.plan.new.filter { chosenNew.contains($0.id) }
        let replacing = review.plan.conflicts.filter { chosenReplace.contains($0.id) }
        return HStack(spacing: 8) {
            Spacer(minLength: 8)
            Button { dismiss() } label: { HubButtonLabel("Cancel") }
                .buttonStyle(.hubBordered)
                .keyboardShortcut(.cancelAction)
            Button {
                onApply(SnippetImportChoice(new: new, replacing: replacing))
                dismiss()
            } label: {
                HubButtonLabel(SnippetImportReview.applyTitle(new: new.count, replacing: replacing.count))
            }
            .buttonStyle(.hubProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(new.isEmpty && replacing.isEmpty)
        }
    }

    private var allNewChosen: Bool { chosenNew.count == review.plan.new.count }

    private func binding(_ id: Snippet.ID, in set: Binding<Set<Snippet.ID>>) -> Binding<Bool> {
        Binding {
            set.wrappedValue.contains(id)
        } set: { on in
            if on { set.wrappedValue.insert(id) } else { set.wrappedValue.remove(id) }
        }
    }
}

/// A checkbox drawn in the Hub's style (an accent square with a check when on), so it also draws in renders.
struct SnippetCheckboxStyle: ToggleStyle {
    var alignment: VerticalAlignment = .center

    func makeBody(configuration: Configuration) -> some View {
        SnippetCheckbox(configuration: configuration, alignment: alignment)
    }
}

private struct SnippetCheckbox: View {
    @Environment(\.hubPalette) private var p
    let configuration: ToggleStyleConfiguration
    let alignment: VerticalAlignment

    var body: some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(alignment: alignment, spacing: 12) {
                let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
                ZStack {
                    if configuration.isOn {
                        shape.fill(LinearGradient(colors: [HubBrand.buttonTop, HubBrand.buttonBase], startPoint: .top, endPoint: .bottom))
                        Image(systemName: "checkmark").font(.system(size: 9, weight: .heavy)).foregroundStyle(.white)
                    } else {
                        shape.fill(p.control).overlay(shape.strokeBorder(p.text3.opacity(0.45), lineWidth: 1))
                    }
                }
                .frame(width: 16, height: 16)
                .padding(.top, alignment == .top ? 11 : 0)
                configuration.label
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
        .accessibilityValue(configuration.isOn ? "checked" : "unchecked")
    }
}
