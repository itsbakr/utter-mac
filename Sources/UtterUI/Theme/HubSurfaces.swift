import SwiftUI

// Surfaces and elevation (DESIGN 6, 7, 8.5). Every surface is drawn here; views pick one with a modifier.

/// The window canvas: warm paper with a peach glow top right and a lilac glow bottom left. The glows drop under
/// Reduce Transparency and Increase Contrast.
public struct HubCanvas: View {
    @Environment(\.hubPalette) private var p

    public init() {}

    public var body: some View {
        ZStack {
            p.canvas
            if p.showsGlow {
                RadialGradient(colors: [p.canvasGlowWarm, .clear], center: UnitPoint(x: 0.92, y: 0),
                               startRadius: 0, endRadius: 560)
                RadialGradient(colors: [p.canvasGlow, .clear], center: UnitPoint(x: 0.35, y: 1.05),
                               startRadius: 0, endRadius: 600)
            }
        }
    }
}

/// The inner top-edge highlight of tactile surfaces: a 1 pt stroke inset by 1 that fades out by 22% of the height.
struct TopHighlight<S: InsettableShape>: View {
    @Environment(\.hubPalette) private var p
    let shape: S
    var fadeTo: UnitPoint = UnitPoint(x: 0.5, y: 0.22)

    var body: some View {
        shape.inset(by: 1)
            .strokeBorder(LinearGradient(colors: [p.highlight, p.highlight.opacity(0)], startPoint: .top, endPoint: fadeTo),
                          lineWidth: 1)
    }
}

/// Tactile card: top-lit fill, contact and ambient shadows, hairline edge, inner highlight.
public struct CardBackground: View {
    @Environment(\.hubPalette) private var p
    var radius: CGFloat

    public init(radius: CGFloat = HubRadius.card) {
        self.radius = radius
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            shape.fill(LinearGradient(colors: [p.cardTop, p.card], startPoint: .top, endPoint: .bottom))
                .shadow(color: p.shadowFar, radius: 16, y: 8)
                .shadow(color: p.shadowNear, radius: 1.2, y: 1)
            shape.strokeBorder(p.hairline, lineWidth: 1)
            TopHighlight(shape: shape)
        }
    }
}

/// Recessed well inside a card: metric strips, players, captions. No shadow.
public struct WellBackground: View {
    @Environment(\.hubPalette) private var p
    var radius: CGFloat

    public init(radius: CGFloat = HubRadius.well) {
        self.radius = radius
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        shape.fill(p.inset).overlay(shape.strokeBorder(p.insetStroke, lineWidth: 1))
    }
}

/// The warm card for tips, suggestions and Library heroes: peach to lilac paper with a peach bloom top right.
public struct WarmCardBackground: View {
    @Environment(\.hubPalette) private var p
    var radius: CGFloat

    public init(radius: CGFloat = HubRadius.card) {
        self.radius = radius
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            shape.fill(LinearGradient(colors: [p.warmCardTop, p.warmCardBottom], startPoint: .topLeading, endPoint: .bottomTrailing))
            shape.fill(RadialGradient(colors: [HubBrand.peach.opacity(p.isDark ? 0.14 : 0.30), .clear],
                                      center: UnitPoint(x: 1, y: 0), startRadius: 0, endRadius: 240))
        }
        .shadow(color: p.shadowFar, radius: 16, y: 8)
        .shadow(color: p.shadowNear, radius: 1.2, y: 1)
        .overlay(shape.strokeBorder(p.hairline, lineWidth: 1))
        .overlay(TopHighlight(shape: shape))
    }
}

/// The brand plate: the app icon's violet surface with a white bloom from the top left and a peach bloom below.
/// Used as a full surface once (the Home hero).
public struct PlateBackground: View {
    @Environment(\.hubPalette) private var p
    var radius: CGFloat

    public init(radius: CGFloat = HubRadius.plate) {
        self.radius = radius
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            shape.fill(LinearGradient(stops: HubBrand.plateStops(dark: p.isDark), startPoint: .topLeading, endPoint: .bottomTrailing))
            shape.fill(RadialGradient(colors: [.white.opacity(p.isDark ? 0.14 : 0.22), .clear], center: UnitPoint(x: 0.15, y: -0.2),
                                      startRadius: 0, endRadius: 380))
            shape.fill(RadialGradient(colors: [HubBrand.peach.opacity(0.30), .clear], center: UnitPoint(x: 0.40, y: 1.25),
                                      startRadius: 0, endRadius: 280))
        }
        .shadow(color: HubBrand.plateShadow.opacity(p.highContrast ? 0 : (p.isDark ? 0.45 : 0.30)), radius: 22, y: 12)
        .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.35), .white.opacity(0.06)], startPoint: .top, endPoint: .bottom),
                                    lineWidth: 1))
    }
}

/// The floating sidebar panel: warm paper one step off the canvas, a top-lit edge and a soft shadow (DESIGN 8.6).
public struct SidebarPanelBackground: View {
    @Environment(\.hubPalette) private var p
    var radius: CGFloat
    var floating: Bool

