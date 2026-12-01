import SwiftUI

/// What a pane's content view is given: where it is, and ways to navigate from there.
@MainActor
public struct PaneContext<Route: PaneRoute> {
    public let store: PaneStore<Route>
    public let paneID: UUID
    public let tabID: UUID
    /// The route the pane is showing.
    public let route: Route
    /// Whether this is the focused pane of the selected tab.
    public let isFocused: Bool

    /// Navigates this pane to `route`, adding to its history.
    public func navigate(to route: Route) {
        store.open(route, in: .focusedPane, from: paneID)
    }

    /// Opens `route` somewhere else: a new tab, or a split beside this pane.
    public func open(_ route: Route, in target: PaneOpenTarget) {
        store.open(route, in: target, from: paneID)
    }

    public func close() {
        store.closePane(paneID)
    }
}

/// Lays out one tab's panes and the dividers between them.
///
/// Panes are positioned from computed frames rather than nested stacks, so a pane keeps its view identity,
/// and with it its scroll position and other state, when the layout around it changes.
struct PaneSplitView<Route: PaneRoute, Content: View>: View {
    let store: PaneStore<Route>
    let tab: PaneTab<Route>
    /// Whether this is the selected tab. Other tabs stay alive but hidden.
    let isActive: Bool
    /// Whether the top bar is hidden, leaving this tab's panes to stand in for the window's title bar.
    let holdsWindowControls: Bool
    /// What the palette in an empty pane can run.
    let commands: [PaneCommandSection]
    let describe: (Route) -> PaneDescription<Route>
    let content: (PaneContext<Route>) -> Content

    /// The leading share of the divider being dragged, as it was when the drag began.
    @State private var dragOrigin: Double?
    /// The pane being dragged to a new place, and where the pointer has taken it.
    @GestureState private var move: PaneMove?

    var body: some View {
        GeometryReader { proxy in
            let bounds = CGRect(origin: .zero, size: proxy.size)
            let visible = tab.arrangement(in: bounds, spacing: PaneMetrics.gutter)
            // Panes hidden behind an expanded one keep their split frames, so they don't lay out again.
            let resting = tab.layout?.arrangement(in: bounds, spacing: PaneMetrics.gutter).frames ?? [:]
            let drop = move.flatMap { dropTarget(for: $0.paneID, at: $0.location, in: visible) }
            // The pane in the top leading corner takes the window buttons.
            let corner = holdsWindowControls ? visible.frames.first { $0.value.minX < 1 && $0.value.minY < 1 } : nil

            ZStack(alignment: .topLeading) {
                ForEach(tab.panes) { pane in
                    let isVisible = visible.frames[pane.id] != nil
                    let frame = visible.frames[pane.id] ?? resting[pane.id] ?? bounds
                    PaneCard(
                        store: store, tab: tab, pane: pane, isActive: isActive,
                        windowRole: windowRole(of: pane.id, corner: corner?.key), commands: commands,
                        description: description(of: pane), content: content, move: _move
                    ) { location in
                        if let target = dropTarget(for: pane.id, at: location, in: visible) {
                            store.movePane(pane.id, beside: target.paneID, direction: target.direction)
                        }
                    }
                    .frame(width: frame.width, height: frame.height)
                    .overlay {
                        // A wash rather than opacity: fading the card would let its outline's shadow show
                        // through, and can't fade content drawn by AppKit views.
                        if move?.paneID == pane.id {
                            RoundedRectangle(cornerRadius: PaneMetrics.paneRadius)
                                .fill(Color.paneGutter.opacity(0.6))
                                .allowsHitTesting(false)
                        }
                    }
                    .position(x: frame.midX, y: frame.midY)
                    .opacity(isVisible ? 1 : 0)
                    .allowsHitTesting(isVisible)
                    .accessibilityHidden(!isVisible)
                    .zIndex(isVisible ? 1 : 0)
                }
                ForEach(visible.dividers) { divider in
                    handle(for: divider)
                }
                if let drop, let frame = visible.frame(of: drop, spacing: PaneMetrics.gutter) {
                    PaneDropHighlight()
                        .frame(width: frame.width, height: frame.height)
                        .position(x: frame.midX, y: frame.midY)
                        .zIndex(3)
                        .transition(.opacity)
                }
                if let move, let pane = tab.pane(move.paneID) {
                    PaneMoveChip(description: description(of: pane))
                        .position(x: move.location.x, y: move.location.y + 24)
                        .zIndex(4)
                }
            }
            .coordinateSpace(.named(PaneMove.space))
            .animation(dragOrigin == nil ? .easeInOut(duration: 0.15) : nil, value: tab.layout)
            .animation(.easeInOut(duration: 0.15), value: tab.expandedPaneID)
            .animation(.easeInOut(duration: 0.1), value: drop)
        }
    }

