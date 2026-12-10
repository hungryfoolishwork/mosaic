import Foundation
import MosaicAgent

/// `mosaic claude`: starts Claude Code in the folder it's run from, as that folder's agent in Mosaic. The rest of
/// the arguments go on to claude, so `mosaic claude --continue` picks the folder's last conversation back up.
///
/// Mosaic is loaded as a channel, which is how what you write there gets into the session. Where Claude Code
/// can't load a channel of its own (through Vertex or Bedrock, say), start it with `--no-channels` first:
///
///     mosaic claude --no-channels [claude arguments]
///
/// Then Mosaic is a plain MCP server, and Claude listens with a doorbell: it leaves `mosaic agent doorbell`
/// running in the background and ends its turn, Claude Code starts a turn when the doorbell ends because you
/// wrote, and Claude collects your message with the wait_for_message tool (`Doorbell`). The opening prompt starts
/// it, and waiting costs no turns. Approvals stay in the terminal, so run it in auto mode
/// (`--permission-mode auto`) if nobody is there to answer them.
enum ClaudeCommand {
    static func run(passing passed: [String]) -> Never {
        let channel = passed.first != "--no-channels"
        let passed = channel ? passed : Array(passed.dropFirst())
        // The session runs this same program, as `mosaic agent`, to serve Mosaic and for the hooks that say
        // what the session is doing.
        let program = Program.path
        // Claude Code hands its environment to both, which is how they know the folder the session speaks for.
        setenv("MOSAIC_AGENT_FOLDER", FileManager.default.currentDirectoryPath, 1)

        func hook(_ event: String) -> [[String: Any]] {
            let command = "\(Shell.word(program)) agent hook \(event)" + (channel ? "" : " --doorbell")
            return [["hooks": [["type": "command", "command": command]]]]
        }
        let settings: [String: Any] = ["hooks": [
            "PreToolUse": hook("pre-tool-use"),
            "UserPromptSubmit": hook("prompt"),
            // Without a channel, this is also what sends Claude back to start a doorbell if it ends its turn
            // without one.
            "Stop": hook("stop"),
        ]]
        let server = channel ? ["agent", "mcp"] : ["agent", "mcp", "--doorbell"]
        let servers: [String: Any] = ["mcpServers": ["mosaic": ["command": program, "args": server]]]

        // The Mosaic tools are allowed without asking: all they can do is write to you.
        var arguments = ["claude", "--mcp-config", json(servers), "--settings", json(settings)]
        if channel {
            arguments += ["--dangerously-load-development-channels", "server:mosaic", "--allowedTools", "mcp__mosaic__reply", "mcp__mosaic__ask"]
            arguments += passed
        } else {
            // The doorbell is the one shell command allowed up front: all it does is wait.
            arguments += [
                "--allowedTools", "mcp__mosaic__wait_for_message", "mcp__mosaic__reply", "mcp__mosaic__ask",
                "Bash(\(Doorbell.command(for: program)))",
            ]
            arguments += passed
            // Claude Code won't take a first turn by itself, so this starts the listening the server's
            // instructions describe. A prompt of your own goes instead of it, and the Stop hook starts the
            // listening when that turn ends.
            if !passed.contains("--") { arguments += ["--", Self.doorbellPrompt] }
        }
        var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) }
        argv.append(nil)
        execvp("claude", argv)
        // Only reached when claude couldn't be started.
        fail("mosaic: couldn't start claude: \(String(cString: strerror(errno)))", code: 127)
    }

    static let doorbellPrompt = "Listen for my messages from Mosaic: start the doorbell in the background, as the mosaic server's instructions say, and end your turn. When it rings, call wait_for_message, do what the messages ask, answer with reply, then start the doorbell again and end your turn."

    private static func json(_ object: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes, .sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}

enum Program {
    /// Where this program is, through any link it was started by.
    static var path: String {
        guard let path = Bundle.main.executableURL?.resolvingSymlinksInPath().path(percentEncoded: false) else {
            fail("mosaic: can't tell where this program is")
        }
        return path
    }
}