    /// `floating` draws the panel's own edge and shadow; the app's split view gets its shape from the system.
    public init(radius: CGFloat = HubRadius.sidebar, floating: Bool = true) {
        self.radius = radius
        self.floating = floating
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let fill = LinearGradient(colors: [p.sidebarTop, p.sidebarBottom], startPoint: .top, endPoint: .bottom)
        if floating {
            ZStack {
                shape.fill(fill)
                    .shadow(color: p.isDark ? .black.opacity(0.40) : Color(hex: 0x6A4426, alpha: p.highContrast ? 0 : 0.10),
                            radius: 12, y: 5)
                shape.strokeBorder(p.hairline, lineWidth: 1)
                shape.inset(by: 1).strokeBorder(
                    LinearGradient(colors: [p.highContrast ? .clear : (p.isDark ? Color.white.opacity(0.07) : Color.white.opacity(0.9)), .clear],
                                   startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.08)),
                    lineWidth: 1)
            }
        } else {
            Rectangle().fill(fill)
        }
    }
}

/// The raised selection behind a sidebar row or a pane item (DESIGN 6, "Selected sidebar row").
public struct RaisedSelectionBackground: View {
    @Environment(\.hubPalette) private var p
    var radius: CGFloat

    public init(radius: CGFloat = HubRadius.row) {
        self.radius = radius
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        shape.fill(p.selection)
            .shadow(color: p.isDark ? .black.opacity(0.35) : Color(hex: 0x6A4426, alpha: 0.09), radius: 4, y: 2)
            .shadow(color: p.isDark ? .black.opacity(0.30) : Color(hex: 0x6A4426, alpha: 0.06), radius: 0.5, y: 0.5)
            .overlay(shape.strokeBorder(p.selectionStroke, lineWidth: 1))
    }
}

/// A plain control surface: `control` fill, hairline edge and a contact shadow (search field, pop-ups, chips).
public struct ControlBackground<S: InsettableShape>: View {
    @Environment(\.hubPalette) private var p
    let shape: S

    public init(_ shape: S) {
        self.shape = shape
    }

    public var body: some View {
        shape.fill(p.control)
            .shadow(color: p.shadowNear, radius: 1, y: 1)
            .overlay(shape.strokeBorder(p.hairline, lineWidth: 1))
    }
}

/// The illustration panel inside a Library hero (DESIGN 8.15): white 55% (dark white 4%) with a white edge.
public struct ArtPanelBackground: View {
    @Environment(\.hubPalette) private var p

    public init() {}

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: HubRadius.card, style: .continuous)
        shape.fill(p.isDark ? Color.white.opacity(0.04) : Color.white.opacity(0.55))
            .overlay(shape.strokeBorder(p.isDark ? Color.white.opacity(0.06) : Color.white, lineWidth: 1))
    }
}

/// The pill and resting bar surface (DESIGN 2.8, 6, 7): `.ultraThinMaterial` forced to the dark scheme under the
/// pill ink at 88%, so a hint of the window behind shows while text keeps its contrast; the ink is solid under
/// Reduce Transparency and in renders. One look in both appearances. `warning` swaps the edge to amber
/// (problem notices); `command` is the Command Mode capsule.
public struct PillSurface<S: InsettableShape>: View {
    @Environment(\.hubPalette) private var p
    @Environment(\.hubRenderMode) private var renderMode
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let shape: S
    let warning: Bool
    let command: Bool

    public init(_ shape: S, warning: Bool = false, command: Bool = false) {
        self.shape = shape
        self.warning = warning
        self.command = command
    }

    public var body: some View {
        let solid = renderMode || reduceTransparency
        ZStack {
            if !solid && !command {
                shape.fill(.ultraThinMaterial).environment(\.colorScheme, .dark)
            }
            shape.fill(LinearGradient(colors: command ? [HubPillInk.commandTop, HubPillInk.commandBase] : [HubPillInk.top, HubPillInk.base],
                                      startPoint: .top, endPoint: .bottom))
                .opacity(solid || command ? 1 : 0.88)
            shape.strokeBorder(warning ? HubPillInk.warn.opacity(0.55)
                               : command ? Color.white.opacity(0.30)
                               : HubPillInk.stroke.opacity(p.isDark ? 0.45 : 0.35), lineWidth: 1)
            shape.inset(by: 1).strokeBorder(
                LinearGradient(colors: [Color.white.opacity(command ? 0.30 : 0.14), .clear], startPoint: .top, endPoint: .center),
                lineWidth: 1)
        }
        .shadow(color: Color(hex: 0x120E22, alpha: p.isDark ? 0.55 : 0.30), radius: 10, y: 5)
        .shadow(color: Color.black.opacity(p.isDark ? 0.45 : 0.22), radius: 1, y: 1)
    }
}

extension View {
    /// A tactile card with padding, filling its frame from the top leading corner.
    public func hubCard(padding: CGFloat = HubSpace.card, radius: CGFloat = HubRadius.card) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(CardBackground(radius: radius))
    }

    /// The warm card (tips, suggestions, Library heroes) with padding.
    public func hubWarmCard(padding: CGFloat = HubSpace.card, radius: CGFloat = HubRadius.card) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(WarmCardBackground(radius: radius))
    }

    /// A recessed well with padding.
    public func hubWell(padding: CGFloat = HubSpace.s, radius: CGFloat = HubRadius.well) -> some View {
        self.padding(padding).background(WellBackground(radius: radius))
    }

    /// The brand plate behind this view.
    public func hubPlate(radius: CGFloat = HubRadius.plate) -> some View {
        background(PlateBackground(radius: radius))
    }

    /// The pill surface behind this view, as a capsule.
    public func hubPill(warning: Bool = false, command: Bool = false) -> some View {
        background(PillSurface(Capsule(), warning: warning, command: command))
    }
}
