import SwiftUI
import UtterCore

/// Add or edit one snippet (DESIGN 8.11 form card in a sheet): what you say, what Yapnip types (multi-line, up to
/// 4,000 characters, with a menu of fill-ins), and a live preview of what lands when you say it, from the same
/// rules pass a take runs. Problems show under the form before saving. Return in the trigger field saves; Escape
/// cancels.
struct SnippetEditorSheet: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.dismiss) private var dismiss
    @State var draft: SnippetEditorDraft
    let snippets: [Snippet]
    let now: Date
    let onSave: (SnippetEditorDraft) -> String?
    /// Edit only: closes the sheet and asks to delete the snippet.
    let onDelete: ((Snippet.ID) -> Void)?
    @State private var failure: String?
    @State private var cursor: TextSelection?
    @State private var tryMode: SnippetTryMode
    @State private var tryText: String
    @FocusState private var focus: Field?

    private enum Field { case trigger, expansion, tryIt }

    static let width: CGFloat = 560

    init(draft: SnippetEditorDraft, snippets: [Snippet], now: Date, tryMode: SnippetTryMode = .onItsOwn, tryText: String = "",
         onSave: @escaping (SnippetEditorDraft) -> String?, onDelete: ((Snippet.ID) -> Void)?) {
        _draft = State(initialValue: draft)
        self.snippets = snippets
        self.now = now
        self.onSave = onSave
        self.onDelete = onDelete
        _tryMode = State(initialValue: tryMode)
        _tryText = State(initialValue: tryText)
    }

    var body: some View {
        let issues = draft.issues(in: snippets)
        VStack(alignment: .leading, spacing: 0) {
            header
            form.padding(.top, 16)
            let messages = issues.filter { $0.message != nil }
            if !messages.isEmpty || failure != nil {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(messages, id: \.self) { issue in
                        SnippetIssueLine(text: issue.message ?? "", warning: issue.isWarning)
                    }
                    if let failure { SnippetIssueLine(text: failure, warning: true) }
                }
                .padding(.top, 12)
                .padding(.horizontal, 4)
            }
            SnippetTryCard(mode: $tryMode, text: tryBinding, hasOwnWords: tryMode == .custom || !tryText.isEmpty,
                           trigger: draft.cleanTrigger, expansion: draft.expansion, now: now, focus: $focus, field: .tryIt)
                .padding(.top, 14)
            footer(canSave: !issues.contains(where: \.blocksSave)).padding(.top, 18)
        }
        .padding(20)
        .frame(width: Self.width)
        .background(HubCanvas())
        .onAppear { focus = draft.isNew ? .trigger : .expansion }
    }

    private var original: Snippet? {
        draft.snippetID.flatMap { id in snippets.first { $0.id == id } }
    }

    private var header: some View {
        HStack(spacing: 12) {
            IconTile(HubSection.snippets.symbol, tile: HubSection.snippets.tile, size: 32, glyph: 15)
            VStack(alignment: .leading, spacing: 2) {
                Text(draft.isNew ? "New snippet" : "Edit snippet").font(HubFont.title2).foregroundStyle(p.text)
                    .accessibilityAddTraits(.isHeader)
                Text(subtitle).font(HubFont.subheadlineMedium).foregroundStyle(p.text3).lineLimit(1)
            }
        }
    }

    /// "Used 14 times · last used today", or what adding does.
    private var subtitle: String {
        guard let original else { return "Say the trigger in any app and \(AppIdentity.name) types the text, word for word." }
        let uses = switch original.useCount {
        case 0: "Not used yet"
        case 1: "Used once"
        default: "Used \(original.useCount.formatted()) times"
        }
        guard let used = original.lastUsed else { return uses }
        return "\(uses) · \(SnippetsText.lastUsedPhrase(used, now: now))"
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 0) {
            SnippetFormField(title: "You say", detail: "A short phrase you won't say by accident. Two or more words work best.") {
                SnippetTextField(text: $draft.trigger, prompt: "print checklist", symbol: "waveform")
                    .focused($focus, equals: .trigger)
                    .onSubmit(save)
            }
            HubDivider().padding(.vertical, 12)
            SnippetFormField(title: "\(AppIdentity.name) types", detail: "Typed exactly as written, line breaks included.") {
                VStack(alignment: .leading, spacing: 6) {
                    SnippetTextEditor(text: $draft.expansion, selection: $cursor,
                                      prompt: "Check the size and margins before printing.")
                        .focused($focus, equals: .expansion)
                    HStack(spacing: 8) {
                        SnippetVariableMenu(now: now, onInsert: insert)
                        Spacer(minLength: 8)
                        Text(characterCount)
                            .font(HubFont.subheadline)
                            .monospacedDigit()
                            .foregroundStyle(draft.expansion.count > SnippetEditorDraft.maxExpansion ? p.warnText : p.text3)
                    }
                }
            }
        }
        .padding(16)
        .background(CardBackground())
    }

    /// "142 of 4,000 characters".
    private var characterCount: String {
        "\(draft.expansion.count.formatted()) of \(SnippetEditorDraft.maxExpansion.formatted()) characters"
    }

    private func footer(canSave: Bool) -> some View {
        HStack(spacing: 8) {
            if let onDelete, let id = draft.snippetID {
                Button {
                    dismiss()
                    onDelete(id)
                } label: { HubButtonLabel("Delete…") }
                .buttonStyle(.hubDanger)
                .accessibilityLabel("Delete \(original?.trigger ?? "snippet")")
            }
            Spacer(minLength: 8)
            Button { dismiss() } label: { HubButtonLabel("Cancel") }
                .buttonStyle(.hubBordered)
                .keyboardShortcut(.cancelAction)
            Button(action: save) { HubButtonLabel(draft.isNew ? "Add snippet" : "Save") }
                .buttonStyle(.hubProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!canSave)
                .help(draft.isNew ? "Add the snippet (Command-Return)" : "Save (Command-Return)")
        }
    }

    /// The phrase the preview says: the trigger alone, the trigger in a sentence, or the user's own words.
    private var tryBinding: Binding<String> {
        Binding {
            SnippetTryMode.phrase(tryMode, trigger: draft.cleanTrigger, custom: tryText)
        } set: { value in
            tryText = value
            tryMode = .custom
        }
    }

    /// Puts the fill-in at the insertion point (replacing a selection), or at the end.
    private func insert(_ variable: SnippetVariable) {
        var text = draft.expansion
        let token = variable.token
        var offset = text.utf16.count
        if case .selection(let range)? = cursor?.indices {
            let lower = range.lowerBound.utf16Offset(in: text)
            let upper = range.upperBound.utf16Offset(in: text)
            if lower >= 0, upper >= lower, upper <= text.utf16.count {
                let start = String.Index(utf16Offset: lower, in: text)
                let end = String.Index(utf16Offset: upper, in: text)
                text.replaceSubrange(start..<end, with: token)
                offset = lower + token.utf16.count
                draft.expansion = text
                cursor = TextSelection(insertionPoint: String.Index(utf16Offset: offset, in: text))
                focus = .expansion
                return
            }
        }
        if let last = text.last, !last.isWhitespace { text += " " }
        text += token
        offset = text.utf16.count
        draft.expansion = text
        cursor = TextSelection(insertionPoint: String.Index(utf16Offset: offset, in: text))
        focus = .expansion
    }

    private func save() {
        guard !draft.issues(in: snippets).contains(where: \.blocksSave) else { return }
        if let reason = onSave(draft) {
            failure = reason
        } else {
            dismiss()
        }
    }
}

