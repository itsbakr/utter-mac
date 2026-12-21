import SwiftUI

/// A page's toolbar search: the text it filters with and the prompt.
public struct HubPageSearch {
    public var text: Binding<String>
    public var prompt: String

    public init(text: Binding<String>, prompt: String) {
        self.text = text
        self.prompt = prompt
    }
}

private struct HubSearchFocusTokenKey: EnvironmentKey {
    static let defaultValue = 0
}

extension EnvironmentValues {
    /// Bumped by Command-F and Command-K; the page's toolbar search takes focus when it changes.
    public var hubSearchFocusToken: Int {
        get { self[HubSearchFocusTokenKey.self] }
        set { self[HubSearchFocusTokenKey.self] = newValue }
    }
}

extension View {
    /// Makes this view a Hub page (DESIGN 8.7): in the app, the window toolbar shows the title with the inline
    /// large display, the subtitle, the page's toolbar items and the system search field; the content sits in
    /// the page margins inside a scroll view pinned to the top, with `hubViewport` set to the visible size. In
    /// renders the toolbar row is drawn above the content instead.
    ///
    /// `scrolls: false` is for pages that fill the window and scroll inside their own cards (History).
    public func hubPage<Toolbar: View>(_ title: String, subtitle: String, search: HubPageSearch? = nil, scrolls: Bool = true,
                                       @ViewBuilder toolbar: () -> Toolbar) -> some View {
        HubPageChrome(title: title, subtitle: subtitle, search: search, scrolls: scrolls, toolbar: toolbar(), content: self)
    }

    public func hubPage(_ title: String, subtitle: String, search: HubPageSearch? = nil, scrolls: Bool = true) -> some View {
        hubPage(title, subtitle: subtitle, search: search, scrolls: scrolls) { EmptyView() }
    }
}

private struct HubPageChrome<Toolbar: View, Content: View>: View {
    @Environment(\.hubRenderMode) private var renderMode
    let title: String
    let subtitle: String
    let search: HubPageSearch?
    let scrolls: Bool
    let toolbar: Toolbar
    let content: Content

    var body: some View {
        if renderMode {
            VStack(alignment: .leading, spacing: 0) {
                ToolbarRow(title: title, subtitle: subtitle) {
                    toolbar
                    if let search { ToolbarSearchStandIn(text: search.text, prompt: search.prompt, shortcut: "⌘F") }
                }
                HubPageBody(scrolls: false) { content }
            }
        } else {
            HubPageBody(scrolls: scrolls) { content }
                .navigationTitle(title)
                .navigationSubtitle(subtitle)
                .toolbarTitleDisplayMode(.inlineLarge)
                .toolbar {
                    ToolbarItemGroup(placement: .primaryAction) { toolbar }
                }
                .modifier(PageSearchModifier(search: search))
        }
    }
}

/// The system toolbar search field, focused by Command-F and Command-K.
private struct PageSearchModifier: ViewModifier {
    @Environment(\.hubSearchFocusToken) private var focusToken
    @FocusState private var focused: Bool
    let search: HubPageSearch?

    func body(content: Content) -> some View {
        if let search {
            content
                .searchable(text: search.text, placement: .toolbar, prompt: Text(search.prompt))
                .searchFocused($focused)
                .onChange(of: focusToken) { focused = true }
        } else {
            content
        }
    }
}

/// The page content area: margins (28 leading, 24 trailing, 14 top, 24 bottom), pinned to the top, filling at
/// least the visible height so flexible cards can fill the window. Sets `hubViewport`.
struct HubPageBody<Content: View>: View {
    @Environment(\.hubRenderMode) private var renderMode
    let scrolls: Bool
    let content: Content

    init(scrolls: Bool, @ViewBuilder content: () -> Content) {
        self.scrolls = scrolls
        self.content = content()
    }

    var body: some View {
        GeometryReader { geo in
            let viewport = HubViewport(width: max(0, geo.size.width - HubLayout.leadingMargin - HubLayout.trailingMargin),
                                       height: max(0, geo.size.height - HubLayout.contentTop - HubLayout.bottomMargin))
            if scrolls && !renderMode {
                ScrollView(.vertical) {
                    padded.frame(minHeight: geo.size.height, alignment: .top)
                }
                .scrollBounceBehavior(.basedOnSize)
                .environment(\.hubViewport, viewport)
            } else {
                padded
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
                    .environment(\.hubViewport, viewport)
            }
        }
    }

    private var padded: some View {
        content
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(.leading, HubLayout.leadingMargin)
            .padding(.trailing, HubLayout.trailingMargin)
            .padding(.top, HubLayout.contentTop)
            .padding(.bottom, HubLayout.bottomMargin)
    }
}

/// The drawn toolbar row for renders: the title block on the leading edge, controls trailing (12 top, 44 high).
public struct ToolbarRow<Trailing: View>: View {
    @Environment(\.hubPalette) private var p
    let title: String
    let subtitle: String
    let trailing: Trailing

    public init(title: String, subtitle: String, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing()
    }

    public var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(HubFont.title).foregroundStyle(p.text).lineLimit(1)
                Text(subtitle).font(HubFont.subheadlineMedium).foregroundStyle(p.text3).lineLimit(1)
            }
            Spacer(minLength: 12)
            trailing
        }
        .frame(height: HubLayout.toolbarHeight)
        .padding(.top, HubLayout.toolbarTop)
        .padding(.leading, HubLayout.leadingMargin)
        .padding(.trailing, HubLayout.trailingMargin)
    }
}
