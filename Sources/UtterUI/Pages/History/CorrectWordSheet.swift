import AppKit
import SwiftUI
import UtterCore

/// Correct a word of one take (Teach Yapnip, SPEC 9.6): the take's words as heard and as cleaned, and the
/// heard-as spelling and the word it should be, prefilled from the first replacement that looks like a misheard
/// word.
public struct TeachDraft: Identifiable, Sendable, Equatable {
    public var id: TakeID
    /// Every word of what Whisper heard, in order.
    public var heardSequence: [String]
    public var cleanedSequence: [String]
    public var heard: String
    public var term: String

    public init(id: TakeID, heard: String, cleaned: String, pair: TeachPair?) {
        self.id = id
        heardSequence = Self.words(heard)
        cleanedSequence = Self.words(cleaned)
        self.heard = pair?.heard ?? ""
        self.term = pair?.term ?? ""
    }

    init(_ detail: HistoryDetailData) {
        self.init(id: detail.id, heard: detail.spokenText ?? "", cleaned: detail.finalText ?? "", pair: detail.teachPair)
    }

    /// Words without the punctuation around them.
    static func words(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace)
            .map { $0.trimmingCharacters(in: .punctuationCharacters.union(.symbols)) }
            .filter { !$0.isEmpty }
    }

    /// Each word once, in order of first use, case-insensitively.
    static func unique(_ words: [String]) -> [String] {
        var seen = Set<String>()
        return words.filter { seen.insert($0.lowercased()).inserted }
    }

    /// The word after the first `phrase` in `sequence`, for "Use the phrase".
    static func nextWord(after phrase: String, in sequence: [String]) -> String? {
        let parts = phrase.lowercased().split(separator: " ").map(String.init)
        guard !parts.isEmpty, sequence.count > parts.count else { return nil }
        let lowered = sequence.map { $0.lowercased() }
        for start in 0...(lowered.count - parts.count) where Array(lowered[start..<start + parts.count]) == parts {
            let next = start + parts.count
            if next < sequence.count { return sequence[next] }
        }
        return nil
    }
}

/// What the sheet warns about before saving (FEATURES "Correct a word").
struct TeachCheck: Equatable {
    enum Problem: Equatable {
        /// The heard-as spelling is a dictionary word of its own.
        case heardIsTerm(String)
        case tooLong
    }

    enum Note: Equatable {
        /// A single everyday word would be replaced everywhere.
        case everydayWord(String)
        /// The spelling moves from another word.
        case movesFrom(String)
    }

    var problem: Problem?
    var notes: [Note]

    static func check(heard: String, term: String, terms: [String], owners: [String: String]) -> TeachCheck {
        let heard = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        let term = term.trimmingCharacters(in: .whitespacesAndNewlines)
        var check = TeachCheck(problem: nil, notes: [])
        if term.count > 60 { check.problem = .tooLong }
        guard !heard.isEmpty, heard.lowercased() != term.lowercased() else { return check }
        if let existing = terms.first(where: { $0.lowercased() == heard.lowercased() }) {
            check.problem = .heardIsTerm(existing)
        }
        if !heard.contains(" "), CommonWords.isCommon(heard) { check.notes.append(.everydayWord(heard)) }
        if let owner = owners[heard.lowercased()], owner.lowercased() != term.lowercased() {
            check.notes.append(.movesFrom(owner))
        }
        return check
    }
}

