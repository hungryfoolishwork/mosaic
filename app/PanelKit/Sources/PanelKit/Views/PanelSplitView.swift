import SwiftUI

/// What a panel's content view is given: where it is, and ways to navigate from there.
@MainActor
public struct PanelContext<Route: PanelRoute> {
    public let store: PanelStore<Route>
    public let panelID: UUID
    public let tabID: UUID
    /// The route the panel is showing.
    public let route: Route
    /// Whether this is the focused panel of the selected tab.
    public let isFocused: Bool

    /// Navigates this panel to `route`, adding to its history.
    public func navigate(to route: Route) {
        store.open(route, in: .focusedPanel, from: panelID)
    }

    /// Opens `route` somewhere else: a new tab, or a split beside this panel.
    public func open(_ route: Route, in target: PanelOpenTarget) {
        store.open(route, in: target, from: panelID)
    }

    public func close() {
        store.closePanel(panelID)
    }
}

/// Lays out one tab's panels and the dividers between them.
///
/// Panels are positioned from computed frames rather than nested stacks, so a panel keeps its view identity,
/// and with it its scroll position and other state, when the layout around it changes.
struct PanelSplitView<Route: PanelRoute, Content: View>: View {
    let store: PanelStore<Route>
    let tab: PanelTab<Route>
    /// Whether this is the selected tab. Other tabs stay alive but hidden.
    let isActive: Bool
    let describe: (Route) -> PanelDescription<Route>
    let content: (PanelContext<Route>) -> Content

    /// The leading share of the divider being dragged, as it was when the drag began.
    @State private var dragOrigin: Double?
    /// The panel being dragged to a new place, and where the pointer has taken it.
    @GestureState private var move: PanelMove?

