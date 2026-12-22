import SwiftUI
import UtterCore

/// What the Styles page shows besides the stored rules.
public struct StylesPageData: Sendable {
    /// Takes per resolved style, all time (DESIGN 13); a rule counts toward its target style.
    public var styleCounts: [AppStyle: Int]
    /// Installed apps by bundle ID: cards show only their icons, and list them first.
    public var installed: Set<String>
    /// Display names of apps in rules, by bundle ID.
    public var appNames: [String: String]
    /// The app in front before Yapnip: "Add Conductor".
    public var lastApp: LastApp?
    /// The browser whose icon stands for sites.
    public var browserBundleID: String?

    public init(styleCounts: [AppStyle: Int], installed: Set<String>, appNames: [String: String] = [:], lastApp: LastApp?,
                browserBundleID: String? = nil) {
        self.styleCounts = styleCounts
        self.installed = installed
        self.appNames = appNames
        self.lastApp = lastApp
        self.browserBundleID = browserBundleID
    }
}

/// One of the user's rules: a style and an insertion method for an app, or a style for a site. Checked before
/// the built-in lists.
public struct StyleRule: Identifiable, Sendable, Equatable {
    public var target: StyleTarget
    /// nil follows the built-in lists.
    public var style: AppStyle?
    /// nil pastes; apps only.
    public var insertion: InsertionMethod?

    public var id: String { "\(target.kind == .app ? "app" : "site"):\(target.value)" }

    /// The rules in `settings`: style rules in their order, then apps with only an insertion method, by name.
    public static func rules(in settings: UtterCore.Settings, name: (String) -> String) -> [StyleRule] {
        var out: [StyleRule] = settings.styleOverrides.map { override in
            let app = override.match == .bundleID
            return StyleRule(target: StyleTarget(app ? .app : .site, override.value, name: app ? name(override.value) : override.value),
                             style: override.style, insertion: app ? settings.insertionOverrides[override.value] : nil)
        }
        let styled = Set(settings.styleOverrides.filter { $0.match == .bundleID }.map(\.value))
        let insertionOnly = settings.insertionOverrides.keys.filter { !styled.contains($0) }
            .map { StyleRule(target: StyleTarget(.app, $0, name: name($0)), style: nil, insertion: settings.insertionOverrides[$0]) }
            .sorted { $0.target.name.localizedCaseInsensitiveCompare($1.target.name) == .orderedAscending }
        out += insertionOnly
        return out
    }

    /// The style the built-in lists give this app or site.
    public var automaticStyle: AppStyle {
        switch target.kind {
        case .app: StyleResolver.resolve(bundleID: target.value, domain: nil, windowTitle: nil, overrides: [])
        case .site: StyleResolver.resolve(bundleID: nil, domain: target.value, windowTitle: nil, overrides: [])
        }
    }
}

extension UtterCore.Settings {
    /// Sets or clears the style rule of an app or site.
    mutating func setStyle(_ style: AppStyle?, for target: StyleTarget) {
        let match: StyleOverride.Match = target.kind == .app ? .bundleID : .domain
        if let index = styleOverrides.firstIndex(where: { $0.match == match && $0.value == target.value }) {
            if let style { styleOverrides[index].style = style } else { styleOverrides.remove(at: index) }
        } else if let style {
            styleOverrides.append(StyleOverride(match: match, value: target.value, style: style))
        }
    }

    /// Removes every rule of an app or site.
    mutating func removeRules(for target: StyleTarget) {
        setStyle(nil, for: target)
        if target.kind == .app { insertionOverrides[target.value] = nil }
    }
}

/// Styles (DESIGN 8.17, 10.9): a card per style with what it writes and the apps that use it, then the user's own
/// rules with a style and an insertion method per app or site. The search filters both by app or site.
public struct StylesPage: View {
    @Environment(\.hubRenderMode) private var renderMode
    @Binding var settings: UtterCore.Settings
    let data: StylesPageData
    let search: HubPageSearch?
    @State private var addingSite = false

    public init(settings: Binding<UtterCore.Settings>, data: StylesPageData, search: HubPageSearch? = nil) {
        _settings = settings
        self.data = data
        self.search = search
    }

