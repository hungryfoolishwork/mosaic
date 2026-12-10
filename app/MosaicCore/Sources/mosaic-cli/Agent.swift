import Foundation
import MosaicAgent
import MosaicCore

/// `mosaic agent`: what Claude Code runs to make a session a folder's agent. `mcp` is the channel the session
/// loads, and `hook` is run by the session's hooks to say what it is doing.
///
/// Claude Code reads this process's standard output as the protocol, so nothing else may ever print there.
@MainActor
enum AgentCommand {
    static func run(_ arguments: [String]) async {
        let environment = ProcessInfo.processInfo.environment
        let socket = environment["MOSAIC_SOCKET"] ?? MosaicPaths.agentSocket
        let started = environment["MOSAIC_AGENT_FOLDER"] ?? FileManager.default.currentDirectoryPath
        let folder = ChatStore.key(for: URL(filePath: started, directoryHint: .isDirectory))

        switch arguments.first {
        case "mcp":
            let link = HostLink(socket: socket, folder: folder)
            let server = AgentServer(link: link, write: MCP.writer(to: .standardOutput))
            await server.run(input: .standardInput)
        case "hook" where arguments.count == 2:
            let input = FileHandle.standardInput.readDataToEndOfFile()
            if let output = await Hooks.run(arguments[1], input: input, socket: socket, folder: folder) {
                FileHandle.standardOutput.write(output)
            }
        default:
            fail("usage: mosaic agent mcp | mosaic agent hook <pre-tool-use|prompt|stop>", code: 64)
        }
    }
}
