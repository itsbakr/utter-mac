import SwiftUI
import UtterCore

/// Add or edit one word (DESIGN 8.11 form card in a sheet): the exact spelling, the heard-as spellings Whisper
/// writes instead (comma separated, previewed as capsules), and the star. Problems show under the form before
/// saving: an everyday word as a heard-as spelling, a spelling that moves from another word, a word that is
/// already there. Return saves, Escape cancels.
struct DictionaryWordSheet: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.dismiss) private var dismiss
    @State var draft: DictionaryWordDraft
    let entries: [DictionaryEntry]
    let now: Date
    let onSave: (DictionaryWordDraft) -> String?
    /// Edit only: closes the sheet and asks to delete the word.
    let onDelete: ((DictionaryEntry.ID) -> Void)?
    @State private var failure: String?
    @FocusState private var focus: Field?

    private enum Field { case term, heardAs }

    static let width: CGFloat = 500

    var body: some View {
        let issues = draft.issues(in: entries)
        VStack(alignment: .leading, spacing: 0) {
            header
            form(issues: issues).padding(.top, 16)
            if !issues.isEmpty || failure != nil {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(issues.filter { $0.message != nil }, id: \.self) { issue in
                        DictionaryIssueLine(text: issue.message ?? "", warning: issue.isWarning)
                    }
                    if let failure { DictionaryIssueLine(text: failure, warning: true) }
                }
                .padding(.top, 12)
                .padding(.horizontal, 4)
            }
            footer(canSave: !issues.contains(where: \.blocksSave)).padding(.top, 18)
        }
        .padding(20)
        .frame(width: Self.width)
        .background(HubCanvas())
        .onAppear { focus = draft.isNew || draft.term.isEmpty ? .term : .heardAs }
    }

    private var original: DictionaryEntry? {
        draft.entryID.flatMap { id in entries.first { $0.id == id } }
    }

    private var header: some View {
        HStack(spacing: 12) {
            IconTile(HubSection.dictionary.symbol, tile: .mint, size: 32, glyph: 15)
            VStack(alignment: .leading, spacing: 2) {
                Text(draft.isNew ? "Add a word" : "Edit word").font(HubFont.title2).foregroundStyle(p.text)
                    .accessibilityAddTraits(.isHeader)
                Text(subtitle).font(HubFont.subheadlineMedium).foregroundStyle(p.text3).lineLimit(1)
            }
        }
    }

    /// "Used 18 times · last used today · from Wispr Flow", or what adding does.
    private var subtitle: String {
        guard let original else { return "\(AppIdentity.name) spells it your way in every app, from your next take." }
        var parts = [DictionaryText.uses(original.useCount)]
        if original.lastUsed != nil { parts.append("last used " + DictionaryText.lastUsed(original.lastUsed, now: now).lowercased()) }
        parts.append("from " + DictionaryText.sourceLabel(original.source))
        return parts.joined(separator: " · ")
    }

    private func form(issues: [DictionaryDraftIssue]) -> some View {
        let everyday = Set(issues.compactMap { issue -> String? in
            if case .everydayWord(let word) = issue { word.lowercased() } else { nil }
        })
        return VStack(alignment: .leading, spacing: 0) {
            FormField(title: "Word", detail: "The exact spelling, as it should appear in your text") {
                DictionaryTextField(text: $draft.term, prompt: "Zentrix")
                    .focused($focus, equals: .term)
            }
            HubDivider().padding(.vertical, 12)
            FormField(title: "Heard as", detail: "What Whisper writes instead. Separate spellings with commas.") {
                VStack(alignment: .leading, spacing: 8) {
                    DictionaryTextField(text: $draft.heardAs, prompt: "zen tricks, zentricks")
                        .focused($focus, equals: .heardAs)
                    let variants = draft.heardAsList
                    if !variants.isEmpty {
                        HeardAsPreview(variants: variants, term: draft.cleanTerm, flagged: everyday)
                    }
                }
            }
            HubDivider().padding(.vertical, 12)
            HStack(spacing: 12) {
                IconTile("star.fill", tile: .amber, size: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Star").font(HubFont.bodyMedium).foregroundStyle(p.text)
                    Text("Starred words go first in the Whisper prompt.").font(HubFont.subheadline).foregroundStyle(p.text3)
                }
                Spacer(minLength: 8)
                HubSwitch("Star", isOn: $draft.starred)
            }
        }
        .padding(16)
        .background(CardBackground())
    }

    private func footer(canSave: Bool) -> some View {
        HStack(spacing: 8) {
            if let onDelete, let id = draft.entryID {
                Button {
                    dismiss()
                    onDelete(id)
                } label: { HubButtonLabel("Delete…") }
                .buttonStyle(.hubDanger)
                .accessibilityLabel("Delete \(original?.term ?? "word")")
            }
            Spacer(minLength: 8)
            Button { dismiss() } label: { HubButtonLabel("Cancel") }
                .buttonStyle(.hubBordered)
                .keyboardShortcut(.cancelAction)
            Button(action: save) { HubButtonLabel(draft.isNew ? "Add word" : "Save") }
                .buttonStyle(.hubProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
        }
    }

    private func save() {
        guard !draft.issues(in: entries).contains(where: \.blocksSave) else { return }
        if let reason = onSave(draft) {
            failure = reason
        } else {
            dismiss()
        }
    }
}

