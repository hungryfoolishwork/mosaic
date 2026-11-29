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
    static let tabWidth: CGFloat = 140
    static let tabHeight: CGFloat = 25
    static let paletteWidth: CGFloat = 320
    /// The palette grows with its list up to this height, then the list scrolls.
    /// Cuts a long list partway through a row, which shows there is more to scroll to.
    static let paletteMaxHeight: CGFloat = 408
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
    static let panelLabel = Color.primary.opacity(0.85)

    /// Glyphs that act, such as the search icon and a command's chevron.
    static let panelSecondaryLabel = Color.primary.opacity(0.5)

    /// Text that stays in the background: placeholders, section headings and shortcut glyphs.
    static let panelTertiaryLabel = Color.primary.opacity(0.25)

    static let panelSeparator = Color.primary.opacity(0.1)

    /// The fill behind the tab bar and the palette's field.
    static let panelWell = Color.primary.opacity(0.05)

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

    /// Fills `shape` with the surface color behind the view and draws a hairline outline around it.
    func panelSurface(_ shape: some InsettableShape, outline: PanelOutline) -> some View {
        background {
            shape
                .fill(Color.panelSurface)
                .shadow(color: .black.opacity(outline.shadowOpacity), radius: 0.5)
        }
        .overlay {
            // The hairline shadow can't be seen in dark mode, so a light edge stands in for it there.
            shape
                .strokeBorder(Color.dynamic(light: .clear, dark: Color(white: 1, opacity: outline.edgeOpacity)), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }
}

/// How strongly a surface is outlined.
enum PanelOutline {
    /// A panel that doesn't have focus.
    case faint
    /// The selected tab and the palette.
    case raised
    /// The focused panel.
    case focused

    var shadowOpacity: Double {
        switch self {
        case .faint: 0.3
        case .raised: 0.8
        case .focused: 1
        }
    }

    var edgeOpacity: Double {
        switch self {
        case .faint: 0.06
        case .raised: 0.16
        case .focused: 0.2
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
