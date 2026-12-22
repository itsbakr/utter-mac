import SwiftUI
import UtterCore

/// Whether the note's latest text is on disk.
public enum NoteSaveState: Equatable, Sendable {
    case saved
    case saving
    case failed(String)
}

/// Where Polish is for the open note (DESIGN 8.18).
public enum NotePolishState: Equatable, Sendable {
    case idle
    /// The one cleanup call is out.
    case running
    /// The change waits for Keep or Discard.
    case review(NotePolishReview)
    /// The answer matched the note.
    case unchanged
    /// Why nothing was polished, in one sentence.
    case failed(String)

    public var isReviewing: Bool {
        if case .review = self { return true }
        return false
    }
}

/// The app Insert pastes into: the last app in front before Yapnip.
public struct NoteInsertTarget: Equatable, Sendable {
    public var name: String
    public var bundleID: String

    public init(name: String, bundleID: String) {
        self.name = name
        self.bundleID = bundleID
    }
}

/// Everything the note editor shows besides the text, as values.
public struct NoteEditorData: Equatable, Sendable {
    /// Shown in the title field while it is empty: the first line of the note, else "New note".
    public var titlePlaceholder: String
    public var created: Date
    public var now: Date
    public var words: Int
    public var save: NoteSaveState
    /// The style dictation into the note is cleaned with ("Dev and AI"), when the note started from dictation.
    public var dictatedStyle: String?
    public var triggerKey: String
    public var triggerSide: String?
    public var target: NoteInsertTarget?
    public var polish: NotePolishState
    /// A short confirmation in the well ("Copied the note"), cleared by the app.
    public var message: String?

    public init(titlePlaceholder: String, created: Date, now: Date, words: Int, save: NoteSaveState = .saved,
                dictatedStyle: String? = nil, triggerKey: String = "⌥", triggerSide: String? = "right",
                target: NoteInsertTarget? = nil, polish: NotePolishState = .idle, message: String? = nil) {
        self.titlePlaceholder = titlePlaceholder
        self.created = created
        self.now = now
        self.words = words
        self.save = save
        self.dictatedStyle = dictatedStyle
        self.triggerKey = triggerKey
        self.triggerSide = triggerSide
        self.target = target
        self.polish = polish
        self.message = message
    }
}

/// What the note editor can ask for. Defaults do nothing, for renders.
public struct NoteEditorActions {
    public var copy: () -> Void
    public var insert: () -> Void
    public var polish: () -> Void
    public var keep: () -> Void
    public var discard: () -> Void

    public init(copy: @escaping () -> Void = {}, insert: @escaping () -> Void = {}, polish: @escaping () -> Void = {},
                keep: @escaping () -> Void = {}, discard: @escaping () -> Void = {}) {
        self.copy = copy
        self.insert = insert
        self.polish = polish
        self.keep = keep
        self.discard = discard
    }
}

