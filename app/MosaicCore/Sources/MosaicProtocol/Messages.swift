import Foundation

public enum MosaicWire {
    /// Goes up whenever a message is added or changed.
    public static let version = 3
    /// The largest frame either side accepts.
    public static let maxFrameBytes = 8 << 20
    /// The most of a file one read returns.
    public static let maxChunkBytes = 1 << 20
    /// The largest layout the host keeps for one workspace.
    public static let maxLayoutBytes = 1 << 20
}

/// What a client may do. A client on the host's own machine is the owner; a paired device is a guest.
public enum Role: Sendable {
    case owner
    case guest
}

public struct Hello: Codable, Sendable {
    public var version: Int
    public var deviceName: String

    public init(version: Int = MosaicWire.version, deviceName: String) {
        self.version = version
        self.deviceName = deviceName
    }
}

public struct WorkspaceInfo: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public var name: String
    /// Where the folder is on the host's disk. Only an owner is told.
    public var location: String?

    public init(id: String, name: String, location: String? = nil) {
        self.id = id
        self.name = name
        self.location = location
    }
}

/// How one workspace's tabs and panes are arranged, as the host keeps it for every client.
public struct Layout: Hashable, Codable, Sendable {
    /// Goes up by one each time the host takes a change. Zero means nobody has arranged the workspace yet.
    public var revision: Int
    /// The arrangement, as a client encoded it. The host keeps it and never reads it.
    public var data: Data

    public init(revision: Int = 0, data: Data = Data()) {
        self.revision = revision
        self.data = data
    }
}

public struct Welcome: Codable, Sendable {
    public var hostName: String
    public var workspaces: [WorkspaceInfo]
    /// Workspaces that were closed, most recent first.
    public var recents: [WorkspaceInfo]
    /// The layout of each open workspace that has one, by workspace ID.
    public var layouts: [String: Layout]
    /// The agents whose folders are in the open workspaces.
    public var agents: [AgentInfo]

    public init(
        hostName: String, workspaces: [WorkspaceInfo], recents: [WorkspaceInfo] = [], layouts: [String: Layout] = [:],
        agents: [AgentInfo] = []
    ) {
        self.hostName = hostName
        self.workspaces = workspaces
        self.recents = recents
        self.layouts = layouts
        self.agents = agents
    }
}

public enum Request: Codable, Sendable {
    case hello(Hello)
    case list(workspace: String, path: String)
    case read(workspace: String, path: String, offset: Int64, length: Int)
    /// Opens the folder at a path on the host's disk as a workspace. Only an owner may ask.
    case open(location: String)
    case close(workspace: String)
    /// Opens a recently closed workspace again.
    case reopen(workspace: String)
    /// Replaces a workspace's layout, provided `basedOn` is still the revision the host has.
    case arrange(workspace: String, data: Data, basedOn: Int)
    /// Asks for a code that pairs one device. Only an owner may ask.
    case offerPairing
    case devices
    case forget(device: String)
    /// The conversation with the agent in a folder, oldest first: the last `limit` messages before `before`.
    case history(workspace: String, path: String, before: String?, limit: Int)
    case say(workspace: String, path: String, text: String)
    /// Answers an approval, which is the message with this ID.
    case decide(workspace: String, path: String, message: String, allow: Bool)
    /// Every folder the host keeps an agent for. Only an owner may ask.
    case agentFolders
    /// Forgets the agent of a folder on the host's disk, and deletes its conversation. Only an owner may ask.
    case forgetAgent(folder: String)
}

/// Part of a file.
public struct FileChunk: Codable, Sendable {
    public var data: Data
    /// How long the whole file is, so the reader knows when it has it all.
    public var size: Int64

    public init(data: Data, size: Int64) {
        self.data = data
        self.size = size
    }
}

public enum Response: Codable, Sendable {
    case welcome(Welcome)
    case entries([FileEntry])
    case chunk(FileChunk)
    case workspace(WorkspaceInfo)
    /// The layout the host has now. `accepted` is false when another client changed it first, and this is theirs.
    case layout(Layout, accepted: Bool)
    case pairing(PairingOffer)
    case devices([PairedDevice])
    case messages([ChatMessage])
    case message(ChatMessage)
    case agentFolders([AgentFolder])
    /// The request was carried out, and there is nothing to send back.
    case done
    case failure(HostError)
}

public enum HostError: Error, Hashable, Codable, Sendable {
    case unsupportedVersion(hostVersion: Int)
    case noSuchWorkspace
    case invalidPath
    /// Nothing is at the path.
    case noSuchFile
    /// Something is at the path, and the host isn't allowed to read it.
    case noPermission
    case unreadable
    case tooLarge
    /// The request is one only an owner may make, or one this host can't carry out.
    case notAllowed
    /// No agent has a conversation in the folder, and no session speaks for it.
    case noSuchAgent
    /// The folder's agent has no session to hand the message to.
    case agentNotRunning
    case unexpected
}

public enum Event: Codable, Sendable {
    /// The open workspaces, in full, whenever one opens, closes or is renamed.
    case workspaces([WorkspaceInfo])
    /// The recently closed workspaces, in full, whenever that list changes.
    case recents([WorkspaceInfo])
    /// Something directly inside these folders changed. `rescan` means anything may have.
    case changed(workspace: String, folders: [String], rescan: Bool)
    /// Another client rearranged a workspace. The client that made the change isn't sent this.
    case layout(workspace: String, Layout)
    /// The paired devices, in full, whenever one is added or removed. Only owners are sent this.
    case devices([PairedDevice])
    /// The agents in the open workspaces, in full, whenever one starts, stops or changes what it is doing.
    case agents([AgentInfo])
    /// A message that is new, or one that changed: the same `id` replaces what was there.
    case message(workspace: String, path: String, ChatMessage)
    /// The folders the host keeps an agent for, in full, whenever one is added or forgotten, starts or
    /// stops, or has something said in it. Only owners are sent this.
    case agentFolders([AgentFolder])
}

public enum Frame: Codable, Sendable {
    case request(id: UInt64, body: Request)
    case response(id: UInt64, body: Response)
    case event(Event)

    public init(_ data: Data) throws {
        self = try JSONDecoder().decode(Frame.self, from: data)
    }

    public func encoded() throws -> Data {
        try JSONEncoder().encode(self)
    }
}
