import SwiftUI

/// A capsule search field, 30 high, for searches inside a page (Scratchpad Recents, the History list). The
/// toolbar search of each page is the system `.searchable` field (`hubPage`); renders draw this field in its
/// place. In renders the field is drawn, since a text field cannot be drawn into an image.
public struct HubSearchField: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubRenderMode) private var renderMode
    @Binding var text: String
    let prompt: String
    let shortcut: String?
    let width: CGFloat?

    public init(text: Binding<String>, prompt: String, shortcut: String? = nil, width: CGFloat? = nil) {
        _text = text
        self.prompt = prompt
        self.shortcut = shortcut
        self.width = width
    }

    public var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(p.text3)
                .accessibilityHidden(true)
            if renderMode {
                Text(text.isEmpty ? prompt : text)
                    .font(HubFont.callout)
                    .foregroundStyle(text.isEmpty ? p.text3 : p.text)
                    .lineLimit(1)
                Spacer(minLength: 4)
            } else {
                TextField(prompt, text: $text)
                    .textFieldStyle(.plain)
                    .font(HubFont.callout)
                    .foregroundStyle(p.text)
                if !text.isEmpty {
                    Button { text = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(p.text3)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            if let shortcut, text.isEmpty { KeyCap(shortcut, compact: true) }
        }
        .padding(.leading, 11)
        .padding(.trailing, 6)
        .frame(width: width, height: 30)
        .background(ControlBackground(Capsule()))
    }
}

/// The drawn stand-in of the toolbar search field, for renders. It shows the page's search text, so a search
/// proof draws its query.
struct ToolbarSearchStandIn: View {
    let text: Binding<String>
    let prompt: String
    let shortcut: String

    var body: some View {
        HubSearchField(text: text, prompt: prompt, shortcut: shortcut, width: 270)
    }
}
