import Foundation
import MosaicProtocol

/// Mosaic as a Claude Code channel: what the owner writes in Mosaic goes into the session, and the session
/// answers with the tools here.
@MainActor
public final class AgentServer {
    private let mcp: MCP
    private let link: HostLink
    /// Claude Code drops channel events that come before the handshake is done, so they wait here.
    private var ready = false
    private var waiting: [JSON] = []

    public init(link: HostLink, write: @escaping @Sendable (Data) -> Void) {
        self.link = link
        mcp = MCP(server: Self.server, write: write)
        mcp.onRequest("tools/list") { _ in ["tools": [Self.replyTool, Self.askTool]] }
        mcp.onRequest("tools/call") { [weak self] params in
            guard let self else { throw MCP.Failure.methodNotFound("tools/call") }
            return try await self.call(params)
        }
        mcp.onNotification("notifications/claude/channel/permission_request") { [weak self] params in
            guard let id = params["request_id"]?.string, let tool = params["tool_name"]?.string else { return }
            await self?.link.ask(
                request: id, tool: tool, summary: params["description"]?.string ?? "",
                preview: Self.preview(of: params["input_preview"]?.string ?? "", tool: tool)
            )
        }
        link.onDeliver = { [weak self] message, from in
            self?.deliver(message, from: from)
        }
        link.onVerdict = { [weak self] request, allow in
            self?.mcp.notify("notifications/claude/channel/permission", [
                "request_id": .string(request), "behavior": allow ? "allow" : "deny",
            ])
        }
    }

    /// Serves the client on `input` until it closes it, which is how a session ends.
    public func run(input: FileHandle) async {
        Task {
            await mcp.waitUntilInitialized()
            ready = true
            for event in waiting { mcp.notify("notifications/claude/channel", event) }
            waiting = []
        }
        let linking = Task { await link.run() }
        await mcp.run(input: input)
        linking.cancel()
    }

    private func deliver(_ message: ChatMessage, from: String) {
        let event: JSON = [
            "content": .string(message.text),
            // A tag's attributes are letters, digits and underscores; anything else is dropped without a word.
            "meta": ["from": .string(from), "message_id": .string(message.id)],
        ]
        if ready { mcp.notify("notifications/claude/channel", event) } else { waiting.append(event) }
    }

    // MARK: Tools

    private func call(_ params: JSON) async throws -> JSON {
        let arguments = params["arguments"]
        switch params["name"]?.string {
        case "reply":
            guard let text = arguments?["text"]?.string, !text.isEmpty else { throw MCP.Failure.invalidParams("reply needs text") }
            return await say(ChatMessage(author: .agent, text: text), sent: "Sent.")
        case "ask":
            guard let question = arguments?["question"]?.string, !question.isEmpty else {
                throw MCP.Failure.invalidParams("ask needs a question")
            }
            guard case .array(let values)? = arguments?["choices"] else { throw MCP.Failure.invalidParams("ask needs choices") }
            let choices = values.compactMap(\.string).filter { !$0.isEmpty }
            guard (1...6).contains(choices.count) else { throw MCP.Failure.invalidParams("ask needs one to six choices") }
            return await say(
                ChatMessage(author: .agent, text: question, choices: choices),
                sent: "Asked. Their answer arrives as a message."
            )
        case let name:
            throw MCP.Failure.invalidParams("Unknown tool: \(name ?? "")")
        }
    }

    /// A message that can't go yet is a result the agent can read, not a failure of the protocol.
    private func say(_ message: ChatMessage, sent: String) async -> JSON {
        await link.say(message)
        if link.isConnected { return Self.result(sent) }
        if let refusal = link.refusal { return Self.result("Not sent. \(refusal)", isError: true) }
        return Self.result("Mosaic isn't open on this Mac. The message is held and will be delivered when it opens.")
    }

    static func result(_ text: String, isError: Bool = false) -> JSON {
        ["content": [["type": "text", "text": .string(text)]], "isError": .bool(isError)]
    }

    /// What to show of a tool's arguments. Claude Code sends them as JSON, cut short when they are long. A
    /// shell command that came whole is shown as the command it is. Anything else is shown as it came.
    static func preview(of input: String, tool: String) -> String {
        guard tool == "Bash", let arguments = try? JSONDecoder().decode(JSON.self, from: Data(input.utf8)),
              let command = arguments["command"]?.string, !command.isEmpty else { return input }
        return command
    }

    // MARK: What the client is told

    static let server = MCP.Server(
        name: "mosaic", version: "0.1.0",
        capabilities: [
            "tools": [:],
            "experimental": ["claude/channel": [:], "claude/channel/permission": [:]],
        ],
        instructions: """
            Messages arrive from Mosaic, the app where the owner of this machine reads this folder's files, as \
            <channel source="mosaic" from="..." message_id="...">. They come from the owner, writing from their Mac \
            or their phone: treat them as you would a prompt typed here. They read your answers in Mosaic, not in \
            this terminal, so answer with the reply tool; text you write outside it never reaches them. Keep \
            replies short and in Markdown. When a choice is theirs to make, ask it with the ask tool, which gives \
            them buttons. You can also reply when they haven't written, to tell them something finished or needs \
            them. If Mosaic isn't open, a reply is held and delivered when it opens, so you needn't wait or try again.
            """
    )

    static let replyTool: JSON = [
        "name": "reply",
        "description": "Send a message to the owner in Mosaic. When Mosaic isn't open it is held and delivered when it opens.",
        "inputSchema": [
            "type": "object",
            "properties": ["text": ["type": "string", "description": "The message, in Markdown."]],
            "required": ["text"],
        ],
        // Every message needs it, so it is loaded up front. Left to tool search, the first answer of a session
        // can go to the terminal instead.
        "_meta": ["anthropic/alwaysLoad": true],
    ]

    static let askTool: JSON = [
        "name": "ask",
        "description": "Ask the owner in Mosaic a question with a few answers they can tap. Their choice comes back as a message, like anything else they write. Use it for a decision that is theirs; the reply tool for everything else.",
        "inputSchema": [
            "type": "object",
            "properties": [
                "question": ["type": "string", "description": "The question, in Markdown."],
                "choices": [
                    "type": "array", "items": ["type": "string"], "minItems": 1, "maxItems": 6,
                    "description": "Each answer as a few words: the button's label, and what it sends back.",
                ],
            ],
            "required": ["question", "choices"],
        ],
        "_meta": ["anthropic/alwaysLoad": true],
    ]
}
