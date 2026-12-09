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

/// A pane lifted out of a tab's split. It is drawn over the tab's other panes, where it can be dragged about
/// and resized, or minimized to a chip at the bottom of the tab.
public struct PaneFloat: Identifiable, Hashable, Codable, Sendable {
    /// The pane's ID.
    public let id: UUID
    /// Where the pane was put, in points from the top leading corner of the tab's area. The area may since have
    /// become too small for it: `frame(in:)` gives where it shows.
    public var frame: CGRect
    /// Whether the pane is put away as a chip.
    public var isMinimized = false

    /// The smallest a floating pane can be made.
    public static let minimumSize = CGSize(width: 240, height: 160)
    /// The size a pane has when it starts to float.
    public static let defaultSize = CGSize(width: 480, height: 400)

    /// Where the pane shows in an area of this size: as close to where it was put as fits inside.
    public func frame(in bounds: CGRect) -> CGRect {
        Self.fit(frame, in: bounds)
    }

    /// `frame` made no smaller than the minimum and moved, then shrunk, to lie inside `bounds`.
    public static func fit(_ frame: CGRect, in bounds: CGRect) -> CGRect {
        let width = min(max(frame.width, minimumSize.width), max(bounds.width, 0))
        let height = min(max(frame.height, minimumSize.height), max(bounds.height, 0))
        let x = min(max(frame.minX, bounds.minX), bounds.maxX - width)
        let y = min(max(frame.minY, bounds.minY), bounds.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

/// A tab: zero or more panes and the split layout that arranges them. Some panes may float over the split
/// instead of taking part in it.
public struct PaneTab<Route: PaneRoute>: Identifiable, Hashable, Codable, Sendable {
    public let id: UUID
    /// A name the user gave the tab. When nil, the tab is titled after `titlePane`.
    public var customTitle: String?
    public private(set) var panes: [Pane<Route>]
    /// The panes in the split. A tab with panes always has at least one of them here.
    public private(set) var layout: SplitLayout?
    public private(set) var focusedPaneID: UUID?
    /// The pane that temporarily fills the tab, hiding the others.
    public private(set) var expandedPaneID: UUID?
    /// The panes floating over the split, backmost first. A minimized one is listed too, and among those the
    /// one minimized last comes last.
    public private(set) var floats: [PaneFloat]
    /// The pane in the split that last had focus, which is where a floating pane goes back to.
    private var anchorPaneID: UUID?

    public init(id: UUID = UUID(), route: Route? = nil) {
        self.id = id
        self.panes = []
        self.floats = []
        if let route {
            addPane(route)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, customTitle, panes, layout, focusedPaneID, expandedPaneID, floats, anchorPaneID
    }

    /// A tab saved before panes could float has none that do.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        customTitle = try container.decodeIfPresent(String.self, forKey: .customTitle)
        panes = try container.decode([Pane<Route>].self, forKey: .panes)
        layout = try container.decodeIfPresent(SplitLayout.self, forKey: .layout)
        focusedPaneID = try container.decodeIfPresent(UUID.self, forKey: .focusedPaneID)
        expandedPaneID = try container.decodeIfPresent(UUID.self, forKey: .expandedPaneID)
        floats = try container.decodeIfPresent([PaneFloat].self, forKey: .floats) ?? []
        anchorPaneID = try container.decodeIfPresent(UUID.self, forKey: .anchorPaneID)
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
        let order = orderedPaneIDs.compactMap(pane)
        let index = order.firstIndex { $0.id == focusedPaneID } ?? 0
        return order[..<index].last { !$0.isEmpty } ?? order[index...].first { !$0.isEmpty }
    }

    /// Every pane in a steady order: the split's panes in reading order, then the floating ones in the order
    /// they were opened. This is the order to page through them in.
    public var orderedPaneIDs: [UUID] {
        let tiled = tiledPaneIDs
        return tiled + panes.map(\.id).filter { !tiled.contains($0) }
    }

    // MARK: Panes

    /// Adds a pane showing `route` and focuses it. Without a route the pane starts empty. The pane goes beside
    /// `target`, or beside the focused pane when no target is given. A floating pane can't be split, so a pane
    /// asked for beside one goes beside the pane in the split that last had focus.
    @discardableResult
    public mutating func addPane(_ route: Route?, beside target: UUID? = nil, direction: SplitDirection = .right) -> UUID {
        let pane = Pane(route: route)
        let requested = target ?? focusedPaneID
        let anchor = requested.flatMap { isFloating($0) ? nil : $0 } ?? dockAnchorID
        if var layout, let anchor, layout.insert(pane.id, beside: anchor, direction: direction) {
            self.layout = layout
        } else {
            layout = .pane(pane.id)
        }
        panes.append(pane)
        setFocus(pane.id)
        expandedPaneID = nil
        return pane.id
    }

    /// Removes a pane. Focus moves to the pane before it in reading order, or the one after. After a floating
    /// pane it goes back to the split.
    ///
    /// Closing the split's last pane while others float puts the frontmost of those in its place, so the tab
    /// is never left with only floating panes.
    public mutating func closePane(_ id: UUID) {
        guard pane(id) != nil else { return }
        let position = tiledPaneIDs.firstIndex(of: id)
        panes.removeAll { $0.id == id }
        floats.removeAll { $0.id == id }
        if position != nil {
            layout = layout?.removing(id)
            if layout == nil, let next = floats.last(where: { !$0.isMinimized }) ?? floats.last {
                floats.removeAll { $0.id == next.id }
                layout = .pane(next.id)
            }
        }
        if anchorPaneID == id {
            anchorPaneID = nil
        }
        if focusedPaneID == id {
            let order = tiledPaneIDs
            var next = dockAnchorID
            if let position, !order.isEmpty {
                next = order[min(max(position - 1, 0), order.count - 1)]
            }
            focusedPaneID = nil
            setFocus(next)
        }
        endExpansionIfNeeded()
    }

    /// Moves a pane next to another pane in the tab and focuses it. Returns false when nothing would change.
    @discardableResult
    public mutating func movePane(_ id: UUID, beside target: UUID, direction: SplitDirection) -> Bool {
        guard let moved = layout?.moving(id, beside: target, direction: direction) else { return false }
        layout = moved
        setFocus(id)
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
        setFocus(id)
        return true
    }

    /// Whether a pane has somewhere to go in a direction. Nothing moves while a pane is expanded, and a
    /// floating pane has no place in the split to move from.
    public func canMovePane(_ id: UUID, toward direction: SplitDirection) -> Bool {
        expandedPaneID == nil && layout?.moving(id, toward: direction) != nil
    }

    /// Gives a pane the focus. A floating pane comes to the front, and a minimized one comes back out.
    ///
    /// Focus going elsewhere ends an expansion, except when it goes to a pane floating over an expanded pane
    /// of the split, which stays as it is underneath.
    public mutating func focus(_ id: UUID) {
        guard pane(id) != nil else { return }
        if let index = floats.firstIndex(where: { $0.id == id }), floats[index].isMinimized {
            floats[index].isMinimized = false
        }
        guard focusedPaneID != id else { return }
        setFocus(id)
        if let expandedPaneID, expandedPaneID != id, isFloating(expandedPaneID) || !isFloating(id) {
            self.expandedPaneID = nil
        }
    }

    /// Moves focus to the pane next to the focused one. Returns false when there is nothing in that direction.
    /// `bounds` is the tab's area, which says where the floating panes are among the others.
    @discardableResult
    public mutating func focusNeighbor(
        _ direction: SplitDirection, in bounds: CGRect = PaneTab.assumedBounds, spacing: CGFloat = 0
    ) -> Bool {
        guard let focusedPaneID,
              let neighbor = neighbor(of: focusedPaneID, toward: direction, in: bounds, spacing: spacing)
        else { return false }
        focus(neighbor)
        return true
    }

    /// The panes focus steps through: those in the split in reading order, then the floating ones that are
    /// out, in the order they were opened. Focusing a floating pane brings it to the front, so the order of
    /// `floats` changes as focus moves and can't be what is stepped through.
    public var focusOrder: [UUID] {
        tiledPaneIDs + panes.map(\.id).filter { float($0)?.isMinimized == false }
    }

    /// Moves focus along `focusOrder` by a number of panes, going around at the ends. Returns false when
    /// there is no other pane to go to.
    @discardableResult
    public mutating func focusPane(offsetBy offset: Int) -> Bool {
        let order = focusOrder
        guard order.count > 1, let focusedPaneID, let index = order.firstIndex(of: focusedPaneID) else { return false }
        let next = ((index + offset) % order.count + order.count) % order.count
        guard next != index else { return false }
        focus(order[next])
        return true
    }

    /// Expands a pane to fill the tab, or restores the others if it is already expanded.
    public mutating func toggleExpanded(_ id: UUID) {
        guard pane(id) != nil else { return }
        if expandedPaneID == id {
            expandedPaneID = nil
        } else if canExpand(id) {
            setFocus(id)
            expandedPaneID = id
        }
    }

    /// Whether a pane has anything to expand over. A pane of the split needs another there to cover. A
    /// floating pane can always grow to fill the tab.
    public func canExpand(_ id: UUID) -> Bool {
        if let float = float(id) { return !float.isMinimized }
        return tiledPaneIDs.contains(id) && tiledPaneIDs.count > 1
    }

    // MARK: Floating

    /// The IDs of the panes in the split, in reading order.
    public var tiledPaneIDs: [UUID] { layout?.paneIDs ?? [] }

    public func float(_ id: UUID) -> PaneFloat? {
        floats.first { $0.id == id }
    }

    /// Whether a pane is out of the split, minimized or not.
    public func isFloating(_ id: UUID) -> Bool {
        float(id) != nil
    }

    /// The floating panes that are minimized, the one minimized last coming last.
    public var minimizedPanes: [Pane<Route>] {
        floats.filter(\.isMinimized).compactMap { pane($0.id) }
    }

    /// Whether a pane can be lifted out of the split. The split keeps at least one pane, so a pane on its own
    /// there stays.
    public func canFloat(_ id: UUID) -> Bool {
        tiledPaneIDs.contains(id) && tiledPaneIDs.count > 1
    }

    /// Lifts a pane out of the split to float over it, in front of any others, and focuses it. Without a frame
    /// it takes the usual place for a new floating pane in `bounds`, the tab's area.
    @discardableResult
    public mutating func floatPane(_ id: UUID, frame: CGRect? = nil, in bounds: CGRect = PaneTab.assumedBounds) -> Bool {
        guard canFloat(id), let remaining = layout?.removing(id) else { return false }
        layout = remaining
        if anchorPaneID == id {
            anchorPaneID = nil
        }
        floats.append(PaneFloat(id: id, frame: frame ?? newFloatFrame(in: bounds)))
        focusedPaneID = nil
        setFocus(id)
        expandedPaneID = nil
        return true
    }

    /// Puts a floating pane back in the split, to the right of the pane there that last had focus, and
    /// focuses it.
    @discardableResult
    public mutating func dockPane(_ id: UUID) -> Bool {
        guard isFloating(id) else { return false }
        floats.removeAll { $0.id == id }
        if var layout, let anchor = dockAnchorID, layout.insert(id, beside: anchor, direction: .right) {
            self.layout = layout
        } else {
            layout = .pane(id)
        }
        focusedPaneID = nil
        setFocus(id)
        expandedPaneID = nil
        return true
    }

    /// Puts a floating pane away as a chip. Focus goes back to the split.
    @discardableResult
    public mutating func minimizePane(_ id: UUID) -> Bool {
        guard let index = floats.firstIndex(where: { $0.id == id }), !floats[index].isMinimized else { return false }
        var float = floats.remove(at: index)
        float.isMinimized = true
        floats.append(float)
        if expandedPaneID == id {
            expandedPaneID = nil
        }
        if focusedPaneID == id {
            focusedPaneID = nil
            setFocus(dockAnchorID)
        }
        return true
    }

    /// Moves or resizes a floating pane. The frame is kept inside `bounds`, the tab's area.
    public mutating func setFloatFrame(_ frame: CGRect, of id: UUID, in bounds: CGRect) {
        guard let index = floats.firstIndex(where: { $0.id == id }) else { return }
        floats[index].frame = PaneFloat.fit(frame, in: bounds)
    }

    /// Where a pane that starts to float goes: toward the bottom trailing corner, stepping up and to the left
    /// of any floating pane that is already there.
    private func newFloatFrame(in bounds: CGRect) -> CGRect {
        let inset: CGFloat = 32
        let step: CGFloat = 24
        let size = CGSize(
            width: min(PaneFloat.defaultSize.width, bounds.width - inset * 2),
            height: min(PaneFloat.defaultSize.height, bounds.height - inset * 2)
        )
        var frame = PaneFloat.fit(
            CGRect(x: bounds.maxX - inset - size.width, y: bounds.maxY - inset - size.height, width: size.width, height: size.height),
            in: bounds
        )
        let taken = floats.filter { !$0.isMinimized }.map { $0.frame(in: bounds).origin }
        while taken.contains(where: { abs($0.x - frame.minX) < 1 && abs($0.y - frame.minY) < 1 }),
              frame.minX - step >= bounds.minX, frame.minY - step >= bounds.minY {
            frame.origin.x -= step
            frame.origin.y -= step
        }
        return frame
    }

    /// The pane of the split a floating pane goes back beside: the one that last had focus, or the last one
    /// in reading order.
    private var dockAnchorID: UUID? {
        let tiled = tiledPaneIDs
        if let anchorPaneID, tiled.contains(anchorPaneID) { return anchorPaneID }
        return tiled.last
    }

    /// Moves the focus, keeping track of what follows from it: a floating pane comes to the front, and a pane
    /// of the split becomes the one a floating pane would go back beside.
    private mutating func setFocus(_ id: UUID?) {
        focusedPaneID = id
        guard let id else { return }
        if let index = floats.firstIndex(where: { $0.id == id }) {
            if !floats[index].isMinimized, let last = floats.lastIndex(where: { !$0.isMinimized }), index != last {
                floats.insert(floats.remove(at: index), at: last)
            }
        } else {
            anchorPaneID = id
        }
    }

    private mutating func endExpansionIfNeeded() {
        if let expandedPaneID, pane(expandedPaneID) == nil || !canExpand(expandedPaneID) {
            self.expandedPaneID = nil
        }
    }

    public mutating func updateHistory(of id: UUID, _ body: (inout PaneHistory<Route>) -> Void) {
        guard let index = panes.firstIndex(where: { $0.id == id }) else { return }
        body(&panes[index].history)
    }

    public mutating func resize(split id: UUID, divider index: Int, to share: Double, minimum: Double = 0.1) {
        layout?.resize(split: id, divider: index, to: share, minimum: minimum)
    }

    // MARK: Balancing

    /// Whether the split has panes to even out. It takes two: a pane on its own there already fills the tab.
    public var canBalancePanes: Bool { tiledPaneIDs.count > 1 }

    /// Evens out the split, so that its panes come out the same size along each axis. See
    /// `SplitLayout.balanced()` for the rule. Returns false when the split was already balanced.
    ///
    /// Only the split changes. A floating pane is outside it and keeps its place and size, and a minimized
    /// one stays minimized. A pane that is expanded stays expanded, over a split that is balanced for when
    /// the others come back.
    @discardableResult
    public mutating func balancePanes() -> Bool {
        guard let balanced = layout?.balanced(), balanced != layout else { return false }
        layout = balanced
        return true
    }

    /// Evens out the two sides of one divider, leaving the rest of the split as it is. See
    /// `SplitLayout.balancing(split:divider:)`.
    public mutating func balance(split id: UUID, divider index: Int) {
        layout = layout?.balancing(split: id, divider: index)
    }

    // MARK: Geometry

    /// The area assumed for a tab where the real one isn't known, such as before it has been on screen.
    public static var assumedBounds: CGRect { CGRect(x: 0, y: 0, width: 1024, height: 700) }

    /// Where each visible pane of the split and each divider goes. An expanded pane takes the whole area on
    /// its own, whether it is in the split or floating.
    public func arrangement(in bounds: CGRect, spacing: CGFloat) -> SplitLayout.Arrangement {
        if let expandedPaneID {
            return SplitLayout.Arrangement(frames: [expandedPaneID: bounds])
        }
        return layout?.arrangement(in: bounds, spacing: spacing) ?? SplitLayout.Arrangement()
    }

    /// The floating panes that show and where, backmost first. Minimized panes are left out. So is every
    /// floating pane while one of them is expanded: the expanded one is in `arrangement`, and it covers the rest.
    public func floatFrames(in bounds: CGRect) -> [(id: UUID, frame: CGRect)] {
        if let expandedPaneID, isFloating(expandedPaneID) { return [] }
        return floats.filter { !$0.isMinimized }.map { ($0.id, $0.frame(in: bounds)) }
    }

    /// The pane to go to from `id` in a direction, or nil when there is none that way or a pane is expanded.
    ///
    /// With nothing floating this is the pane sharing that edge in the split. Floating panes lie over the
    /// split, so with one showing the choice goes by where the panes are: the nearest pane whose middle is
    /// farther that way, preferring one that lines up with `id` across the direction of travel.
    public func neighbor(
        of id: UUID, toward direction: SplitDirection, in bounds: CGRect = PaneTab.assumedBounds, spacing: CGFloat = 0
    ) -> UUID? {
        guard expandedPaneID == nil else { return nil }
        let floating = floatFrames(in: bounds)
        guard !floating.isEmpty else { return layout?.neighbor(of: id, toward: direction) }

        var frames = arrangement(in: bounds, spacing: spacing).frames
        for float in floating {
            frames[float.id] = float.frame
        }
        guard let origin = frames[id] else { return nil }
        let isHorizontal = direction.axis == .horizontal
        let sign: CGFloat = direction == .right || direction == .down ? 1 : -1

        var best: (id: UUID, misses: Bool, distance: CGFloat, offset: CGFloat)?
        for candidate in orderedPaneIDs where candidate != id {
            guard let frame = frames[candidate] else { continue }
            let distance = (isHorizontal ? frame.midX - origin.midX : frame.midY - origin.midY) * sign
            guard distance > 1 else { continue }
            let overlap = isHorizontal
                ? min(frame.maxY, origin.maxY) - max(frame.minY, origin.minY)
                : min(frame.maxX, origin.maxX) - max(frame.minX, origin.minX)
            let offset = abs(isHorizontal ? frame.midY - origin.midY : frame.midX - origin.midX)
            let entry = (id: candidate, misses: overlap <= 0, distance: distance, offset: offset)
            if let current = best,
               (current.misses ? 1 : 0, current.distance, current.offset) <= (entry.misses ? 1 : 0, entry.distance, entry.offset) {
                continue
            }
            best = entry
        }
        return best?.id
    }
}

// MARK: Sharing a tab between clients

extension PaneTab {

    /// The tab as every client has it: its panes and what each shows, how the split divides, and which panes
    /// float and where.
    ///
    /// Left out is how one client is looking at it: the focused pane, an expanded pane, which floating panes
    /// are minimized, and which of them is in front. Two clients whose tabs have equal `shared` values show
    /// the same arrangement, however differently each is looking at it.
    public var shared: PaneTab {
        var tab = self
        tab.focusedPaneID = nil
        tab.expandedPaneID = nil
        tab.anchorPaneID = nil
        // Listed in the order the panes were opened, which is the same for every client.
        tab.floats = panes.compactMap { pane in
            float(pane.id).map { PaneFloat(id: $0.id, frame: $0.frame) }
        }
        return tab
    }

    /// Takes an arrangement another client made, and keeps how this client was looking at the tab wherever
    /// that still applies.
    /// - Parameter arrangement: The other client's tab, as its `shared` gave it.
    public mutating func adopt(_ arrangement: PaneTab) {
        let mine = self
        self = arrangement.shared

        // A floating pane this client already had keeps its place in the pile, and stays put away if it was.
        // One that is new here goes in front.
        var pile = mine.floats.compactMap { old -> PaneFloat? in
            guard var float = float(old.id) else { return nil }
            float.isMinimized = old.isMinimized
            return float
        }
        for float in floats where mine.float(float.id) == nil {
            pile.insert(float, at: pile.lastIndex { !$0.isMinimized }.map { $0 + 1 } ?? 0)
        }
        floats = pile

        // Focus stays where it was. When that pane is gone, focus goes to the pane before it in the split, or
        // the one after, which is where closing the pane here would have sent it.
        if let focused = mine.focusedPaneID, pane(focused) != nil {
            focusedPaneID = focused
        } else {
            let order = mine.orderedPaneIDs
            let position = mine.focusedPaneID.flatMap(order.firstIndex) ?? 0
            let tiled = tiledPaneIDs
            focusedPaneID = order[..<position].last(where: tiled.contains)
                ?? order[position...].first(where: tiled.contains)
                ?? tiled.first
        }
        if let anchor = mine.anchorPaneID, tiledPaneIDs.contains(anchor) {
            anchorPaneID = anchor
        }
        if let expanded = mine.expandedPaneID, pane(expanded) != nil, canExpand(expanded) {
            expandedPaneID = expanded
        }
    }
}
