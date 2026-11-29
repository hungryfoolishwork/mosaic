import SwiftUI

/// Sizes taken from the design mocks.
enum PanelMetrics {
    /// The space around the window's edge and between neighboring panels.
    static let gutter: CGFloat = 8
    static let panelRadius: CGFloat = 8
    static let topBarHeight: CGFloat = 28
    static let topBarPadding: CGFloat = 12
    static let titleBarHeight: CGFloat = 36
    static let fontSize: CGFloat = 11
    static let iconSize: CGFloat = 16
    static let tabWidth: CGFloat = 120
    static let tabHeight: CGFloat = 25
    static let paletteWidth: CGFloat = 500
    static let paletteRadius: CGFloat = 16
    /// How far the palette sits below the top of the panel area.
    static let paletteOffset: CGFloat = 48
    /// The smallest a panel can be dragged along a split's axis.
    static let minimumPanelLength: CGFloat = 120
}

extension Font {
    static let panel = Font.system(size: PanelMetrics.fontSize)
}

extension Color {

    /// The window background that shows in the gutters.
    static let panelGutter = dynamic(light: Color(white: 0.95), dark: Color(white: 0.1))

    /// The background of panels, the selected tab and the palette.
    static let panelSurface = dynamic(light: .white, dark: Color(white: 0.16))

    /// Label text in the chrome. Slightly softer than primary text.
    static let panelLabel = Color.primary.opacity(0.82)

    static let panelSeparator = Color.primary.opacity(0.1)

    /// A light edge for raised surfaces in dark mode, where the hairline shadow can't be seen.
    static let panelEdge = dynamic(light: .clear, dark: Color(white: 1, opacity: 0.16))

    static func dynamic(light: Color, dark: Color) -> Color {
        #if os(macOS)
        Color(nsColor: NSColor(name: nil) { appearance in
            NSColor(appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light)
        })
        #else
        Color(uiColor: UIColor { traits in
            UIColor(traits.userInterfaceStyle == .dark ? dark : light)
        })
        #endif
    }
}

extension View {

    /// Fills `shape` with the surface color behind the view. A raised surface also gets the hairline outline
    /// that marks the focused panel and the selected tab.
    func panelSurface(_ shape: some InsettableShape, isRaised: Bool) -> some View {
        background {
            shape
                .fill(Color.panelSurface)
                .shadow(color: .black.opacity(isRaised ? 0.8 : 0), radius: 0.5)
        }
        .overlay {
            if isRaised {
                shape
                    .strokeBorder(Color.panelEdge, lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
    }
}

// MARK: Icons and labels

/// A small icon shown beside a title in the chrome.
public struct PanelIcon {
    enum Source {
        case symbol(String, Color?)
        case image(Image)
        case custom(AnyView)
    }

    let source: Source

    /// An SF Symbol. Without a tint it takes the secondary label color.
    public static func symbol(_ name: String, tint: Color? = nil) -> PanelIcon {
        PanelIcon(source: .symbol(name, tint))
    }

    /// An image scaled to fit the 16 point icon box.
    public static func image(_ image: Image) -> PanelIcon {
        PanelIcon(source: .image(image))
    }

    public static func custom(_ view: some View) -> PanelIcon {
        PanelIcon(source: .custom(AnyView(view)))
    }
}

/// A title with an optional icon, used for workspaces.
public struct PanelLabel {
    public var title: String
    public var icon: PanelIcon?

    public init(_ title: String, icon: PanelIcon? = nil) {
        self.title = title
        self.icon = icon
    }
}

/// How a route appears in the chrome: its title and icon, and the path leading to it.
public struct PanelDescription<Route: PanelRoute> {
    public var title: String
    public var icon: PanelIcon?
    /// The breadcrumbs before this route, outermost first.
    public var ancestors: [PanelCrumb<Route>]
    /// The menu for the last breadcrumb, the route itself. See `PanelCrumb.menu`.
    public var menu: (@MainActor () -> [PanelMenuItem<Route>])?

    public init(
        _ title: String,
        icon: PanelIcon? = nil,
        ancestors: [PanelCrumb<Route>] = [],
        menu: (@MainActor () -> [PanelMenuItem<Route>])? = nil
    ) {
        self.title = title
        self.icon = icon
        self.ancestors = ancestors
        self.menu = menu
    }
}

/// One step in a panel's breadcrumb.
///
/// A crumb with a menu shows it when clicked. Without one, clicking navigates the panel to `route`.
public struct PanelCrumb<Route: PanelRoute> {
    public var title: String
    public var icon: PanelIcon?
    public var route: Route?
    /// What else is at this level, usually the crumb's siblings with the crumb among them. The item whose route
    /// matches the crumb's opens under the pointer. Called each time the menu is about to show.
    public var menu: (@MainActor () -> [PanelMenuItem<Route>])?

    public init(
        _ title: String,
        icon: PanelIcon? = nil,
        route: Route? = nil,
        menu: (@MainActor () -> [PanelMenuItem<Route>])? = nil
    ) {
        self.title = title
        self.icon = icon
        self.route = route
        self.menu = menu
    }
}

/// An entry in a breadcrumb's menu.
public struct PanelMenuItem<Route: PanelRoute> {
    public var title: String
    public var icon: PanelIcon?
    /// Where choosing the item takes the panel. An item with neither a route nor children is shown disabled.
    public var route: Route?
    /// The items of a submenu. Called when the submenu is about to open, so a deep tree is only read as far
    /// as the user goes.
    public var children: (@MainActor () -> [PanelMenuItem<Route>])?

    public init(
        _ title: String,
        icon: PanelIcon? = nil,
        route: Route? = nil,
        children: (@MainActor () -> [PanelMenuItem<Route>])? = nil
    ) {
        self.title = title
        self.icon = icon
        self.route = route
        self.children = children
    }
}

/// Draws a `PanelIcon` in the 16 point box the chrome uses, for when your own content shows the same icons.
public struct PanelIconView: View {
    private let icon: PanelIcon

    public init(_ icon: PanelIcon) {
        self.icon = icon
    }

    public var body: some View {
        Group {
            switch icon.source {
            case .symbol(let name, let tint):
                Image(systemName: name)
                    .font(.system(size: 12))
                    .foregroundStyle(tint.map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondary))
            case .image(let image):
                image
                    .resizable()
                    .scaledToFit()
            case .custom(let view):
                view
            }
        }
        .frame(width: PanelMetrics.iconSize, height: PanelMetrics.iconSize)
    }
}

/// A small symbol button, such as the title bar controls.
struct PanelGlyphButton: View {
    let symbol: String
    let help: String
    var isEnabled = true
    var width: CGFloat = 16
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.panel)
                .foregroundStyle(isEnabled ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
                .frame(width: width, height: 13)
                .contentShape(Rectangle().inset(by: -6))
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .help(help)
        .accessibilityLabel(help)
    }
}
