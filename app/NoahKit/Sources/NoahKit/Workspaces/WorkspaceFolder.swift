import Foundation

/// A folder on disk that is open as a workspace, or was recently.
///
/// The ID is the workspace's ID in the pane store. The bookmark finds the folder again after it is renamed or
/// moved, and gives a sandboxed build access to it across launches.
public struct WorkspaceFolder: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    /// Where the folder was when it was last found.
    public private(set) var url: URL
    private var bookmark: Data?

    public var name: String { url.lastPathComponent }

    /// In a sandboxed build, call this while access to `url` is open so the bookmark can be made.
    public init(id: String = UUID().uuidString, url: URL) {
        self.id = id
        self.url = url.standardizedFileURL
        self.bookmark = try? url.bookmarkData(options: Self.creationOptions)
    }

    /// Where the folder is now, or nil when it can't be found. Updates `url` when the folder has moved.
    public mutating func resolve() -> URL? {
        if let bookmark {
            var isStale = false
            let resolved = try? URL(
                resolvingBookmarkData: bookmark, options: Self.resolutionOptions, bookmarkDataIsStale: &isStale
            )
            if let resolved = resolved?.standardizedFileURL {
                if isStale || resolved != url {
                    let isAccessing = resolved.startAccessingSecurityScopedResource()
                    defer { if isAccessing { resolved.stopAccessingSecurityScopedResource() } }
                    self.bookmark = (try? resolved.bookmarkData(options: Self.creationOptions)) ?? bookmark
                    url = resolved
                }
                return Self.isFolder(resolved) ? resolved : nil
            }
        }
        return Self.isFolder(url) ? url : nil
    }

    private static func isFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    #if os(macOS)
    private static let creationOptions: URL.BookmarkCreationOptions = .withSecurityScope
    private static let resolutionOptions: URL.BookmarkResolutionOptions = .withSecurityScope
    #else
    private static let creationOptions: URL.BookmarkCreationOptions = []
    private static let resolutionOptions: URL.BookmarkResolutionOptions = []
    #endif
}
