import SwiftUI

/// Recents (DESIGN 8.18, 10.10): pinned notes first, then the newest. A click opens the note in its own window;
/// the context menu pins, copies and deletes (with Undo for 10 seconds). The list scrolls inside the card, and in
/// renders a list cut by the card fades out.
struct ScratchpadRecentsCard: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubRenderMode) private var renderMode
    let data: ScratchpadPageData
    let actions: ScratchpadActions

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CardHeader("Recents", symbol: "clock.fill", tile: .teal) {
                if data.totalNotes > 0 {
                    Text(caption).font(HubFont.subheadlineMedium).foregroundStyle(p.text3).monospacedDigit()
                }
            }
            .padding(.bottom, 10)
            if data.notes.isEmpty {
                emptyState
            } else if renderMode {
                OverflowFade { rows }
            } else {
                ScrollView(.vertical) { rows }
                    .scrollIndicators(.automatic)
                    .scrollBounceBehavior(.basedOnSize)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(CardBackground())
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Recents")
    }

    private var caption: String {
        if !data.query.isEmpty { return HubFormat.count(data.notes.count, "match", "matches") }
        return data.notes.contains(where: \.pinned) ? "Pinned, then newest" : "Newest first"
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(Array(data.notes.enumerated()), id: \.element.id) { index, note in
                ScratchpadNoteRowView(note: note, now: data.now, selected: note.id == data.selectedID, actions: actions)
                    // Hairlines sit on the row edge and take no height, so six notes fit the card at the default size
                    .overlay(alignment: .bottom) {
                        if index < data.notes.count - 1, note.id != data.selectedID,
                           data.notes[index + 1].id != data.selectedID {
                            RowSeparator(leadingInset: 52).offset(y: 0.5)
                        }
                    }
            }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        let searching = !data.query.isEmpty
        VStack(spacing: 10) {
            Spacer(minLength: 0)
            if searching {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(p.text3)
            } else {
                // The sheet on a lilac-to-peach glow that fades out well inside its frame (DESIGN 8.12)
                ScratchpadSheetGlyph(size: 1.5)
                    .padding(28)
                    .background {
                        RadialGradient(colors: [HubBrand.lilac.opacity(p.isDark ? 0.20 : 0.30),
                                                HubBrand.peach.opacity(p.isDark ? 0.07 : 0.14), .clear],
                                       center: .center, startRadius: 0, endRadius: 80)
                            .frame(width: 200, height: 200)
                            .allowsHitTesting(false)
                    }
            }
            Text(searching ? "No notes match \u{201C}\(data.query)\u{201D}" : "No notes yet")
                .font(HubFont.title3)
                .foregroundStyle(p.text)
                .multilineTextAlignment(.center)
                .padding(.top, 4)
            Text(searching ? "Search looks at every word of the titles and the text."
                 : "Start a note, hold the trigger key and talk. It saves as you go.")
                .font(HubFont.callout)
                .foregroundStyle(p.text2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
            if !searching {
                Button(action: actions.newNote) { HubButtonLabel("Start new note", symbol: "square.and.pencil") }
                    .buttonStyle(.hubBordered)
                    .padding(.top, 6)
                if let keys = data.shortcutKeys {
                    HStack(spacing: 5) {
                        Text("Or press").font(HubFont.subheadline).foregroundStyle(p.text3)
                        KeyCombo(keys)
                        Text("anywhere").font(HubFont.subheadline).foregroundStyle(p.text3)
                    }
                    .padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
    }
}

/// A note row: a tilted paper sheet, the title with its tags and time, one line of preview and the words. Tags
/// drop before the title truncates.
struct ScratchpadNoteRowView: View {
    @Environment(\.hubPalette) private var p
    let note: ScratchpadNoteRow
    let now: Date
    let selected: Bool
    let actions: ScratchpadActions
    @State private var hovered = false

    var body: some View {
        Button { actions.open(note.id) } label: {
            HStack(alignment: .top, spacing: 12) {
                ScratchpadSheetGlyph()
                VStack(alignment: .leading, spacing: 3) {
                    titleLine
                    Text(note.preview.isEmpty ? "No text yet" : note.preview)
                        .font(HubFont.callout)
                        .foregroundStyle(note.preview.isEmpty ? p.text3 : p.text2)
                        .lineSpacing(1.5)
                        .lineLimit(1)
                    Text(HubFormat.words(note.words))
                        .font(HubFont.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(p.text3)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if hovered && !selected {
                    RoundedRectangle(cornerRadius: HubRadius.row, style: .continuous).fill(p.neutralWash.opacity(0.6))
                }
            }
            .hubRowSelection(selected)
        }
        .buttonStyle(.hubPlain)
        .onHover { hovered = $0 }
        .contextMenu {
            Button("Open") { actions.open(note.id) }
            Button(note.pinned ? "Unpin" : "Pin to the top") { actions.setPinned(note.id, !note.pinned) }
            Button("Copy the note") { actions.copy(note.id) }
            Divider()
            Button("Delete", role: .destructive) { actions.delete(note.id) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ScratchpadText.rowLabel(note, now: now))
        .accessibilityHint("Opens the note")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: note.pinned ? "Unpin" : "Pin") { actions.setPinned(note.id, !note.pinned) }
        .accessibilityAction(named: "Copy") { actions.copy(note.id) }
        .accessibilityAction(named: "Delete") { actions.delete(note.id) }
    }

    private var time: some View {
        Text(ScratchpadText.rowTime(note.updatedAt, now: now))
            .font(HubFont.subheadline)
            .monospacedDigit()
            .foregroundStyle(p.text3)
            .fixedSize()
    }

    private var title: some View {
        HStack(spacing: 5) {
            if note.pinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(p.accent)
                    .rotationEffect(.degrees(40))
                    .accessibilityHidden(true)
            }
            Text(note.title).font(HubFont.headline).foregroundStyle(p.text)
        }
    }

    private var titleLine: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                title.fixedSize()
                tags
                Spacer(minLength: 8)
                time
            }
            HStack(spacing: 6) {
                title.fixedSize()
                if note.polished {
                    Image(systemName: "sparkles").font(.system(size: 9, weight: .bold)).foregroundStyle(p.accent)
                }
                Spacer(minLength: 8)
                time
            }
            HStack(spacing: 6) {
                title.lineLimit(1)
                Spacer(minLength: 8)
                time
            }
        }
    }

    @ViewBuilder
    private var tags: some View {
        if note.polished { HubTag("Polished", symbol: "sparkles", tone: .accent) }
        if note.openTodos >= 2 { HubTag("\(note.openTodos) to-dos", symbol: "checklist") }
        if let app = note.sentTo { HubTag("Sent to \(app)", symbol: "checkmark", tone: .good) }
    }
}

/// A tiny paper sheet, tilted 3 degrees: white with a teal rule and three lines (DESIGN 8.18).
struct ScratchpadSheetGlyph: View {
    @Environment(\.hubPalette) private var p
    var size: CGFloat = 1

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(p.isDark ? Color(hex: 0x332D3C) : Color.white)
                .shadow(color: p.shadowNear, radius: 1, y: 1)
            RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(p.hairline, lineWidth: 1)
            VStack(alignment: .leading, spacing: 3) {
                Capsule().fill(HubTile.teal.bottom.opacity(0.8)).frame(width: 14, height: 3)
                ForEach([1.0, 0.8, 0.9], id: \.self) { width in
                    Capsule().fill(p.text3.opacity(0.28)).frame(width: 18 * width, height: 2)
                }
            }
            .padding(6)
        }
        .frame(width: 30, height: 36)
        .rotationEffect(.degrees(-3))
        .scaleEffect(size)
        .frame(width: 30 * size, height: 36 * size)
        .accessibilityHidden(true)
    }
}
