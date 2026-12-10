import SwiftUI

/// Sizes taken from the design mocks.
enum PaneMetrics {
    /// The space around the window's edge and between neighboring panes.
    static let gutter: CGFloat = 8
    static let paneRadius: CGFloat = 8
    /// How wide the ring around the pane with focus is. It is drawn outside the pane's edge, in the gutter.
    static let focusRingWidth: CGFloat = 2
    /// The height of a pane's title bar.
    static let titleBarHeight: CGFloat = 36
    /// The top bar is as tall as a pane's title bar and starts at the same corner of the window, so the window
    /// buttons stay where they are when one takes over from the other.
    static let topBarHeight = titleBarHeight
    /// How far the window buttons sit in from the leading edge of the bar that holds them.
    static let barPadding: CGFloat = 12
    static let fontSize: CGFloat = 11
    /// A tab's width when the tab bar has room, and the selected tab's width when it doesn't.
    static let tabWidth: CGFloat = 140
    /// Below this width a tab has no room for a close button beside a readable title.
    static let compactTabWidth: CGFloat = 96
    /// The narrowest a tab gets. With less room than this for each, the tab bar scrolls.
    static let minimumTabWidth: CGFloat = 72
    static let tabHeight: CGFloat = 28
    static let tabRadius: CGFloat = 7
    static let paletteWidth: CGFloat = 320
    /// The palette grows with its list up to this height, then the list scrolls.
    /// Cuts a long list partway through a row, which shows there is more to scroll to.
    static let paletteMaxHeight: CGFloat = 408
    static let paletteRadius: CGFloat = 16
    /// How far the palette sits below the top of the pane area.
    static let paletteOffset: CGFloat = 48
    /// The least of a long title a pane's title bar shows. With less room than this the title is hidden.
    static let minimumTitleWidth: CGFloat = 56
    /// The height of the field a pane's title bar has for a route that is typed (`PaneAddress`).
    static let addressHeight: CGFloat = 24
    static let addressRadius: CGFloat = 8
    /// The least room the regular title bar keeps for the field. A narrower bar folds its controls away first.
    static let addressWidth: CGFloat = 160
    /// The least room any title bar keeps for the field. With less than this the field is hidden.
    static let minimumAddressWidth: CGFloat = 80
    /// The smallest a pane can be dragged along a split's axis.
    static let minimumPaneLength: CGFloat = 120
    /// The height of the chips that minimized panes are put away as.
    static let chipHeight: CGFloat = 30
    /// A chip is as wide as its title until the row runs out of room. Then chips narrow, down to the least.
    static let chipWidths: ClosedRange<CGFloat> = 72...200
    /// How far a floating pane's edge can be grabbed from, to either side of it, to resize the pane.
    static let floatGrip: CGFloat = 4
    /// How a floating pane turns into its chip when it is minimized, and back into a pane again.
    static let minimize = Animation.snappy(duration: minimizeDuration)
    /// How long a pane takes to get to its chip. The chip itself shows once the pane has arrived.
    static let minimizeDuration: TimeInterval = 0.3
}

extension Font {
    static let pane = Font.system(size: PaneMetrics.fontSize)
}

extension Color {

    /// The window background that shows in the gutters.
    static let paneGutter = dynamic(light: Color(white: 0.95), dark: Color(white: 0.1))

    /// The background of panes, the selected tab and the palette.
    static let paneSurface = dynamic(light: .white, dark: Color(white: 0.16))

    /// Label text in the chrome. Slightly softer than primary text.
    static let paneLabel = Color.primary.opacity(0.85)

    /// Glyphs that act, such as the search icon and a command's chevron.
    static let paneSecondaryLabel = Color.primary.opacity(0.5)

    /// Text that stays in the background: placeholders, section headings and shortcut glyphs.
    static let paneTertiaryLabel = Color.primary.opacity(0.25)

    static let paneSeparator = Color.primary.opacity(0.1)

    /// The ring around the pane with focus.
    static let paneFocusRing = Color.indigo

