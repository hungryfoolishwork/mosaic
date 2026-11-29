import SwiftUI

/// One step of a panel's breadcrumb: an icon and title, followed by a chevron unless it is the last step.
///
/// A crumb with a menu pops it up when clicked, with the crumb's own item under the pointer. Folders in the menu
/// open submenus, and choosing any item navigates the panel there. A crumb without a menu navigates directly.
struct PanelCrumbButton<Route: PanelRoute>: View {
    let title: String
    let icon: PanelIcon?
    let route: Route?
    let menu: (@MainActor () -> [PanelMenuItem<Route>])?
    /// Whether this is the last crumb, the route the panel is showing.
    let isCurrent: Bool
    let showsTitle: Bool
    /// The width the title asks for when the bar is being measured. Nil asks for the whole title.
    var titleIdealWidth: CGFloat?
    let onSelect: (Route) -> Void

    @State private var isHovering = false
    @Environment(\.colorScheme) private var colorScheme
    #if os(macOS)
    @State private var anchor = PanelMenuAnchor()
    #endif

    /// The current crumb has nowhere to navigate to, so it only responds when it has a menu.
    private var isInteractive: Bool {
        menu != nil || (route != nil && !isCurrent)
    }

    var body: some View {
        if isInteractive {
            control
                .onHover { isHovering = $0 }
                .help(title)
        } else {
            label
        }
    }

    @ViewBuilder
    private var control: some View {
        #if os(macOS)
        Button(action: activate) { label }
            .buttonStyle(.plain)
        #else
        if let menu {
            Menu {
                PanelMenuContent(items: menu(), onSelect: onSelect)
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
                    PanelIconView(icon)
                }
                if showsTitle {
                    Text(title)
                        .foregroundStyle(Color.panelLabel)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(idealWidth: titleIdealWidth, alignment: .leading)
                }
            }
            #if os(macOS)
            .background { PanelMenuAnchorView(anchor: anchor) }
            #endif

            if !isCurrent {
                // Hovering a crumb that has a menu swaps the separator for the pop-up indicator.
                let showsIndicator = isHovering && menu != nil
                Image(systemName: showsIndicator ? "chevron.up.chevron.down" : "chevron.compact.right")
                    .font(.system(size: showsIndicator ? 9 : PanelMetrics.fontSize, weight: showsIndicator ? .medium : .regular))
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
                PanelMenuBuilder.popUp(items, current: route, from: view, colorScheme: colorScheme, onSelect: onSelect)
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
@MainActor
final class PanelMenuAnchor {
    weak var view: NSView?
}

private struct PanelMenuAnchorView: NSViewRepresentable {
    let anchor: PanelMenuAnchor

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        anchor.view = view
        return view
    }

    func updateNSView(_ view: AnchorView, context: Context) {
        anchor.view = view
    }

    final class AnchorView: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// Builds the native menu for a breadcrumb.
@MainActor
enum PanelMenuBuilder {

    /// Where a menu item's icon starts, measured from the menu's leading edge, and how tall an item is, as
    /// measured on macOS 27. Used to land the current item's icon on top of the crumb's.
    private static let iconInset: CGFloat = 16
    private static let itemHeight: CGFloat = 24

    /// Shows the menu over `view`, the crumb's icon and title. The item for `current` opens under the crumb, the
    /// way a pop-up button shows its selection. Returns once the menu closes.
    static func popUp<Route: PanelRoute>(
        _ items: [PanelMenuItem<Route>], current: Route?, from view: NSView,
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

    static func menu<Route: PanelRoute>(
        _ items: [PanelMenuItem<Route>], colorScheme: ColorScheme, onSelect: @escaping (Route) -> Void
    ) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.items = menuItems(items, colorScheme: colorScheme, onSelect: onSelect)
        return menu
    }

    private static func menuItems<Route: PanelRoute>(
        _ items: [PanelMenuItem<Route>], colorScheme: ColorScheme, onSelect: @escaping (Route) -> Void
    ) -> [NSMenuItem] {
        items.map { item in
            let result = NSMenuItem(title: item.title, action: nil, keyEquivalent: "")
            result.image = image(for: item.icon, colorScheme: colorScheme)
            result.isEnabled = item.route != nil || item.children != nil

            if let route = item.route {
                // The item keeps its action alive through `representedObject`; `target` alone is a weak reference.
                let action = PanelMenuAction { onSelect(route) }
                result.representedObject = action
                result.target = action
                result.action = #selector(PanelMenuAction.invoke)
            }
            if let children = item.children {
                result.submenu = PanelLazyMenu {
                    menuItems(children(), colorScheme: colorScheme, onSelect: onSelect)
                }
            }
            return result
        }
    }

    private static func image(for icon: PanelIcon?, colorScheme: ColorScheme) -> NSImage? {
        guard let icon else { return nil }
        // An untinted symbol stays a template image, so the menu draws it white while the item is highlighted.
        if case .symbol(let name, nil) = icon.source {
            return NSImage(systemSymbolName: name, accessibilityDescription: nil)
        }
        let renderer = ImageRenderer(content: PanelIconView(icon).environment(\.colorScheme, colorScheme))
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        return renderer.nsImage
    }
}

private final class PanelMenuAction: NSObject {
    private let run: () -> Void

    init(_ run: @escaping () -> Void) {
        self.run = run
    }

    @objc func invoke() {
        run()
    }
}

/// A submenu that reads its items the first time it is about to open.
final class PanelLazyMenu: NSMenu, NSMenuDelegate {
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
private struct PanelMenuContent<Route: PanelRoute>: View {
    let items: [PanelMenuItem<Route>]
    let onSelect: (Route) -> Void

    var body: some View {
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
            if let children = item.children {
                Menu {
                    if let route = item.route {
                        Button("Open") { onSelect(route) }
                        Divider()
                    }
                    PanelMenuContent(items: children(), onSelect: onSelect)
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

    private func label(_ item: PanelMenuItem<Route>) -> some View {
        Label {
            Text(item.title)
        } icon: {
            if let icon = item.icon {
                PanelIconView(icon)
            }
        }
    }
}
#endif
