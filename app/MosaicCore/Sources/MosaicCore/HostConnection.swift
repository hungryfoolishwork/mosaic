import Foundation
import MosaicProtocol

/// The host's side of one attached client.
public enum HostConnection {

    /// Serves a client until either side closes the transport.
    public static func serve(_ transport: any Transport, host: WorkspaceHost, role: Role) async {
        do {
            // Nothing is answered before a hello.
            guard let first = try await transport.receive(),
                  case .request(let id, .hello(let hello)) = try Frame(first) else {
                await transport.close()
                return
            }
            guard hello.version == MosaicWire.version else {
                let refusal = Response.failure(.unsupportedVersion(hostVersion: MosaicWire.version))
                try await transport.send(Frame.response(id: id, body: refusal).encoded())
                await transport.close()
                return
            }

            let (client, welcome, events) = await host.attach(as: role)
            try await transport.send(Frame.response(id: id, body: .welcome(welcome)).encoded())

            await withTaskGroup(of: Void.self) { connection in
                connection.addTask {
                    for await event in events {
                        guard let data = try? Frame.event(event).encoded(), (try? await transport.send(data)) != nil else { return }
                    }
                }
                connection.addTask {
                    await withTaskGroup(of: Void.self) { requests in
                        while let data = try? await transport.receive() {
                            guard case .request(let id, let body) = try? Frame(data) else { continue }
                            // Each request gets its own task, so a slow read doesn't hold up a listing.
                            requests.addTask {
                                let response = await answer(body, host: host, role: role, client: client, device: hello.deviceName)
                                guard let data = try? Frame.response(id: id, body: response).encoded() else { return }
                                try? await transport.send(data)
                            }
                        }
                    }
                }
                // Whichever ends first, the connection is over. Closing the transport is what frees the other.
                await connection.next()
                connection.cancelAll()
                await transport.close()
            }
        } catch {
            await transport.close()
        }
    }

    /// - Parameter device: The client's name for itself, which an agent is told when the client writes to it.
    private static func answer(
        _ request: Request, host: WorkspaceHost, role: Role, client: UUID, device: String
    ) async -> Response {
        do {
            switch request {
            case .hello:
                return .failure(.unexpected)
            case .list(let workspace, let path):
                return .entries(try await host.list(path, in: workspace))
            case .read(let workspace, let path, let offset, let length):
                return .chunk(try await host.read(path, in: workspace, offset: offset, length: length))
            case .open(let location):
                // A path on the host's disk is only taken from a client on the host's own machine.
                guard role == .owner else { return .failure(.notAllowed) }
                return .workspace(try await host.open(location))
            case .close(let workspace):
                try await host.close(workspace)
                return .done
            case .reopen(let workspace):
                return .workspace(try await host.reopen(workspace))
            case .arrange(let workspace, let data, let revision):
                let (layout, accepted) = try await host.arrange(workspace, data: data, basedOn: revision, by: client)
                return .layout(layout, accepted: accepted)
            case .offerPairing:
                guard role == .owner else { return .failure(.notAllowed) }
                return .pairing(try await host.offerPairing())
            case .devices:
                guard role == .owner else { return .failure(.notAllowed) }
                return .devices(await host.devices())
            case .forget(let device):
                guard role == .owner else { return .failure(.notAllowed) }
                await host.forget(device: device)
                return .done
            case .history(let workspace, let path, let before, let limit):
                return .messages(try await host.history(of: path, in: workspace, before: before, limit: limit))
            case .say(let workspace, let path, let text):
                return .message(try await host.say(text, from: device, to: path, in: workspace))
            case .decide(let workspace, let path, let message, let allow):
                try await host.decide(message, allow: allow, for: path, in: workspace)
                return .done
            case .agentFolders:
                // These are paths on the host's disk, which only a client on its own machine is told.
                guard role == .owner else { return .failure(.notAllowed) }
                return .agentFolders(await host.agentFolders())
            case .forgetAgent(let folder):
                guard role == .owner else { return .failure(.notAllowed) }
                try await host.forgetAgent(in: folder)
                return .done
            }
        } catch let error as HostError {
            return .failure(error)
        } catch {
            return .failure(.unreadable)
        }
    }
}
