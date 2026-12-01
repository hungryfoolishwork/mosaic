import SwiftUI

/// One step of a pane's breadcrumb: an icon and title, followed by a chevron unless it is the last step.
///
/// A crumb with a menu pops it up when pressed, with the crumb's own item under the pointer. Folders in the menu
/// open submenus, and choosing any item navigates the pane there. A crumb without a menu navigates when clicked.
struct PaneCrumbButton<Route: PaneRoute>: View {
    let title: String
    let icon: PaneIcon?
    let route: Route?
    let menu: (@MainActor () -> [PaneMenuItem<Route>])?
    /// Whether this is the last crumb, the route the pane is showing.
    let isCurrent: Bool
    let showsTitle: Bool
    /// How much of the title has to show for a bar to count as fitting, when the title is wider than this. Nil
    /// asks for the whole title.
    var titleFittingWidth: CGFloat?
    let onSelect: (Route) -> Void

    @State private var isHovering = false
    @Environment(\.colorScheme) private var colorScheme
    #if os(macOS)
    @State private var anchor = PaneMenuAnchor()
    #endif

    /// The current crumb has nowhere to navigate to, so it only responds when it has a menu.
    private var isInteractive: Bool {
        menu != nil || (route != nil && !isCurrent)
    }

    /// On a Mac a crumb's menu opens as the mouse goes down, the way a pop-up button's does, so one press can
    /// carry on into the menu and let go on an item.
    private var opensOnPress: Bool {
        #if os(macOS)
        menu != nil
        #else
        false
        #endif
    }

    var body: some View {
        if isInteractive {
            control
                // A crumb that opens on press is covered by the view that takes the press, which reports the
                // pointer itself.
                .onHover { if !opensOnPress { isHovering = $0 } }
                .help(title)
        } else {
            label
        }
    }

    @ViewBuilder
    private var control: some View {
        #if os(macOS)
        // The button stays under the press view so the crumb still reads as a button to assistive
        // technology, and can be activated from there.
        Button(action: activate) { label }
            .buttonStyle(.plain)
            .overlay {
                if opensOnPress {
                    PanePressView(help: title, onPress: activate) { isHovering = $0 }
                }
            }
        #else
        if let menu {
            Menu {
                PaneMenuContent(items: menu(), onSelect: onSelect)
            } label: {
                label
            }
            .buttonStyle(.plain)
        } else {
            Button(action: activate) { label }
                .buttonStyle(.plain)
        }
        #endif
    }

    private var label: some View {
        HStack(spacing: 4) {
            HStack(spacing: 4) {
                if let icon {
                    PaneIconView(icon)
                }
                if showsTitle {
                    Text(title)
                        .foregroundStyle(Color.paneLabel)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .idealWidth(atMost: titleFittingWidth)
                }
            }
            #if os(macOS)
            .background { PaneMenuAnchorView(anchor: anchor) }
            #endif

            if !isCurrent {
                // Hovering a crumb that has a menu swaps the separator for the pop-up indicator.
                let showsIndicator = isHovering && menu != nil
                Image(systemName: showsIndicator ? "chevron.up.chevron.down" : "chevron.compact.right")
                    .font(.system(size: showsIndicator ? 9 : PaneMetrics.fontSize, weight: showsIndicator ? .medium : .regular))
                    .foregroundStyle(showsIndicator ? .secondary : .tertiary)
                    .frame(width: 12)
            }
        }
        .padding(4)
        .background {
            if isHovering {
                RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.06))
            }
        }
        .contentShape(Rectangle())
    }

    private func activate() {
        #if os(macOS)
        if let menu, let view = anchor.view {
            let items = menu()
            if !items.isEmpty {
                PaneMenuBuilder.popUp(items, current: route, from: view, colorScheme: colorScheme, onSelect: onSelect)
                return
            }
        }
        #endif
        if let route, !isCurrent {
            onSelect(route)
        }
    }
}

#if os(macOS)
import AppKit

/// Holds the AppKit view a crumb's menu pops up from.
///
/// A crumb's label is rebuilt when the crumb starts or stops responding to clicks, such as when an empty pane
/// is first given something to show. SwiftUI makes the new label's view and retires the old one in no promised
/// order, so the anchor keeps every view it is given and answers with the one that is in a window.
@MainActor
final class PaneMenuAnchor {
    private struct Entry {
        weak var view: NSView?
    }

    private var entries: [Entry] = []

    var view: NSView? {
        entries.last { $0.view?.window != nil }?.view
    }

    func add(_ view: NSView) {
        entries.removeAll { $0.view == nil || $0.view === view }
        entries.append(Entry(view: view))
    }
}

private struct PaneMenuAnchorView: NSViewRepresentable {
    let anchor: PaneMenuAnchor

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        anchor.add(view)
        return view
    }

    func updateNSView(_ view: AnchorView, context: Context) {
        anchor.add(view)
    }

    final class AnchorView: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// Takes a press the moment the mouse goes down, where a button waits for it to come back up.
private struct PanePressView: NSViewRepresentable {
    let help: String
    let onPress: () -> Void
    let onHover: (Bool) -> Void

    func makeNSView(context: Context) -> PressView {
        PressView()
    }

    func updateNSView(_ view: PressView, context: Context) {
        view.onPress = onPress
        view.onHover = onHover
        view.toolTip = help
    }

    final class PressView: NSView {
        var onPress: (() -> Void)?
        var onHover: ((Bool) -> Void)?
        private var trackingArea: NSTrackingArea?

        /// A pane's title bar can stand in for the window's, where a press would otherwise start moving the
        /// window.
        override var mouseDownCanMoveWindow: Bool { false }