/// The note editor window's content (DESIGN 8.18, 10.11): the toolbar (dictation hint, words, Copy, Insert into
/// the last app, Polish), then the note as one tactile card: title, meta line, the text and a well that says what
/// Polish does. After Polish a review bar sits above the note, which shows the change as an inline diff.
///
/// `editor` is the text view, supplied by the app (a plain AppKit text view, so dictation pastes into it like any
/// app). It stays in place, hidden, during a review, so its undo history survives a kept polish. In renders the
/// toolbar row and traffic lights are drawn, and `editor` is a stand-in.
public struct NoteEditorView<Editor: View>: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubRenderMode) private var renderMode
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var title: String
    let data: NoteEditorData
    let actions: NoteEditorActions
    let editor: Editor
    @State private var reviewView: NoteReviewView

    public static var defaultSize: CGSize { CGSize(width: 720, height: 520) }
    public static var minimumSize: CGSize { CGSize(width: 520, height: 380) }

    public init(title: Binding<String>, data: NoteEditorData, actions: NoteEditorActions = NoteEditorActions(),
                reviewView: NoteReviewView = .changes, @ViewBuilder editor: () -> Editor) {
        _title = title
        self.data = data
        self.actions = actions
        self.editor = editor()
        _reviewView = State(initialValue: reviewView)
    }

    public var body: some View {
        if renderMode {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    TrafficLights().padding(.trailing, 10)
                    hint
                    Spacer(minLength: 8)
                    trailingItems
                }
                .padding(.leading, 16)
                .padding(.trailing, 14)
                .frame(height: 52)
                content
            }
        } else {
            content
                .toolbar {
                    ToolbarItem(placement: .navigation) { hint }
                        .sharedBackgroundVisibility(.hidden)
                    ToolbarItemGroup(placement: .primaryAction) { trailingItems }
                        .sharedBackgroundVisibility(.hidden)
                }
                .background(HubCanvas().ignoresSafeArea())
        }
    }

    private var review: NotePolishReview? {
        if case .review(let review) = data.polish { return review }
        return nil
    }

    private var content: some View {
        VStack(spacing: 0) {
            if let review {
                reviewBar(review)
                    .padding(.bottom, 12)
                    // The review bar slides down 8 pt and fades in; Reduce Motion cross-fades only (DESIGN 11)
                    .transition(reduceMotion ? .opacity : .offset(y: -8).combined(with: .opacity))
            }
            card
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .padding(.top, renderMode ? 0 : 4)
        .animation(.easeOut(duration: 0.25), value: data.polish.isReviewing)
    }

    // MARK: Toolbar

    /// "Hold [⌥ right] to dictate here".
    private var hint: some View {
        HStack(spacing: 5) {
            Image(systemName: "mic.fill").font(.system(size: 9.5, weight: .bold)).foregroundStyle(p.accent)
            Text("Hold").font(HubFont.subheadlineMedium).foregroundStyle(p.text2)
            KeyCap(data.triggerKey, detail: data.triggerSide, compact: true)
            Text("to dictate here").font(HubFont.subheadlineMedium).foregroundStyle(p.text2)
        }
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(Capsule().fill(p.accentWash.opacity(0.7)))
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Hold \(data.triggerSide.map { "the \($0) " } ?? "")Option key to dictate into this note")
    }

    @ViewBuilder
    private var trailingItems: some View {
        let busy = data.polish == .running || review != nil
        Text(HubFormat.words(review.map { ScratchpadText.words($0.polished) } ?? data.words))
            .font(HubFont.subheadlineMedium)
            .monospacedDigit()
            .foregroundStyle(p.text3)
            .fixedSize()
            .padding(.trailing, 4)
        Button(action: actions.copy) { Image(systemName: "doc.on.doc") }
            .buttonStyle(.hubIcon)
            .keyboardShortcut("c", modifiers: [.command, .shift])
            .help("Copy the whole note (Shift-Command-C)")
            .accessibilityLabel("Copy the note")
            .disabled(data.words == 0)
        Button(action: actions.insert) {
            HStack(spacing: 6) {
                if let target = data.target { AppIconView(bundleID: target.bundleID, size: 16) }
                Text(data.target.map { "Insert into \($0.name)" } ?? "Insert into an app")
            }
        }
        .buttonStyle(.hubBordered)
        .disabled(data.target == nil || data.words == 0 || busy)
        .help(data.target.map { "Switches to \($0.name) and pastes the note where its cursor is" }
              ?? "Use another app first, then Insert pastes the note there")
        polishButton
    }

    @ViewBuilder
    private var polishButton: some View {
        switch data.polish {
        case .running:
            Button {} label: {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small).tint(.white)
                    Text("Polishing")
                }
            }
            .buttonStyle(.hubProminent)
            .allowsHitTesting(false)
            .accessibilityLabel("Polishing")
        case .review:
            Button {} label: { HubButtonLabel("Polished", symbol: "sparkles") }
                .buttonStyle(.hubBordered)
                .disabled(true)
        default:
            Button(action: actions.polish) { HubButtonLabel("Polish", symbol: "sparkles") }
                .buttonStyle(.hubProminent)
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(data.words == 0)
                .help("One cleanup call rewrites the note; you review each change (Shift-Command-P)")
        }
    }

    // MARK: Review bar

    private func reviewBar(_ review: NotePolishReview) -> some View {
        HStack(spacing: 10) {
            IconTile("sparkles", tile: .coral, size: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text("Polished. Keep it?").font(HubFont.headline).foregroundStyle(p.text)
                NoteDiffLegend(review: review)
            }
            Spacer(minLength: 8)
            Button("Discard", action: actions.discard)
                .buttonStyle(.hub(.bordered, compact: true))
                .keyboardShortcut(.cancelAction)
                .help("Keeps the note as it was (Escape)")
            Button(action: actions.keep) { HubButtonLabel("Keep polished", symbol: "checkmark", shortcut: "⌘↩") }
                .buttonStyle(.hub(.prominent, compact: true))
                .keyboardShortcut(.return, modifiers: .command)
                .help("Replaces the note with the polished text. Undo brings the original back")
        }
        .padding(.horizontal, 14)
        .frame(height: 56)
        .background(WarmCardBackground(radius: HubRadius.well))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Polished. Keep it?")
    }

    // MARK: The note

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            if review != nil {
                HStack(alignment: .center, spacing: 12) {
                    Text(title.isEmpty ? data.titlePlaceholder : title)
                        .font(Self.titleFont)
                        .foregroundStyle(p.text)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    HubSegmented("Show", selection: $reviewView,
                                 segments: NoteReviewView.allCases.map { HubSegment($0, $0.title) })
                }
                HubDivider().padding(.vertical, 12)
            } else {
                titleField
                meta.padding(.top, 6)
                HubDivider().padding(.vertical, 14)
            }
            ZStack(alignment: .topLeading) {
                editor
                    .opacity(review == nil ? 1 : 0)
                    .allowsHitTesting(review == nil)
                    .accessibilityHidden(review != nil)
                if let review { diff(review) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            well.padding(.top, 12)
        }
        .padding(.horizontal, 32)
        .padding(.top, review == nil ? 26 : 20)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(CardBackground())
    }

    static var titleFont: Font { .system(size: 20, weight: .bold, design: .rounded) }

    @ViewBuilder
    private var titleField: some View {
        if renderMode {
            Text(title.isEmpty ? data.titlePlaceholder : title)
                .font(Self.titleFont)
                .foregroundStyle(title.isEmpty ? p.text3 : p.text)
                .lineLimit(1)
        } else {
            TextField("Title", text: $title, prompt: Text(data.titlePlaceholder).foregroundStyle(p.text3))
                .textFieldStyle(.plain)
                .font(Self.titleFont)
                .foregroundStyle(p.text)
                .accessibilityLabel("Title")
        }
    }

    private var meta: some View {
        HStack(spacing: 6) {
            Text(ScratchpadText.editorTime(data.created, now: data.now))
            Text("·")
            switch data.save {
            case .saved: Text("Saved on this Mac")
            case .saving: Text("Saving…")
            case .failed(let reason):
                Label("Not saved: \(reason)", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(p.danger)
            }
        }
        .font(HubFont.subheadline)
        .foregroundStyle(p.text3)
        .lineLimit(1)
    }

    @ViewBuilder
    private func diff(_ review: NotePolishReview) -> some View {
        let paragraphs = NoteDiffLayout.paragraphs(review, view: reviewView)
        let paragraphViews = VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, paragraph in
                Text(p.noteDiff(paragraph, size: 14))
                    .font(.system(size: 14))
                    .lineSpacing(5)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel(reviewView == .changes ? NoteDiffLayout.spoken(paragraph)
                                        : paragraph.map(\.text).joined())
            }
        }
        if renderMode {
            paragraphViews
        } else {
            ScrollView(.vertical) { paragraphViews }.scrollIndicators(.automatic)
        }
    }

    // MARK: The well

    private var well: some View {
        HStack(spacing: 8) {
            wellContent
            Spacer(minLength: 0)
        }
        .font(HubFont.subheadline)
        .foregroundStyle(p.text3)
        .lineLimit(2)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(minHeight: 34)
        .background(WellBackground(radius: 10))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var wellContent: some View {
        if let message = data.message {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 10, weight: .bold)).foregroundStyle(p.good)
            Text(message)
        } else {
            switch data.polish {
            case .review(let review):
                Image(systemName: "bolt.fill").font(.system(size: 10, weight: .bold))
                Text(review.costLine).monospacedDigit()
            case .running:
                ProgressView().controlSize(.mini)
                Text("Polishing with one cleanup call. Keep writing; the review compares against this version.")
            case .unchanged:
                Image(systemName: "checkmark.circle.fill").font(.system(size: 10, weight: .bold)).foregroundStyle(p.good)
                Text("Polish found nothing to change. The note reads well as it is.")
            case .failed(let reason):
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10, weight: .bold)).foregroundStyle(p.warn)
                Text(reason).foregroundStyle(p.warnText)
            case .idle:
                Image(systemName: "sparkles").font(.system(size: 10, weight: .bold)).foregroundStyle(p.peachMark)
                Text((data.dictatedStyle.map { "Dictated with \($0) cleanup. " } ?? "")
                     + "Polish tightens the wording and shows each change first.")
            }
        }
    }
}

