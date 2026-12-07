import Foundation
import NoahCore
import NoahProtocol

// A throwaway: hosts one folder, listens for helpers, and is a chat client in the terminal.
//
//     agent-console <folder>
//
// A line you type goes to the first running agent. `@name words` picks one. `/allow` and `/deny` answer the
// newest approval that is waiting.

setlinebuf(stdout)
let folder = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory)
let environment = ProcessInfo.processInfo.environment
let socket = environment["NOAH_SOCKET"] ?? NoahPaths.agentSocket
let chats = ChatStore(directory: URL(filePath: environment["NOAH_CHATS"] ?? NSTemporaryDirectory() + "agent-console"))

let host = WorkspaceHost(name: "Console", chats: chats)
let listener = try await SocketListener(path: socket) { transport in
    Task { await AgentConnection.serve(transport, host: host) }
}
let workspace = try await host.open(folder.path(percentEncoded: false))

let session = HostSession(deviceName: "Console")
let (client, server) = PipeTransport.pair()
Task { await HostConnection.serve(server, host: host, role: .owner) }
try await session.attach(over: client)
print("listening on \(socket)")
print("agents: \(session.agents.map { "\($0.name) \($0.isRunning ? "running" : "not running")" })")

var pendingApproval: (path: String, id: String)?

Task {
    for await event in session.events {
        switch event {
        case .agents(let agents):
            print("agents: " + agents.map { "\($0.name) \($0.isRunning ? "running" : "not running")\($0.activity.map { " (\($0))" } ?? "")" }.joined(separator: ", "))
        case .message(_, let path, let message):
            if let approval = message.approval {
                print("[\(path)] approval \(approval.state.rawValue): \(approval.tool): \(message.text) \(approval.preview)")
                pendingApproval = approval.state == .pending ? (path, message.id) : nil
            } else {
                let choices = message.choices.isEmpty ? "" : " " + message.choices.map { "[\($0)]" }.joined(separator: " ")
                print("[\(path)] \(message.author.rawValue): \(message.text)\(choices)")
            }
        default:
            break
        }
    }
}

for try await line in FileHandle.standardInput.bytes.lines {
    do {
        if line == "/allow" || line == "/deny", let pending = pendingApproval {
            try await session.decide(pending.id, allow: line == "/allow", for: pending.path, in: workspace.id)
        } else if line == "/history" {
            for agent in session.agents {
                let messages = try await session.history(of: agent.path, in: workspace.id)
                print("history of \(agent.name): \(messages.count) messages")
            }
        } else {
            var words = line
            var agent = session.agents.first { $0.isRunning }
            if line.hasPrefix("@"), let space = line.firstIndex(of: " ") {
                let name = line[line.index(after: line.startIndex)..<space]
                agent = session.agents.first { $0.name == name }
                words = String(line[line.index(after: space)...])
            }
            guard let agent else { print("no agent is running"); continue }
            try await session.say(words, to: agent.path, in: workspace.id)
        }
    } catch {
        print("failed: \(error)")
    }
}
listener.stop()