struct CorrectWordSheet: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.dismiss) private var dismiss
    let terms: [String]
    let owners: [String: String]
    let save: @MainActor (String, String?) -> String?
    let cleanAgain: (@MainActor () -> Void)?
    private let draft: TeachDraft
    @State private var heard: String
    @State private var term: String
    @State private var source: Source = .heard
    @State private var error: String?
    @State private var saved: String?

    enum Source: Hashable { case heard, cleaned }

    init(draft: TeachDraft, terms: [String], owners: [String: String], save: @escaping @MainActor (String, String?) -> String?,
         cleanAgain: (@MainActor () -> Void)?) {
        self.draft = draft
        self.terms = terms
        self.owners = owners
        self.save = save
        self.cleanAgain = cleanAgain
        _heard = State(initialValue: draft.heard)
        _term = State(initialValue: draft.term)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                IconTile("character.book.closed.fill", tile: .mint, size: 32, glyph: 15)
                VStack(alignment: .leading, spacing: 2) {
                    Eyebrow("Teach \(AppIdentity.name)", color: p.goodText)
                    Text(saved == nil ? "Correct a word" : "Added to your dictionary").font(HubFont.title3).foregroundStyle(p.text)
                }
            }
            if let saved {
                done(saved)
            } else {
                form
            }
        }
        .padding(22)
        .frame(width: 540)
        .background(p.card)
        .hubTheme()
    }

    // MARK: Form

    private var form: some View {
        let check = TeachCheck.check(heard: heard, term: term, terms: terms, owners: owners)
        return VStack(alignment: .leading, spacing: 14) {
            Text("Click what \(AppIdentity.name) heard. Shift-click adds the next word of a phrase.")
                .font(HubFont.callout).foregroundStyle(p.text2)
            HubSegmented("Words", selection: $source, segments: [
                HubSegment(.heard, "As heard"), HubSegment(.cleaned, "Cleaned"),
            ])
            ScrollView {
                WordFlow(spacing: 6) {
                    ForEach(TeachDraft.unique(source == .heard ? draft.heardSequence : draft.cleanedSequence), id: \.self) { word in
                        wordChip(word)
                    }
                }
                .padding(2)
            }
            .frame(maxHeight: 150)
            .background(WellBackground())

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("Heard as").font(HubFont.bodyMedium).foregroundStyle(p.text2).gridColumnAlignment(.trailing)
                    TextField("Heard as", text: $heard, prompt: Text("super base"))
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Heard as")
                }
                GridRow {
                    Text("Write it as").font(HubFont.bodyMedium).foregroundStyle(p.text2)
                    TextField("Write it as", text: $term, prompt: Text("Supabase"))
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Write it as")
                }
                if !suggestions.isEmpty {
                    GridRow {
                        Color.clear.frame(width: 1, height: 1)
                        HStack(spacing: 6) {
                            Text("In your dictionary:").font(HubFont.subheadline).foregroundStyle(p.text3)
                            ForEach(suggestions, id: \.self) { suggestion in
                                Button(suggestion) { term = suggestion }
                                    .buttonStyle(.plain)
                                    .font(HubFont.subheadlineSemibold)
                                    .foregroundStyle(p.accentStrong)
                            }
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                if let problem = check.problem { line(problemText(problem), symbol: "xmark.octagon.fill", color: p.danger) }
                ForEach(Array(check.notes.enumerated()), id: \.offset) { _, note in noteLine(note) }
                if let error { line(error, symbol: "exclamationmark.triangle.fill", color: p.warnText) }
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.hub(.bordered))
                Button("Add to dictionary") { submit() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.hub(.prominent))
                    .disabled(term.trimmingCharacters(in: .whitespaces).isEmpty || check.problem != nil)
            }
        }
    }

    private func wordChip(_ word: String) -> some View {
        let picked = heard.lowercased().split(separator: " ").contains(Substring(word.lowercased()))
        return Button {
            pick(word)
        } label: {
            Text(word)
                .font(HubFont.callout)
                .foregroundStyle(picked ? p.accentStrong : p.text)
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background {
                    if picked {
                        Capsule().fill(p.accentWash).overlay(Capsule().strokeBorder(p.accent.opacity(0.35), lineWidth: 1))
                    } else {
                        ControlBackground(Capsule())
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(picked ? .isSelected : [])
    }

    private var suggestions: [String] {
        let typed = term.trimmingCharacters(in: .whitespaces).lowercased()
        guard typed.count >= 2 else { return [] }
        return Array(terms.filter { $0.lowercased().hasPrefix(typed) && $0.lowercased() != typed }.prefix(4))
    }

    private func line(_ text: String, symbol: String, color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: symbol).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(color)
                .accessibilityHidden(true)
            Text(text).font(HubFont.subheadline).foregroundStyle(p.text2).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func noteLine(_ note: TeachCheck.Note) -> some View {
        switch note {
        case .everydayWord(let word):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                line("\u{201C}\(word)\u{201D} is an everyday word, so \(AppIdentity.name) would change it everywhere.",
                     symbol: "exclamationmark.triangle.fill", color: p.warnText)
                if let next = TeachDraft.nextWord(after: heard, in: draft.heardSequence) {
                    Button("Use the phrase") {
                        heard = "\(heard) \(next)"
                        if !term.lowercased().hasSuffix(next.lowercased()) { term = "\(term) \(next)" }
                    }
                    .buttonStyle(.hub(.bordered, compact: true))
                }
            }
        case .movesFrom(let owner):
            line("This spelling moves here from \u{201C}\(owner)\u{201D}.", symbol: "arrow.right.circle.fill", color: p.accent)
        }
    }

    private func problemText(_ problem: TeachCheck.Problem) -> String {
        switch problem {
        case .heardIsTerm(let word): "\u{201C}\(word)\u{201D} is already a dictionary word, so it can\u{2019}t be a heard-as spelling."
        case .tooLong: "A dictionary word has 60 characters at most."
        }
    }

    private func pick(_ word: String) {
        if NSEvent.modifierFlags.contains(.shift), !heard.isEmpty {
            heard += " " + word
        } else {
            heard = word
        }
        if term.isEmpty { term = word }
    }

    private func submit() {
        let cleanTerm = term.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanHeard = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        let heardAs = cleanHeard.isEmpty || cleanHeard.caseInsensitiveCompare(cleanTerm) == .orderedSame ? nil : cleanHeard
        if let problem = save(cleanTerm, heardAs) {
            error = problem
        } else {
            saved = cleanTerm
        }
    }

    // MARK: Done

    private func done(_ word: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(p.good).accessibilityHidden(true)
                Text("\u{201C}\(word)\u{201D} applies from your next take.").font(HubFont.body).foregroundStyle(p.text)
            }
            if cleanAgain != nil {
                Text("Clean this take again so it uses the new spelling?").font(HubFont.callout).foregroundStyle(p.text2)
            }
            HStack {
                Spacer()
                if let cleanAgain {
                    Button("Not now") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .buttonStyle(.hub(.bordered))
                    Button("Clean again") {
                        cleanAgain()
                        dismiss()
                    }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.hub(.prominent))
                } else {
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.hub(.prominent))
                }
            }
        }
    }
}

/// Lays words out in rows, wrapping when a row is full.
struct WordFlow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if !row.indices.isEmpty, row.width + spacing + size.width > width {
                rows.append(row)
                row = Row()
            }
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
        }
        if !row.indices.isEmpty { rows.append(row) }
        return rows
    }
}
