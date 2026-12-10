import Foundation
import Observation

public enum SessionStatus: Hashable, Sendable {
    case detached
    case attaching
    case attached
}

/// One device's attachment to one host.
@MainActor
public protocol Session: AnyObject, Observable, Sendable {
    var status: SessionStatus { get }
    var hostName: String { get }
    /// The host's open workspaces, kept current while attached.
    var workspaces: [WorkspaceInfo] { get }
    /// The host's recently closed workspaces, kept current while attached.
    var recents: [WorkspaceInfo] { get }
    /// Changes on the host, as they arrive. One consumer.
    var events: AsyncStream<Event> { get }

    func list(_ path: String, in workspace: String) async throws -> [FileEntry]
    /// Part of a file: at most `length` bytes from `offset`, and never more than `MosaicWire.maxChunkBytes`.
    func read(_ path: String, in workspace: String, offset: Int64, length: Int) async throws -> FileChunk

    /// Opens a folder on the host's disk as a workspace. A folder that is already open gives back the workspace it is.
    @discardableResult
    func open(_ location: String) async throws -> WorkspaceInfo
    func close(_ workspace: String) async throws
    @discardableResult
    func reopen(_ workspace: String) async throws -> WorkspaceInfo

    /// Offers the host a new layout for a workspace, made from the one at `revision`. The host's layout
    /// afterwards comes back: this one if `accepted`, and otherwise the one another client got in first.
    func arrange(_ data: Data, for workspace: String, basedOn revision: Int) async throws -> (layout: Layout, accepted: Bool)

    func offerPairing() async throws -> PairingOffer
    func devices() async throws -> [PairedDevice]
    func forget(device: String) async throws

    /// The agents in the host's open workspaces, kept current while attached.
    var agents: [AgentInfo] { get }
    /// An agent's conversation, oldest first: the last `limit` messages before the one with the ID `before`,
    /// or the last of all when that is nil.
    func history(of path: String, in workspace: String, before: String?, limit: Int) async throws -> [ChatMessage]
    /// Writes to the agent in a folder. What comes back is the message as the host stored it.
    @discardableResult
    func say(_ text: String, to path: String, in workspace: String) async throws -> ChatMessage
    /// Answers an approval, which is the message with the ID `message`.
    func decide(_ message: String, allow: Bool, for path: String, in workspace: String) async throws

    /// Every folder the host keeps an agent for, in an open workspace or not. Only its owner may ask.
    func agentFolders() async throws -> [AgentFolder]
    /// Forgets the agent of a folder on the host's disk, and deletes its conversation. The folder is left as
    /// it is. An agent with a session running is not forgotten.
    func forgetAgent(in folder: String) async throws
}
