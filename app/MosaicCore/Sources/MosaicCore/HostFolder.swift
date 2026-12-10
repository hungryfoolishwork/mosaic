#if os(macOS)
import CoreServices
#endif
import Foundation
import MosaicProtocol

/// A folder on disk that is open as a workspace, or was recently.
///
/// The ID is the workspace's ID. The bookmark finds the folder again after it is renamed or moved. It is a
/// plain bookmark, which any program can read: one made with a security scope can only be read by the program
/// that made it, and the host is not always the program that opened the folder.
public struct WorkspaceFolder: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    /// Where the folder was when it was last found.
    public private(set) var url: URL
    private var bookmark: Data?

    public var name: String { url.lastPathComponent }

    /// Where access to `url` has to be opened first, as on a phone, call this while it is open so the bookmark
    /// can be made. Pass the URL as the picker gave it: the bookmark is made from that one.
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
        guard access.isFolder else { return nil }
        // The bookmark is missing or can't be read here, as one the app made with a security scope can't be.
        // The folder is where it was, so it gets a bookmark that can.
        if let fresh = try? url.bookmarkData(options: Self.creationOptions) {
            bookmark = fresh
        }
        return access
    }

    private static let creationOptions: URL.BookmarkCreationOptions = []
    private static let resolutionOptions: URL.BookmarkResolutionOptions = []
}

/// Access to a folder, open for as long as this is kept.
///
/// A folder outside the app's own, such as one chosen in the picker or found from a bookmark, can only be read
/// while access to it is open. The access belongs to the URL the system handed over. A URL made from that one,
/// even from the same path, doesn't carry it, so this keeps the URL as it was given.
public final class FolderAccess: Sendable {
    /// Where the folder is, in the form the app compares and shows.
    public let url: URL
    private let source: URL
    private let isAccessing: Bool

    /// - Parameter source: The URL as the picker or a bookmark gave it.
    public init(_ source: URL) {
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

extension FileEntry {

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
            let isPackage = values?.isPackage == true || (isFolder && FileEntry.isPackage(folderNamed: url.lastPathComponent))
            let kind: Kind = isPackage ? .package : isFolder ? .folder : .file
            return FileEntry(path: WorkspacePath.join(path, url.lastPathComponent), kind: kind)
        }
        return entries.sorted { a, b in
            if (a.kind == .folder) != (b.kind == .folder) { return a.kind == .folder }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }
}

#if os(macOS)

/// Watches a folder and everything under it, and reports which folders had something in them change.
///
/// Watching stops when the watcher is released.
final class FolderWatcher: @unchecked Sendable {

    /// - Parameters:
    ///   - folders: The folders whose contents changed, as paths relative to the watched folder.
    ///   - rescan: True when changes were missed or the watched folder itself moved, so anything may have
    ///     changed.
    typealias Handler = @Sendable (_ folders: Set<String>, _ rescan: Bool) -> Void

    private let stream: FSEventStreamRef
    private let queue = DispatchQueue(label: "mosaic.folder-watcher")

    /// Returns nil when the folder can't be watched, such as when it doesn't exist.
    init?(url: URL, handler: @escaping Handler) {
        // Events name real paths, so links in the folder's path are resolved before comparing against it.
        guard let real = realpath(url.path(percentEncoded: false), nil) else { return nil }
        let root = String(cString: real)
        free(real)

        // The stream owns the box and releases it when the stream is, so a callback already under way never
        // outlives what it uses.
        let box = Box(root: root, handler: handler)
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passRetained(box).toOpaque(), retain: nil,
            release: { info in
                if let info { Unmanaged<Box>.fromOpaque(info).release() }
            },
            copyDescription: nil
        )
        let flags = kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot
        guard let stream = FSEventStreamCreate(
            nil,
            { _, info, count, paths, flags, _ in
                guard let info else { return }
                let box = Unmanaged<Box>.fromOpaque(info).takeUnretainedValue()
                let paths = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
                box.report(paths, flags: Array(UnsafeBufferPointer(start: flags, count: count)))
            },
            &context, [root] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.25,
            FSEventStreamCreateFlags(flags)
        ) else {
            Unmanaged<Box>.fromOpaque(context.info!).release()
            return nil
        }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
    }

    deinit {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    private final class Box: Sendable {
        let root: String
        let handler: Handler

        init(root: String, handler: @escaping Handler) {
            self.root = root
            self.handler = handler
        }

        func report(_ paths: [String], flags: [FSEventStreamEventFlags]) {
            let rescanFlags = kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged
            let rescan = flags.contains { Int($0) & rescanFlags != 0 }
            var folders = Set<String>()
            for path in paths where path == root || path.hasPrefix(root + "/") {
                let relative = path.dropFirst(root.count)
                folders.insert(relative.split(separator: "/").joined(separator: "/"))
            }
            guard rescan || !folders.isEmpty else { return }
            handler(folders, rescan)
        }
    }
}
#endif
