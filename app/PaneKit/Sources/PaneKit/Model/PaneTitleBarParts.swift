import Foundation

/// A part of a pane's title bar that can be shown or hidden.
///
/// A part is known by its name, which is what gets saved. The names are open rather than a fixed list, so a
/// part added later, by PaneKit or by an app's own content, can be saved beside these without changing them.
public struct PaneTitleBarPart: RawRepresentable, Hashable, Codable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    /// The back and forward buttons.
    public static let navigation = PaneTitleBarPart(rawValue: "navigation")
    /// The breadcrumbs before the current one. The current title and its icon show either way.
    public static let breadcrumb = PaneTitleBarPart(rawValue: "breadcrumb")
    public static let splitRight = PaneTitleBarPart(rawValue: "splitRight")
    public static let splitDown = PaneTitleBarPart(rawValue: "splitDown")
    /// The button that lifts the pane out of the split to float over the others, and puts it back.
    public static let float = PaneTitleBarPart(rawValue: "float")
    /// The button on a floating pane that puts it away as a chip.
    public static let minimize = PaneTitleBarPart(rawValue: "minimize")
    /// The button that expands the pane over the others in its tab, and restores them.
    public static let expand = PaneTitleBarPart(rawValue: "expand")
    public static let close = PaneTitleBarPart(rawValue: "close")
}

/// Which parts of a pane's title bar show. Encode it to keep the choice for the next launch.
///
/// Only the hidden parts are recorded, so everything shows to begin with, and a part added in a later version
/// shows until it is hidden. A name this version doesn't know is kept and saved again as it was, in case a
/// newer version put it there.
public struct PaneTitleBarParts: Hashable, Codable, Sendable {
    public private(set) var hidden: Set<PaneTitleBarPart>

    public init(hidden: Set<PaneTitleBarPart> = []) {
        self.hidden = hidden
    }

    public func shows(_ part: PaneTitleBarPart) -> Bool {
        !hidden.contains(part)
    }

    public mutating func setShown(_ isShown: Bool, _ part: PaneTitleBarPart) {
        if isShown {
            hidden.remove(part)
        } else {
            hidden.insert(part)
        }
    }

    public mutating func toggle(_ part: PaneTitleBarPart) {
        setShown(!shows(part), part)
    }

    private enum CodingKeys: String, CodingKey {
        case hidden
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        hidden = Set(try container.decodeIfPresent([PaneTitleBarPart].self, forKey: .hidden) ?? [])
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        // Sorted, so the same choice is always saved as the same data.
        try container.encode(hidden.sorted { $0.rawValue < $1.rawValue }, forKey: .hidden)
    }
}