// MARK: - Live preview

/// Which phrase the preview says.
public enum SnippetTryMode: Sendable, Hashable {
    case onItsOwn, inSentence, custom

    /// The phrase for the mode: the trigger, the trigger in a short sentence, or what the user typed.
    public static func phrase(_ mode: SnippetTryMode, trigger: String, custom: String) -> String {
        switch mode {
        case .onItsOwn: trigger
        case .inSentence: trigger.isEmpty ? "" : "Okay, \(trigger), thanks"
        case .custom: custom
        }
    }
}

/// "Try it": what you say, an arrow, and what lands, as a white card in a well. The trigger alone is typed as
/// written; inside a sentence the snippet is kept word for word while cleanup tidies the rest.
struct SnippetTryCard<Field: Hashable>: View {
    @Environment(\.hubPalette) private var p
    @Binding var mode: SnippetTryMode
    @Binding var text: String
    /// Shows a "Your words" segment, so typing selects it and the user can switch back to it.
    let hasOwnWords: Bool
    let trigger: String
    let expansion: String
    let now: Date
    let focus: FocusState<Field?>.Binding
    let field: Field

    var body: some View {
        let result = SnippetTry.run(phrase: text, trigger: trigger, expansion: expansion, now: now)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Eyebrow("Try it", symbol: "waveform")
                Spacer(minLength: 8)
                HubSegmented("Say it", selection: $mode, segments: [
                    HubSegment(.onItsOwn, "On its own"),
                    HubSegment(.inSentence, "In a sentence"),
                ] + (hasOwnWords ? [HubSegment(.custom, "Your words")] : []))
            }
            HStack(spacing: 8) {
                Text("You say").font(HubFont.subheadlineMedium).foregroundStyle(p.text3).frame(width: 80, alignment: .leading)
                SnippetTextField(text: $text, prompt: "Say the trigger, alone or in a sentence", symbol: "waveform", spoken: true)
                    .focused(focus, equals: field)
            }
            HStack(alignment: .top, spacing: 8) {
                Text("\(AppIdentity.name) types").font(HubFont.subheadlineMedium).foregroundStyle(p.text3).frame(width: 80, alignment: .leading)
                    .padding(.top, 9)
                SnippetTryOutput(result: result)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                chip(result.kind)
                Text(caption(result.kind)).font(HubFont.subheadline).foregroundStyle(p.text2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, 88)
        }
        .padding(14)
        .background(WellBackground())
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Try it")
    }

    @ViewBuilder
    private func chip(_ kind: SnippetTryResult.Kind) -> some View {
        switch kind {
        case .onItsOwn: HubChip("Typed as is", symbol: "checkmark", tone: .good)
        case .inSentence: HubChip("Kept word for word", symbol: "text.quote", tone: .accent)
        case .noMatch: HubChip("No match", symbol: "xmark", tone: .neutral)
        case .empty: EmptyView()
        }
    }

    private func caption(_ kind: SnippetTryResult.Kind) -> String {
        switch kind {
        case .onItsOwn: "Said on its own, it skips the cleanup call."
        case .inSentence: "Cleanup tidies the words around it."
        case .noMatch: "The trigger isn't said here. Triggers match whole words, ignoring case and punctuation."
        case .empty: "Fill in what you say and what \(AppIdentity.name) types to see it here."
        }
    }
}

