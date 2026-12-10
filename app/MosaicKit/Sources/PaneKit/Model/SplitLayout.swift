import CoreGraphics
import Foundation

public enum SplitAxis: String, Codable, Sendable {
    /// Children sit side by side.
    case horizontal
    /// Children are stacked top to bottom.
    case vertical
}

public enum SplitDirection: String, Codable, Sendable, CaseIterable {
    case left, right, up, down

    public var axis: SplitAxis {
        switch self {
        case .left, .right: .horizontal
        case .up, .down: .vertical
        }
    }

    var isTrailing: Bool { self == .right || self == .down }
}

/// How a tab's panes are arranged: a tree whose leaves are pane IDs.
///
/// The tree only knows about IDs, so it can be laid out and tested without the panes themselves.
public enum SplitLayout: Hashable, Codable, Sendable {
    case pane(UUID)
    case split(Split)

    public struct Split: Hashable, Codable, Sendable, Identifiable {
        public var id: UUID
        public var axis: SplitAxis
        public var children: [SplitLayout]
        /// Each child's share of the split's length. Read `shares` for values that sum to one.
        public var fractions: [Double]

        public init(id: UUID = UUID(), axis: SplitAxis, children: [SplitLayout], fractions: [Double]? = nil) {
            self.id = id
            self.axis = axis
            self.children = children
            self.fractions = fractions ?? Array(repeating: 1, count: children.count)
        }

        /// The fractions, normalized to sum to one. Falls back to equal shares if the stored values are unusable.
        public var shares: [Double] {
            let total = fractions.reduce(0, +)
            guard fractions.count == children.count, total > 0, fractions.allSatisfy({ $0 >= 0 }) else {
                return Array(repeating: 1 / Double(max(children.count, 1)), count: children.count)
            }
            return fractions.map { $0 / total }
        }

        /// Adds a child with an equal share of the split, scaling the others down to make room: two children
        /// at 50/50 become three at a third each, and two at 70/30 keep 7:3 between them beside the new third.
        ///
        /// This is the one rule for the size of whatever joins a row or column, whether it is a new pane or
        /// one that was moved there.
        mutating func insertEvenly(_ child: SplitLayout, at index: Int) {
            let count = Double(children.count)
            var shares = shares.map { $0 * count / (count + 1) }
            shares.insert(1 / (count + 1), at: index)
            children.insert(child, at: index)
            fractions = shares
        }
    }

    /// The pane IDs in reading order: left to right, top to bottom.
    public var paneIDs: [UUID] {
        switch self {
        case .pane(let id): [id]
        case .split(let split): split.children.flatMap(\.paneIDs)
        }
    }

    public func contains(_ id: UUID) -> Bool {
        paneIDs.contains(id)
    }

    // MARK: Editing

    /// Places `new` next to `target`. A neighbor on the same axis joins the existing split with an equal share
    /// of it, and the panes already there shrink in proportion to make room. Otherwise the target is replaced
    /// by a new two-way split, which it shares half and half.
    @discardableResult
    public mutating func insert(_ new: UUID, beside target: UUID, direction: SplitDirection) -> Bool {
        switch self {
        case .pane(let id):
            guard id == target else { return false }
            let children: [SplitLayout] = direction.isTrailing ? [self, .pane(new)] : [.pane(new), self]
            self = .split(Split(axis: direction.axis, children: children))
            return true

        case .split(var split):
            if split.axis == direction.axis, let index = split.children.firstIndex(of: .pane(target)) {
                split.insertEvenly(.pane(new), at: direction.isTrailing ? index + 1 : index)
                self = .split(split)
                return true
            }
            for index in split.children.indices where split.children[index].insert(new, beside: target, direction: direction) {
                self = .split(split)
                return true
            }
            return false
        }
    }

    /// The layout without `id`, or nil when nothing is left. Splits left with one child collapse into it.
    public func removing(_ id: UUID) -> SplitLayout? {
        switch self {
        case .pane(let pane):
            return pane == id ? nil : self

        case .split(var split):
            var children: [SplitLayout] = []
            var fractions: [Double] = []
            for (child, share) in zip(split.children, split.shares) {
                guard let kept = child.removing(id) else { continue }
                if case .split(let inner) = kept, inner.axis == split.axis {
                    children += inner.children
                    fractions += inner.shares.map { $0 * share }
                } else {
                    children.append(kept)
                    fractions.append(share)
                }
            }
            guard children.count > 1 else { return children.first }
            let total = fractions.reduce(0, +)
            split.children = children
            split.fractions = fractions.map { $0 / total }
            return .split(split)
        }
    }

