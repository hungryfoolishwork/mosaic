import Foundation
import MosaicCore
import MosaicProtocol
import Observation

/// An open workspace's folder, as this device sees it: what is in it, and what has changed since it was read.
///
/// The folder belongs to a host, and what is in it is asked of the host through a session. Where the host is
/// on this device the files are read where they are. Where it is another device they are copied into a mirror
/// as they are opened, and shown from there.
///
/// Views that show a folder or file read `revision(of:)` so they load again when that folder changes.
@MainActor
@Observable
public final class WorkspaceFiles: Identifiable {
    public nonisolated let id: String
    /// What the host says about the workspace.
    public private(set) var info: WorkspaceInfo
    /// What is directly inside the folder, for the command palette to offer.
    public private(set) var topLevel: [FileEntry] = []
    /// Everything under the folder, for finding a file by name. It reads nothing until it is asked to
    /// (`WorkspaceIndex.load`). Nil for a folder on another device, which can't be walked, and for one on a
    /// phone or a tablet: only a Mac's host watches its folders, and an index that nothing brings up to date
    /// would go on finding files that are gone.
    public nonisolated let index: WorkspaceIndex?

    @ObservationIgnored private let session: any Session
    /// Where copies of another device's files are kept. Nil for a folder on this device.
    @ObservationIgnored private let mirror: FileMirror?
    /// What the host last said is in each folder that was asked about, by path.
    private var listings: [String: [FileEntry]] = [:]
    /// What was learned about the files that have been opened, by path.
    private var infos: [String: FileInfo] = [:]
    private var revisions: [String: Int] = [:]
    private var epoch = 0
    /// The path that was last typed and the folder it led to (`folder(typed:)`), until something changes.
    @ObservationIgnored private var typedFolder: (text: String, folder: (path: String, entries: [FileEntry])?)?
    /// Forgetting copies that are out of date. A fetch waits for it, so it never finds one about to go.
    @ObservationIgnored private var forgetting: Task<Void, Never>?

    public var name: String { info.name }

    /// Whether the folder is on this device. A file in one is read and written where it is. Any other is a
    /// copy, which is only read.
    public var isLocal: Bool { mirror == nil }

    /// Where the workspace's files are on this device: the folder itself, or the mirror of a folder on
    /// another device. Nil when the host hasn't said where its folder is.
    public var root: URL? {
        if let mirror { return mirror.root }
        return info.location.map { URL(filePath: $0, directoryHint: .isDirectory) }
    }

    /// - Parameters:
    ///   - session: The session with the host that has the folder.
    ///   - mirror: Where to keep copies of the files. Nil for a host on this device.
    public init(info: WorkspaceInfo, session: any Session, mirror: FileMirror? = nil) {
        self.id = info.id
        self.info = info
        self.session = session
        self.mirror = mirror
        #if os(macOS)
        self.index = mirror == nil ? WorkspaceIndex() : nil
        #else
        self.index = nil
        #endif
        loadTopLevel()
    }

    /// Takes what the host now says about the workspace. A folder that has moved is read afresh.
    func update(_ info: WorkspaceInfo) {
        guard info != self.info else { return }
        let moved = info.location != self.info.location
        self.info = info
        if moved { noteChanges(in: [], rescan: true) }
    }

    // MARK: Reading

    public func url(for path: String) -> URL? {
        root.flatMap { WorkspacePath.url(for: path, in: $0) }
    }

    /// Whether something is at a path. For a folder on another device this goes by what the host last listed,
    /// and says yes for a folder that hasn't been listed, so a title doesn't show as missing while it loads.
    public func exists(_ path: String) -> Bool {
        if isLocal {
            guard let url = url(for: path) else { return false }
            return FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
        }
        guard let parent = WorkspacePath.parent(of: path) else { return true }
        return listings[parent]?.contains { $0.path == path } ?? true
    }

    /// What is directly inside a folder, or nil when that isn't known. For a folder on this device this reads
    /// the disk on the calling thread, which suits a menu that is about to open. For one on another device it
    /// is what the host last listed, and asking for a folder that hasn't been listed starts the listing, so
    /// the next opening of the menu has it. Views use `loadEntries(in:)`.
    public func entries(in path: String) -> [FileEntry]? {
        if isLocal {
            return root.flatMap { try? FileEntry.list(in: path, root: $0) }
        }
        if let listed = listings[path] { return listed }
        Task { _ = await loadEntries(in: path) }
        return nil
    }

