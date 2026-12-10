import Foundation
import MosaicProtocol
import Observation

public enum SessionError: Error {
    case detached
}

/// A `Session` that talks to its host over a transport.
@MainActor
@Observable
public final class HostSession: Session {
    public private(set) var status: SessionStatus = .detached
    public private(set) var hostName = ""
    public private(set) var workspaces: [WorkspaceInfo] = []
    public private(set) var recents: [WorkspaceInfo] = []
    public private(set) var agents: [AgentInfo] = []
    public nonisolated let events: AsyncStream<Event>

    @ObservationIgnored private let deviceName: String
    @ObservationIgnored private let eventsContinuation: AsyncStream<Event>.Continuation
    @ObservationIgnored private var transport: (any Transport)?
    @ObservationIgnored private var pending: [UInt64: CheckedContinuation<Response, any Error>] = [:]
    @ObservationIgnored private var nextID: UInt64 = 0
    /// Goes up with each attach, so a receive loop from an earlier one can tell it has been replaced.
    @ObservationIgnored private var attachment = 0
    @ObservationIgnored private var receiving: Task<Void, Never>?

    public init(deviceName: String) {
        self.deviceName = deviceName
        (events, eventsContinuation) = AsyncStream<Event>.makeStream()
    }

    // MARK: Attaching

    /// Says hello over a fresh transport and takes the host's snapshot, which it also returns. Replaces any
    /// earlier attachment.
    @discardableResult
    public func attach(over transport: any Transport) async throws -> Welcome {
        detach()
        attachment += 1
        self.transport = transport
        status = .attaching

        let attachment = attachment
        receiving = Task { await receive(from: transport, attachment: attachment) }

        do {
            guard case .welcome(let welcome) = try await send(.hello(Hello(deviceName: deviceName))) else {
                throw HostError.unexpected
            }
            hostName = welcome.hostName
            workspaces = welcome.workspaces
            recents = welcome.recents
            agents = welcome.agents
            status = .attached
            return welcome
        } catch {
            if attachment == self.attachment { detach() }
            throw error
        }
    }

    /// Returns once the current attachment has ended, however it ended.
    public func detached() async {
        await receiving?.value
    }

    public func detach() {
        guard let transport else { return }
        self.transport = nil
        status = .detached
        Task { await transport.close() }
        let waiting = pending
        pending = [:]
        for continuation in waiting.values {
            continuation.resume(throwing: SessionError.detached)
        }
    }

    // MARK: Requests

    public func list(_ path: String, in workspace: String) async throws -> [FileEntry] {
        guard case .entries(let entries) = try await send(.list(workspace: workspace, path: path)) else {
            throw HostError.unexpected
        }
        return entries
    }

    public func read(_ path: String, in workspace: String, offset: Int64, length: Int) async throws -> FileChunk {
        let request = Request.read(workspace: workspace, path: path, offset: offset, length: length)
        guard case .chunk(let chunk) = try await send(request) else { throw HostError.unexpected }
        return chunk
    }

    @discardableResult
    public func open(_ location: String) async throws -> WorkspaceInfo {
        guard case .workspace(let info) = try await send(.open(location: location)) else { throw HostError.unexpected }
        return info
    }

    public func close(_ workspace: String) async throws {
        _ = try await send(.close(workspace: workspace))
    }

    @discardableResult
    public func reopen(_ workspace: String) async throws -> WorkspaceInfo {
        guard case .workspace(let info) = try await send(.reopen(workspace: workspace)) else { throw HostError.unexpected }
        return info
    }

    public func arrange(
        _ data: Data, for workspace: String, basedOn revision: Int
    ) async throws -> (layout: Layout, accepted: Bool) {
        let request = Request.arrange(workspace: workspace, data: data, basedOn: revision)
        guard case .layout(let layout, let accepted) = try await send(request) else { throw HostError.unexpected }
        return (layout, accepted)
    }

    public func offerPairing() async throws -> PairingOffer {
        guard case .pairing(let offer) = try await send(.offerPairing) else { throw HostError.unexpected }
        return offer
    }

    public func devices() async throws -> [PairedDevice] {
        guard case .devices(let devices) = try await send(.devices) else { throw HostError.unexpected }
        return devices
    }

    public func forget(device: String) async throws {
        _ = try await send(.forget(device: device))
    }

    public func agentFolders() async throws -> [AgentFolder] {
        guard case .agentFolders(let folders) = try await send(.agentFolders) else { throw HostError.unexpected }
        return folders
    }

    public func forgetAgent(in folder: String) async throws {
        _ = try await send(.forgetAgent(folder: folder))
    }

    public func history(
        of path: String, in workspace: String, before: String? = nil, limit: Int = 50
    ) async throws -> [ChatMessage] {
        let request = Request.history(workspace: workspace, path: path, before: before, limit: limit)
        guard case .messages(let messages) = try await send(request) else { throw HostError.unexpected }
        return messages
    }

    @discardableResult
    public func say(_ text: String, to path: String, in workspace: String) async throws -> ChatMessage {
        guard case .message(let message) = try await send(.say(workspace: workspace, path: path, text: text)) else {
            throw HostError.unexpected
        }
        return message
    }

    public func decide(_ message: String, allow: Bool, for path: String, in workspace: String) async throws {
        _ = try await send(.decide(workspace: workspace, path: path, message: message, allow: allow))
    }

    private func send(_ request: Request) async throws -> Response {
        guard let transport else { throw SessionError.detached }
        nextID += 1
        let id = nextID
        let data = try Frame.request(id: id, body: request).encoded()

        let response = try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            Task {
                do {
                    try await transport.send(data)
                } catch {
                    pending.removeValue(forKey: id)?.resume(throwing: error)
                }
            }
        }
        if case .failure(let error) = response { throw error }
        return response
    }

    // MARK: Receiving

    private func receive(from transport: any Transport, attachment: Int) async {
        while let data = try? await transport.receive() {
            guard attachment == self.attachment, let frame = try? Frame(data) else { continue }
            switch frame {
            case .response(let id, let body):
                pending.removeValue(forKey: id)?.resume(returning: body)
            case .event(let event):
                if case .workspaces(let workspaces) = event { self.workspaces = workspaces }
                if case .recents(let recents) = event { self.recents = recents }
                if case .agents(let agents) = event { self.agents = agents }
                eventsContinuation.yield(event)
            case .request:
                break
            }
        }
        if attachment == self.attachment { detach() }
    }
}