    private var query: String { search?.text.wrappedValue.trimmingCharacters(in: .whitespaces) ?? "" }

    private func name(_ bundleID: String) -> String {
        data.appNames[bundleID] ?? StyleCatalog.name(bundleID: bundleID) ?? bundleID
    }

    public var body: some View {
        let rules = StyleRule.rules(in: settings, name: name)
        StylesContent(settings: $settings, rules: rules, data: data, query: query, onAddSite: { addingSite = true })
            .hubPage("Styles", subtitle: subtitle(rules.count), search: search) { addRule(rules: rules) }
            .sheet(isPresented: $addingSite) {
                AddSiteSheet(onAdd: { addSite($0) }, onCancel: { addingSite = false }).hubTheme()
            }
    }

    private func subtitle(_ count: Int) -> String {
        count == 0 ? "How cleanup writes in each app"
            : "How cleanup writes in each app · \(HubFormat.count(count, "rule", "rules")) of your own"
    }

    @ViewBuilder
    private func addRule(rules: [StyleRule]) -> some View {
        let canAddLast = data.lastApp.map { last in !rules.contains { $0.target.kind == .app && $0.target.value == last.bundleID } } ?? false
        if renderMode {
            Button {} label: { HubButtonLabel("Add a rule", symbol: "plus") }.buttonStyle(.hubProminent)
        } else {
            Menu {
                if canAddLast, let last = data.lastApp {
                    Button("Add \(last.name)") { addApp(last) }
                }
                Button("Add a site…") { addingSite = true }
            } label: {
                HubButtonLabel("Add a rule", symbol: "plus")
            }
            .menuIndicator(.hidden)
            .help("A rule picks the style and the insertion method for one app or site")
        }
    }

    private func addApp(_ app: LastApp) {
        let target = StyleTarget(.app, app.bundleID, name: app.name)
        settings.setStyle(StyleResolver.resolve(bundleID: app.bundleID, domain: nil, windowTitle: nil, overrides: []), for: target)
    }

    private func addSite(_ text: String) {
        addingSite = false
        let domain = StyleCatalog.normalizedDomain(text)
        guard !domain.isEmpty, domain.contains(".") else { return }
        let target = StyleTarget(.site, domain, name: domain)
        guard !settings.styleOverrides.contains(where: { $0.match == .domain && $0.value == domain }) else { return }
        settings.setStyle(StyleResolver.resolve(bundleID: nil, domain: domain, windowTitle: nil, overrides: []), for: target)
    }
}

/// The cards and the rules, inside the page chrome so they read the visible size: short windows drop each card's
/// app line and the rules footer.
private struct StylesContent: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubViewport) private var viewport
    @Binding var settings: UtterCore.Settings
    let rules: [StyleRule]
    let data: StylesPageData
    let query: String
    let onAddSite: () -> Void

    var body: some View {
        let compact = viewport.height < 650
        let cards = StyleCatalog.order.map { StyleCardData(style: $0, rules: rules, data: data) }
            .filter { query.isEmpty || $0.matches(query) }
        let shownRules = rules.filter { query.isEmpty || $0.target.name.localizedCaseInsensitiveContains(query)
            || $0.target.value.localizedCaseInsensitiveContains(query) }
        VStack(spacing: 16) {
            if cards.isEmpty && shownRules.isEmpty {
                noMatches
            } else {
                if !cards.isEmpty {
                    VStack(spacing: 16) {
                        ForEach(Array(stride(from: 0, to: cards.count, by: 3)), id: \.self) { start in
                            HStack(alignment: .top, spacing: 16) {
                                ForEach(cards[start..<min(start + 3, cards.count)]) { card in
                                    StyleCard(card: card, compact: compact).frame(height: compact ? 166 : 192)
                                }
                                ForEach(0..<(3 - min(3, cards.count - start)), id: \.self) { _ in
                                    Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                                }
                            }
                        }
                    }
                }
                RulesCard(settings: $settings, rules: shownRules, totalRules: rules.count, data: data, compact: compact,
                          onAddSite: onAddSite)
            }
        }
    }

    private var noMatches: some View {
        VStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 22, weight: .semibold)).foregroundStyle(p.text3)
            Text("No apps or sites match \u{201C}\(query)\u{201D}").font(HubFont.title3).foregroundStyle(p.text)
            Text("Add a rule for it, and \(AppIdentity.name) writes there in the style you pick.").font(HubFont.callout)
                .foregroundStyle(p.text2)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
        .background(CardBackground(radius: HubRadius.card))
    }
}