    /// The folder a path leads to that a person typed from the top of the workspace, and what is directly
    /// inside it, or nil when the path leads to no folder. The case of a name doesn't have to be the folder's
    /// own, the "/" between names can be doubled or at either end, and ".." goes back up a folder. A path that
    /// goes above the top of the workspace leads nowhere.
    ///
    /// Each folder on the way is looked for in the list of the one holding it, so the path can't go through
    /// what a list hides, or into a package, which a list has as a file. It can go into a folder nothing else
    /// looks inside, such as `node_modules`.
    ///
    /// This is for a text that is being typed, which is asked about again each time it is drawn. The disk is
    /// read on the calling thread the first time a text is asked about, and what was found is kept until
    /// another text is, or the host reports a change. Only a folder on this device is read: for one on another
    /// device the answer is nil.
    func folder(typed text: String) -> (path: String, entries: [FileEntry])? {
        guard isLocal else { return nil }
        if let typedFolder, typedFolder.text == text { return typedFolder.folder }
        let folder = readFolder(typed: text)
        typedFolder = (text, folder)
        return folder
    }

    private func readFolder(typed text: String) -> (path: String, entries: [FileEntry])? {
        var names: [String] = []
        var listed = entries(in: WorkspacePath.root)
        for part in text.split(separator: "/") where part != "." {
            if part == ".." {
                guard !names.isEmpty else { return nil }
                names.removeLast()
            } else {
                let folders = listed?.filter { $0.kind == .folder } ?? []
                // The name as it was typed, before one that differs from it only in its case or its accents'
                // form: a disk can hold both.
                guard let found = folders.first(where: { $0.name == part })
                    ?? folders.first(where: { $0.name.caseInsensitiveCompare(part) == .orderedSame })
                else { return nil }
                names.append(found.name)
            }
            listed = entries(in: names.joined(separator: "/"))
        }
        return listed.map { (names.joined(separator: "/"), $0) }
    }

    /// Whether a folder holds an `AGENTS.md`, the file that says the folder is an agent's. For a folder on
    /// another device this goes by what the host last listed, and says no until it has listed the folder.
    public func holdsAgentFile(in folder: String) -> Bool {
        if isLocal {
            return exists(WorkspacePath.join(folder, Self.agentFile))
        }
        return entries(in: folder)?.contains { $0.name == Self.agentFile } ?? false
    }

    static let agentFile = "AGENTS.md"

    /// What is directly inside a folder, as the host lists it, or nil when it can't be read.
    public func loadEntries(in path: String) async -> [FileEntry]? {
        try? await listEntries(in: path)
    }

    /// `loadEntries(in:)`, throwing the reason when the folder can't be read: a `HostError` from the host, or
    /// a `SessionError` when the host can't be reached.
    public func listEntries(in path: String) async throws -> [FileEntry] {
        let epoch = epoch
        let entries = try await session.list(path, in: id)
        // A listing that was asked for before everything changed isn't kept.
        if epoch == self.epoch, listings[path] != entries { listings[path] = entries }
        return entries
    }

    /// Makes sure a file is on this device, and says where. A file in a folder on this device is where it
    /// is. One on another device is copied into the mirror the first time it is asked for. Nil when nothing
    /// is at the path, or the host can't be reached to copy it.
    public func materialize(_ path: String) async -> URL? {
        guard let mirror else { return url(for: path) }
        await forgetting?.value
        guard let parent = WorkspacePath.parent(of: path) else { return mirror.root }
        // What kind of thing it is comes from the listing of the folder it is in.
        var listed = listings[parent]
        if listed == nil { listed = try? await listEntries(in: parent) }
        guard let entry = listed?.first(where: { $0.path == path }) else { return nil }
        switch entry.kind {
        case .file:
            return try? await fetch(path, into: mirror)
        case .folder, .package:
            // A folder is its place in the mirror. One of Mosaic's packages says what it is in its config,
            // which is all of it that is read here.
            guard let url = mirror.url(for: path) else { return nil }
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            if FileEntry.isPackage(folderNamed: entry.name) {
                _ = try? await fetch(WorkspacePath.join(path, PackageConfig.fileName), into: mirror)
            }
            return url
        }
    }

