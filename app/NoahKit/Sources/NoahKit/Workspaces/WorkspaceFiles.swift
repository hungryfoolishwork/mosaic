import Foundation
import Observation

/// An open workspace's folder: where it is, what is in it, and what has changed since it was read.
///
/// Reading is read-only. Views that show a folder or file read `revision(of:)` so they load again when that
/// folder changes on disk.
@MainActor
@Observable
public final class WorkspaceFiles: Identifiable {
    public nonisolated let id: String
    public private(set) var folder: WorkspaceFolder
    /// The folder's location, or nil when it can't be found.
    public private(set) var root: URL?
    /// What is directly inside the folder, for the command palette to offer.
    public private(set) var topLevel: [FileEntry] = []

    /// What was learned about the files that have been opened, by path.
    private var infos: [String: FileInfo] = [:]
    private var revisions: [String: Int] = [:]
    private var epoch = 0

    /// Access to the folder where it was last found.
    @ObservationIgnored private var access: FolderAccess?
    /// The access a folder came with from the picker, kept until the workspace closes. A network folder may
    /// give no other: its bookmark can find it again without being able to open it.
    @ObservationIgnored private var pickedAccess: FolderAccess?
    #if os(macOS)
    @ObservationIgnored private var watcher: FolderWatcher?
    #endif

    public var name: String { folder.name }

    public init(folder: WorkspaceFolder) {
        self.id = folder.id
        self.folder = folder
        locate()
    }

    /// A folder that has just been chosen in the picker, with the access the picker gave.
    init(folder: WorkspaceFolder, access: FolderAccess) {
        self.id = folder.id
        self.folder = folder
        self.pickedAccess = access
        locate()
    }

    /// Stops watching the folder and gives up access to it. Call when the workspace closes.
    public func close() {
        #if os(macOS)
        watcher = nil
        #endif
        access = nil
        pickedAccess = nil
    }

    // MARK: Reading

    public func url(for path: String) -> URL? {
        root.flatMap { WorkspacePath.url(for: path, in: $0) }
    }

    public func exists(_ path: String) -> Bool {
        guard let url = url(for: path) else { return false }
        return FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }

    /// What is directly inside a folder, or nil when the folder can't be read. This reads the disk on the
    /// calling thread, which suits a menu that is about to open. Views use `loadEntries(in:)`.
    public func entries(in path: String) -> [FileEntry]? {
        root.flatMap { try? FileEntry.list(in: path, root: $0) }
    }

    /// `entries(in:)`, read off the main thread.
    public func loadEntries(in path: String) async -> [FileEntry]? {
        try? await listEntries(in: path)
    }

    /// `loadEntries(in:)`, throwing the reason when the folder can't be read.
    public func listEntries(in path: String) async throws -> [FileEntry] {
        guard let root else { throw CocoaError(.fileReadNoSuchFile) }
        return try await Self.list(path, root: root)
    }

    /// Looks at a file to find what kind it is, and remembers the answer for `info(for:)`. Nil when the file
    /// is missing.
    @discardableResult
    public func inspect(_ path: String) async -> FileInfo? {
        let info: FileInfo? = if let url = url(for: path) { await Self.inspect(url) } else { nil }
        if infos[path] != info { infos[path] = info }
        return info
    }

    /// What `inspect` last found for a file, or nil for one that hasn't been looked at. This doesn't read the
    /// disk, so menus and commands can ask it as often as they like.
    public func info(for path: String) -> FileInfo? {
        infos[path]
    }

    @concurrent
    private static func list(_ path: String, root: URL) async throws -> [FileEntry] {
        try FileEntry.list(in: path, root: root)
    }

    @concurrent
    private static func inspect(_ url: URL) async -> FileInfo? {
        FileInfo.inspect(url)
    }

    // MARK: Changes

    /// A number that goes up each time something directly inside a folder changes on disk.
    public func revision(of path: String) -> Int {
        epoch + revisions[path, default: 0]
    }

    /// Records changes found on disk. `rescan` means anything may have changed, the folder's location included.
    func noteChanges(in folders: Set<String>, rescan: Bool) {
        for path in folders {
            revisions[path, default: 0] += 1
        }
        if rescan {
            epoch += 1
            locate()
        } else if folders.contains(WorkspacePath.root) {
            loadTopLevel()
        }
    }

    /// Finds the folder, opens access to it and starts watching it.
    private func locate() {
        var folder = folder
        let found = folder.open()
        if folder != self.folder { self.folder = folder }

        // Found where it already was, the access already open is the one to keep.
        if found?.url != root {
            root = found?.url
            access = found
            #if os(macOS)
            watcher = root.flatMap { root in
                FolderWatcher(url: root) { [weak self] folders, rescan in
                    Task { @MainActor in self?.noteChanges(in: folders, rescan: rescan) }
                }
            }
            #endif
        }
        loadTopLevel()
    }

    private func loadTopLevel() {
        Task {
            topLevel = await loadEntries(in: WorkspacePath.root) ?? []
        }
    }
}
