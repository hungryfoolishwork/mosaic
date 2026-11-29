import Foundation

/// What a value needs in order to identify the content a pane shows.
public typealias PaneRoute = Hashable & Codable & Sendable

/// A pane's back and forward stack. It is empty until the pane is first navigated somewhere.
public struct PaneHistory<Route: PaneRoute>: Hashable, Codable, Sendable {

    /// The most entries a history keeps. The oldest entries are dropped first.
    public static var limit: Int { 100 }

    public private(set) var entries: [Route]
    public private(set) var index: Int

    public init() {
        entries = []
        index = 0
    }

    public init(_ route: Route) {
        entries = [route]
        index = 0
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let entries = try container.decode([Route].self, forKey: .entries)
        let index = try container.decode(Int.self, forKey: .index)
        self.entries = entries
        self.index = min(max(index, 0), max(entries.count - 1, 0))
    }

    /// The route being shown, or nil while the history is empty.
    public var current: Route? { entries.isEmpty ? nil : entries[index] }
    public var canGoBack: Bool { index > 0 }
    public var canGoForward: Bool { index < entries.count - 1 }

    /// Navigates to `route`, discarding any forward entries. Pushing the current route does nothing.
    public mutating func push(_ route: Route) {
        guard route != current else { return }
        if !entries.isEmpty {
            entries.removeSubrange((index + 1)...)
        }
        entries.append(route)
        if entries.count > Self.limit {
            entries.removeFirst(entries.count - Self.limit)
        }
        index = entries.count - 1
    }

    /// Swaps the current entry without adding to the stack, for example after a rename.
    public mutating func replaceCurrent(with route: Route) {
        if entries.isEmpty {
            entries = [route]
        } else {
            entries[index] = route
        }
    }

    @discardableResult
    public mutating func goBack() -> Bool {
        guard canGoBack else { return false }
        index -= 1
        return true
    }

    @discardableResult
    public mutating func goForward() -> Bool {
        guard canGoForward else { return false }
        index += 1
        return true
    }
}