    var body: some View {
        GeometryReader { proxy in
            let bounds = CGRect(origin: .zero, size: proxy.size)
            let visible = tab.arrangement(in: bounds, spacing: PanelMetrics.gutter)
            // Panels hidden behind an expanded one keep their split frames, so they don't lay out again.
            let resting = tab.layout?.arrangement(in: bounds, spacing: PanelMetrics.gutter).frames ?? [:]
            let drop = move.flatMap { dropTarget(for: $0.panelID, at: $0.location, in: visible) }

            ZStack(alignment: .topLeading) {
                ForEach(tab.panels) { panel in
                    let isVisible = visible.frames[panel.id] != nil
                    let frame = visible.frames[panel.id] ?? resting[panel.id] ?? bounds
                    PanelCard(
                        store: store, tab: tab, panel: panel, isActive: isActive,
                        describe: describe, content: content, move: _move
                    ) { location in
                        if let target = dropTarget(for: panel.id, at: location, in: visible) {
                            store.movePanel(panel.id, beside: target.panelID, direction: target.direction)
                        }
                    }
                    .frame(width: frame.width, height: frame.height)
                    .overlay {
                        // A wash rather than opacity: fading the card would let its outline's shadow show
                        // through, and can't fade content drawn by AppKit views.
                        if move?.panelID == panel.id {
                            RoundedRectangle(cornerRadius: PanelMetrics.panelRadius)
                                .fill(Color.panelGutter.opacity(0.6))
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
                if let drop, let frame = visible.frame(of: drop, spacing: PanelMetrics.gutter) {
                    PanelDropHighlight()
                        .frame(width: frame.width, height: frame.height)
                        .position(x: frame.midX, y: frame.midY)
                        .zIndex(3)
                        .transition(.opacity)
                }
                if let move, let panel = tab.panel(move.panelID) {
                    PanelMoveChip(description: describe(panel.route))
                        .position(x: move.location.x, y: move.location.y + 24)
                        .zIndex(4)
                }
            }
            .coordinateSpace(.named(PanelMove.space))
            .animation(dragOrigin == nil ? .snappy(duration: 0.2) : nil, value: tab.layout)
            .animation(.snappy(duration: 0.2), value: tab.expandedPanelID)
            .animation(.snappy(duration: 0.15), value: drop)
        }
    }

    /// Where dropping a panel at `location` would put it, or nil when a drop there would change nothing.
    private func dropTarget(
        for panelID: UUID, at location: CGPoint, in arrangement: SplitLayout.Arrangement
    ) -> SplitLayout.DropTarget? {
        guard let target = arrangement.dropTarget(at: location, spacing: PanelMetrics.gutter),
              tab.layout?.moving(panelID, beside: target.panelID, direction: target.direction) != nil
        else { return nil }
        return target
    }

    private func handle(for divider: SplitLayout.Divider) -> some View {
        let isHorizontal = divider.axis == .horizontal
        let minimum = divider.extent > 0 ? Double(PanelMetrics.minimumPanelLength / divider.extent) : 0.5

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

/// A panel on its way to a new place in the tab.
private struct PanelMove: Equatable {
    /// The coordinate space `location` is measured in: the area the tab's panels are laid out in.
    static let space = "PanelSplitView"

    var panelID: UUID
    var location: CGPoint
}

/// Marks the half of a panel that a dragged panel would take.
private struct PanelDropHighlight: View {
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PanelMetrics.panelRadius)
        shape
            .fill(Color.accentColor.opacity(0.16))
            .overlay { shape.strokeBorder(Color.accentColor.opacity(0.7), lineWidth: 1.5) }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The dragged panel's icon and title, following the pointer.
private struct PanelMoveChip<Route: PanelRoute>: View {
    let description: PanelDescription<Route>

    var body: some View {
        HStack(spacing: 4) {
            if let icon = description.icon {
                PanelIconView(icon)
            }
            Text(description.title)
                .foregroundStyle(Color.panelLabel)
                .lineLimit(1)
        }
        .font(.panel)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background {
            Capsule()
                .fill(Color.panelSurface)
                .shadow(color: .black.opacity(0.2), radius: 6, y: 2)
        }
        .overlay { Capsule().strokeBorder(Color.panelSeparator) }
        .fixedSize()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A panel: its title bar above the app's content, drawn as a rounded card.
private struct PanelCard<Route: PanelRoute, Content: View>: View {
    let store: PanelStore<Route>
    let tab: PanelTab<Route>
    let panel: Panel<Route>
    let isActive: Bool
    let describe: (Route) -> PanelDescription<Route>
    let content: (PanelContext<Route>) -> Content
    let move: GestureState<PanelMove?>
    /// Called when a drag of this panel's title bar ends, with where it ended.
    let onDrop: (CGPoint) -> Void

    var body: some View {
        let isFocused = tab.focusedPanelID == panel.id
        let shape = RoundedRectangle(cornerRadius: PanelMetrics.panelRadius)
        let context = PanelContext(
            store: store, panelID: panel.id, tabID: tab.id,
            route: panel.route, isFocused: isFocused && isActive
        )

        VStack(spacing: 0) {
            PanelTitleBar(
                store: store, tab: tab, panel: panel, description: describe(panel.route),
                move: move, onDrop: onDrop
            )
            Rectangle()
                .fill(Color.panelSeparator)
                .frame(height: 1)
            content(context)
                // Navigating gives the content a fresh identity, as pushing onto a navigation stack would.
                .id(panel.route)
                // A minimum of zero keeps content that wants more room from pushing the card past its frame.
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        }
        .clipShape(shape)
        .panelSurface(shape, isRaised: isFocused)
        .onPanelClick(isEnabled: isActive) { store.focus(panel.id) }
    }
}

/// The bar at the top of a panel: back and forward, the breadcrumb, and the split, expand and close controls.
/// When the panel is too narrow for all of it, the breadcrumb and the controls collapse.
private struct PanelTitleBar<Route: PanelRoute>: View {
    let store: PanelStore<Route>
    let tab: PanelTab<Route>
    let panel: Panel<Route>
    let description: PanelDescription<Route>
    let move: GestureState<PanelMove?>
    let onDrop: (CGPoint) -> Void

    /// A panel can be dragged elsewhere when there is another panel showing to drop it on.
    private var canMove: Bool {
        store.configuration.allowsSplits && tab.panels.count > 1 && tab.expandedPanelID == nil
    }

    /// How much the bar shows. A panel uses the fullest one it has room for.
    private enum Density {
        /// Everything, with breadcrumb titles and each control as its own button.
        case regular
        /// Earlier breadcrumbs as icons, and the controls behind a menu.
        case compact
        /// No earlier breadcrumbs.
        case minimal
        /// No back and forward buttons either.
        case bare
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            bar(.regular)
            bar(.compact)
            bar(.minimal)
            bar(.bare)
        }
        .font(.panel)
        // Narrower than the barest bar, the trailing end is cut off rather than spilling out of the panel.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .frame(height: PanelMetrics.titleBarHeight)
        .clipped()
        .contentShape(Rectangle())
        // Simultaneous, so a drag can start on the breadcrumb or a button as well as on the bare bar. In a
        // narrow panel there is little else to grab.
        .simultaneousGesture(moveGesture, isEnabled: canMove)
    }

    /// Dragging the title bar carries the panel to a new place in the tab.
    private var moveGesture: some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .named(PanelMove.space))
            .updating(move) { value, state, _ in
                state = PanelMove(panelID: panel.id, location: value.location)
            }
            .onEnded { onDrop($0.location) }
    }

    private func bar(_ density: Density) -> some View {
        HStack(spacing: 8) {
            if density != .bare {
                HStack(spacing: 4) {
                    PanelGlyphButton(symbol: "chevron.left", help: "Back", isEnabled: panel.history.canGoBack) {
                        store.goBack(panel.id)
                    }
                    PanelGlyphButton(symbol: "chevron.right", help: "Forward", isEnabled: panel.history.canGoForward) {
                        store.goForward(panel.id)
                    }
                }
            }
            breadcrumb(density)
            Spacer(minLength: 0)
            controls(isCompact: density != .regular)
        }
        .padding(.horizontal, 12)
    }

    // MARK: Breadcrumb

    private func breadcrumb(_ density: Density) -> some View {
        HStack(spacing: 0) {
            if density == .regular || density == .compact {
                ForEach(Array(description.ancestors.enumerated()), id: \.offset) { _, crumb in
                    PanelCrumbButton(
                        title: crumb.title, icon: crumb.icon, route: crumb.route, menu: crumb.menu,
                        isCurrent: false, showsTitle: density == .regular || crumb.icon == nil
                    ) { route in
                        store.open(route, from: panel.id)
                    }
                }
            }
            PanelCrumbButton(
                title: description.title, icon: description.icon, route: panel.route, menu: description.menu,
                isCurrent: true, showsTitle: true,
                // Past the regular bar the title may be cut short, so a bar counts as fitting with only the
                // start of it showing.
                titleIdealWidth: density == .regular ? nil : 16
            ) { route in
                store.open(route, from: panel.id)
            }
        }
        .padding(.horizontal, 4)
    }

    // MARK: Controls

    @ViewBuilder
    private func controls(isCompact: Bool) -> some View {
        let allowsSplits = store.configuration.allowsSplits
        let isExpanded = tab.expandedPanelID == panel.id
        let expandTitle = isExpanded ? "Restore Panels" : "Expand Panel"
        let canExpand = tab.panels.count > 1

        HStack(spacing: 16) {
            if allowsSplits, isCompact {
                Menu {
                    Button("Split Panel Right", systemImage: "rectangle.split.2x1") { store.split(.right, panel: panel.id) }
                    Button("Split Panel Down", systemImage: "rectangle.split.1x2") { store.split(.down, panel: panel.id) }
                    Button(expandTitle, systemImage: expandSymbol(isExpanded)) { store.toggleExpanded(panel.id) }
                        .disabled(!canExpand)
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
                .help("Panel Options")
            } else if allowsSplits {
                PanelGlyphButton(symbol: "rectangle.split.2x1", help: "Split Panel Right") {
                    store.split(.right, panel: panel.id)
                }
                PanelGlyphButton(symbol: "rectangle.split.1x2", help: "Split Panel Down") {
                    store.split(.down, panel: panel.id)
                }
                PanelGlyphButton(symbol: expandSymbol(isExpanded), help: expandTitle, isEnabled: canExpand) {
                    store.toggleExpanded(panel.id)
                }
            }
            PanelGlyphButton(symbol: "xmark", help: "Close Panel", width: 12) {
                store.closePanel(panel.id)
            }
        }
    }

    private func expandSymbol(_ isExpanded: Bool) -> String {
        isExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
    }
}
