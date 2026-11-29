import CoreGraphics
import Foundation

/// One pane of content with its own back and forward stack.
public struct Panel<Route: PanelRoute>: Identifiable, Hashable, Codable, Sendable {
    public let id: UUID
    public var history: PanelHistory<Route>

    public init(id: UUID = UUID(), route: Route) {
        self.id = id
        self.history = PanelHistory(route)
    }

    public var route: Route { history.current }
}

/// A tab: zero or more panels and the split layout that arranges them.
public struct PanelTab<Route: PanelRoute>: Identifiable, Hashable, Codable, Sendable {
    public let id: UUID
    /// A name the user gave the tab. When nil, the tab is titled after its focused panel.
    public var customTitle: String?
    public private(set) var panels: [Panel<Route>]
    public private(set) var layout: SplitLayout?
    public private(set) var focusedPanelID: UUID?
    /// The panel that temporarily fills the tab, hiding the others.
    public private(set) var expandedPanelID: UUID?

    public init(id: UUID = UUID(), route: Route? = nil) {
        self.id = id
        self.panels = []
        if let route {
            addPanel(route)
        }
    }

    public var isEmpty: Bool { panels.isEmpty }

    public var focusedPanel: Panel<Route>? {
        focusedPanelID.flatMap(panel)
    }

    public func panel(_ id: UUID) -> Panel<Route>? {
        panels.first { $0.id == id }
    }

    // MARK: Panels

    /// Adds a panel showing `route` and focuses it. The panel goes beside `target`, or beside the focused panel
    /// when no target is given.
    @discardableResult
    public mutating func addPanel(_ route: Route, beside target: UUID? = nil, direction: SplitDirection = .right) -> UUID {
        let panel = Panel(route: route)
        if var layout, let anchor = target ?? focusedPanelID ?? layout.panelIDs.last {
            layout.insert(panel.id, beside: anchor, direction: direction)
            self.layout = layout
        } else {
            layout = .panel(panel.id)
        }
        panels.append(panel)
        focusedPanelID = panel.id
        expandedPanelID = nil
        return panel.id
    }

    /// Removes a panel. Focus moves to the panel before it in reading order, or the one after.
    public mutating func closePanel(_ id: UUID) {
        guard let layout, let position = layout.panelIDs.firstIndex(of: id) else { return }
        let remaining = layout.removing(id)
        self.layout = remaining
        panels.removeAll { $0.id == id }

        if focusedPanelID == id {
            let order = remaining?.panelIDs ?? []
            focusedPanelID = order.isEmpty ? nil : order[max(position - 1, 0)]
        }
        if expandedPanelID == id || panels.count < 2 {
            expandedPanelID = nil
        }
    }

    /// Moves a panel next to another panel in the tab and focuses it. Returns false when nothing would change.
    @discardableResult
    public mutating func movePanel(_ id: UUID, beside target: UUID, direction: SplitDirection) -> Bool {
        guard let moved = layout?.moving(id, beside: target, direction: direction) else { return false }
        layout = moved
        focusedPanelID = id
        expandedPanelID = nil
        return true
    }

    /// Moves a panel one step in a direction and focuses it. See `SplitLayout.moving(_:toward:)` for what a
    /// step is. Returns false when the panel can't go that way.
    @discardableResult
    public mutating func movePanel(_ id: UUID, toward direction: SplitDirection) -> Bool {
        guard canMovePanel(id, toward: direction), let moved = layout?.moving(id, toward: direction) else {
            return false
        }
        layout = moved
        focusedPanelID = id
        return true
    }

    /// Whether a panel has somewhere to go in a direction. Nothing moves while a panel is expanded.
    public func canMovePanel(_ id: UUID, toward direction: SplitDirection) -> Bool {
        expandedPanelID == nil && layout?.moving(id, toward: direction) != nil
    }

    public mutating func focus(_ id: UUID) {
        guard panel(id) != nil, focusedPanelID != id else { return }
        focusedPanelID = id
        if expandedPanelID != nil {
            expandedPanelID = nil
        }
    }

    /// Moves focus to the panel next to the focused one. Returns false when there is nothing in that direction.
    @discardableResult
    public mutating func focusNeighbor(_ direction: SplitDirection) -> Bool {
        guard let focusedPanelID, let neighbor = layout?.neighbor(of: focusedPanelID, toward: direction) else {
            return false
        }
        focus(neighbor)
        return true
    }

    /// Expands a panel to fill the tab, or restores the split if it is already expanded.
    public mutating func toggleExpanded(_ id: UUID) {
        guard panel(id) != nil else { return }
        if expandedPanelID == id {
            expandedPanelID = nil
        } else if panels.count > 1 {
            focusedPanelID = id
            expandedPanelID = id
        }
    }

    public mutating func updateHistory(of id: UUID, _ body: (inout PanelHistory<Route>) -> Void) {
        guard let index = panels.firstIndex(where: { $0.id == id }) else { return }
        body(&panels[index].history)
    }

    public mutating func resize(split id: UUID, divider index: Int, to share: Double, minimum: Double = 0.1) {
        layout?.resize(split: id, divider: index, to: share, minimum: minimum)
    }

    // MARK: Geometry

    /// Where each visible panel and divider goes. An expanded panel takes the whole area on its own.
    public func arrangement(in bounds: CGRect, spacing: CGFloat) -> SplitLayout.Arrangement {
        if let expandedPanelID {
            return SplitLayout.Arrangement(frames: [expandedPanelID: bounds])
        }
        return layout?.arrangement(in: bounds, spacing: spacing) ?? SplitLayout.Arrangement()
    }
}