        override func mouseDown(with event: NSEvent) {
            // Showing a menu doesn't return until the menu closes, and the pointer may have left by then
            // without this view hearing of it.
            onPress?()
            guard let window else { return }
            onHover?(bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)))
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea { removeTrackingArea(trackingArea) }
            let area = NSTrackingArea(
                rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self
            )
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseEntered(with event: NSEvent) {
            onHover?(true)
        }

        override func mouseExited(with event: NSEvent) {
            onHover?(false)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { onHover?(false) }
        }
    }
}

/// Builds the native menu for a breadcrumb.
@MainActor
enum PaneMenuBuilder {

    /// Where a menu item's icon starts, measured from the menu's leading edge, and how tall an item is, as
    /// measured on macOS 27. Used to land the current item's icon on top of the crumb's.
    private static let iconInset: CGFloat = 16
    private static let itemHeight: CGFloat = 24

    /// Shows the menu over `view`, the crumb's icon and title. The item for `current` opens under the crumb, the
    /// way a pop-up button shows its selection. Returns once the menu closes.
    static func popUp<Route: PaneRoute>(
        _ items: [PaneMenuItem<Route>], current: Route?, from view: NSView,
        colorScheme: ColorScheme, onSelect: @escaping (Route) -> Void
    ) {
        let menu = menu(items, colorScheme: colorScheme, onSelect: onSelect)
        let index = current.flatMap { route in items.firstIndex { $0.route == route } }
        popUp(menu, positioning: index, from: view)
    }

    /// Shows `menu` with the item at `index` over `view`, or below `view` when there is no such item.
    static func popUp(_ menu: NSMenu, positioning index: Int?, from view: NSView) {
        if let index, menu.items.indices.contains(index) {
            let location = NSPoint(x: -iconInset, y: view.bounds.midY - itemHeight / 2)
            menu.popUp(positioning: menu.items[index], at: location, in: view)
        } else {
            menu.popUp(positioning: nil, at: NSPoint(x: -iconInset, y: view.bounds.maxY + 8), in: view)
        }
    }

    static func menu<Route: PaneRoute>(
        _ items: [PaneMenuItem<Route>], colorScheme: ColorScheme, onSelect: @escaping (Route) -> Void
    ) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.items = menuItems(items, colorScheme: colorScheme, onSelect: onSelect)
        return menu
    }

    private static func menuItems<Route: PaneRoute>(
        _ items: [PaneMenuItem<Route>], colorScheme: ColorScheme, onSelect: @escaping (Route) -> Void
    ) -> [NSMenuItem] {
        items.map { item in
            let result = NSMenuItem(title: item.title, action: nil, keyEquivalent: "")
            result.image = image(for: item.icon, colorScheme: colorScheme)
            result.isEnabled = item.route != nil || item.children != nil

            if let route = item.route {
                // The item keeps its action alive through `representedObject`; `target` alone is a weak reference.
                let action = PaneMenuAction { onSelect(route) }
                result.representedObject = action
                result.target = action
                result.action = #selector(PaneMenuAction.invoke)
            }
            if let children = item.children {
                result.submenu = PaneLazyMenu {
                    menuItems(children(), colorScheme: colorScheme, onSelect: onSelect)
                }
            }
            return result
        }
    }

    private static func image(for icon: PaneIcon?, colorScheme: ColorScheme) -> NSImage? {
        guard let icon else { return nil }
        // An untinted symbol stays a template image, so the menu draws it white while the item is highlighted.
        if case .symbol(let name, nil) = icon.source {
            return NSImage(systemSymbolName: name, accessibilityDescription: nil)
        }
        let renderer = ImageRenderer(content: PaneIconView(icon).environment(\.colorScheme, colorScheme))
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        return renderer.nsImage
    }
}

private final class PaneMenuAction: NSObject {
    private let run: () -> Void

    init(_ run: @escaping () -> Void) {
        self.run = run
    }

    @objc func invoke() {
        run()
    }
}

/// A submenu that reads its items the first time it is about to open.
final class PaneLazyMenu: NSMenu, NSMenuDelegate {
    private var load: (() -> [NSMenuItem])?

    init(load: @escaping () -> [NSMenuItem]) {
        self.load = load
        super.init(title: "")
        autoenablesItems = false
        delegate = self
    }

    required init(coder: NSCoder) {
        super.init(coder: coder)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let load else { return }
        self.load = nil
        let loaded = load()
        if loaded.isEmpty {
            let placeholder = NSMenuItem(title: "No Items", action: nil, keyEquivalent: "")
            placeholder.isEnabled = false
            items = [placeholder]
        } else {
            items = loaded
        }
    }
}

#else

/// The menu's items as SwiftUI views, for platforms without a native pop-up menu. A folder's submenu starts
/// with an item that opens the folder itself.
private struct PaneMenuContent<Route: PaneRoute>: View {
    let items: [PaneMenuItem<Route>]
    let onSelect: (Route) -> Void

    var body: some View {
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
            if let children = item.children {
                Menu {
                    if let route = item.route {
                        Button("Open") { onSelect(route) }
                        Divider()
                    }
                    PaneMenuContent(items: children(), onSelect: onSelect)
                } label: {
                    label(item)
                }
            } else {
                Button {
                    if let route = item.route { onSelect(route) }
                } label: {
                    label(item)
                }
                .disabled(item.route == nil)
            }
        }
    }

    private func label(_ item: PaneMenuItem<Route>) -> some View {
        Label {
            Text(item.title)
        } icon: {
            if let icon = item.icon {
                PaneIconView(icon)
            }
        }
    }
}
#endif
