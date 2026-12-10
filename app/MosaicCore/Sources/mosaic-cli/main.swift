import Foundation
import MosaicCore

// A peer that goes away in the middle of a write must not take this process with it: a client of the host, or
// Claude Code, which leaves a pipe nobody reads when it has gone.
signal(SIGPIPE, SIG_IGN)
setlinebuf(stdout)

let usage = """
    usage: mosaic host                  run the host, as launchd does
           mosaic status                list the host's workspaces
           mosaic open <folder>         open a folder as a workspace
           mosaic watch                 print what the host tells its clients, as it happens
           mosaic claude [--no-channels] [arguments]
                                        start Claude Code in this folder, as the folder's agent
           mosaic agent mcp [--doorbell]
                                        the server Claude Code loads: a channel, or one to listen to with a doorbell
           mosaic agent doorbell        wait until the owner has written, for a session without a channel
           mosaic agent hook <pre-tool-use|prompt|stop> [--doorbell]
    """

let arguments = Array(CommandLine.arguments.dropFirst())

do {
    switch (arguments.first, arguments.count) {
    case ("host", 1): try await HostCommand.serve()
    case ("status", 1): try await HostCommand.status()
    case ("open", 2): try await HostCommand.open(arguments[1])
    case ("watch", 1): try await HostCommand.watch()
    case ("claude", _): ClaudeCommand.run(passing: Array(arguments.dropFirst()))
    case ("agent", _): await AgentCommand.run(Array(arguments.dropFirst()))
    default: fail(usage, code: 64)
    }
} catch {
    fail("mosaic: \(error)")
}

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
    exit(code)
}
