import SwiftUI

/// The Hub window's content in the app (DESIGN 7, 8.6): a `NavigationSplitView` with the sidebar (the same rows
/// the renders draw) and the selected page on the warm canvas. The app supplies each page through `page`, so stateful screens can bind
/// stores while the views stay value driven.
///
/// Keyboard: Command-1 to Command-8 switch pages, Command-comma opens Settings, Command-F and Command-K focus the
/// page's search.
public struct HubShell<Page: View>: View {
    @Bindable var model: HubModel
    let sidebar: HubSidebarData
    let onProblem: (HubRoute) -> Void
    let page: (HubSection) -> Page

    public init(model: HubModel, sidebar: HubSidebarData, onProblem: @escaping (HubRoute) -> Void,
                @ViewBuilder page: @escaping (HubSection) -> Page) {
        self.model = model
        self.sidebar = sidebar
        self.onProblem = onProblem
        self.page = page
    }

    public var body: some View {
        NavigationSplitView(columnVisibility: $model.columnVisibility) {
            HubSidebarList(selection: $model.selection, data: sidebar, onProblem: { model.open($0); onProblem($0) })
                .navigationSplitViewColumnWidth(min: 220, ideal: HubLayout.sidebarWidth, max: 300)
        } detail: {
            page(model.selection)
                .id(model.selection)
                .transition(.opacity)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(HubCanvas().ignoresSafeArea())
        }
        .environment(\.hubSearchFocusToken, model.searchFocusToken)
        .background { shortcuts }
        .containerBackground(for: .window) { HubCanvas() }
        .hubTheme()
    }

    /// Invisible buttons that carry the page shortcuts while the window is key.
    private var shortcuts: some View {
        ZStack {
            ForEach(HubSection.allCases) { section in
                Button(section.title) { withAnimation(.easeOut(duration: 0.2)) { model.selection = section } }
                    .keyboardShortcut(KeyEquivalent(section.shortcutKey), modifiers: .command)
            }
            Button("Find") { model.requestSearchFocus() }.keyboardShortcut("f", modifiers: .command)
            Button("Search") { model.requestSearchFocus() }.keyboardShortcut("k", modifiers: .command)
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A Hub window drawn into an image (yapnip-render): the canvas, the drawn sidebar panel and the page, at a fixed
/// window size, with the window's rounded edge. Everything AppKit would draw is drawn here instead.
public struct HubRenderWindow<Page: View>: View {
    let selection: HubSection
    let sidebar: HubSidebarData
    let size: CGSize
    let page: Page

    public init(selection: HubSection, sidebar: HubSidebarData, size: CGSize = HubLayout.defaultWindow,
                @ViewBuilder page: () -> Page) {
        self.selection = selection
        self.sidebar = sidebar
        self.size = size
        self.page = page()
    }

    public var body: some View {
        RenderWindowBody(selection: selection, sidebar: sidebar, size: size, page: page)
            .environment(\.hubRenderMode, true)
            .hubTheme()
    }
}

private struct RenderWindowBody<Page: View>: View {
    @Environment(\.hubPalette) private var p
    let selection: HubSection
    let sidebar: HubSidebarData
    let size: CGSize
    let page: Page

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: HubRadius.window, style: .continuous)
        ZStack(alignment: .topLeading) {
            HubCanvas()
            HStack(spacing: 0) {
                HubSidebarStatic(selection: selection, data: sidebar)
                    .padding(HubLayout.sidebarInset)
                    .frame(width: HubLayout.sidebarWidth)
                page.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(shape)
        .overlay(shape.strokeBorder(p.isDark ? Color.white.opacity(0.16) : Color.black.opacity(0.14), lineWidth: 1))
    }
}