    private func fetch(_ path: String, into mirror: FileMirror) async throws -> URL {
        let session = session
        let id = id
        return try await mirror.fetch(path) { offset, length in
            try await session.read(path, in: id, offset: offset, length: length)
        }
    }

    /// Looks at a file to find what kind it is, and remembers the answer for `info(for:)`. Nil when the file
    /// is missing.
    @discardableResult
    public func inspect(_ path: String) async -> FileInfo? {
        let info: FileInfo? = if let url = await materialize(path) { await Self.inspect(url) } else { nil }
        if infos[path] != info { infos[path] = info }
        return info
    }

    /// What `inspect` last found for a file, or nil for one that hasn't been looked at. This doesn't read the
    /// disk, so menus and commands can ask it as often as they like.
    public func info(for path: String) -> FileInfo? {
        infos[path]
    }

    @concurrent
    private static func inspect(_ url: URL) async -> FileInfo? {
        FileInfo.inspect(url)
    }

    // MARK: Creating

    /// Makes an empty file in a folder, and returns its path. The name is used as typed, with the white space
    /// around it taken off (`NewItemError.name(from:)`). Nothing is written over: a name that is taken throws
    /// `NewItemError.taken` and leaves what is there alone.
    ///
    /// Only a folder on this device can be written to. When the host learns to create, this is where it is
    /// asked.
    @discardableResult
    public func createFile(named name: String, in folder: String) throws -> String {
        try create(named: name, in: folder) { url in
            try Data().write(to: url, options: .withoutOverwriting)
        }
    }

    /// Makes an empty folder in a folder, and returns its path. See `createFile(named:in:)`.
    @discardableResult
    public func createFolder(named name: String, in folder: String) throws -> String {
        try create(named: name, in: folder) { url in
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        }
    }

    private func create(named name: String, in folder: String, make: (URL) throws -> Void) throws -> String {
        guard isLocal else { throw NewItemError.notLocal }
        let name = try NewItemError.name(from: name)
        let path = WorkspacePath.join(folder, name)
        guard let url = url(for: path) else { throw NewItemError.noFolder }
        do {
            try make(url)
        } catch let error as CocoaError {
            switch error.code {
            case .fileWriteFileExists: throw NewItemError.taken(name)
            case .fileNoSuchFile, .fileReadNoSuchFile: throw NewItemError.noFolder
            case .fileWriteNoPermission, .fileWriteVolumeReadOnly: throw NewItemError.noPermission
            default: throw NewItemError.failed(error.localizedDescription)
            }
        } catch {
            throw NewItemError.failed(error.localizedDescription)
        }
        // The folder's list shows the item at once, and where nothing watches the folder this is the only
        // word of it.
        noteChanges(in: [folder], rescan: false)
        return path
    }

    // MARK: Changes

    /// A number that goes up each time something directly inside a folder changes.
    public func revision(of path: String) -> Int {
        epoch + revisions[path, default: 0]
    }

    /// Records changes the host reported. `rescan` means anything may have changed.
    func noteChanges(in folders: Set<String>, rescan: Bool) {
        typedFolder = nil
        for path in folders {
            revisions[path, default: 0] += 1
            listings[path] = nil
        }
        if rescan {
            epoch += 1
            listings = [:]
        }
        if let mirror {
            // Copies of what changed are out of date. They are fetched again when next asked for.
            forgetting = Task { [forgetting] in
                await forgetting?.value
                if rescan {
                    await mirror.forgetAll()
                } else {
                    for path in folders { await mirror.forget(directlyIn: path) }
                }
            }
        }
        index?.noteChanges(in: folders, rescan: rescan, root: root)
        if rescan || folders.contains(WorkspacePath.root) {
            loadTopLevel()
        }
    }

    private func loadTopLevel() {
        Task {
            let entries = await loadEntries(in: WorkspacePath.root) ?? []
            if topLevel != entries { topLevel = entries }
        }
    }
}