    /// The fill behind the tab bar and the palette's field.
    static let paneWell = Color.primary.opacity(0.05)

    /// The fill of the field in a pane's title bar, which has only the pane's surface to stand out from.
    static let paneAddressWell = Color.primary.opacity(0.08)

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

    /// Fills `shape` with the surface color behind the view and draws a hairline outline around it. `fill`
    /// takes the surface color's place. A focused outline is a ring around the surface.
    ///
    /// A floating pane's surface is see-through, with what is beneath it blurred, and a shadow lifts it off the
    /// panes it is over. `floating` is how much of that the surface is, from 0 to 1, and `solid` how much of
    /// the plain surface, so it can turn from one into the other by degrees. Both are drawn behind the view,
    /// so the view itself stays the same one and keeps its state when a pane starts or stops floating.
    func paneSurface(
        _ shape: some InsettableShape, outline: PaneOutline, floating: Double = 0, solid: Double? = nil,
        fill: Color? = nil
    ) -> some View {
        let solid = solid ?? 1 - floating
        let fill = fill ?? Color.paneSurface
        return background {
            if floating > 0 {
                ZStack {
                    // The fill is see-through, so the shadows are cut away from behind it. Otherwise they
                    // would darken it.
                    shape
                        .fill(.black)
                        .shadow(color: .black.opacity(0.2), radius: 16, y: 16)
                        .shadow(color: .black.opacity(outline.shadowOpacity), radius: 0.5)
                        .mask {
                            Rectangle()
                                .padding(-80)
                                .overlay { shape.blendMode(.destinationOut) }
                                .compositingGroup()
                        }
                    // The blur keeps text beneath from showing through as text.
                    shape.fill(.ultraThinMaterial)
                    shape.fill(fill.opacity(0.75))
                }
                .opacity(floating)
                // The amounts say how much of each shows. A fade of its own as one comes or goes would
                // leave the surface thinner than asked for.
                .transition(.identity)
            }
            if solid > 0 {
                ZStack {
                    shape
                        .fill(fill)
                        .shadow(color: .black.opacity(outline.shadowOpacity), radius: 0.5)
                    if outline == .focused {
                        // From the surface's edge outward, so the ring takes no room from what is inside.
                        shape
                            .inset(by: -PaneMetrics.focusRingWidth)
                            .strokeBorder(Color.paneFocusRing, lineWidth: PaneMetrics.focusRingWidth)
                            .transition(.identity)
                    }
                }
                .opacity(solid)
                .transition(.identity)
            }
        }
        .overlay {
            // The hairline shadow can't be seen in dark mode, so a light edge stands in for it there.
            shape
                .strokeBorder(Color.dynamic(light: .clear, dark: Color(white: 1, opacity: outline.edgeOpacity)), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }
}

extension View {

    /// Draws the view for a light or a dark setting whatever is around it. Nil leaves it as it is. The view
    /// is the same one either way, so it keeps its state when the setting comes or goes.
    func paneColorScheme(_ colorScheme: ColorScheme?) -> some View {
        transformEnvironment(\.colorScheme) { current in
            if let colorScheme { current = colorScheme }
        }
    }

    /// Caps the width the view asks for when it is measured at its ideal size, as `ViewThatFits` does. The view
    /// still takes whatever room it is given.
    func idealWidth(atMost limit: CGFloat?) -> some View {
        PaneIdealWidthCap(limit: limit) { self }
    }
}

private struct PaneIdealWidthCap: Layout {
    var limit: CGFloat?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        var size = subview.sizeThatFits(proposal)
        if let limit, proposal.width == nil {
            size.width = min(size.width, limit)
        }
        return size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// How strongly a surface is outlined.
enum PaneOutline {
    /// A pane that doesn't have focus.
    case faint
    /// A surface that stands out from the ones beside it: the selected tab, and a floating pane with focus,
    /// which its shadow already sets apart.
    case strong
    /// A pane in the split with focus. It has a ring around it.
    case focused
    /// A pane with no outline.
    case none

    var shadowOpacity: Double {
        switch self {
        case .faint: 0.3
        // The ring covers a focused pane's hairline in light mode.
        case .strong, .focused: 1
        case .none: 0
        }
    }

    var edgeOpacity: Double {
        switch self {
        // Inside the ring a strong edge would read as a second ring.
        case .faint, .focused: 0.06
        case .strong: 0.2
        case .none: 0
        }
    }
}

// MARK: Icons and labels

/// A small icon shown beside a title in the chrome.
public struct PaneIcon {
    enum Source {
        case symbol(String, Color?)
        case image(Image)
        case custom(AnyView)
    }

    let source: Source

    /// An SF Symbol. Without a tint it takes the secondary label color.
    public static func symbol(_ name: String, tint: Color? = nil) -> PaneIcon {
        PaneIcon(source: .symbol(name, tint))
    }

    /// What stands for a tab when the app gives no icon of its own.
    public static var tab: PaneIcon { .symbol("rectangle.on.rectangle") }

    /// An image scaled to fit the 16 point icon box.
    public static func image(_ image: Image) -> PaneIcon {
        PaneIcon(source: .image(image))
    }

    public static func custom(_ view: some View) -> PaneIcon {
        PaneIcon(source: .custom(AnyView(view)))
    }
}

/// A title with an optional icon, used for workspaces and for the note under a prompt's field.
public struct PaneLabel {
    public var title: String
    public var icon: PaneIcon?

    public init(_ title: String, icon: PaneIcon? = nil) {
        self.title = title
        self.icon = icon
    }
}

/// How a route appears in the chrome: its title and icon, and the path leading to it.
public struct PaneDescription<Route: PaneRoute> {
    public var title: String
    public var icon: PaneIcon?
    /// An SF Symbol that stands for the route where the chrome draws in one color, such as the pane switcher
    /// on a phone. Without one, `icon` is shown there too.
    public var symbol: String?
    /// The breadcrumbs before this route, outermost first.
    public var ancestors: [PaneCrumb<Route>]
    /// The menu for the last breadcrumb, the route itself. See `PaneCrumb.menu`.
    public var menu: (@MainActor () -> [PaneMenuItem<Route>])?
    /// Draws the pane, its title bar included, for a light or a dark setting whatever the window's is. Nil
    /// follows the window. A pane showing a film is dark in a light window, say.
    public var colorScheme: ColorScheme?
    /// The color behind the pane's title bar and content, in place of the usual surface.
    public var surface: Color?
    /// A field for the pane's title bar, where the breadcrumb would be, for a route that is reached by typing
    /// where to go. The tabs and the other places a pane is named still use `title`.
    public var address: PaneAddress<Route>?
    /// What the pane's content is known by, when that is something other than the route. A pane that goes
    /// from one route to another with the same identity keeps its content view, and whatever state the view
    /// has, where it would otherwise start over. Nil gives each route its own. A web page that follows a
    /// link is still the same browser, say.
    public var contentID: AnyHashable?

    public init(
        _ title: String,
        icon: PaneIcon? = nil,
        symbol: String? = nil,
        ancestors: [PaneCrumb<Route>] = [],
        menu: (@MainActor () -> [PaneMenuItem<Route>])? = nil
    ) {
        self.title = title
        self.icon = icon
        self.symbol = symbol
        self.ancestors = ancestors
        self.menu = menu
    }

    /// The identity of the view that shows `route` in a pane.
    func contentIdentity(of route: Route) -> AnyHashable {
        contentID ?? AnyHashable(route)
    }
}

/// A field in a pane's title bar for a route that is reached by typing where to go, as a web page is by its
/// address. It takes the breadcrumb's place.
///
/// The field shows `title` until it is clicked. Then it holds `text`, selected, to be typed over or changed.
/// Return gives what was typed to `resolve` and sends the pane to the route that comes back, adding to the
/// pane's history. Escape, or a click somewhere else, leaves the pane where it was.
///
/// ```swift
/// var description = PaneDescription(page.title, icon: .symbol("globe"))
/// description.address = PaneAddress(title: page.host, text: page.url.absoluteString, placeholder: "Address") {
///     URL(string: $0).map(Route.page)
/// }
/// ```
///
/// A field with no `text` has nowhere to be yet. It is typed in from the start while its pane has focus, as
/// an empty pane's command palette is. `PaneStore.editAddress` starts the typing from a command.
public struct PaneAddress<Route: PaneRoute> {
    /// What the field shows while it isn't being typed in, such as a site's name. When empty, the placeholder
    /// shows.
    public var title: String
    /// What the field holds when typing starts, such as the whole address.
    public var text: String
    public var placeholder: String
    /// Where what was typed leads. Nil when it leads nowhere, which leaves it in the field to be put right.
    public var resolve: @MainActor (String) -> Route?

    public init(
        title: String = "", text: String = "", placeholder: String = "",
        resolve: @escaping @MainActor (String) -> Route?
    ) {
        self.title = title
        self.text = text
        self.placeholder = placeholder
        self.resolve = resolve
    }
}

/// One step in a pane's breadcrumb.
///
/// A crumb with a menu shows it when clicked. Without one, clicking navigates the pane to `route`.
public struct PaneCrumb<Route: PaneRoute> {
    public var title: String
    public var icon: PaneIcon?
    public var route: Route?
    /// What else is at this level, usually the crumb's siblings with the crumb among them. The item whose route
    /// matches the crumb's opens under the pointer. Called each time the menu is about to show.
    public var menu: (@MainActor () -> [PaneMenuItem<Route>])?

    public init(
        _ title: String,
        icon: PaneIcon? = nil,
        route: Route? = nil,
        menu: (@MainActor () -> [PaneMenuItem<Route>])? = nil
    ) {
        self.title = title
        self.icon = icon
        self.route = route
        self.menu = menu
    }
}

/// An entry in a breadcrumb's menu.
public struct PaneMenuItem<Route: PaneRoute> {
    public var title: String
    public var icon: PaneIcon?
    /// Where choosing the item takes the pane. An item with neither a route nor children is shown disabled.
    public var route: Route?
    /// The items of a submenu. Called when the submenu is about to open, so a deep tree is only read as far
    /// as the user goes.
    public var children: (@MainActor () -> [PaneMenuItem<Route>])?

    public init(
        _ title: String,
        icon: PaneIcon? = nil,
        route: Route? = nil,
        children: (@MainActor () -> [PaneMenuItem<Route>])? = nil
    ) {
        self.title = title
        self.icon = icon
        self.route = route
        self.children = children
    }
}

/// Draws a `PaneIcon` in the 16 point box the chrome uses, for when your own content shows the same icons.
/// Give a larger `size` where rows are sized for a finger.
public struct PaneIconView: View {
    private let icon: PaneIcon
    private let size: CGFloat

    public init(_ icon: PaneIcon, size: CGFloat = 16) {
        self.icon = icon
        self.size = size
    }

    public var body: some View {
        Group {
            switch icon.source {
            case .symbol(let name, let tint):
                Image(systemName: name)
                    .font(.system(size: size * 0.75))
                    .foregroundStyle(tint.map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondary))
            case .image(let image):
                image
                    .resizable()
                    .scaledToFit()
            case .custom(let view):
                view
            }
        }
        .frame(width: size, height: size)
    }
}

/// A small symbol button, such as the title bar controls.
struct PaneGlyphButton: View {
    let symbol: String
    let help: String
    var isEnabled = true
    /// Whether the button shows something that is on, which tints it.
    var isOn = false
    var width: CGFloat = 16
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.pane)
                .foregroundStyle(!isEnabled ? AnyShapeStyle(.tertiary) : isOn ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                .frame(width: width, height: 13)
                .contentShape(Rectangle().inset(by: -6))
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .help(help)
        .accessibilityLabel(help)
    }
}