    // MARK: Moving

    /// The layout with `id` taken out and put next to `target`, the way `insert` places a new pane. Nil when
    /// either pane is missing, or when every pane would end up where it already is.
    public func moving(_ id: UUID, beside target: UUID, direction: SplitDirection) -> SplitLayout? {
        guard id != target, contains(id), var result = removing(id),
              result.insert(id, beside: target, direction: direction)
        else { return nil }
        return result.shape == shape ? nil : result
    }

    /// The layout with `id` moved one step in a direction. Nil when the pane is already at that edge.
    ///
    /// A step is the smallest change that takes the pane that way:
    /// - Next to a pane in the same row or column, the two swap places.
    /// - Next to a group of panes, it joins the group as its first pane.
    /// - Otherwise it leaves its row or column and sits beside it, spanning its whole length. At the edge of
    ///   the layout, that means spanning the whole tab.
    public func moving(_ id: UUID, toward direction: SplitDirection) -> SplitLayout? {
        guard let path = path(to: id), let index = path.last else { return nil }
        let parentPath = path.dropLast()
        guard let parent = split(at: parentPath) else { return nil }

        // The pane is added in its new place under a stand-in ID and then removed from its old one. Removing
        // can collapse splits, so doing it first would shift the paths worked out above.
        let placeholder = UUID()
        var result = self
        let neighbor = index + (direction.isTrailing ? 1 : -1)

        if parent.axis == direction.axis, parent.children.indices.contains(neighbor) {
            if case .pane = parent.children[neighbor] {
                result.updateSplit(at: parentPath) { split in
                    var shares = split.shares
                    shares.swapAt(index, neighbor)
                    split.children.swapAt(index, neighbor)
                    split.fractions = shares
                }
                return result
            }
            result.updateSplit(at: parentPath + [neighbor]) { $0.insertEvenly(.pane(placeholder), at: 0) }
        } else if let level = (0..<parentPath.count).reversed().first(where: { split(at: path.prefix($0))?.axis == direction.axis }) {
            // The nearest split further out that runs the right way: go beside the branch the pane is in.
            let position = path[level] + (direction.isTrailing ? 1 : 0)
            result.updateSplit(at: path.prefix(level)) { $0.insertEvenly(.pane(placeholder), at: position) }
        } else if parent.axis == direction.axis, parentPath.isEmpty {
            return nil
        } else {
            let children: [SplitLayout] = direction.isTrailing ? [self, .pane(placeholder)] : [.pane(placeholder), self]
            result = .split(Split(axis: direction.axis, children: children))
        }
        return result.removing(id)?.replacing(placeholder, with: id)
    }

    /// The child indexes that lead from the root to a pane.
    private func path(to id: UUID) -> [Int]? {
        switch self {
        case .pane(let pane):
            return pane == id ? [] : nil
        case .split(let split):
            for (index, child) in split.children.enumerated() {
                if let rest = child.path(to: id) { return [index] + rest }
            }
            return nil
        }
    }

    private func split(at path: ArraySlice<Int>) -> Split? {
        guard case .split(let split) = self else { return nil }
        guard let first = path.first else { return split }
        guard split.children.indices.contains(first) else { return nil }
        return split.children[first].split(at: path.dropFirst())
    }

    private mutating func updateSplit(at path: ArraySlice<Int>, _ body: (inout Split) -> Void) {
        guard case .split(var split) = self else { return }
        if let first = path.first {
            guard split.children.indices.contains(first) else { return }
            split.children[first].updateSplit(at: path.dropFirst(), body)
        } else {
            body(&split)
        }
        self = .split(split)
    }

    private func replacing(_ old: UUID, with new: UUID) -> SplitLayout {
        switch self {
        case .pane(let id):
            return .pane(id == old ? new : id)
        case .split(var split):
            split.children = split.children.map { $0.replacing(old, with: new) }
            return .split(split)
        }
    }

    /// The arrangement without its sizes or split IDs, for telling whether an edit moved anything.
    private indirect enum Shape: Equatable {
        case pane(UUID)
        case split(SplitAxis, [Shape])
    }

    private var shape: Shape {
        switch self {
        case .pane(let id): .pane(id)
        case .split(let split): .split(split.axis, split.children.map(\.shape))
        }
    }

    // MARK: Balancing

