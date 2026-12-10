import Foundation
import MosaicProtocol

/// The folders one machine has open, how each is arranged, and everyone attached to them.
public actor WorkspaceHost {
    public nonisolated let name: String

    /// A folder the host has open, or had: where it is, and what keeps it readable and watched while it is open.
    struct Folder {
        var record: WorkspaceFolder
        /// Access to the folder where it was last found. Nil when it can't be found, or isn't open.
        var access: FolderAccess?
        /// The access a folder came with from the picker, kept until the workspace closes. A network folder
        /// may give no other: its bookmark can find it again without being able to open it.
        var picked: FolderAccess?
        #if os(macOS)
        var watcher: FolderWatcher?
        #endif

        var id: String { record.id }
        /// Where the folder is, or nil when it can't be found.
        var root: URL? { access?.url }
        var info: WorkspaceInfo {
            WorkspaceInfo(id: record.id, name: record.name, location: record.url.path(percentEncoded: false))
        }
    }

    /// What a folder's watcher saw.
    struct Change: Sendable {
        var workspace: String
        var folders: Set<String>
        var rescan: Bool
    }

    private struct Subscriber {
        var role: Role
        var continuation: AsyncStream<Event>.Continuation
    }

    var folders: [Folder] = []
    var recent: [Folder] = []
    var layouts: [String: Layout]
    let defaults: UserDefaults?
    let layoutStore: LayoutStore?
    private var subscribers: [UUID: Subscriber] = [:]
    /// Where the folders' watchers report. They run on a queue of their own, and this brings what they saw
    /// to the actor in the order they saw it.
    let changes: AsyncStream<Change>.Continuation
    var sharing: (any Sharing)?
    /// What the host keeps for each agent, by its folder as `ChatStore.key` spells it.
    var seats: [String: AgentSeat] = [:]
    let chats: ChatStore?

    /// - Parameters:
    ///   - defaults: Where the open and recent folders are kept between launches. Nil keeps nothing.
    ///   - layouts: Where layouts are kept between launches. Nil keeps them in memory.
    ///   - chats: Where conversations with agents are kept. Nil keeps them in memory.
    public init(name: String, defaults: UserDefaults? = nil, layouts store: LayoutStore? = nil, chats: ChatStore? = nil) {
        self.name = name
        self.defaults = defaults
        self.layoutStore = store
        self.chats = chats
        // An agent that has a conversation is listed whether or not a session is running.
        for folder in chats?.folders() ?? [] {
            seats[folder] = AgentSeat()
        }
        let (changed, changes) = AsyncStream<Change>.makeStream()
        self.changes = changes
        (folders, recent) = Self.restoredFolders(from: defaults, reportingTo: changes)
        // A layout is only kept for a workspace that is open.
        var layouts = store?.all() ?? [:]
        for id in layouts.keys where !folders.contains(where: { $0.info.id == id }) {
            layouts[id] = nil
            store?.remove(id)
        }
        self.layouts = layouts
        // The stream ends when the host and its watchers are gone, and the task with it.
        Task { [weak self] in
            for await change in changed {
                await self?.noteChanges(in: change.folders, rescan: change.rescan, workspace: change.workspace)
            }
        }
    }

    // MARK: Attaching

    /// What the host has now, and every change after it. Both come from one call, so no change can fall between them.
    public func attach(as role: Role) -> (client: UUID, welcome: Welcome, events: AsyncStream<Event>) {
        let id = UUID()
        let (events, continuation) = AsyncStream<Event>.makeStream()
        continuation.onTermination = { [weak self] _ in
            Task { await self?.detach(id) }
        }
        subscribers[id] = Subscriber(role: role, continuation: continuation)
        let welcome = Welcome(
            hostName: name, workspaces: visible(folders, to: role), recents: visible(recent, to: role), layouts: layouts,
            agents: agents()
        )
        return (id, welcome, events)
    }

    private func detach(_ id: UUID) {
        subscribers[id] = nil
    }

    /// Tells the attached clients about a change. `event` makes it for a role, or returns nil when clients
    /// with that role aren't told. `skipping` leaves out the client that made the change.
    func publish(skipping client: UUID? = nil, _ event: (Role) -> Event?) {
        for (id, subscriber) in subscribers where id != client {
            if let event = event(subscriber.role) {
                subscriber.continuation.yield(event)
            }
        }
    }

    func visible(_ folders: [Folder], to role: Role) -> [WorkspaceInfo] {
        folders.map { folder in
            var info = folder.info
            if role != .owner { info.location = nil }
            return info
        }
    }

    // MARK: Layouts

    /// Replaces a workspace's layout, provided the change was made from the layout the host has now.
    /// Either way, what comes back is the layout the host has afterwards.
    /// - Parameter client: The client asking, from `attach`. Everyone else is told of the change.
    public func arrange(
        _ workspace: String, data: Data, basedOn revision: Int, by client: UUID? = nil
    ) throws -> (layout: Layout, accepted: Bool) {
        guard folders.contains(where: { $0.info.id == workspace }) else { throw HostError.noSuchWorkspace }
        guard data.count <= MosaicWire.maxLayoutBytes else { throw HostError.tooLarge }
        let current = layouts[workspace] ?? Layout()
        guard revision == current.revision else { return (current, false) }

        let next = Layout(revision: current.revision + 1, data: data)
        layouts[workspace] = next
        layoutStore?.save(next, for: workspace)
        publish(skipping: client) { _ in .layout(workspace: workspace, next) }
        return (next, true)
    }

    // MARK: Reading

    public func list(_ path: String, in workspace: String) async throws -> [FileEntry] {
        try await Self.list(path, root: root(of: workspace))
    }

    public func read(_ path: String, in workspace: String, offset: Int64, length: Int) async throws -> FileChunk {
        try await Self.read(path, root: root(of: workspace), offset: offset, length: length)
    }

    func root(of workspace: String) throws -> URL {
        guard let folder = folders.first(where: { $0.id == workspace }) else { throw HostError.noSuchWorkspace }
        // The workspace is open, and its folder has gone missing.
        guard let root = folder.root else { throw HostError.noSuchFile }
        return root
    }

    @concurrent
    private static func list(_ path: String, root: URL) async throws -> [FileEntry] {
        do {
            return try FileEntry.list(in: path, root: root)
        } catch let error as CocoaError {
            switch error.code {
            case .fileReadInvalidFileName: throw HostError.invalidPath
            case .fileReadNoSuchFile, .fileNoSuchFile: throw HostError.noSuchFile
            case .fileReadNoPermission: throw HostError.noPermission
            default: throw HostError.unreadable
            }
        }
    }

    @concurrent
    private static func read(_ path: String, root: URL, offset: Int64, length: Int) async throws -> FileChunk {
        guard offset >= 0, let url = WorkspacePath.url(for: path, in: root) else { throw HostError.invalidPath }
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            let isThere = FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
            throw isThere ? HostError.unreadable : HostError.noSuchFile
        }
        defer { try? handle.close() }
        do {
            let size = try handle.seekToEnd()
            try handle.seek(toOffset: UInt64(offset))
            // The client asks for a length, and the host decides the most it will give.
            let count = min(max(length, 0), MosaicWire.maxChunkBytes)
            return FileChunk(data: try handle.read(upToCount: count) ?? Data(), size: Int64(size))
        } catch {
            throw HostError.unreadable
        }
    }
}