/// One style card's content: the catalog with the user's rules applied.
struct StyleCardData: Identifiable {
    let style: AppStyle
    /// Apps and sites that use this style: rules first, then the built-in lists, installed apps before the rest.
    let targets: [StyleTarget]
    let fromRules: Set<String>
    let icons: [String]
    let hasSites: Bool
    /// The browser whose icon stands for sites, when no app icon shows.
    let browser: String?
    let takes: Int

    var id: AppStyle { style }

    init(style: AppStyle, rules: [StyleRule], data: StylesPageData) {
        self.style = style
        let moved = Set(rules.filter { $0.style != nil && $0.style != style }.map(\.target.value))
        let ruled = rules.filter { $0.style == style }.map(\.target)
        let builtIn = StyleCatalog.targets(for: style).filter { !moved.contains($0.value) && !ruled.contains($0) }
        // Installed apps first, then the user's rules, then the other apps, then sites
        let rank: (StyleTarget) -> Int = { target in
            target.kind == .site ? 3 : data.installed.contains(target.value) ? 0 : 2
        }
        let ranked = builtIn.map { ($0, rank($0)) } + ruled.map { ($0, 1) }
        targets = ranked.enumerated().sorted { a, b in
            a.element.1 != b.element.1 ? a.element.1 < b.element.1 : a.offset < b.offset
        }.map(\.element.0)
        fromRules = Set(ruled.map(\.value))
        icons = Array(targets.filter { $0.kind == .app && data.installed.contains($0.value) }.map(\.value).prefix(4))
        hasSites = targets.contains { $0.kind == .site }
        browser = data.browserBundleID.flatMap { data.installed.contains($0) ? $0 : nil }
        takes = data.styleCounts[style] ?? 0
    }

    /// "Cursor, Warp and 10 more"; Dev and AI adds "every app not listed"; Raw says when only rules use it.
    var usedIn: String {
        let names = targets.map(\.name)
        switch style {
        case .general:
            if names.isEmpty { return "Every app not listed" }
            let shown = names.count <= 2 ? names.joined(separator: ", ") : "\(names[0]), \(names[1]), \(names.count - 2) more"
            return "\(shown) and every app not listed"
        default:
            if names.isEmpty { return style == .raw ? "Only apps you pick in a rule" : "No apps yet" }
            let list = StyleCatalog.list(names)
            return !fromRules.isEmpty && fromRules.count == targets.count
                ? "\(list), by your \(fromRules.count == 1 ? "rule" : "rules")" : list
        }
    }

    func matches(_ query: String) -> Bool {
        StyleCatalog.name(style).localizedCaseInsensitiveContains(query)
            || targets.contains { $0.name.localizedCaseInsensitiveContains(query) || $0.value.localizedCaseInsensitiveContains(query) }
    }
}

/// A style card (DESIGN 8.17): header with tile and chip, the rule in one line, a sample well with a quote glyph,
/// the apps line over overlapping icons, and the take count.
private struct StyleCard: View {
    @Environment(\.hubPalette) private var p
    let card: StyleCardData
    let compact: Bool

