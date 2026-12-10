import Foundation
import MosaicProtocol

/// The host's side of one connection on the agent link.
public enum AgentConnection {

    /// Serves a helper until either side closes, or takes the one note a hook came to leave.
    public static func serve(_ transport: any Transport, host: WorkspaceHost) async {
        defer { Task { await transport.close() } }
        guard let first = try? await transport.receive(), let opening = try? JSONDecoder().decode(AgentUp.self, from: first) else { return }

        switch opening {
        case .activity(let folder, let activity):
            let owesReply = await host.agentActivity(activity, folder: key(folder))
            await send(.noted(owesReply: owesReply), over: transport)
            // The hook hangs up once it has read that: a frame followed at once by a close can be lost.
            _ = try? await transport.receive()

        case .hello(let hello):
            let folder = key(hello.folder)
            let link = AgentLink { await send($0, over: transport) }
            guard hello.version == MosaicWire.version else {
                await refuse("This helper and Mosaic are different versions. Install the helper again.", link, transport)
                return
            }
            guard await host.agentConnected(link, folder: folder) else {
                await refuse("Another session is already the agent for this folder.", link, transport)
                return
            }
            await link.send(.welcome)

            while let data = try? await transport.receive() {
                guard let up = try? JSONDecoder().decode(AgentUp.self, from: data) else { continue }
                switch up {
                case .said(let message):
                    await host.agentSaid(message, folder: folder)
                    await link.send(.stored(id: message.id))
                case .approval(let id, let tool, let summary, let preview):
                    await host.agentAsked(request: id, tool: tool, summary: summary, preview: preview, folder: folder)
                case .hello, .activity:
                    break
                }
            }
            await host.agentDisconnected(link, folder: folder)

        case .said, .approval:
            break
        }
    }

    /// Says no, then waits for the helper to hang up.
    private static func refuse(_ why: String, _ link: AgentLink, _ transport: any Transport) async {
        await link.send(.refused(why))
        _ = try? await transport.receive()
    }

    private static func send(_ down: AgentDown, over transport: any Transport) async {
        guard let data = try? JSONEncoder().encode(down) else { return }
        try? await transport.send(data)
    }

    private static func key(_ folder: String) -> String {
        ChatStore.key(for: URL(filePath: folder, directoryHint: .isDirectory))
    }
}