    private func windowRole(of paneID: UUID, corner: UUID?) -> PaneWindowRole {
        guard holdsWindowControls else { return .none }
        return paneID == corner ? .titleBar : .beside
    }

    /// How a pane appears in the chrome. An empty pane has no route to describe, so it gets a stand-in title.
    private func description(of pane: Pane<Route>) -> PaneDescription<Route> {
        pane.route.map(describe) ?? PaneDescription(store.configuration.newPaneTitle)
    }

    /// Where dropping a pane at `location` would put it, or nil when a drop there would change nothing.
    private func dropTarget(
        for paneID: UUID, at location: CGPoint, in arrangement: SplitLayout.Arrangement
    ) -> SplitLayout.DropTarget? {
        guard let target = arrangement.dropTarget(at: location, spacing: PaneMetrics.gutter),
              tab.layout?.moving(paneID, beside: target.paneID, direction: target.direction) != nil
        else { return nil }
        return target
    }

    private func handle(for divider: SplitLayout.Divider) -> some View {
        let isHorizontal = divider.axis == .horizontal
        let minimum = divider.extent > 0 ? Double(PaneMetrics.minimumPaneLength / divider.extent) : 0.5

        return Color.clear
            .contentShape(Rectangle())
            .frame(width: divider.frame.width, height: divider.frame.height)
            .position(x: divider.frame.midX, y: divider.frame.midY)
            .zIndex(2)
            #if os(macOS)
            .pointerStyle(isHorizontal ? .columnResize : .rowResize)
            #endif
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        guard divider.extent > 0 else { return }
                        let origin = dragOrigin ?? divider.leadingShare
                        dragOrigin = origin
                        let distance = isHorizontal ? value.translation.width : value.translation.height
                        store.resize(
                            tab: tab.id, split: divider.splitID, divider: divider.index,
                            to: origin + Double(distance / divider.extent), minimum: minimum
                        )
                    }
                    .onEnded { _ in dragOrigin = nil }
            )
            .accessibilityHidden(true)
    }
}

/// A pane's part in standing in for the window's title bar while the top bar is hidden.
enum PaneWindowRole {
    /// The top bar is showing, and the panes sit below it.
    case none
    /// The pane in the top leading corner. Its title bar holds the window buttons, and dragging it moves the
    /// window instead of the pane.
    case titleBar
    /// Any other pane. Its title bar may reach into the window's title bar area, where a drag would move the
    /// window unless it is stopped.
    case beside
}

/// A pane on its way to a new place in the tab.
private struct PaneMove: Equatable {
    /// The coordinate space `location` is measured in: the area the tab's panes are laid out in.
    static let space = "PaneSplitView"

    var paneID: UUID
    var location: CGPoint
}

/// Marks the half of a pane that a dragged pane would take.
private struct PaneDropHighlight: View {
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PaneMetrics.paneRadius)
        shape
            .fill(Color.accentColor.opacity(0.16))
            .overlay { shape.strokeBorder(Color.accentColor.opacity(0.7), lineWidth: 1.5) }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The dragged pane's icon and title, following the pointer.
private struct PaneMoveChip<Route: PaneRoute>: View {
    let description: PaneDescription<Route>

