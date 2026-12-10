import Foundation
import MosaicAgent
import MosaicCore

/// `mosaic agent`: what Claude Code runs to make a session a folder's agent. `mcp` is the server the session
/// loads, a channel unless it is given `--doorbell`, and `hook` is run by the session's hooks to say what it is
/// doing. `doorbell` is what a session without a channel leaves running to hear that the owner has written
/// (`Doorbell`); its hooks are given `--doorbell` too, and keep it listening.
///
/// Claude Code reads the server's standard output as the protocol, so nothing else may ever print there.
@MainActor
enum AgentCommand {
    static func run(_ arguments: [String]) async {
        let environment = ProcessInfo.processInfo.environment
        let socket = environment["MOSAIC_SOCKET"] ?? MosaicPaths.agentSocket
        let started = environment["MOSAIC_AGENT_FOLDER"] ?? FileManager.default.currentDirectoryPath
        let folder = ChatStore.key(for: URL(filePath: started, directoryHint: .isDirectory))

        let doorbell = Doorbell(files: SessionFiles(socket: socket, folder: folder), command: Doorbell.command(for: Program.path))
        let flags = arguments.dropFirst()

        switch arguments.first {
        case "mcp" where flags.isEmpty || flags.elementsEqual(["--doorbell"]):
            let link = HostLink(socket: socket, folder: folder)
            let server = AgentServer(link: link, doorbell: flags.isEmpty ? nil : doorbell, write: MCP.writer(to: .standardOutput))
            await server.run(input: .standardInput)
        case "hook" where arguments.count == 2 || (arguments.count == 3 && arguments[2] == "--doorbell"):
            let input = FileHandle.standardInput.readDataToEndOfFile()
            let output = await Hooks.run(arguments[1], input: input, socket: socket, folder: folder, doorbell: arguments.count == 3 ? doorbell : nil)
            if let output { FileHandle.standardOutput.write(output) }
        case "doorbell" where arguments.count == 1:
            // What it prints is for the session: Claude Code shows it the output of a background command that ended.
            let (text, status) = await doorbell.run()
            print(text)
            exit(status)
        default:
            fail("usage: mosaic agent mcp [--doorbell] | mosaic agent doorbell | mosaic agent hook <pre-tool-use|prompt|stop> [--doorbell]", code: 64)
        }
    }
}
