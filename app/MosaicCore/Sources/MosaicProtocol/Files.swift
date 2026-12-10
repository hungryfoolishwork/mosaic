import Foundation

/// Paths inside a workspace. They are relative to the workspace's folder and separated by "/", and the folder
/// itself is the empty path.
public enum WorkspacePath {

    public static let root = ""

    public static func name(of path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? ""
    }

    /// The folder holding `path`, or nil for the workspace's own folder.
    public static func parent(of path: String) -> String? {
        let parts = path.split(separator: "/")
        guard !parts.isEmpty else { return nil }
        return parts.dropLast().joined(separator: "/")
    }

    /// The folders leading to `path`, outermost first. The workspace's folder and `path` itself are left out.
    public static func ancestors(of path: String) -> [String] {
        let parts = path.split(separator: "/")
        return (1..<max(parts.count, 1)).map { parts.prefix($0).joined(separator: "/") }
    }

    public static func join(_ folder: String, _ name: String) -> String {
        folder.isEmpty ? name : "\(folder)/\(name)"
    }

    /// The item directly inside `folder` that is `path` or holds it, or nil when `path` isn't inside `folder`.
    public static func child(of folder: String, containing path: String) -> String? {
        let parts = path.split(separator: "/")
        let depth = folder.split(separator: "/").count
        guard parts.count > depth else { return nil }
        let child = parts.prefix(depth + 1).joined(separator: "/")
        return parent(of: child) == folder ? child : nil
    }

    /// The path a reference written in a file leads to, such as a link or a picture's source. A reference is
    /// relative to the `folder` holding the file, or to the top of the workspace when it starts with "/".
    /// Nil when it would leave the workspace.
    public static func resolve(_ reference: String, from folder: String) -> String? {
        var parts = reference.hasPrefix("/") ? [] : folder.split(separator: "/").map(String.init)
        for part in reference.split(separator: "/") {
            switch part {
            case ".":
                continue
            case "..":
                guard !parts.isEmpty else { return nil }
                parts.removeLast()
            default:
                parts.append(String(part))
            }
        }
        return parts.joined(separator: "/")
    }

    /// Where `path` is on disk, or nil for a path that would leave the workspace's folder.
    public static func url(for path: String, in root: URL) -> URL? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.hasPrefix("/"), !parts.contains(".."), !parts.contains(".") else { return nil }
        return path.isEmpty ? root : root.appending(path: path)
    }
}

/// A file or folder in a workspace.
public struct FileEntry: Identifiable, Hashable, Codable, Sendable {

    public enum Kind: String, Codable, Sendable {
        case folder
        case file
        /// A folder presented as one file, such as an app or one of Mosaic's own kinds of package.
        case package
    }

    public let path: String
    public let kind: Kind

    public var id: String { path }
    public var name: String { WorkspacePath.name(of: path) }

    public init(path: String, kind: Kind) {
        self.path = path
        self.kind = kind
    }

    /// The extensions of the folders that are Mosaic's own kinds of package. A host lists one as a single file
    /// whatever its system makes of it, so every client is shown the same thing.
    public static let packageExtensions: Set<String> = ["stream"]

    /// Whether a folder with this name is one of Mosaic's own kinds of package.
    public static func isPackage(folderNamed name: String) -> Bool {
        packageExtensions.contains((name as NSString).pathExtension.lowercased())
    }
}
