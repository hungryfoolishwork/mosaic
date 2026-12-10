import Foundation
import MosaicCore
import MosaicIroh
import MosaicProtocol

// A client that goes away in the middle of a write must not take the host with it.
signal(SIGPIPE, SIG_IGN)
setlinebuf(stdout)

let socket = MosaicPaths.hostSocket
let arguments = Array(CommandLine.arguments.dropFirst())

do {
    switch (arguments.first, arguments.count) {
    case (nil, _):
        try await serve()
    case ("status", 1):
        let (_, welcome) = try await attach()
        print(welcome.hostName)
        for workspace in welcome.workspaces {
            print("  open    \(workspace.name)  \(workspace.location ?? "")  layout \(welcome.layouts[workspace.id]?.revision ?? 0)")
        }
        for workspace in welcome.recents {
            print("  recent  \(workspace.name)  \(workspace.location ?? "")")
        }
    case ("open", 2):
        let (session, _) = try await attach()
        let folder = URL(filePath: arguments[1], directoryHint: .isDirectory).standardizedFileURL
        print("opened \(try await session.open(folder.path(percentEncoded: false)).name)")
    case ("watch", 1):
        let (session, _) = try await attach()
        for await event in session.events {
            switch event {
            case .workspaces(let workspaces): print("workspaces: \(workspaces.map(\.name))")
            case .recents(let workspaces): print("recents: \(workspaces.map(\.name))")
            case .changed(_, let folders, let rescan): print("changed: \(rescan ? ["everything"] : folders)")
            case .layout(let workspace, let layout): print("layout: \(workspace.prefix(8)) revision \(layout.revision), \(layout.data.count) bytes")
            case .devices(let devices): print("devices: \(devices.map(\.name))")
            case .agents(let agents): print("agents: \(agents.map { "\($0.name) \($0.isRunning ? $0.activity ?? "running" : "not running")" })")
            case .message(_, let path, let message): print("message: [\(path)] \(message.author.rawValue): \(message.text)")
            case .agentFolders(let folders): print("agent folders: \(folders.map { "\($0.path) \($0.isRunning ? "running" : "not running")" })")
            }
        }
    default:
        fail("usage: mosaic-host [status | open <folder> | watch]", code: 64)
    }
} catch {
    fail("mosaic-host: \(error)")
}

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
    exit(code)
}

/// Runs the host until it is told to stop.
@MainActor
func serve() async throws {
    // Starting a second host would take the socket from the first.
    if let running = try? await SocketTransport.connect(to: socket) {
        await running.close()
        fail("mosaic-host: already running")
    }

    let name = Host.current().localizedName ?? "Mac"
    let host = WorkspaceHost(
        name: name, defaults: UserDefaults(suiteName: MosaicPaths.defaultsSuite), layouts: LayoutStore(directory: MosaicPaths.layouts),
        chats: ChatStore(directory: MosaicPaths.chats)
    )
    let listener = try await SocketListener(path: socket) { transport in
        // The socket's permissions let in this Mac's user and nobody else, so whoever connects is the owner.
        Task { await HostConnection.serve(transport, host: host, role: .owner) }
    }
    // Sessions' helpers come in by a socket of their own: what a peer is, is settled by the door it used.
    let agents = try await SocketListener(path: MosaicPaths.agentSocket) { transport in
        Task { await AgentConnection.serve(transport, host: host) }
    }

    let desk = PairingDesk(defaults: UserDefaults(suiteName: MosaicPaths.defaultsSuite))
    let sharing = HostSharing(host: host, desk: desk, keyFile: MosaicPaths.support.appending(path: "host.key"))
    await host.share(through: sharing)
    await sharing.resume()

    // launchd stops a job with SIGTERM.
    signal(SIGTERM, SIG_IGN)
    let stop = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    stop.setEventHandler {
        listener.stop()
        agents.stop()
        exit(0)
    }
    stop.resume()
    print("mosaic-host: \(name), listening on \(socket)")
    while true {
        try await Task.sleep(for: .seconds(3600))
    }
}

/// Attaches to the host that is running, as any client on this Mac would.
@MainActor
func attach() async throws -> (session: HostSession, welcome: Welcome) {
    guard let transport = try? await SocketTransport.connect(to: socket) else {
        fail("mosaic-host: no host is running")
    }
    let session = HostSession(deviceName: "mosaic-host")
    return (session, try await session.attach(over: transport))
}