    var body: some View {
        HStack(spacing: 4) {
            if let icon = description.icon {
                PaneIconView(icon)
            }
            Text(description.title)
                .foregroundStyle(Color.paneLabel)
                .lineLimit(1)
        }
        .font(.pane)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background {
            Capsule()
                .fill(Color.paneSurface)
                .shadow(color: .black.opacity(0.2), radius: 6, y: 2)
        }
        .overlay { Capsule().strokeBorder(Color.paneSeparator) }
        .fixedSize()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A pane: its title bar above the app's content, drawn as a rounded card. An empty pane shows the command
/// palette where its content would be.
private struct PaneCard<Route: PaneRoute, Content: View>: View {
    let store: PaneStore<Route>
    let tab: PaneTab<Route>
    let pane: Pane<Route>
    let isActive: Bool
    let windowRole: PaneWindowRole
    let commands: [PaneCommandSection]
    let description: PaneDescription<Route>
    let content: (PaneContext<Route>) -> Content
    let move: GestureState<PaneMove?>
    /// Called when a drag of this pane's title bar ends, with where it ended.
    let onDrop: (CGPoint) -> Void

    var body: some View {
        // Whether this is the pane the keyboard and the commands go to.
        let isFocused = tab.focusedPaneID == pane.id && isActive
        let shape = RoundedRectangle(cornerRadius: PaneMetrics.paneRadius)

        VStack(spacing: 0) {
            PaneTitleBar(
                store: store, tab: tab, pane: pane, description: description, windowRole: windowRole,
                move: move, onDrop: onDrop
            )
            Group {
                if let route = pane.route {
                    content(PaneContext(store: store, paneID: pane.id, tabID: tab.id, route: route, isFocused: isFocused))
                        // Navigating gives the content a fresh identity, as pushing onto a navigation stack would.
                        .id(route)
                } else if store.configuration.showsCommandPalette {
                    palette(isFocused: isFocused)
                        .frame(maxHeight: .infinity, alignment: .top)
                } else {
                    Color.clear
                }
            }
            // A minimum of zero keeps content that wants more room from pushing the card past its frame.
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        }
        .clipShape(shape)
        .paneSurface(shape, outline: tab.focusedPaneID == pane.id ? .focused : .faint)
        .onPaneClick(isEnabled: isActive) { store.focus(pane.id) }
    }

    /// The palette for an empty pane. Each empty pane shows one, and the focused pane's is the one that takes
    /// the keyboard and shows a command's prompt.
    private func palette(isFocused: Bool) -> some View {
        PaneCommandPalette(
            sections: commands,
            placeholder: store.configuration.palettePlaceholder,
            placement: .pane,
            isActive: isFocused,
            promptID: Binding {
                isFocused ? store.palettePromptID : nil
            } set: { id in
                if isFocused { store.palettePromptID = id }
            },
            onDismiss: { store.dismissPalette() }
        )
        // Puts the palette where it sits in an empty tab, for a pane at the top of the tab.
        .padding(.top, PaneMetrics.paletteOffset - PaneMetrics.titleBarHeight)
        .onChange(of: isFocused) {
            // A prompt belongs to the pane it was asked in, so it doesn't follow focus to another empty pane.
            if !isFocused { store.palettePromptID = nil }
        }
    }
}

/// The bar at the top of a pane: back and forward, the breadcrumb, and the split, expand and close controls.
/// When the pane is too narrow for all of it, the breadcrumb and the controls collapse.
private struct PaneTitleBar<Route: PaneRoute>: View {
    let store: PaneStore<Route>
    let tab: PaneTab<Route>
    let pane: Pane<Route>
    let description: PaneDescription<Route>
    let windowRole: PaneWindowRole
    let move: GestureState<PaneMove?>
    let onDrop: (CGPoint) -> Void

    /// The window's close, minimize and zoom buttons in the bar's coordinates, while this bar holds them.
    @State private var windowControls: CGRect?

    private static var padding: CGFloat { 12 }

    /// A pane can be dragged elsewhere when there is another pane showing to drop it on. The pane holding the
    /// window buttons stays put: dragging its title bar moves the window, and the other panes are moved around it.
    private var canMove: Bool {
        store.configuration.allowsSplits && tab.panes.count > 1 && tab.expandedPaneID == nil && windowRole != .titleBar
    }

    /// How much the bar shows. A pane uses the fullest one it has room for.
    private enum Density {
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

        var showsNavigation: Bool { self != .bare && self != .menuOnly }
        var showsBreadcrumb: Bool { self == .regular || self == .compact || self == .minimal }
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            bar(.regular)
            bar(.compact)
            bar(.minimal)
            bar(.untitled)
            bar(.bare)
            bar(.menuOnly)
        }
        .font(.pane)
        // Narrower than the barest bar, the trailing end is cut off rather than spilling out of the pane.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .frame(height: PaneMetrics.titleBarHeight)
        .clipped()
        // Behind the controls and inside the bar's own shape, so the bare parts of the bar take the drag.
        .movesWindow(isEnabled: windowRole == .titleBar)
        .contentShape(Rectangle())
        // Simultaneous, so a drag can start on a button as well as on the bare bar. In a narrow pane there is
        // little else to grab. A breadcrumb with a menu takes the press for itself, so a drag can't start there.
        .simultaneousGesture(moveGesture, isEnabled: canMove)
        .blocksWindowDrag(isEnabled: canMove && windowRole == .beside)
        .onWindowControlsChange(
            isEnabled: windowRole == .titleBar,
            leadingInset: store.configuration.alignsWindowControls ? Self.padding : nil
        ) {
            windowControls = $0
        }
        .onChange(of: windowRole) {
            if windowRole != .titleBar { windowControls = nil }
        }
    }

    /// Dragging the title bar carries the pane to a new place in the tab.
    private var moveGesture: some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .named(PaneMove.space))
            .updating(move) { value, state, _ in
                state = PaneMove(paneID: pane.id, location: value.location)
            }
            .onEnded { onDrop($0.location) }
    }

    private func bar(_ density: Density) -> some View {
        HStack(spacing: 8) {
            if let windowControls {
                // Keeps the bar's content clear of the window buttons.
                Color.clear.frame(width: max(0, windowControls.maxX - Self.padding))
            }
            if density.showsNavigation {
                HStack(spacing: 4) {
                    PaneGlyphButton(symbol: "chevron.left", help: "Back", isEnabled: pane.history.canGoBack) {
                        store.goBack(pane.id)
                    }
                    PaneGlyphButton(symbol: "chevron.right", help: "Forward", isEnabled: pane.history.canGoForward) {
                        store.goForward(pane.id)
                    }
                }
            }
            if density.showsBreadcrumb {
                breadcrumb(density)
            }
            Spacer(minLength: 0)
            controls(density)
        }
        .padding(.horizontal, Self.padding)
    }

    // MARK: Breadcrumb

    private func breadcrumb(_ density: Density) -> some View {
        HStack(spacing: 0) {
            if density == .regular || density == .compact {
                ForEach(Array(description.ancestors.enumerated()), id: \.offset) { _, crumb in
                    PaneCrumbButton(
                        title: crumb.title, icon: crumb.icon, route: crumb.route, menu: crumb.menu,
                        isCurrent: false, showsTitle: density == .regular || crumb.icon == nil
                    ) { route in
                        store.open(route, from: pane.id)
                    }
                }
            }
            PaneCrumbButton(
                title: description.title, icon: description.icon, route: pane.route, menu: description.menu,
                isCurrent: true, showsTitle: true,
                // Past the regular bar the title may be cut short, so a bar counts as fitting with part of it
                // showing.
                titleFittingWidth: density == .regular ? nil : PaneMetrics.minimumTitleWidth
            ) { route in
                store.open(route, from: pane.id)
            }
        }
        .padding(.horizontal, 4)
    }

    // MARK: Controls

    @ViewBuilder
    private func controls(_ density: Density) -> some View {
        let allowsSplits = store.configuration.allowsSplits
        let isCompact = density != .regular
        // Without splits there is no menu for the close button to go into, so it stays.
        let closesFromMenu = density == .menuOnly && allowsSplits
        let isExpanded = tab.expandedPaneID == pane.id
        let expandTitle = isExpanded ? "Restore Panes" : "Expand Pane"
        let canExpand = tab.panes.count > 1

        HStack(spacing: 16) {
            if allowsSplits, isCompact {
                Menu {
                    Button("Split Pane Right", systemImage: "rectangle.split.2x1") { store.split(.right, pane: pane.id) }
                    Button("Split Pane Down", systemImage: "rectangle.split.1x2") { store.split(.down, pane: pane.id) }
                    Button(expandTitle, systemImage: expandSymbol(isExpanded)) { store.toggleExpanded(pane.id) }
                        .disabled(!canExpand)
                    if closesFromMenu {
                        Divider()
                        Button("Close Pane", systemImage: "xmark") { store.closePane(pane.id) }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .foregroundStyle(.secondary)
                        .frame(width: 16, height: 13)
                        .contentShape(Rectangle().inset(by: -6))
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Pane Options")
            } else if allowsSplits {
                PaneGlyphButton(symbol: "rectangle.split.2x1", help: "Split Pane Right") {
                    store.split(.right, pane: pane.id)
                }
                PaneGlyphButton(symbol: "rectangle.split.1x2", help: "Split Pane Down") {
                    store.split(.down, pane: pane.id)
                }
                PaneGlyphButton(symbol: expandSymbol(isExpanded), help: expandTitle, isEnabled: canExpand) {
                    store.toggleExpanded(pane.id)
                }
            }
            if !closesFromMenu {
                PaneGlyphButton(symbol: "xmark", help: "Close Pane") {
                    store.closePane(pane.id)
                }
            }
        }
    }

    private func expandSymbol(_ isExpanded: Bool) -> String {
        isExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
    }
}
