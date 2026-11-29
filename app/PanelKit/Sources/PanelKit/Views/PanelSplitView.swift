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

    var body: some View {
        GeometryReader { proxy in
            let bounds = CGRect(origin: .zero, size: proxy.size)
            let visible = tab.arrangement(in: bounds, spacing: PanelMetrics.gutter)
            // Panels hidden behind an expanded one keep their split frames, so they don't lay out again.
            let resting = tab.layout?.arrangement(in: bounds, spacing: PanelMetrics.gutter).frames ?? [:]

            ZStack(alignment: .topLeading) {
                ForEach(tab.panels) { panel in
                    let isVisible = visible.frames[panel.id] != nil
                    let frame = visible.frames[panel.id] ?? resting[panel.id] ?? bounds
                    PanelCard(
                        store: store, tab: tab, panel: panel, isActive: isActive,
                        describe: describe, content: content
                    )
                    .frame(width: frame.width, height: frame.height)
                    .position(x: frame.midX, y: frame.midY)
                    .opacity(isVisible ? 1 : 0)
                    .allowsHitTesting(isVisible)
                    .accessibilityHidden(!isVisible)
                    .zIndex(isVisible ? 1 : 0)
                }
                ForEach(visible.dividers) { divider in
                    handle(for: divider)
                }
            }
            .animation(dragOrigin == nil ? .snappy(duration: 0.2) : nil, value: tab.layout)
            .animation(.snappy(duration: 0.2), value: tab.expandedPanelID)
        }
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

/// A panel: its title bar above the app's content, drawn as a rounded card.
private struct PanelCard<Route: PanelRoute, Content: View>: View {
    let store: PanelStore<Route>
    let tab: PanelTab<Route>
    let panel: Panel<Route>
    let isActive: Bool
    let describe: (Route) -> PanelDescription<Route>
    let content: (PanelContext<Route>) -> Content

    var body: some View {
        let isFocused = tab.focusedPanelID == panel.id
        let shape = RoundedRectangle(cornerRadius: PanelMetrics.panelRadius)
        let context = PanelContext(
            store: store, panelID: panel.id, tabID: tab.id,
            route: panel.route, isFocused: isFocused && isActive
        )

        VStack(spacing: 0) {
            PanelTitleBar(store: store, tab: tab, panel: panel, description: describe(panel.route))
            Rectangle()
                .fill(Color.panelSeparator)
                .frame(height: 1)
            content(context)
                // Navigating gives the content a fresh identity, as pushing onto a navigation stack would.
                .id(panel.route)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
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

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                PanelGlyphButton(symbol: "chevron.left", help: "Back", isEnabled: panel.history.canGoBack) {
                    store.goBack(panel.id)
                }
                PanelGlyphButton(symbol: "chevron.right", help: "Forward", isEnabled: panel.history.canGoForward) {
                    store.goForward(panel.id)
                }
            }
            ViewThatFits(in: .horizontal) {
                trailing(isCompact: false)
                trailing(isCompact: true)
            }
        }
        .font(.panel)
        .padding(.horizontal, 12)
        .frame(height: PanelMetrics.titleBarHeight)
    }

    private func trailing(isCompact: Bool) -> some View {
        HStack(spacing: 8) {
            breadcrumb(isCompact: isCompact)
            Spacer(minLength: 0)
            controls(isCompact: isCompact)
        }
    }

    // MARK: Breadcrumb

    private func breadcrumb(isCompact: Bool) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(description.ancestors.enumerated()), id: \.offset) { _, crumb in
                Button {
                    if let route = crumb.route {
                        store.open(route, from: panel.id)
                    }
                } label: {
                    HStack(spacing: 4) {
                        if let icon = crumb.icon {
                            PanelIconView(icon)
                        }
                        if !isCompact || crumb.icon == nil {
                            Text(crumb.title)
                                .foregroundStyle(Color.panelLabel)
                                .lineLimit(1)
                        }
                        Image(systemName: "chevron.compact.right")
                            .foregroundStyle(.tertiary)
                            .frame(width: 12)
                    }
                    .padding(4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(crumb.route == nil)
                .help(crumb.title)
            }
            HStack(spacing: 4) {
                if let icon = description.icon {
                    PanelIconView(icon)
                }
                Text(description.title)
                    .foregroundStyle(Color.panelLabel)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(4)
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