/// A form row: a 13 medium title with a description over its control.
private struct FormField<Control: View>: View {
    @Environment(\.hubPalette) private var p
    let title: String
    let detail: String
    let control: Control

    init(title: String, detail: String, @ViewBuilder control: () -> Control) {
        self.title = title
        self.detail = detail
        self.control = control()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(HubFont.bodyMedium).foregroundStyle(p.text)
                Text(detail).font(HubFont.subheadline).foregroundStyle(p.text3).fixedSize(horizontal: false, vertical: true)
            }
            control
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

/// A text field on the control surface, 30 high. In renders the text (or its prompt) is drawn.
struct DictionaryTextField: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubRenderMode) private var renderMode
    @Binding var text: String
    let prompt: String

    var body: some View {
        Group {
            if renderMode {
                Text(text.isEmpty ? prompt : text)
                    .foregroundStyle(text.isEmpty ? p.text3 : p.text)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                TextField(prompt, text: $text)
                    .textFieldStyle(.plain)
                    .foregroundStyle(p.text)
            }
        }
        .font(HubFont.body)
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(ControlBackground(RoundedRectangle(cornerRadius: HubRadius.button, style: .continuous)))
    }
}

/// The parsed spellings as capsules pointing at the word; an everyday word is flagged in amber.
private struct HeardAsPreview: View {
    @Environment(\.hubPalette) private var p
    let variants: [String]
    let term: String
    let flagged: Set<String>

    var body: some View {
        HStack(spacing: 6) {
            ForEach(variants.prefix(4), id: \.self) { variant in
                let warn = flagged.contains(variant.lowercased())
                HStack(spacing: 4) {
                    if warn {
                        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 8.5, weight: .bold))
                            .accessibilityHidden(true)
                    }
                    Text(variant).strikethrough(!warn, color: p.text3).lineLimit(1)
                }
                .font(HubFont.subheadlineMedium)
                .foregroundStyle(warn ? p.warnText : p.text2)
                .padding(.horizontal, 7)
                .frame(height: 20)
                .background(Capsule().fill(warn ? p.warnWash : p.inset))
                .overlay(Capsule().strokeBorder(p.insetStroke, lineWidth: 1))
            }
            if variants.count > 4 {
                Text("+\(variants.count - 4)").font(HubFont.subheadlineMedium).foregroundStyle(p.text3)
            }
            if !term.isEmpty {
                Image(systemName: "arrow.right").font(.system(size: 9.5, weight: .bold)).foregroundStyle(p.peachMark)
                    .accessibilityHidden(true)
                Text(term).font(.system(size: 12, weight: .semibold)).foregroundStyle(p.accentStrong).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(variants.joined(separator: ", ")) become \(term)")
    }
}

/// One line under the form: a warning triangle in amber, or an info mark.
struct DictionaryIssueLine: View {
    @Environment(\.hubPalette) private var p
    let text: String
    let warning: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: warning ? "exclamationmark.triangle.fill" : "info.circle.fill")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(warning ? p.warn : p.text3)
                .accessibilityHidden(true)
            Text(text).font(HubFont.callout).foregroundStyle(warning ? p.warnText : p.text2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
