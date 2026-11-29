import CoreGraphics
import Foundation

/// One area of a tab, showing a route and keeping its own back and forward stack.
///
/// A pane without a route is empty: it has been opened but not yet navigated anywhere.
public struct Pane<Route: PaneRoute>: Identifiable, Hashable, Codable, Sendable {
    public let id: UUID
    public var history: PaneHistory<Route>

    public init(id: UUID = UUID(), route: Route? = nil) {
        self.id = id
        self.history = route.map { PaneHistory($0) } ?? PaneHistory()
    }

    public var route: Route? { history.current }

    public var isEmpty: Bool { route == nil }
}

/// A tab: zero or more panes and the split layout that arranges them.
public struct PaneTab<Route: PaneRoute>: Identifiable, Hashable, Codable, Sendable {
    public let id: UUID
    /// A name the user gave the tab. When nil, the tab is titled after `titlePane`.
    public var customTitle: String?
    public private(set) var panes: [Pane<Route>]
    public private(set) var layout: SplitLayout?
    public private(set) var focusedPaneID: UUID?
    /// The pane that temporarily fills the tab, hiding the others.
    public private(set) var expandedPaneID: UUID?

    public init(id: UUID = UUID(), route: Route? = nil) {
        self.id = id
        self.panes = []
        if let route {
            addPane(route)
        }
    }

    /// Whether the tab has no panes at all. A tab whose panes are all empty is not itself empty.
    public var isEmpty: Bool { panes.isEmpty }

    public var focusedPane: Pane<Route>? {
        focusedPaneID.flatMap(pane)
    }

    public func pane(_ id: UUID) -> Pane<Route>? {
        panes.first { $0.id == id }
    }

    /// The pane the tab is titled after. That is the focused pane, unless it is empty: then it is the nearest
    /// pane in reading order that shows something, looking back before looking ahead, so splitting a pane
    /// doesn't rename the tab. Nil when every pane is empty.
    public var titlePane: Pane<Route>? {
        if let focusedPane, !focusedPane.isEmpty { return focusedPane }
        let order = (layout?.paneIDs ?? []).compactMap(pane)
        let index = order.firstIndex { $0.id == focusedPaneID } ?? 0
        return order[..<index].last { !$0.isEmpty } ?? order[index...].first { !$0.isEmpty }
    }

    // MARK: Panes

    /// Adds a pane showing `route` and focuses it. Without a route the pane starts empty. The pane goes beside
    /// `target`, or beside the focused pane when no target is given.
    @discardableResult
    public mutating func addPane(_ route: Route?, beside target: UUID? = nil, direction: SplitDirection = .right) -> UUID {
        let pane = Pane(route: route)
        if var layout, let anchor = target ?? focusedPaneID ?? layout.paneIDs.last {
            layout.insert(pane.id, beside: anchor, direction: direction)
            self.layout = layout
        } else {
            layout = .pane(pane.id)
        }
        panes.append(pane)
        focusedPaneID = pane.id
        expandedPaneID = nil
        return pane.id
    }

    /// Removes a pane. Focus moves to the pane before it in reading order, or the one after.
    public mutating func closePane(_ id: UUID) {
        guard let layout, let position = layout.paneIDs.firstIndex(of: id) else { return }
        let remaining = layout.removing(id)
        self.layout = remaining
        panes.removeAll { $0.id == id }

        if focusedPaneID == id {
            let order = remaining?.paneIDs ?? []
            focusedPaneID = order.isEmpty ? nil : order[max(position - 1, 0)]
        }
        if expandedPaneID == id || panes.count < 2 {
            expandedPaneID = nil
        }
    }

    /// Moves a pane next to another pane in the tab and focuses it. Returns false when nothing would change.
    @discardableResult
    public mutating func movePane(_ id: UUID, beside target: UUID, direction: SplitDirection) -> Bool {
        guard let moved = layout?.moving(id, beside: target, direction: direction) else { return false }
        layout = moved
        focusedPaneID = id
        expandedPaneID = nil
        return true
    }

    /// Moves a pane one step in a direction and focuses it. See `SplitLayout.moving(_:toward:)` for what a
    /// step is. Returns false when the pane can't go that way.
    @discardableResult
    public mutating func movePane(_ id: UUID, toward direction: SplitDirection) -> Bool {
        guard canMovePane(id, toward: direction), let moved = layout?.moving(id, toward: direction) else {
            return false
        }
        layout = moved
        focusedPaneID = id
        return true
    }

    /// Whether a pane has somewhere to go in a direction. Nothing moves while a pane is expanded.
    public func canMovePane(_ id: UUID, toward direction: SplitDirection) -> Bool {
        expandedPaneID == nil && layout?.moving(id, toward: direction) != nil
    }

    public mutating func focus(_ id: UUID) {
        guard pane(id) != nil, focusedPaneID != id else { return }
        focusedPaneID = id
        if expandedPaneID != nil {
            expandedPaneID = nil
        }
    }

    /// Moves focus to the pane next to the focused one. Returns false when there is nothing in that direction.
    @discardableResult
    public mutating func focusNeighbor(_ direction: SplitDirection) -> Bool {
        guard let focusedPaneID, let neighbor = layout?.neighbor(of: focusedPaneID, toward: direction) else {
            return false
        }
        focus(neighbor)
        return true
    }

    /// Expands a pane to fill the tab, or restores the split if it is already expanded.
    public mutating func toggleExpanded(_ id: UUID) {
        guard pane(id) != nil else { return }
        if expandedPaneID == id {
            expandedPaneID = nil
        } else if panes.count > 1 {
            focusedPaneID = id
            expandedPaneID = id
        }
    }

    public mutating func updateHistory(of id: UUID, _ body: (inout PaneHistory<Route>) -> Void) {
        guard let index = panes.firstIndex(where: { $0.id == id }) else { return }
        body(&panes[index].history)
    }

    public mutating func resize(split id: UUID, divider index: Int, to share: Double, minimum: Double = 0.1) {
        layout?.resize(split: id, divider: index, to: share, minimum: minimum)
    }

    // MARK: Geometry

    /// Where each visible pane and divider goes. An expanded pane takes the whole area on its own.
    public func arrangement(in bounds: CGRect, spacing: CGFloat) -> SplitLayout.Arrangement {
        if let expandedPaneID {
            return SplitLayout.Arrangement(frames: [expandedPaneID: bounds])
        }
        return layout?.arrangement(in: bounds, spacing: spacing) ?? SplitLayout.Arrangement()
    }
}
