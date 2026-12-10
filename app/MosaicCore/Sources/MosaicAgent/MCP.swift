import Foundation

/// The slice of the Model Context Protocol an agent's server needs: newline-delimited JSON-RPC
/// 2.0 on stdin and stdout, the `initialize` handshake, cancellation, and whatever requests and
/// notifications the owner registers. The client (Claude Code, Codex, opencode, …) spawns the
/// process and is its only client.
@MainActor
public final class MCP {

    public typealias RequestHandler = @MainActor (_ params: JSON) async throws -> JSON
    public typealias NotificationHandler = @MainActor (_ params: JSON) async -> Void

    /// A JSON-RPC error a request handler can throw to answer with that code.
    public struct Failure: Error {
        public var code: Int
        public var message: String

        public static let parseError = Failure(code: -32700, message: "Parse error")
        public static func methodNotFound(_ method: String) -> Failure { Failure(code: -32601, message: "Method not found: \(method)") }
        public static func invalidParams(_ message: String) -> Failure { Failure(code: -32602, message: message) }
    }

    /// Sent back from `initialize`: who we are, what we can do, and what Claude should know.
    public struct Server: Sendable {
        public var name: String
        public var version: String
        public var capabilities: JSON
        public var instructions: String

        public init(name: String, version: String, capabilities: JSON, instructions: String) {
            self.name = name
            self.version = version
            self.capabilities = capabilities
            self.instructions = instructions
        }
    }

    /// Revisions this server speaks, newest first. Not 2026-07-28: Claude Code does not register
    /// a channel that negotiates it, and probes for it with `server/discover` before falling
    /// back to `initialize`.
    static let protocolVersions = ["2025-11-25", "2025-06-18", "2025-03-26"]

    private let server: Server
    private let write: @Sendable (Data) -> Void
    private var requests: [String: RequestHandler] = [:]
    private var notifications: [String: NotificationHandler] = [:]
    private var initialized: CheckedContinuation<Void, Never>?
    public private(set) var isInitialized = false
    /// `clientInfo.name` from `initialize`: `claude-code`, `codex-mcp-client`, `opencode`, …
    public private(set) var clientName: String?
    /// Requests being answered, by ID, so the client can cancel one.
    private var running: [String: Task<Void, Never>] = [:]

    /// A `write` that sends each message down `handle`, the client's end of our stdout. A
    /// client that has gone, its terminal closed, leaves a pipe nobody reads: a write to it
    /// fails, and that is taken as the client being gone, not raised. `FileHandle.write(_:)`
    /// would raise an exception there. The process must ignore SIGPIPE as well, or the write
    /// ends it before it can fail.
    public nonisolated static func writer(to handle: FileHandle) -> @Sendable (Data) -> Void {
        { try? handle.write(contentsOf: $0) }
    }

    /// `write` gets one encoded message at a time, newline included, and must not interleave them.
    public init(server: Server, write: @escaping @Sendable (Data) -> Void) {
        self.server = server
        self.write = write
        requests["initialize"] = { [weak self, server] params in
            self?.clientName = params["clientInfo"]?["name"]?.string
            let asked = params["protocolVersion"]?.string ?? ""
            let version = Self.protocolVersions.contains(asked) ? asked : Self.protocolVersions[0]
            return [
                "protocolVersion": .string(version),
                "capabilities": server.capabilities,
                "serverInfo": ["name": .string(server.name), "version": .string(server.version)],
                "instructions": .string(server.instructions),
            ]
        }
        requests["ping"] = { _ in [:] }
        notifications["notifications/initialized"] = { [weak self] _ in
            self?.isInitialized = true
            self?.initialized?.resume()
            self?.initialized = nil
        }
        // The client gave up on a request: its handler sees the cancellation, and no answer goes.
        notifications["notifications/cancelled"] = { [weak self] params in
            guard let id = params["requestId"] else { return }
            self?.running[Self.key(id)]?.cancel()
        }
    }

    public func onRequest(_ method: String, _ handler: @escaping RequestHandler) {
        requests[method] = handler
    }

    public func onNotification(_ method: String, _ handler: @escaping NotificationHandler) {
        notifications[method] = handler
    }

    /// Returns once the client has sent `notifications/initialized`. A notification sent
    /// before then may be dropped.
    public func waitUntilInitialized() async {
        guard !isInitialized else { return }
        await withCheckedContinuation { initialized = $0 }
    }

    /// Read `input` a line at a time until it closes, which is how the client says goodbye.
    public func run(input: FileHandle) async {
        do {
            try await Self.lines(of: input) { await self.receive($0) }
        } catch {
            try? FileHandle.standardError.write(contentsOf: Data("mosaic agent: stdin failed: \(error)\n".utf8))
        }
    }

    /// Hands `each` the lines of `input` in turn. A line ends at a line feed and nowhere else:
    /// `bytes.lines` also splits at U+2028, U+2029 and U+0085, which JSON lets stand as they
    /// are inside a string, so a message carrying one would arrive as two halves. Off the main
    /// actor, where taking a byte at a time would cost a hop there and back for each.
    private nonisolated static func lines(of input: FileHandle, _ each: @Sendable (Data) async -> Void) async throws {
        var line: [UInt8] = []
        for try await byte in input.bytes {
            guard byte == 0x0A else {
                line.append(byte)
                continue
            }
            await each(Data(line))
            line.removeAll(keepingCapacity: true)
        }
        await each(Data(line))
    }

    /// Handle one message. A notification is handled before this returns; a request is
    /// answered from its own task, so a slow tool call does not hold up a ping behind it. A
    /// line that isn't JSON is answered with a parse error under no ID, so a client whose
    /// request it was hears at once rather than waiting out its own timeout. A blank line is
    /// nothing, and neither is a message with no method: an answer, and we ask nothing.
    public func receive(_ line: Data) async {
        guard !line.allSatisfy({ $0 == 0x20 || $0 == 0x09 || $0 == 0x0D }) else { return }
        guard let message = try? JSONDecoder().decode(JSON.self, from: line) else {
            let failure = Failure.parseError
            send(["jsonrpc": "2.0", "id": nil, "error": ["code": .number(Double(failure.code)), "message": .string(failure.message)]])
            return
        }
        guard let method = message["method"]?.string else { return }
        let params = message["params"] ?? [:]
        guard let id = message["id"] else {
            await notifications[method]?(params)
            return
        }
        let handler = requests[method]
        let key = Self.key(id)
        running[key] = Task {
            defer { running[key] = nil }
            let response: JSON
            do {
                guard let handler else { throw Failure.methodNotFound(method) }
                response = ["jsonrpc": "2.0", "id": id, "result": try await handler(params)]
            } catch let failure as Failure {
                response = ["jsonrpc": "2.0", "id": id, "error": ["code": .number(Double(failure.code)), "message": .string(failure.message)]]
            } catch {
                response = ["jsonrpc": "2.0", "id": id, "error": ["code": -32603, "message": .string("\(error)")]]
            }
            guard !Task.isCancelled else { return }
            send(response)
        }
    }

    /// A request ID as a dictionary key: `1` and `"1"` are different requests.
    private static func key(_ id: JSON) -> String {
        switch id {
        case .string(let value): "s\(value)"
        case .number(let value): "n\(value)"
        default: "\(id)"
        }
    }

    /// Send a notification to the client. There is no answer and no acknowledgement.
    public func notify(_ method: String, _ params: JSON) {
        send(["jsonrpc": "2.0", "method": .string(method), "params": params])
    }

    private func send(_ message: JSON) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard var data = try? encoder.encode(message) else { return }
        data.append(0x0A)
        write(data)
    }
}
