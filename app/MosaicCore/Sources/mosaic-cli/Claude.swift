import Foundation

/// `mosaic claude`: starts Claude Code in the folder it's run from, as that folder's agent in Mosaic. The rest of
/// the arguments go on to claude, so `mosaic claude --continue` picks the folder's last conversation back up.
enum ClaudeCommand {
    static func run(passing passed: [String]) -> Never {
        // The session runs this same program, as `mosaic agent`, to serve the channel and for the hooks that say
        // what the session is doing.
        guard let program = Bundle.main.executableURL?.resolvingSymlinksInPath().path(percentEncoded: false) else {
            fail("mosaic: can't tell where this program is")
        }
        // Claude Code hands its environment to both, which is how they know the folder the session speaks for.
        setenv("MOSAIC_AGENT_FOLDER", FileManager.default.currentDirectoryPath, 1)

        func hook(_ event: String) -> [[String: Any]] {
            [["hooks": [["type": "command", "command": "\(quoted(program)) agent hook \(event)"]]]]
        }
        let settings: [String: Any] = ["hooks": [
            "PreToolUse": hook("pre-tool-use"),
            "UserPromptSubmit": hook("prompt"),
            "Stop": hook("stop"),
        ]]
        let servers: [String: Any] = ["mcpServers": ["mosaic": ["command": program, "args": ["agent", "mcp"]]]]

        // The two Mosaic tools are allowed without asking: all they can do is write to you.
        let arguments = [
            "claude",
            "--mcp-config", json(servers),
            "--settings", json(settings),
            "--dangerously-load-development-channels", "server:mosaic",
            "--allowedTools", "mcp__mosaic__reply", "mcp__mosaic__ask",
        ] + passed
        var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) }
        argv.append(nil)
        execvp("claude", argv)
        // Only reached when claude couldn't be started.
        fail("mosaic: couldn't start claude: \(String(cString: strerror(errno)))", code: 127)
    }

    /// A path as one word of a shell command, which is what a hook's command is.
    private static func quoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func json(_ object: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes, .sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}