/// The note text as drawn in renders, with the insertion point at the end: paragraphs 10 apart, 14 regular with
/// line spacing 5 (DESIGN 3, "Note body").
public struct NoteBodyStandIn: View {
    @Environment(\.hubPalette) private var p
    let text: String

    public init(text: String) {
        self.text = text
    }

    public var body: some View {
        let paragraphs = text.split(separator: "\n").map(String.init)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(paragraphs.enumerated()), id: \.offset) { index, paragraph in
                Text(line(paragraph, caret: index == paragraphs.count - 1))
                    .font(.system(size: 14))
                    .lineSpacing(5)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func line(_ text: String, caret: Bool) -> AttributedString {
        var out = AttributedString(text)
        out.foregroundColor = p.text
        if caret {
            var mark = AttributedString(" \u{258F}")
            mark.foregroundColor = p.accent
            mark.font = .system(size: 17, weight: .regular)
            out += mark
        }
        return out
    }
}

/// The note editor drawn as its own window for renders: the canvas, the rounded window edge and the content.
public struct NoteEditorRenderWindow<Content: View>: View {
    @Environment(\.hubPalette) private var p
    let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: HubRadius.window, style: .continuous)
        ZStack(alignment: .topLeading) {
            HubCanvas()
            content
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(p.isDark ? Color.white.opacity(0.16) : Color.black.opacity(0.14), lineWidth: 1))
    }
}