    /// The layout with every split's shares set so that panes come out the same size along each axis, however
    /// the splits are nested. What the shares were before makes no difference.
    ///
    /// A child's share of a split is in proportion to how many panes it spans along the split's axis, so a
    /// row of three is thirds, and a pane beside a column holding a row of two takes one third of the width.
    public func balanced() -> SplitLayout {
        guard case .split(var split) = self else { return self }
        split.children = split.children.map { $0.balanced() }
        split.fractions = Self.balancedShares(of: split.children, along: split.axis)
        return .split(split)
    }

    /// The layout with the divider after child `index` of a split moved to balance the two children on either
    /// side of it. They keep the share they have between them, and nothing else changes.
    public func balancing(split id: UUID, divider index: Int) -> SplitLayout {
        guard case .split(var split) = self else { return self }
        if split.id == id {
            var shares = split.shares
            guard shares.indices.contains(index), shares.indices.contains(index + 1) else { return self }
            let pair = shares[index] + shares[index + 1]
            let leading = Self.balancedShares(of: Array(split.children[index...index + 1]), along: split.axis)[0]
            shares[index] = pair * leading
            shares[index + 1] = pair - shares[index]
            split.fractions = shares
        } else {
            split.children = split.children.map { $0.balancing(split: id, divider: index) }
        }
        return .split(split)
    }

    /// The share each of a split's children takes when they are balanced along its axis: in proportion to the
    /// panes each spans, and summing to one.
    private static func balancedShares(of children: [SplitLayout], along axis: SplitAxis) -> [Double] {
        let spans = children.map { Double($0.span(along: axis)) }
        let total = spans.reduce(0, +)
        return spans.map { $0 / total }
    }

    /// How many panes the layout spans along an axis. A pane spans one. A split on that axis spans the sum of
    /// its children, which sit end to end. A split on the other axis spans as many as its widest child, since
    /// its children lie alongside each other.
    private func span(along axis: SplitAxis) -> Int {
        switch self {
        case .pane:
            return 1
        case .split(let split):
            let spans = split.children.map { $0.span(along: axis) }
            return max(split.axis == axis ? spans.reduce(0, +) : spans.max() ?? 1, 1)
        }
    }

    // MARK: Resizing

    /// Moves the divider after child `index` so that child takes `share` of the split. Only the two children
    /// on either side of the divider change, and neither drops below `minimum`.
    @discardableResult
    public mutating func resize(split id: UUID, divider index: Int, to share: Double, minimum: Double = 0.1) -> Bool {
        guard case .split(var split) = self else { return false }
        if split.id == id {
            var shares = split.shares
            guard shares.indices.contains(index), shares.indices.contains(index + 1) else { return false }
            let pair = shares[index] + shares[index + 1]
            let floor = min(minimum, pair / 2)
            shares[index] = min(max(share, floor), pair - floor)
            shares[index + 1] = pair - shares[index]
            split.fractions = shares
            self = .split(split)
            return true
        }
        for child in split.children.indices where split.children[child].resize(split: id, divider: index, to: share, minimum: minimum) {
            self = .split(split)
            return true
        }
        return false
    }

    // MARK: Geometry

    public struct Divider: Identifiable, Equatable, Sendable {
        public var splitID: UUID
        /// The divider sits after the child at this index.
        public var index: Int
        public var axis: SplitAxis
        public var frame: CGRect
        /// The share of the child before the divider.
        public var leadingShare: Double
        /// The length the split divides among its children, with the gaps taken out.
        public var extent: CGFloat

        public var id: String { "\(splitID)-\(index)" }
    }

    public struct Arrangement: Equatable, Sendable {
        public var frames: [UUID: CGRect] = [:]
        public var dividers: [Divider] = []

        /// Where a pane dragged to `point` would go: beside the pane under the point, on the side the point
        /// is nearest. A point in the gap between panes counts toward the closest one within `spacing`.
        public func dropTarget(at point: CGPoint, spacing: CGFloat = 0) -> DropTarget? {
            func distance(to frame: CGRect) -> CGFloat {
                let dx = max(frame.minX - point.x, 0, point.x - frame.maxX)
                let dy = max(frame.minY - point.y, 0, point.y - frame.maxY)
                return max(dx, dy)
            }
            let nearest = frames
                .map { (id: $0.key, frame: $0.value, distance: distance(to: $0.value)) }
                .filter { $0.distance <= spacing }
                .min { ($0.distance, $0.frame.minY, $0.frame.minX) < ($1.distance, $1.frame.minY, $1.frame.minX) }
            guard let nearest, nearest.frame.width > 0, nearest.frame.height > 0 else { return nil }

            // Comparing the offsets as fractions of the pane's size divides it along its diagonals.
            let dx = (point.x - nearest.frame.midX) / nearest.frame.width
            let dy = (point.y - nearest.frame.midY) / nearest.frame.height
            let direction: SplitDirection = abs(dx) > abs(dy) ? (dx < 0 ? .left : .right) : (dy < 0 ? .up : .down)
            return DropTarget(paneID: nearest.id, direction: direction)
        }