    var body: some View {
        let style = card.style
        VStack(alignment: .leading, spacing: 0) {
            CardHeader(StyleCatalog.name(style), symbol: StyleCatalog.symbol(style), tile: StyleCatalog.tile(style)) {
                if let chip = StyleCatalog.chip(style) { HubChip(chip.text, tone: chip.tone) }
            }
            Text(StyleCatalog.summary(style)).font(HubFont.subheadline).foregroundStyle(p.text3).lineLimit(1)
                .padding(.top, 8)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(StyleCatalog.sample(style), id: \.self) { line in
                    Text(line)
                        .font(style == .code ? .system(size: 11.5, weight: .medium, design: .monospaced) : .system(size: 12, weight: .medium))
                        .foregroundStyle(p.text)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
            .background(WellBackground(radius: 10))
            .overlay(alignment: .topTrailing) {
                Image(systemName: "quote.closing").font(.system(size: 9, weight: .bold)).foregroundStyle(p.text3.opacity(0.5))
                    .padding(7)
                    .accessibilityHidden(true)
            }
            .padding(.top, 10)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Sample: " + StyleCatalog.sample(style).joined(separator: " "))
            Spacer(minLength: 10)
            if !compact {
                Text(card.usedIn).font(HubFont.subheadlineMedium).foregroundStyle(p.text2).lineLimit(1)
                    .padding(.bottom, 7)
            }
            HStack(spacing: 8) {
                if card.icons.isEmpty, card.hasSites, let browser = card.browser {
                    AppIconStack(bundleIDs: [browser], size: 22)
                } else if card.icons.isEmpty {
                    IconTile(card.hasSites ? "globe" : "app.dashed", tile: .slate, size: 22, glyph: 11)
                } else {
                    AppIconStack(bundleIDs: card.icons, size: 22)
                }
                Spacer(minLength: 4)
                Text(card.takes == 0 ? "No takes yet" : HubFormat.takes(card.takes))
                    .font(card.takes == 0 ? HubFont.subheadline : HubFont.subheadlineSemibold)
                    .monospacedDigit()
                    .foregroundStyle(card.takes == 0 ? p.text3 : p.text)
                    .fixedSize()
            }
        }
        .hubCard(padding: 16)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(StyleCatalog.name(style)), \(StyleCatalog.summary(style)). Used in \(card.usedIn). "
                            + (card.takes == 0 ? "No takes yet" : HubFormat.takes(card.takes)))
    }
}

