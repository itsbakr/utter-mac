import SwiftUI
import UtterCore

/// "How Yapnip uses them" (DESIGN 10.4): the three places a word goes, with live figures. The Whisper prompt meter
/// counts the characters the prompt uses now, from the pipeline's own code. Short cards drop the second lines.
struct DictionaryPathsCard: View {
    @Environment(\.hubPalette) private var p
    let promptCharacters: Int
    let promptLimit: Int
    let spellings: Int
    let fixes: Int?
    let glossaryLimit: Int

    var body: some View {
        ViewThatFits(in: .vertical) {
            content(compact: false)
            content(compact: true)
            CardHeader("How \(AppIdentity.name) uses them", symbol: "point.3.connected.trianglepath.dotted", tile: .violet)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(CardBackground())
        .accessibilityElement(children: .contain)
    }

    private func content(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            CardHeader("How \(AppIdentity.name) uses them", symbol: "point.3.connected.trianglepath.dotted", tile: .violet)
            VStack(alignment: .leading, spacing: compact ? 10 : 12) {
                path("waveform", .blue, "Whisper prompt", "Top words, starred first", compact: compact) {
                    VStack(alignment: .leading, spacing: 4) {
                        HubMeter(promptLimit > 0 ? Double(promptCharacters) / Double(promptLimit) : 0, height: 5,
                                 color: p.seriesWhisper)
                            .accessibilityLabel("Whisper prompt characters")
                        Text("\(promptCharacters.formatted()) of \(promptLimit.formatted()) characters")
                            .font(HubFont.footnote).monospacedDigit().foregroundStyle(p.text3)
                    }
                }
                path("arrow.triangle.swap", .mint, "Heard-as spellings", "Fixed before cleanup runs", compact: compact) {
                    Text(spellingsLine).font(HubFont.footnote).monospacedDigit().foregroundStyle(p.text3)
                }
                path("wand.and.stars", .coral, "Cleanup glossary", "Up to \(glossaryLimit.formatted()) words per take",
                     compact: compact) {
                    Text("Keeps names exactly as spelled").font(HubFont.footnote).foregroundStyle(p.text3)
                }
            }
            .padding(.top, compact ? 10 : 12)
        }
    }

    /// "14 spellings · 1 fix so far".
    private var spellingsLine: String {
        let base = HubFormat.count(spellings, "spelling", "spellings")
        guard let fixes else { return base }
        return "\(base) · \(HubFormat.count(fixes, "fix", "fixes")) so far"
    }

    private func path<Extra: View>(_ symbol: String, _ tile: HubTile, _ title: String, _ subtitle: String, compact: Bool,
                                   @ViewBuilder extra: () -> Extra) -> some View {
        HStack(alignment: .top, spacing: 10) {
            IconTile(symbol, tile: tile, size: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(HubFont.headline).foregroundStyle(p.text)
                if !compact {
                    Text(subtitle).font(HubFont.subheadline).foregroundStyle(p.text2)
                }
                extra().padding(.top, 2)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// "Bring your words" (DESIGN 10.4): Wispr Flow, a CSV file and a text file, each a row that opens the import.
/// Nothing is added before the review sheet.
struct DictionaryImportSourcesCard: View {
    @Environment(\.hubPalette) private var p
    let wisprFlowFound: Bool
    let enabled: Bool
    let onWisprFlow: () -> Void
    let onFile: (DictionaryFileKind) -> Void

    static let wisprFlowBundleID = "com.electron.wispr-flow"

    var body: some View {
        // Short cards drop the caption, then the row details
        ViewThatFits(in: .vertical) {
            content(caption: true, compact: false)
            content(caption: false, compact: false)
            content(caption: false, compact: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(CardBackground())
        .accessibilityElement(children: .contain)
    }

    private func content(caption: Bool, compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            CardHeader("Bring your words", symbol: "square.and.arrow.down", tile: .blue)
            if caption {
                Text("You review every word before it is added.")
                    .font(HubFont.subheadline).foregroundStyle(p.text3)
                    .padding(.top, 8)
            }
            VStack(spacing: 0) {
                SourceRow(title: "Wispr Flow", detail: wisprFlowFound ? "Its dictionary and spellings" : "Not found on this Mac",
                          compact: compact, enabled: enabled && wisprFlowFound, action: onWisprFlow) {
                    WisprFlowIcon()
                }
                RowSeparator(leadingInset: 40)
                SourceRow(title: "CSV file", detail: "word, heard as", compact: compact, enabled: enabled) {
                    onFile(.csv)
                } icon: {
                    IconTile("tablecells.fill", tile: .mint, size: 26)
                }
                RowSeparator(leadingInset: 40)
                SourceRow(title: "Text file", detail: "One word per line", compact: compact, enabled: enabled) {
                    onFile(.text)
                } icon: {
                    IconTile("doc.plaintext.fill", tile: .slate, size: 26)
                }
            }
            .padding(.top, caption ? 8 : 4)
        }
    }
}

/// Wispr Flow's own icon when it is installed, else a neutral tile.
private struct WisprFlowIcon: View {
    var body: some View {
        if AppIconCache.name(bundleID: DictionaryImportSourcesCard.wisprFlowBundleID) != nil {
            AppIconView(bundleID: DictionaryImportSourcesCard.wisprFlowBundleID, size: 28)
        } else {
            IconTile("waveform", tile: .slate, size: 26)
        }
    }
}

private struct SourceRow<Icon: View>: View {
    @Environment(\.hubPalette) private var p
    let title: String
    let detail: String
    let compact: Bool
    let enabled: Bool
    let action: () -> Void
    let icon: Icon
    @State private var hovering = false

    init(title: String, detail: String, compact: Bool, enabled: Bool, action: @escaping () -> Void,
         @ViewBuilder icon: () -> Icon) {
        self.title = title
        self.detail = detail
        self.compact = compact
        self.enabled = enabled
        self.action = action
        self.icon = icon()
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                icon.frame(width: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(HubFont.headline).foregroundStyle(p.text)
                    if !compact {
                        Text(detail).font(HubFont.subheadline).foregroundStyle(p.text3).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.system(size: 9.5, weight: .bold)).foregroundStyle(p.text3)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, compact ? 6 : 8)
            .padding(.horizontal, 6)
            .background {
                RoundedRectangle(cornerRadius: HubRadius.row, style: .continuous)
                    .fill(p.neutralWash)
                    .opacity(hovering && enabled ? 1 : 0)
            }
            .padding(.horizontal, -6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.hubPlain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.55)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .accessibilityLabel("Import from \(title)")
        .accessibilityHint(detail)
    }
}
