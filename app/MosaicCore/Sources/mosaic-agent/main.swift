import Foundation
import MosaicAgent
import MosaicCore

// The client reads this process's standard output as the protocol, so nothing else may ever print there.
// A client that has gone leaves a pipe nobody reads, and a write to it must fail rather than end the process.
signal(SIGPIPE, SIG_IGN)

let arguments = Array(CommandLine.arguments.dropFirst())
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
    FileHandle.standardError.write(Data("usage: mosaic-agent mcp | mosaic-agent hook <pre-tool-use|prompt|stop>\n".utf8))
    exit(64)
}