/// The typed result as a white card: the snippet's words in `text`, the sentence around it in `text2`, fill-ins
/// as accent tokens with their values. Long results end with an ellipsis after six lines.
struct SnippetTryOutput: View {
    @Environment(\.hubPalette) private var p
    let result: SnippetTryResult

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: HubRadius.button + 2, style: .continuous)
        Text(attributed)
            .font(HubFont.body)
            .lineSpacing(3)
            .lineLimit(6)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(minHeight: 36, alignment: .topLeading)
            .background(shape.fill(p.isDark ? p.cardTop : Color.white)
            .shadow(color: p.shadowNear, radius: 1, y: 1)
            .shadow(color: p.shadowFar, radius: 6, y: 3))
        .overlay(shape.strokeBorder(p.hairline, lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(result.kind == .empty ? "Nothing yet" : result.text)
    }

    private var attributed: AttributedString {
        guard result.kind != .empty, !result.pieces.isEmpty else {
            var none = AttributedString("Nothing yet")
            none.foregroundColor = p.text3
            return none
        }
        var out = AttributedString()
        for piece in result.pieces {
            switch piece {
            case .said(let words):
                var part = AttributedString(words)
                part.foregroundColor = result.kind == .noMatch ? p.text : p.text2
                out += part
            case .typed(let words):
                var part = AttributedString(words)
                part.foregroundColor = p.text
                out += part
            case .lineBreak:
                out += AttributedString("\n")
            case .variable(let variable, let value):
                var part = AttributedString(value ?? variable.token)
                part.foregroundColor = p.accentStrong
                part.backgroundColor = p.accentWash
                part.font = .system(size: 12, weight: .semibold, design: .monospaced)
                out += part
            }
        }
        return out
    }
}

