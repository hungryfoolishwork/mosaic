import Foundation
import MosaicCore
import MosaicProtocol

/// What `mosaic agent hook <event>` does. Claude Code runs it before each tool, when a prompt is typed and when
/// a turn ends, and it tells the host what the session is doing. For a session that listens with a doorbell
/// it also keeps the session listening: a turn may end, but not with a message waiting or with no doorbell
/// running.
public enum Hooks {

    /// Leaves one note with the host, and returns what the hook should print for Claude Code, if anything.
    /// With no host to tell, it returns just the same: a hook must never hold the session up.
    public static func run(_ event: String, input: Data, socket: String, folder: String, doorbell: Doorbell? = nil) async -> Data? {
        let input = try? JSONDecoder().decode(JSON.self, from: input)
        let files = doorbell?.files
        switch event {
        case "pre-tool-use":
            guard let status = status(tool: input?["tool_name"]?.string ?? "", input: input?["tool_input"]) else { return nil }
            _ = await note(status, socket: socket, folder: folder)
            return nil
        case "prompt":
            files?.nudgedClear()
            _ = await note("Thinking", socket: socket, folder: folder)
            return nil
        case "stop":
            // A doorbell that rang as the turn was ending: its notice may not have got in yet. The turn isn't
            // over, so the host isn't told it is, and still knows the owner is owed an answer.
            if let files, files.isWaiting, files.shouldNudge {
                files.nudgedWrite()
                return try? JSONEncoder().encode(collectOutput)
            }
            let answer = await note(nil, socket: socket, folder: folder)
            if input?["stop_hook_active"] != true, case .noted(owesReply: true)? = answer {
                return try? JSONEncoder().encode(unansweredOutput)
            }
            if let doorbell, let files, !files.isWaiting, !files.doorbellArmed, files.shouldNudge {
                files.nudgedWrite()
                return try? JSONEncoder().encode(startDoorbellOutput(command: doorbell.command))
            }
            return nil
        default:
            _ = await note(nil, socket: socket, folder: folder)
            return nil
        }
    }

    /// Tells the host what the session is doing, nil for nothing, and gives back its answer when there is one.
    private static func note(_ activity: String?, socket: String, folder: String) async -> AgentDown? {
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
        return answer.flatMap { try? JSONDecoder().decode(AgentDown.self, from: $0) }
    }

    /// Blocks the stop: Claude carries on with this as its next instruction.
    static let unansweredOutput: JSON = [
        "decision": "block",
        "reason": "The owner wrote to you from Mosaic and can't see this terminal. Send your answer with the reply tool.",
    ]

    /// Blocks the stop of a session with a doorbell while a message waits for it.
    static let collectOutput: JSON = [
        "decision": "block",
        "reason": "A message from Mosaic is waiting. Call wait_for_message to read it before you end your turn.",
    ]

    /// Blocks the stop of a session with a doorbell while none is running: ended like that, it would hear
    /// nothing more from the owner.
    static func startDoorbellOutput(command: String) -> JSON {
        [
            "decision": "block",
            "reason": .string("You're listening for the owner's messages from Mosaic, and no doorbell is running. Start it in the background, then end your turn: \(command)"),
        ]
    }

    /// A few words on what the session is about to do. Nil for a tool that isn't news: talking in Mosaic.
    static func status(tool: String, input: JSON?) -> String? {
        func file(_ key: String) -> String {
            input?[key]?.string.map { URL(filePath: $0).lastPathComponent } ?? "a file"
        }
        switch tool {
        // Starting to listen isn't work.
        case "Bash" where Doorbell.isDoorbell(input?["command"]?.string ?? ""):
            return nil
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