        /// The half of the target pane that a drop there would take.
        public func frame(of target: DropTarget, spacing: CGFloat) -> CGRect? {
            guard let frame = frames[target.paneID] else { return nil }
            let width = max(0, (frame.width - spacing) / 2)
            let height = max(0, (frame.height - spacing) / 2)
            switch target.direction {
            case .left: return CGRect(x: frame.minX, y: frame.minY, width: width, height: frame.height)
            case .right: return CGRect(x: frame.maxX - width, y: frame.minY, width: width, height: frame.height)
            case .up: return CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: height)
            case .down: return CGRect(x: frame.minX, y: frame.maxY - height, width: frame.width, height: height)
            }
        }
    }

    /// A place to drop a dragged pane: next to `paneID`, on the given side of it.
    public struct DropTarget: Equatable, Sendable {
        public var paneID: UUID
        public var direction: SplitDirection
    }

    /// Frames for every pane and divider, with `spacing` between neighbors. Edges land on whole points.
    public func arrangement(in bounds: CGRect, spacing: CGFloat) -> Arrangement {
        var result = Arrangement()
        arrange(in: bounds, spacing: spacing, into: &result)
        return result
    }

    private func arrange(in bounds: CGRect, spacing: CGFloat, into result: inout Arrangement) {
        switch self {
        case .pane(let id):
            result.frames[id] = bounds

        case .split(let split):
            let shares = split.shares
            let isHorizontal = split.axis == .horizontal
            let length = isHorizontal ? bounds.width : bounds.height
            let extent = max(0, length - spacing * CGFloat(shares.count - 1))
            var consumed = 0.0
            var start: CGFloat = 0

            for (index, child) in split.children.enumerated() {
                consumed += shares[index]
                let isLast = index == split.children.count - 1
                let end = isLast ? extent : (extent * consumed).rounded()
                let origin = start + spacing * CGFloat(index)
                let frame = isHorizontal
                    ? CGRect(x: bounds.minX + origin, y: bounds.minY, width: end - start, height: bounds.height)
                    : CGRect(x: bounds.minX, y: bounds.minY + origin, width: bounds.width, height: end - start)
                child.arrange(in: frame, spacing: spacing, into: &result)

                if !isLast {
                    let edge = end + spacing * CGFloat(index)
                    let frame = isHorizontal
                        ? CGRect(x: bounds.minX + edge, y: bounds.minY, width: spacing, height: bounds.height)
                        : CGRect(x: bounds.minX, y: bounds.minY + edge, width: bounds.width, height: spacing)
                    result.dividers.append(Divider(
                        splitID: split.id, index: index, axis: split.axis,
                        frame: frame, leadingShare: shares[index], extent: extent
                    ))
                }
                start = end
            }
        }
    }

    /// The pane that shares an edge with `id` in the given direction. When several do, the one that overlaps
    /// it most wins.
    public func neighbor(of id: UUID, toward direction: SplitDirection) -> UUID? {
        let frames = arrangement(in: CGRect(x: 0, y: 0, width: 10_000, height: 10_000), spacing: 0).frames
        guard let origin = frames[id] else { return nil }

        var best: (id: UUID, overlap: CGFloat, position: CGFloat)?
        for (candidate, frame) in frames where candidate != id {
            let touches: Bool
            switch direction {
            case .left: touches = abs(frame.maxX - origin.minX) < 1
            case .right: touches = abs(frame.minX - origin.maxX) < 1
            case .up: touches = abs(frame.maxY - origin.minY) < 1
            case .down: touches = abs(frame.minY - origin.maxY) < 1
            }
            let isHorizontal = direction.axis == .horizontal
            let overlap = isHorizontal
                ? min(frame.maxY, origin.maxY) - max(frame.minY, origin.minY)
                : min(frame.maxX, origin.maxX) - max(frame.minX, origin.minX)
            guard touches, overlap > 0 else { continue }

            let position = isHorizontal ? frame.minY : frame.minX
            if let current = best, (current.overlap, -current.position) >= (overlap, -position) { continue }
            best = (candidate, overlap, position)
        }
        return best?.id
    }
}