/// "Insert ⌄": the fill-ins with what each becomes. Drawn in renders.
struct SnippetVariableMenu: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubRenderMode) private var renderMode
    let now: Date
    let onInsert: (SnippetVariable) -> Void

    var body: some View {
        if renderMode {
            label
        } else {
            Menu {
                ForEach(SnippetVariable.allCases, id: \.self) { variable in
                    Button {
                        onInsert(variable)
                    } label: {
                        Text("\(variable.title)  \(variable.token)")
                        Text(variable.detail(now: now))
                    }
                }
            } label: {
                label
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Insert a fill-in: the date, the time or your clipboard")
        }
    }

    private var label: some View {
        HStack(spacing: 5) {
            Image(systemName: "curlybraces").font(.system(size: 10, weight: .bold)).accessibilityHidden(true)
            Text("Insert fill-in").font(HubFont.calloutSemibold)
            Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).opacity(0.7).accessibilityHidden(true)
        }
        .foregroundStyle(p.accentStrong)
        .padding(.horizontal, 9)
        .frame(height: 24)
        .background(Capsule().fill(p.accentWash))
        .contentShape(Capsule())
    }
}

// MARK: - Fields

/// A form row: a 13 medium title with a description over its control.
struct SnippetFormField<Control: View>: View {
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

/// A one-line text field on the control surface, 30 high, with an optional leading glyph. `spoken` sets the
/// text in the accent, as a trigger is. In renders the text (or its prompt) is drawn.
struct SnippetTextField: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubRenderMode) private var renderMode
    @Binding var text: String
    let prompt: String
    var symbol: String?
    var spoken = false

    var body: some View {
        HStack(spacing: 7) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 10, weight: .bold)).foregroundStyle(p.accent)
                    .accessibilityHidden(true)
            }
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
            .font(spoken ? HubFont.bodyMedium : HubFont.body)
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(ControlBackground(RoundedRectangle(cornerRadius: HubRadius.button, style: .continuous)))
    }
}

/// A multi-line editor on the control surface, 100 high, that keeps the insertion point for the fill-in menu.
/// In renders the text (or its prompt) is drawn.
struct SnippetTextEditor: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubRenderMode) private var renderMode
    @Binding var text: String
    @Binding var selection: TextSelection?
    let prompt: String

    var body: some View {
        Group {
            if renderMode {
                Text(text.isEmpty ? prompt : text)
                    .foregroundStyle(text.isEmpty ? p.text3 : p.text)
                    .lineSpacing(3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
            } else {
                TextEditor(text: $text, selection: $selection)
                    .scrollContentBackground(.hidden)
                    .foregroundStyle(p.text)
                    .lineSpacing(3)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 6)
                    .overlay(alignment: .topLeading) {
                        if text.isEmpty {
                            Text(prompt).foregroundStyle(p.text3)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                    .accessibilityLabel("\(AppIdentity.name) types")
            }
        }
        .font(HubFont.body)
        .frame(height: 100)
        .background(ControlBackground(RoundedRectangle(cornerRadius: HubRadius.button, style: .continuous)))
    }
}

/// One line under a form: a warning triangle in amber, or an info mark.
struct SnippetIssueLine: View {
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
