import SwiftUI
import UtterCore
import UtterUI

/// Every shared component on one sheet, in the current appearance, so a change to the theme can be checked at a
/// glance and screens can see what exists.
struct ComponentSheet: View {
    static let size = CGSize(width: 1180, height: 1240)

    @Environment(\.hubPalette) private var p
    let heatmap: Heatmap
    @State private var range = "all"
    @State private var on = true
    @State private var off = false
    @State private var style = AppStyle.general
    @State private var volume = 0.35

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Components").font(HubFont.title).foregroundStyle(p.text)
            HStack(alignment: .top, spacing: 16) {
                controls.frame(width: 360)
                cards.frame(width: 360)
                charts.frame(maxWidth: .infinity)
            }
            HStack(alignment: .top, spacing: 16) {
                LibraryHero(eyebrow: "Snippets", symbol: "text.badge.plus", headline: "The stuff you shouldn't have to re-type",
                            message: "Say a short trigger and \(AppIdentity.name) types the whole thing, word for word.",
                            caption: "Wispr Flow, CSV or JSON") {
                    Button {} label: { HubButtonLabel("Add new", symbol: "plus") }.buttonStyle(.hubProminent)
                    Button {} label: { HubButtonLabel("Import", symbol: "square.and.arrow.down", menu: true) }.buttonStyle(.hubBordered)
                } art: {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 10) {
                            SpokenChip("print checklist")
                            Image(systemName: "arrow.right").font(.system(size: 10, weight: .bold)).foregroundStyle(p.peachMark)
                            Text("Check the size and margins").font(HubFont.callout).foregroundStyle(p.text)
                                .padding(.horizontal, 10).frame(height: 28).background(ControlBackground(Capsule()))
                        }
                        HStack(spacing: 10) {
                            SpokenChip("club inbox")
                            Image(systemName: "arrow.right").font(.system(size: 10, weight: .bold)).foregroundStyle(p.peachMark)
                            Text(verbatim: "studio@example.org").font(HubFont.callout).foregroundStyle(p.text)
                                .padding(.horizontal, 10).frame(height: 28).background(ControlBackground(Capsule()))
                        }
                    }
                    .padding(18)
                }
                .frame(height: 184)
            }
            HStack(alignment: .top, spacing: 16) {
                HubEmptyState("Nothing here yet", message: "One or two sentences that say what lands here and how to start.",
                              primary: EmptyStateAction("Primary", symbol: "plus") {},
                              secondary: EmptyStateAction("Secondary", symbol: "square.and.arrow.down") {},
                              startersTitle: "Starters",
                              starters: [
                                EmptyStateStarter("Hold to talk", detail: "speak, let go", symbol: "hand.tap.fill", tile: .violet, keys: ["⌥"]),
                                EmptyStateStarter("Go hands-free", detail: "for long prompts", symbol: "lock.fill", tile: .coral, keys: ["⌥", "⌥"]),
                                EmptyStateStarter("Print checklist", detail: "print instructions", symbol: "checklist", tile: .amber) {},
                              ]) {
                    PlateMark(size: 64)
                }
                .frame(height: 420)
            }
        }
        .padding(28)
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        .background(HubCanvas())
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader("Buttons and controls")
            HStack(spacing: 8) {
                Button {} label: { HubButtonLabel("Polish", symbol: "sparkles", shortcut: "⇧⌘P") }.buttonStyle(.hubProminent)
                Button {} label: { HubButtonLabel("Copy", symbol: "doc.on.doc", shortcut: "⌘C") }.buttonStyle(.hubBordered)
            }
            HStack(spacing: 8) {
                Button {} label: { HubButtonLabel("Delete…") }.buttonStyle(.hubDanger)
                Button {} label: { Image(systemName: "ellipsis") }.buttonStyle(.hubIcon).accessibilityLabel("More")
                Button {} label: { HubButtonLabel("Compact", symbol: "plus") }.buttonStyle(.hub(.prominent, compact: true))
            }
            HubSegmented("Range", selection: $range, segments: [HubSegment("7", "7 days"), HubSegment("30", "30 days"),
                                                                 HubSegment("all", "All time")])
            HStack(spacing: 12) {
                HubSwitch("On", isOn: $on)
                HubSwitch("Off", isOn: $off)
                HubPopUp("Style", selection: $style, options: AppStyle.allCases.map { ($0, $0.displayName) }, width: 150)
            }
            HubSlider("Volume", value: $volume, in: 0...1).frame(width: 200)
            HubSearchField(text: .constant(""), prompt: "Search notes", shortcut: "⌘F")
            HStack(spacing: 6) {
                HubChip("Healthy", symbol: "checkmark", tone: .good)
                HubChip("★ Best", tone: .peach)
                HubChip("Lean mode", symbol: "leaf.fill", tone: .warn)
            }
            HStack(spacing: 6) {
                HubTag("AI chat", tone: .accent)
                HubTag("as spoken")
                HubTag("Fallback", symbol: "exclamationmark.triangle.fill", tone: .warn)
                ScopeChip("All", count: 64, selected: true) {}
                ScopeChip("Safari", selected: false) {} icon: { AppIconView(bundleID: "com.apple.Safari", size: 16) }
            }
            HStack(spacing: 10) {
                KeyCap("⌥", detail: "right")
                KeyCombo(["⌃", "⌥", "V"], compact: false)
                ShortcutLabel("Insert again", symbol: "arrow.uturn.left", keys: ["⌘", "↩"])
            }
            HStack(spacing: 8) {
                ForEach(HubTile.allCases, id: \.self) { tile in IconTile("star.fill", tile: tile, size: 26) }
            }
        }
    }

    private var cards: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader("Cards and rows")
            HubCard("Recent takes", symbol: "clock.fill", tile: .blue) {
                CardLink("All history") {}
            } content: {
                VStack(spacing: 0) {
                    HubListRow("Selected row", subtitle: "Safari · 3:00 PM", selected: true) {
                        AppIconView(bundleID: "com.apple.Safari", size: 26)
                    } trailing: { HubTag("as spoken") }
                    HubListRow("Plain row", subtitle: "Google Chrome · 12:45 PM") {
                        AppIconView(bundleID: "com.google.Chrome", size: 26)
                    } trailing: { EmptyView() }
                }
            }
            .frame(height: 170)
            HStack(spacing: 12) {
                MetricTile("Streak", value: "11", unit: "days", caption: "Your longest yet", symbol: "flame.fill", tile: .coral,
                           badge: "Best") {
                    MiniBars([3, 8, 5, 12, 2, 9], firstLabel: "9a", lastLabel: "4p")
                }
                VStack(alignment: .leading, spacing: 10) {
                    MetricStrip([MetricStripCell("Audio", value: "1m 21s", symbol: "waveform"),
                                 MetricStripCell("Words", value: "145")])
                    StatPair("Best day", value: "158 words", labelWidth: 70)
                    HubMeter(0.34, color: p.good)
                    HubMeter(0.002, color: p.warn)
                }
                .frame(maxWidth: .infinity)
            }
            .frame(height: 188)
            HStack(spacing: 8) {
                AppIconStack(bundleIDs: ["com.apple.Safari", "com.google.Chrome", "com.apple.mail"])
                SpokenChip("meeting link")
                PlateMark(size: 30)
            }
            HStack(spacing: 10) {
                HStack(spacing: 9) {
                    VoiceBars([0.4, 0.7, 0.55, 1, 0.8, 0.5, 0.9, 0.6, 0.35], barWidth: 3, gap: 2.5, height: 18, colors: HubBrand.voiceBar)
                    Text(verbatim: "0:07").font(.system(size: 12, weight: .semibold)).monospacedDigit().foregroundStyle(HubPillInk.text)
                }
                .padding(.horizontal, 15)
                .frame(height: 34)
                .hubPill()
                HStack(spacing: 6) {
                    Image(systemName: "wand.and.stars").font(.system(size: 11, weight: .semibold))
                    Text(verbatim: "Command").font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .frame(height: 34)
                .hubPill(command: true)
            }
        }
    }

    private var charts: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader("Charts")
            HStack(alignment: .top, spacing: 12) {
                SpeedGauge(value: 115, maxValue: 160, marker: 40)
                    .padding(.leading, 18)
                    .frame(width: 200, height: 130)
                CalendarHeatmap(heatmap: heatmap, cell: 22, gap: 3)
            }
            HeatmapLegend().frame(width: 380)
            HubBarChart([HubBarItem("Under 15 s", value: 455, valueLabel: "0.46 s"),
                         HubBarItem("15 to 40 s", value: 797, valueLabel: "0.80 s"),
                         HubBarItem("40 to 90 s", value: 1003, valueLabel: "1.00 s"),
                         HubBarItem("Over 90 s", value: 1250, valueLabel: "1.25 s", highlighted: true)],
                        title: "Latency by take length")
                .frame(height: 150)
            HubSparkline([820, 760, 900, 700, 980, 640, 810, 780, 760, 790, 810], title: "Daily median")
                .frame(height: 34)
            let parts = [BarPart("Whisper", value: 351, valueLabel: "0.35 s", color: p.seriesWhisper),
                         BarPart("Cleanup", value: 432, valueLabel: "0.43 s", color: p.seriesCleanup),
                         BarPart("Other", value: 130, valueLabel: "0.13 s", color: p.seriesOther)]
            SegmentedBar(parts, title: "Where a typical take spends it")
            ChartLegend(parts)
        }
    }
}
