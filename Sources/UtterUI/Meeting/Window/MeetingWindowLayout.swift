import CoreGraphics
import SwiftUI

/// The meeting window's sizes and fixed metrics (NOTETAKER.md 7.2, SPEC 14.16). The window is a normal titled
/// window the app hosts, like the note editor: a 52 high unified toolbar row, then the content inset 12 from the
/// window's edges.
public enum MeetingWindowLayout {
    /// The header controls, one banner, the tabs with about a dozen transcript lines, and the Ask bar.
    public static let defaultSize = CGSize(width: 760, height: 680)
    /// The smallest size where the controls, one banner, a few lines of each tab and the Ask bar still fit
    /// (the `meeting-stopped-min` render checks it).
    public static let minimumSize = CGSize(width: 600, height: 520)

    /// The toolbar row, as the note editor draws it.
    static let toolbarHeight: CGFloat = 52
    /// The banner, the tabs, the tab card and the Ask bar sit this far from the window's edges.
    static let inset: CGFloat = 12
    /// The answers sheet above the Ask bar never grows past this; longer answers scroll inside it.
    static let answersMaxHeight: CGFloat = 300
    /// The skills menu above the Ask bar.
    static let skillsMaxHeight: CGFloat = 260
    /// Note title (DESIGN 3): the meeting's editable title.
    static var titleFont: Font { .system(size: 20, weight: .bold, design: .rounded) }
}
