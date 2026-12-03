import SwiftUI

/// Which parts of the interface are on, and the defaults they use.
public struct PaneConfiguration: Sendable {

    /// Shows the workspace switcher at the leading edge of the top bar.
    public var showsSwitcher = true

    /// Shows the tab bar and the new tab button. When off, each workspace has a single implicit tab.
    public var showsTabs = true

    /// Lets panes be split, resized and expanded.
    public var allowsSplits = true

    /// Lets the person choose which parts of a pane's title bar show, from a menu that a right click on the bar
    /// brings up, or a long press where there is no pointer. When off there is no menu, and the bar shows what
    /// `PaneStore.titleBarParts` says.
    public var allowsTitleBarCustomization = true

    /// Enables the command palette, including the one shown in an empty tab or pane.
    public var showsCommandPalette = true

    /// Draws the top bar in the title bar area, beside the window buttons. This expects a window whose content
    /// extends under the title bar, such as one using `.windowStyle(.hiddenTitleBar)`.
    public var extendsIntoTitleBar = true

    /// Moves the window's close, minimize and zoom buttons down onto the top bar's center line and in from its
    /// leading edge, so they line up with the tabs. When off, the buttons stay where the system puts them.
    public var alignsWindowControls = true

    /// Hides the top bar while a workspace has one tab with something in it, so its panes fill the window. The
    /// window buttons move onto the title bar of the pane in the top leading corner, and dragging that title bar
    /// moves the window. A second tab brings the top bar back.
    ///
    /// On by default on macOS, where New Tab and the command palette are also in the menu bar. Elsewhere the
    /// top bar's buttons may be the only way to reach them.
    public var hidesTopBarForSingleTab = PaneConfiguration.isMac

    /// Shows what is behind the window, blurred, in the gutters around the panes, for a frosted look. When off,
    /// the gutters are a solid color. Only macOS has anything behind a window to show; elsewhere the gutters stay
    /// solid. This expects the view to fill its window.
    public var frostsBackground = false

    public var palettePlaceholder = "Search commands"
    public var newTabTitle = "New Tab"
    /// The title of a pane that isn't showing anything yet.
    public var newPaneTitle = "New Pane"

    /// The workspace created on demand when something is opened before any workspace exists. Set it to nil when
    /// workspaces only come from your app, such as folders the user chooses. Nothing can be opened then until
    /// a workspace has been added, and the window shows the command palette in the meantime.
    public var defaultWorkspaceID: String? = "default"

    public var keymap = PaneKeymap()

    public init() {}

    /// The top bar only exists to hold the switcher and the tabs.
    var showsTopBar: Bool { showsSwitcher || showsTabs }

    private static var isMac: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }
}

/// Where `PaneStore.open` puts a route.
public enum PaneOpenTarget: Hashable, Sendable {
    /// Navigates the focused pane, adding to its history.
    case focusedPane
    case newTab
    /// Opens a new pane beside the focused one.
    case split(SplitDirection)
}
