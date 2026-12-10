import Foundation
import MosaicProtocol

/// A helper's connection, as the host holds it.
public struct AgentLink: Sendable {
    public let id = UUID()
    public let send: @Sendable (AgentDown) async -> Void

    public init(send: @escaping @Sendable (AgentDown) async -> Void) {
        self.send = send
    }
}

/// What the host keeps for one agent's folder.
struct AgentSeat {
    /// The session that speaks for the folder, while one is connected.
    var link: AgentLink?
    var activity: String?
    /// Approvals that are waiting: the session's ID for each request, by the ID of the message that shows it.
    var requests: [String: String] = [:]
    /// Whether the owner has written and the agent hasn't written back.
    var owesReply = false
    /// The conversation, once something has needed it.
    var log: [ChatMessage]?
}

extension WorkspaceHost {

    // MARK: The helper's door

    /// Seats a session as the agent for a folder. False when another session already has the seat.
    public func agentConnected(_ link: AgentLink, folder: String) -> Bool {
        guard seats[folder]?.link == nil else { return false }
        seats[folder, default: AgentSeat()].link = link
        publishAgents()
        publishAgentFolders()
        return true
    }

    public func agentDisconnected(_ link: AgentLink, folder: String) {
        guard seats[folder]?.link?.id == link.id else { return }
        seats[folder]?.link = nil
        seats[folder]?.activity = nil
        expireApprovals(in: folder)
        publishAgents()
        publishAgentFolders()
    }

    /// Something the agent wrote. A helper sends a message again when it isn't sure the first one arrived, so
    /// one that is already here is left alone.
    public func agentSaid(_ message: ChatMessage, folder: String) {
        guard !log(of: folder).contains(where: { $0.id == message.id }) else { return }
        var message = message
        message.author = .agent
        message.approval = nil
        seats[folder]?.owesReply = false
        record(message, in: folder)
    }

    /// The session wants to use a tool, and is waiting to be told whether it may.
    public func agentAsked(request: String, tool: String, summary: String, preview: String, folder: String) {
        let message = ChatMessage(author: .agent, text: summary, approval: Approval(tool: tool, preview: preview))
        seats[folder]?.requests[message.id] = request
        record(message, in: folder)
    }

    /// What the session is doing, from its hooks. Nil means its turn has ended, so nothing is waiting any more.
    ///
    /// - Returns: Whether the turn ended with the owner's message unanswered. That is said once for each
    ///   message, so a session that won't answer isn't asked forever.
    @discardableResult
    public func agentActivity(_ activity: String?, folder: String) -> Bool {
        guard seats[folder]?.link != nil else { return false }
        seats[folder]?.activity = activity
        publishAgents()
        guard activity == nil else { return false }
        expireApprovals(in: folder)
        let owesReply = seats[folder]?.owesReply ?? false
        seats[folder]?.owesReply = false
        return owesReply
    }

    // MARK: The client's door

    public func history(of path: String, in workspace: String, before: String?, limit: Int) throws -> [ChatMessage] {
        let log = log(of: try seat(at: path, in: workspace))
        let end = before.flatMap { id in log.firstIndex { $0.id == id } } ?? log.count
        return Array(log[..<end].suffix(min(max(limit, 0), 200)))
    }

    /// Stores what a client wrote and hands it to the session.
    public func say(_ text: String, from device: String, to path: String, in workspace: String) async throws -> ChatMessage {
        let folder = try seat(at: path, in: workspace)
        guard let link = seats[folder]?.link else { throw HostError.agentNotRunning }
        let text = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(16_000))
        guard !text.isEmpty else { throw HostError.unexpected }

