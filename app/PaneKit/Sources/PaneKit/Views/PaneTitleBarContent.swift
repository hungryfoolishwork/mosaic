import Foundation

/// How much a pane's title bar shows. A pane uses the fullest one it has room for.
enum PaneTitleBarDensity: CaseIterable {
    /// Everything, with breadcrumb titles and each control as its own button.
    case regular
    /// Earlier breadcrumbs as icons, and the controls behind a menu.
    case compact
    /// No earlier breadcrumbs.
    case minimal
    /// No breadcrumb at all. A title cut down to an ellipsis says nothing, so it goes instead.
    case untitled
    /// No back and forward buttons either.
    case bare
    /// Only the menu, which takes on the close button.
    case menuOnly
}

/// A control at the trailing end of a pane's title bar.
enum PaneTitleBarControl: CaseIterable {
    case splitRight
    case splitDown
    /// Lifts the pane out of the split to float over the others, or puts it back.
    case float
    /// Puts a floating pane away as a chip.
    case minimize
    case expand
    case close

    /// The part of the bar that is shown or hidden to show or hide the control.
    var part: PaneTitleBarPart {
        switch self {
        case .splitRight: .splitRight
        case .splitDown: .splitDown
        case .float: .float
        case .minimize: .minimize
        case .expand: .expand
        case .close: .close
        }
    }

    /// Whether the control only exists while panes can be split.
    var needsSplits: Bool { self != .close }

    /// Whether the control belongs on the bar of a pane in the split, or of a floating one. A floating pane
    /// isn't split, and only a floating pane is minimized.
    func applies(isFloating: Bool) -> Bool {
        switch self {
        case .splitRight, .splitDown: !isFloating
        case .minimize: isFloating
        case .float, .expand, .close: true
        }
    }

    /// What the control does, for its tooltip and for the "•••" menu.
    func title(isExpanded: Bool, isFloating: Bool = false) -> String {
        switch self {
        case .splitRight: "Split Pane Right"
        case .splitDown: "Split Pane Down"
        case .float: isFloating ? "Dock Pane" : "Float Pane"
        case .minimize: "Minimize Pane"
        case .expand: isExpanded ? "Restore Panes" : "Expand Pane"
        case .close: "Close Pane"
        }
    }

    func symbol(isExpanded: Bool) -> String {
        switch self {
        case .splitRight: "rectangle.split.2x1"
        case .splitDown: "rectangle.split.1x2"
        case .float: "rectangle.on.rectangle"
        case .minimize: "minus"
        case .expand: isExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
        case .close: "xmark"
        }
    }

    /// Whether the control can act on a pane of `tab`. A pane on its own in the split has nothing to expand
    /// over and can't leave to float.
    func isEnabled<Route>(for paneID: UUID, in tab: PaneTab<Route>) -> Bool {
        switch self {
        case .expand: tab.expandedPaneID == paneID || tab.canExpand(paneID)
        case .float: tab.isFloating(paneID) || tab.canFloat(paneID)
        case .minimize: tab.isFloating(paneID)
        case .splitRight, .splitDown, .close: true
        }
    }
}

/// What a pane's title bar holds at one density, out of the parts that are set to show. A hidden part is
/// absent at every density.
struct PaneTitleBarContent: Equatable {

    /// How much of the breadcrumb shows.
    enum Breadcrumb {
        /// Every crumb, with its title.
        case titles
        /// The earlier crumbs as icons, where they have one, then the current title.
        case icons
        /// Only the current title and its icon.
        case current
    }

    /// Whether the back and forward buttons show.
    let showsNavigation: Bool
    /// Nil when the bar is too narrow for a title.
    let breadcrumb: Breadcrumb?
    /// Whether the bar counts as fitting with only part of the current title showing.
    let shortensTitle: Bool
    /// The controls that are buttons on the bar, in the order they appear.
    let buttons: [PaneTitleBarControl]
    /// The controls behind the "•••" menu, in the order it lists them. Empty when the bar has no such menu.
    let menu: [PaneTitleBarControl]

    /// - Parameter isFloating: Whether the bar belongs to a floating pane, which has a different set of
    ///   controls. See `PaneTitleBarControl.applies(isFloating:)`.
    init(parts: PaneTitleBarParts, density: PaneTitleBarDensity, allowsSplits: Bool, isFloating: Bool = false) {
        showsNavigation = parts.shows(.navigation) && density != .bare && density != .menuOnly

        switch density {
        case .regular: breadcrumb = parts.shows(.breadcrumb) ? .titles : .current
        case .compact: breadcrumb = parts.shows(.breadcrumb) ? .icons : .current
        case .minimal: breadcrumb = .current
        case .untitled, .bare, .menuOnly: breadcrumb = nil
        }
        shortensTitle = density != .regular

        let shown = PaneTitleBarControl.allCases.filter { control in
            parts.shows(control.part) && (allowsSplits || !control.needsSplits) && control.applies(isFloating: isFloating)
        }
        // Past the regular bar every control but close goes behind the menu, and at the narrowest the
        // close button joins them.
        let folded: [PaneTitleBarControl]
        switch density {
        case .regular: folded = []
        case .menuOnly: folded = shown
        default: folded = shown.filter { $0 != .close }
        }
        // The menu is as wide as a button, so a control that would be alone in it stays a button.
        let menu = folded.count > 1 ? folded : []
        self.menu = menu
        buttons = shown.filter { !menu.contains($0) }
    }
}

/// A row of the menu that chooses which parts of the title bar show.
struct PaneTitleBarMenuRow: Equatable {
    let part: PaneTitleBarPart
    let title: String
    /// The symbol of the button the row shows or hides. A row for more than one button has none.
    let symbol: String?
    /// Whether the part is showing, which the menu marks with a tick.
    let isOn: Bool
}

extension PaneTitleBarParts {

    /// The rows of the menu that chooses which parts show, in groups the menu puts a separator between.
    /// Without splits there are no split or expand controls to list.
    func menuSections(allowsSplits: Bool) -> [[PaneTitleBarMenuRow]] {
        func row(_ part: PaneTitleBarPart, _ title: String, symbol: String? = nil) -> PaneTitleBarMenuRow {
            PaneTitleBarMenuRow(part: part, title: title, symbol: symbol, isOn: shows(part))
        }
        let controls = PaneTitleBarControl.allCases.filter { allowsSplits || !$0.needsSplits }
        return [
            [row(.navigation, "Navigation"), row(.breadcrumb, "Breadcrumb")],
            controls.map { control in
                let title = switch control {
                case .splitRight: "Split Right"
                case .splitDown: "Split Down"
                case .float: "Float"
                case .minimize: "Minimize"
                case .expand: "Zoom"
                case .close: "Close"
                }
                return row(control.part, title, symbol: control.symbol(isExpanded: false))
            },
        ]
    }
}
