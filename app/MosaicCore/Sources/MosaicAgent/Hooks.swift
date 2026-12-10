import Foundation
import MosaicCore
import MosaicProtocol

/// What `mosaic-agent hook <event>` does. Claude Code runs it before each tool, when a prompt is typed and when
/// a turn ends, and it tells the host what the session is doing.
public enum Hooks {

    /// Leaves one note with the host, and returns what the hook should print for Claude Code, if anything.
    /// With no host to tell, it returns just the same: a hook must never hold the session up.
    public static func run(_ event: String, input: Data, socket: String, folder: String) async -> Data? {
        let input = try? JSONDecoder().decode(JSON.self, from: input)
        let activity: String?
        switch event {
        case "pre-tool-use":
            guard let status = status(tool: input?["tool_name"]?.string ?? "", input: input?["tool_input"]) else { return nil }
            activity = status
        case "prompt":
            activity = "Thinking"
        default:
            activity = nil
        }
        guard let note = try? JSONEncoder().encode(AgentUp.activity(folder: folder, activity)),
              let transport = try? await SocketTransport.connect(to: socket) else { return nil }
        try? await transport.send(note)
        // The host answers every note, and is given two seconds to.
        let answer = await withTaskGroup(of: Data?.self) { waiting in
            waiting.addTask { try? await transport.receive() }
            waiting.addTask {
                try? await Task.sleep(for: .seconds(2))
                return nil
            }
            let first = await waiting.next() ?? nil
            waiting.cancelAll()
            await transport.close()
            return first
        }
        guard event == "stop", input?["stop_hook_active"] != true, let answer,
              case .noted(owesReply: true)? = try? JSONDecoder().decode(AgentDown.self, from: answer) else { return nil }
        return try? JSONEncoder().encode(unansweredOutput)
    }

    /// Blocks the stop: Claude carries on with this as its next instruction.
    static let unansweredOutput: JSON = [
        "decision": "block",
        "reason": "The owner wrote to you from Mosaic and can't see this terminal. Send your answer with the reply tool.",
    ]

    /// A few words on what the session is about to do. Nil for a tool that isn't news: talking in Mosaic.
    static func status(tool: String, input: JSON?) -> String? {
        func file(_ key: String) -> String {
            input?[key]?.string.map { URL(filePath: $0).lastPathComponent } ?? "a file"
        }
        switch tool {
        case "Bash":
            if let description = input?["description"]?.string, !description.isEmpty { return description }
            let command = input?["command"]?.string?.split(whereSeparator: \.isNewline).first ?? ""
            return "Running \(command.prefix(60))"
        case "Edit", "MultiEdit", "Write": return "Editing \(file("file_path"))"
        case "Read": return "Reading \(file("file_path"))"
        case "Grep", "Glob": return "Searching"
        case "WebSearch": return "Searching the web"
        case "WebFetch": return "Reading \(input?["url"]?.string.flatMap { URL(string: $0)?.host() } ?? "the web")"
        case "Agent", "Task": return "Working with a subagent"
        case _ where tool.hasPrefix("mcp__mosaic__"): return nil
        default: return "Using \(tool)"
        }
    }
}