/// The user's rules, checked before the built-in lists: app or site, a Style pop-up, an Insert by pop-up and an
/// overflow menu; Add the last app in the footer.
private struct RulesCard: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubRenderMode) private var renderMode
    @Binding var settings: UtterCore.Settings
    let rules: [StyleRule]
    let totalRules: Int
    let data: StylesPageData
    let compact: Bool
    let onAddSite: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CardHeader("Your rules", symbol: "slider.horizontal.3", tile: .rose) {
                Text("Checked before the lists above").font(HubFont.subheadlineMedium).foregroundStyle(p.text3)
            }
            if rules.isEmpty {
                Text(totalRules == 0 ? "No rules yet. Add one when an app needs a different style or insertion method."
                     : "No rules match the search.")
                    .font(HubFont.callout).foregroundStyle(p.text2)
                    .padding(.vertical, 16)
            } else {
                HStack(spacing: 0) {
                    header("App or site").frame(maxWidth: .infinity, alignment: .leading)
                    header("Style").frame(width: 190, alignment: .leading)
                    header("Insert by").frame(width: 190, alignment: .leading)
                        .help("Paste uses the clipboard and ⌘V, then restores it, and works almost everywhere. "
                              + "Accessibility sets the text directly and falls back to paste.")
                    Color.clear.frame(width: 28, height: 1)
                }
                .padding(.horizontal, 10)
                .padding(.top, 12)
                .padding(.bottom, 6)
                Rectangle().fill(p.hairline).frame(height: 1)
                ForEach(Array(rules.enumerated()), id: \.element.id) { index, rule in
                    if index > 0 { Rectangle().fill(p.hairline).frame(height: 1).padding(.leading, 46) }
                    row(rule)
                }
            }
            Spacer(minLength: 0)
            if !compact { footer.padding(.top, 10) }
        }
        .hubCard(padding: 16)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var footer: some View {
        let last = data.lastApp.flatMap { last in
            settings.styleOverrides.contains { $0.match == .bundleID && $0.value == last.bundleID }
                || settings.insertionOverrides[last.bundleID] != nil ? nil : last
        }
        return HStack(spacing: 10) {
            if let last {
                Button {
                    settings.setStyle(StyleResolver.resolve(bundleID: last.bundleID, domain: nil, windowTitle: nil, overrides: []),
                                      for: StyleTarget(.app, last.bundleID, name: last.name))
                } label: { HubButtonLabel("Add \(last.name)", symbol: "plus") }
                    .buttonStyle(.hub(.bordered, compact: true))
            }
            Button(action: onAddSite) { HubButtonLabel("Add a site", symbol: "globe") }
                .buttonStyle(.hub(.bordered, compact: true))
            Text(last == nil ? "Command Mode in a terminal inserts at the prompt."
                 : "The last app you used. Command Mode in a terminal inserts at the prompt.")
                .font(HubFont.subheadline).foregroundStyle(p.text3).lineLimit(1)
            Spacer(minLength: 0)
        }
    }

    private func header(_ text: String) -> some View {
        Text(text).font(HubFont.subheadlineSemibold).foregroundStyle(p.text3)
    }

    private func row(_ rule: StyleRule) -> some View {
        let automatic = rule.automaticStyle
        return HStack(spacing: 0) {
            HStack(spacing: 10) {
                Group {
                    if rule.target.kind == .app {
                        AppIconView(bundleID: rule.target.value, size: 26)
                    } else if let browser = data.browserBundleID {
                        AppIconView(bundleID: browser, size: 26)
                    } else {
                        IconTile("globe", tile: .blue, size: 26)
                    }
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text(rule.target.name).font(HubFont.bodyMedium).foregroundStyle(p.text).lineLimit(1)
                    Text(rule.target.kind == .app ? "App" : "Site, in any browser").font(HubFont.subheadline).foregroundStyle(p.text3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HubPopUp("Style for \(rule.target.name)", selection: Binding<AppStyle?>(
                get: { rule.style }, set: { settings.setStyle($0, for: rule.target) }),
                     options: [(nil, "Automatic, \(StyleCatalog.name(automatic))")]
                        + StyleCatalog.order.map { (Optional($0), StyleCatalog.name($0)) },
                     width: 172)
                .frame(width: 190, alignment: .leading)
            Group {
                if rule.target.kind == .app {
                    HubPopUp("Insert into \(rule.target.name) by", selection: Binding<InsertionMethod>(
                        get: { rule.insertion ?? .paste },
                        set: { settings.insertionOverrides[rule.target.value] = $0 == .paste ? nil : $0 }),
                             options: [(InsertionMethod.paste, "Paste"), (.accessibility, "Accessibility")], width: 172)
                } else {
                    Text("As the browser does").font(HubFont.callout).foregroundStyle(p.text3)
                        .help("Insertion is set per app; sites use their browser's method")
                }
            }
            .frame(width: 190, alignment: .leading)
            overflow(rule)
        }
        .padding(.horizontal, 10)
        .frame(height: 46)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(rule.target.name)
    }

    @ViewBuilder
    private func overflow(_ rule: StyleRule) -> some View {
        let label = Image(systemName: "ellipsis").font(.system(size: 11, weight: .bold)).foregroundStyle(p.text3)
            .frame(width: 28, height: 28)
        if renderMode {
            label
        } else {
            Menu {
                Button("Remove rule", role: .destructive) { settings.removeRules(for: rule.target) }
            } label: { label }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .frame(width: 28, height: 28)
                .help("More for \(rule.target.name)")
                .accessibilityLabel("More for \(rule.target.name)")
        }
    }
}

/// A site typed by hand: "linear.app" or a full address.
private struct AddSiteSheet: View {
    @Environment(\.hubPalette) private var p
    let onAdd: (String) -> Void
    let onCancel: () -> Void
    @State private var text = ""

    private var domain: String { StyleCatalog.normalizedDomain(text) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Add a site").font(HubFont.title3).foregroundStyle(p.text)
                Text("The rule applies in every browser, subdomains included. \(AppIdentity.name) reads the site only to pick the style.")
                    .font(HubFont.callout).foregroundStyle(p.text2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            TextField("Site", text: $text, prompt: Text("linear.app"))
                .textFieldStyle(.roundedBorder)
                .onSubmit { if domain.contains(".") { onAdd(text) } }
            HStack {
                Spacer()
                Button("Cancel", action: onCancel).buttonStyle(.hubBordered).keyboardShortcut(.cancelAction)
                Button("Add") { onAdd(text) }.buttonStyle(.hubProminent).keyboardShortcut(.defaultAction)
                    .disabled(!domain.contains("."))
            }
        }
        .padding(20)
        .frame(width: 400)
        .background(HubCanvas())
    }
}
