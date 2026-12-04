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

    /// In a sandboxed build, call this while access to `url` is open so the bookmark can be made. Pass the URL
    /// as the picker gave it: the bookmark is made from that one.
    public init(id: String = UUID().uuidString, url: URL) {
        self.id = id
        self.url = url.standardizedFileURL
        self.bookmark = try? url.bookmarkData(options: Self.creationOptions)
    }

    /// Where the folder is now, or nil when it can't be found. Updates `url` when the folder has moved.
    public mutating func resolve() -> URL? {
        open()?.url
    }

    /// Finds the folder and opens access to it, or nil when it can't be found. Updates `url` when the folder
    /// has moved.
    mutating func open() -> FolderAccess? {
        if let bookmark {
            var isStale = false
            let resolved = try? URL(
                resolvingBookmarkData: bookmark, options: Self.resolutionOptions, bookmarkDataIsStale: &isStale
            )
            if let resolved {
                // Access comes with the URL the bookmark gives, so that is the one to open.
                let access = FolderAccess(resolved)
                if isStale || access.url != url {
                    self.bookmark = (try? resolved.bookmarkData(options: Self.creationOptions)) ?? bookmark
                    url = access.url
                }
                return access.isFolder ? access : nil
            }
        }
        let access = FolderAccess(url)
        return access.isFolder ? access : nil
    }

    #if os(macOS)
    private static let creationOptions: URL.BookmarkCreationOptions = .withSecurityScope
    private static let resolutionOptions: URL.BookmarkResolutionOptions = .withSecurityScope
    #else
    private static let creationOptions: URL.BookmarkCreationOptions = []
    private static let resolutionOptions: URL.BookmarkResolutionOptions = []
    #endif
}

/// Access to a folder, open for as long as this is kept.
///
/// A folder outside the app's own, such as one chosen in the picker or found from a bookmark, can only be read
/// while access to it is open. The access belongs to the URL the system handed over. A URL made from that one,
/// even from the same path, doesn't carry it, so this keeps the URL as it was given.
final class FolderAccess: Sendable {
    /// Where the folder is, in the form the app compares and shows.
    let url: URL
    private let source: URL
    private let isAccessing: Bool

    /// - Parameter source: The URL as the picker or a bookmark gave it.
    init(_ source: URL) {
        self.source = source
        self.url = source.standardizedFileURL
        self.isAccessing = source.startAccessingSecurityScopedResource()
    }

    deinit {
        if isAccessing { source.stopAccessingSecurityScopedResource() }
    }

    var isFolder: Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory)
            && isDirectory.boolValue
    }
}
