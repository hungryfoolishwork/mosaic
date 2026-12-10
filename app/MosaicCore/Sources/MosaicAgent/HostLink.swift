import Foundation
import MosaicCore
import MosaicProtocol

/// The helper's connection to the Mosaic host. It keeps trying while Mosaic isn't open, and holds what the agent
/// wrote until the host says it has it.
@MainActor
public final class HostLink {
    public var onDeliver: ((ChatMessage, _ from: String) -> Void)?
    public var onVerdict: ((_ request: String, _ allow: Bool) -> Void)?

    public private(set) var isConnected = false
    /// Why the host turned this session away, when it did.
    public private(set) var refusal: String?

    private let socket: String
    private let folder: String
    private var transport: SocketTransport?
    private var outbox: [ChatMessage] = []

    public init(socket: String, folder: String) {
        self.socket = socket
        self.folder = folder
    }

    /// Sends something the agent wrote, now or when the host is next there.
    public func say(_ message: ChatMessage) async {
        outbox.append(message)
        await send(.said(message))
    }

    /// Passes on a request for approval. It isn't held: with no host to ask, the terminal's dialog is the only one.
    public func ask(request: String, tool: String, summary: String, preview: String) async {
        await send(.approval(id: request, tool: tool, summary: summary, preview: preview))
    }

    /// Connects, and connects again whenever the connection ends, until the task is cancelled.
    public func run() async {
        var delay = Duration.milliseconds(500)
        while !Task.isCancelled {
            if let transport = try? await SocketTransport.connect(to: socket) {
                await converse(over: transport)
                delay = .milliseconds(500)
            }
            try? await Task.sleep(for: delay)
            delay = min(delay * 2, .seconds(5))
        }
    }

    private func converse(over transport: SocketTransport) async {
        defer {
            self.transport = nil
            isConnected = false
            Task { await transport.close() }
        }
        guard (try? await transport.send(Self.encoded(.hello(AgentHello(folder: folder))))) != nil,
              let first = try? await transport.receive() else { return }
        guard case .welcome = Self.decoded(first) else {
            if case .refused(let why) = Self.decoded(first) { refusal = why }
            return
        }
        refusal = nil
        self.transport = transport
        isConnected = true

        // Whatever was written while Mosaic was away, or was on its way when the last connection dropped.
        for message in outbox {
            try? await transport.send(Self.encoded(.said(message)))
        }
        while let data = try? await transport.receive() {
            switch Self.decoded(data) {
            case .stored(let id): outbox.removeAll { $0.id == id }
            case .deliver(let message, let from): onDeliver?(message, from)
            case .verdict(let id, let allow): onVerdict?(id, allow)
            default: break
            }
        }
    }

    private func send(_ up: AgentUp) async {
        guard let transport else { return }
        try? await transport.send(Self.encoded(up))
    }

    private static func encoded(_ up: AgentUp) -> Data {
        (try? JSONEncoder().encode(up)) ?? Data()
    }

    private static func decoded(_ data: Data) -> AgentDown? {
        try? JSONDecoder().decode(AgentDown.self, from: data)
    }
}
