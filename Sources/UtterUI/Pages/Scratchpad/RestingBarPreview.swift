import SwiftUI
import UtterCore

/// The resting bar as it shows on hover, in the compact form used inside Hub cards (DESIGN 8.20): a plate disc
/// with a white microphone, "Click to dictate", and with "Add to resting bar" on, a hairline and the New note
/// button. Pill ink in both appearances.
public struct RestingBarPreview: View {
    let newNote: Bool

    public init(newNote: Bool) {
        self.newNote = newNote
    }

    public var body: some View {
        HStack(spacing: 8) {
            ZStack {
                Circle().fill(LinearGradient(colors: [HubBrand.plateTop, HubBrand.plateMid], startPoint: .top, endPoint: .bottom))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.25), lineWidth: 0.75))
                Image(systemName: "mic.fill").font(.system(size: 10.5, weight: .bold)).foregroundStyle(.white)
            }
            .frame(width: 24, height: 24)
            Text("Click to dictate")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(HubPillInk.text)
                .fixedSize()
            if newNote {
                Rectangle().fill(Color.white.opacity(0.16)).frame(width: 1, height: 16)
                RestingBarNoteButton(action: {})
            }
        }
        .padding(.leading, 5)
        .padding(.trailing, newNote ? 6 : 14)
        .frame(height: 34)
        .hubPill()
        .animation(.easeOut(duration: 0.18), value: newNote)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(newNote ? "\(AppIdentity.name) bar with Click to dictate and New note" : "\(AppIdentity.name) bar with Click to dictate")
    }
}

/// The 22 pt round New note button on the resting bar (DESIGN 8.20). Used by the bar itself and its previews.
public struct RestingBarNoteButton: View {
    let action: () -> Void
    @State private var hovered = false

    public init(action: @escaping () -> Void) {
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: "square.and.pencil")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(HubPillInk.text)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.white.opacity(hovered ? 0.22 : 0.12)))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help("New Scratchpad note")
        .accessibilityLabel("New note")
    }
}
