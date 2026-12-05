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
public struct FileEntry: Identifiable, Hashable, Sendable {

    public enum Kind: Sendable {
        case folder
        case file
        /// A folder presented as one file, such as an app or one of Noah's own kinds of package.
        case package
    }

    public let path: String
    public let kind: Kind

    public var id: String { path }
    public var name: String { WorkspacePath.name(of: path) }

    public var route: Route {
        kind == .folder ? .folder(path) : .file(path)
    }

    /// What kind of file this is, going by its name.
    public var type: FileType {
        FileType(name: name, isDirectory: kind != .file)
    }

    /// What is directly inside a folder: folders first, then files, each in the order Finder would list them.
    /// Hidden files are left out. Throws when the folder can't be read.
    public static func list(in path: String, root: URL) throws -> [FileEntry] {
        guard let url = WorkspacePath.url(for: path, in: root) else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey]
        let urls = try FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
        )
        let entries = urls.map { url in
            let values = try? url.resourceValues(forKeys: keys)
            var isFolder = values?.isDirectory == true
            if values?.isSymbolicLink == true {
                // A link to a folder is browsed like one.
                var isDirectory: ObjCBool = false
                FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory)
                isFolder = isDirectory.boolValue
            }
            let isPackage = values?.isPackage == true || (isFolder && FileType.claimsFolder(named: url.lastPathComponent))
            let kind: Kind = isPackage ? .package : isFolder ? .folder : .file
            return FileEntry(path: WorkspacePath.join(path, url.lastPathComponent), kind: kind)
        }
        return entries.sorted { a, b in
            if (a.kind == .folder) != (b.kind == .folder) { return a.kind == .folder }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }
}

/// What a file holds, as far as it can be shown.
public enum FileContents: Hashable, Sendable {
    /// The file's text. When the file is longer than the limit, only the start of it.
    case text(String, isTruncated: Bool)
    /// Not text.
    case unsupported
    case missing

    /// The most of a file that is read, in bytes.
    public static let limit = 1 << 20

    /// How much of the start of a file is looked at to tell whether it is text.
    static let sniffLength = 8192

    /// Whether a file that starts with `bytes` is text. Text has no zero bytes, unless it says up front that
    /// it is UTF-16. Anything else that has one is some other kind of file.
    static func isText(_ bytes: Data) -> Bool {
        hasUTF16Mark(bytes) || !bytes.prefix(sniffLength).contains(0)
    }

    private static func hasUTF16Mark(_ bytes: Data) -> Bool {
        bytes.starts(with: [0xFF, 0xFE]) || bytes.starts(with: [0xFE, 0xFF])
    }

    public static func read(_ url: URL, limit: Int = FileContents.limit) -> FileContents {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory) else {
            return .missing
        }
        guard !isDirectory.boolValue else { return .unsupported }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return .missing }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: limit + 1) else { return .missing }
        return decode(data.prefix(limit), isTruncated: data.count > limit)
    }

    /// Reads the bytes at the start of a file as text.
    ///
    /// - Parameter isTruncated: Whether the file goes on past `bytes`.
    static func decode(_ bytes: Data, isTruncated: Bool) -> FileContents {
        if hasUTF16Mark(bytes) {
            return String(data: bytes, encoding: .utf16).map { .text($0, isTruncated: isTruncated) } ?? .unsupported
        }
        guard isText(bytes) else { return .unsupported }
        // Cutting a file short can split a character, so a truncated file is decoded leniently.
        if !isTruncated, let text = String(data: bytes, encoding: .utf8) {
            return .text(text, isTruncated: false)
        }
        return .text(String(decoding: bytes, as: UTF8.self), isTruncated: isTruncated)
    }
}
