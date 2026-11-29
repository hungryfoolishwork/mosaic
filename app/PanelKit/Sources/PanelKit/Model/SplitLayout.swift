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

/// How a tab's panels are arranged: a tree whose leaves are panel IDs.
///
/// The tree only knows about IDs, so it can be laid out and tested without the panels themselves.
public enum SplitLayout: Hashable, Codable, Sendable {
    case panel(UUID)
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
    }

    /// The panel IDs in reading order: left to right, top to bottom.
    public var panelIDs: [UUID] {
        switch self {
        case .panel(let id): [id]
        case .split(let split): split.children.flatMap(\.panelIDs)
        }
    }

    public func contains(_ id: UUID) -> Bool {
        panelIDs.contains(id)
    }

    // MARK: Editing

    /// Places `new` next to `target`. A neighbor on the same axis joins the existing split and takes half of
    /// the target's share; otherwise the target is replaced by a new two-way split.
    @discardableResult
    public mutating func insert(_ new: UUID, beside target: UUID, direction: SplitDirection) -> Bool {
        switch self {
        case .panel(let id):
            guard id == target else { return false }
            let children: [SplitLayout] = direction.isTrailing ? [self, .panel(new)] : [.panel(new), self]
            self = .split(Split(axis: direction.axis, children: children))
            return true

        case .split(var split):
            if split.axis == direction.axis, let index = split.children.firstIndex(of: .panel(target)) {
                var shares = split.shares
                let half = shares[index] / 2
                shares[index] = half
                let position = direction.isTrailing ? index + 1 : index
                shares.insert(half, at: position)
                split.children.insert(.panel(new), at: position)
                split.fractions = shares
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
        case .panel(let panel):
            return panel == id ? nil : self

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
    }

    /// Frames for every panel and divider, with `spacing` between neighbors. Edges land on whole points.
    public func arrangement(in bounds: CGRect, spacing: CGFloat) -> Arrangement {
        var result = Arrangement()
        arrange(in: bounds, spacing: spacing, into: &result)
        return result
    }

    private func arrange(in bounds: CGRect, spacing: CGFloat, into result: inout Arrangement) {
        switch self {
        case .panel(let id):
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

    /// The panel that shares an edge with `id` in the given direction. When several do, the one that overlaps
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