        let message = ChatMessage(author: .user, text: text)
        record(message, in: folder)
        seats[folder]?.activity = "Reading your message"
        seats[folder]?.owesReply = true
        publishAgents()
        await link.send(.deliver(message, from: device))
        return message
    }

    /// Answers an approval. Only the first answer counts.
    public func decide(_ id: String, allow: Bool, for path: String, in workspace: String) async throws {
        let folder = try seat(at: path, in: workspace)
        guard let link = seats[folder]?.link else { throw HostError.agentNotRunning }
        guard let request = seats[folder]?.requests.removeValue(forKey: id),
              var message = log(of: folder).first(where: { $0.id == id }) else { return }
        message.approval?.state = allow ? .allowed : .denied
        record(message, in: folder)
        await link.send(.verdict(id: request, allow: allow))
    }

    // MARK: Agents and where they are

    /// Every agent whose folder is inside an open workspace.
    func agents() -> [AgentInfo] {
        seats.flatMap { folder, seat in
            places(of: folder).map { workspace, path in
                AgentInfo(
                    workspace: workspace, path: path, name: URL(filePath: folder).lastPathComponent,
                    isRunning: seat.link != nil, activity: seat.activity
                )
            }
        }
        .sorted { ($0.workspace, $0.path) < ($1.workspace, $1.path) }
    }

    func publishAgents() {
        let agents = agents()
        publish { _ in .agents(agents) }
    }

    /// Every folder with an agent's seat, in an open workspace or not, by path.
    public func agentFolders() -> [AgentFolder] {
        // Reading a conversation keeps it in its seat, so the seats can't be gone through as they change.
        seats.keys.sorted().map { folder in
            AgentFolder(
                path: folder, name: URL(filePath: folder).lastPathComponent,
                isRunning: seats[folder]?.link != nil, lastActive: log(of: folder).last?.date
            )
        }
    }

    /// Forgets a folder's agent and deletes its conversation. The folder is left as it is. An agent with a
    /// session running is refused: the session would go on speaking for a folder nobody keeps.
    public func forgetAgent(in folder: String) throws {
        guard let seat = seats[folder] else { throw HostError.noSuchAgent }
        guard seat.link == nil else { throw HostError.notAllowed }
        seats[folder] = nil
        chats?.remove(folder)
        publishAgents()
        publishAgentFolders()
    }

    func publishAgentFolders() {
        let folders = agentFolders()
        publish { $0 == .owner ? .agentFolders(folders) : nil }
    }

    /// Where a folder is in each open workspace that holds it.
    private func places(of folder: String) -> [(workspace: String, path: String)] {
        folders.compactMap { open in
            // A workspace whose folder has gone missing holds nothing.
            guard let root = open.root.map(ChatStore.key(for:)) else { return nil }
            if folder == root { return (open.id, WorkspacePath.root) }
            // With the slash, so `research` isn't taken for the parent of `researcher`.
            let prefix = root.hasSuffix("/") ? root : root + "/"
            guard folder.hasPrefix(prefix) else { return nil }
            return (open.id, String(folder.dropFirst(prefix.count)))
        }
    }

    /// The folder a client means, when an agent has a seat there.
    private func seat(at path: String, in workspace: String) throws -> String {
        guard let url = WorkspacePath.url(for: path, in: try root(of: workspace)) else { throw HostError.invalidPath }
        let folder = ChatStore.key(for: url)
        guard seats[folder] != nil else { throw HostError.noSuchAgent }
        return folder
    }

    // MARK: The conversation

    private func log(of folder: String) -> [ChatMessage] {
        if let log = seats[folder]?.log { return log }
        let log = chats?.messages(for: folder) ?? []
        seats[folder]?.log = log
        return log
    }

    /// Stores a message, new or changed, and tells everyone attached.
    private func record(_ message: ChatMessage, in folder: String) {
        var log = log(of: folder)
        if let place = log.firstIndex(where: { $0.id == message.id }) {
            log[place] = message
        } else {
            log.append(message)
        }
        seats[folder]?.log = log
        chats?.append(message, for: folder)
        for place in places(of: folder) {
            publish { _ in .message(workspace: place.workspace, path: place.path, message) }
        }
        publishAgentFolders()
    }

    private func expireApprovals(in folder: String) {
        guard let waiting = seats[folder]?.requests, !waiting.isEmpty else { return }
        seats[folder]?.requests = [:]
        for var message in log(of: folder) where waiting[message.id] != nil {
            message.approval?.state = .expired
            record(message, in: folder)
        }
    }
}
