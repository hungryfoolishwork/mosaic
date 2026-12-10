import Foundation
import MosaicProtocol

/// Mosaic as an MCP server a Claude Code session loads: what the owner writes in Mosaic goes into the session,
/// and the session answers with the tools here.
///
/// How the owner's messages reach the session depends on how Claude Code loaded the server, which the server
/// can't see for itself, so whoever starts it says so:
///
/// - **Channel**, the default: each message is pushed as a `notifications/claude/channel` event, and the tool
///   approvals Claude Code relays are asked of the owner in Mosaic.
/// - **Doorbell**, for where Claude Code can't load a channel: messages queue here, and the session leaves
///   `mosaic agent doorbell` running in the background and ends its turn (`Doorbell`). The doorbell rings when
///   the queue has something in it, and the `wait_for_message` tool hands it over at once. Approvals stay in
///   the terminal.
@MainActor
public final class AgentServer {
    private let mcp: MCP
    private let link: HostLink
    /// Set when the session listens with a doorbell instead of being a channel.
    private let doorbell: Doorbell?
    /// Claude Code drops channel events that come before the handshake is done, so they wait here.
    private var ready = false
    private var waiting: [JSON] = []

    /// A message from the owner, waiting for `wait_for_message`.
    struct Inbound: Equatable {
        var from: String
        var id: String
        var text: String
    }

    /// Messages nobody has collected yet, oldest first. Only with a doorbell, whose marker says whether there
    /// are any.
    private var inbox: [Inbound] = [] {
        didSet {
            guard inbox.isEmpty != oldValue.isEmpty else { return }
            doorbell?.files.waitingMark(!inbox.isEmpty)
        }
    }
    /// Held while the server is up, so a doorbell knows there is someone to ring for.
    private var serving: FileHold?

    public init(link: HostLink, doorbell: Doorbell? = nil, write: @escaping @Sendable (Data) -> Void) {
        self.link = link
        self.doorbell = doorbell
        mcp = MCP(server: Self.server(doorbell: doorbell), write: write)
        let tools: JSON = .array(doorbell == nil ? [Self.replyTool, Self.askTool] : [Self.collectTool, Self.replyTool, Self.askTool])
        mcp.onRequest("tools/list") { _ in ["tools": tools] }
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
        if let files = doorbell?.files {
            try? FileManager.default.createDirectory(at: files.directory, withIntermediateDirectories: true)
            // What a session that ended some other way than by closing its input left behind.
            files.waitingMark(false)
            files.nudgedClear()
            serving = FileHold.take(files.servingFile)
        }
        defer {
            inbox = []
            serving = nil
        }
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
        guard doorbell == nil else {
            inbox.append(Inbound(from: from, id: message.id, text: message.text))
            return
        }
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
                sent: doorbell == nil ? "Asked. Their answer arrives as a message." : "Asked. Their answer arrives as a message: the doorbell rings for it."
            )
        case "wait_for_message":
            guard let doorbell else {
                return Self.result("Messages from Mosaic arrive in this session by themselves; there's nothing to collect.")
            }
            // A look for messages counts as listening for the `Stop` hook, as starting a doorbell does.
            doorbell.files.listeningWrite()
            let messages = inbox
            inbox = []
            return Self.result(Self.collected(messages, command: doorbell.command, armed: doorbell.files.doorbellArmed))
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

    /// What `wait_for_message` returns: whatever is waiting, at once, and what to do about listening next.
    /// Nothing waiting is no reason to wait here: that is the doorbell's job, and the session is told whether
    /// one is running.
    static func collected(_ messages: [Inbound], command: String, armed: Bool) -> String {
        guard !messages.isEmpty else {
            return armed
                ? "No message is waiting. The doorbell is running, so end your turn; it rings when one comes."
                : "No message is waiting. Start the doorbell in the background and end your turn: \(command)"
        }
        // In the shape Claude Code shows a channel event, so a session reads them the same way either way.
        let tags = messages.map { message in
            "<message source=\"mosaic\" from=\"\(attribute(message.from))\" message_id=\"\(attribute(message.id))\">\n\(message.text)\n</message>"
        }
        return tags.joined(separator: "\n\n")
            + "\n\nAnswer with reply (or ask). When you're done, start the doorbell again in the background and end your turn: \(command)"
    }

    /// A value made safe inside a double-quoted attribute of the tag `wait_for_message` writes. A channel's tag
    /// is written by Claude Code, which does its own.
    static func attribute(_ value: String) -> String {
        value.replacing("&", with: "&amp;").replacing("\"", with: "&quot;").replacing("<", with: "&lt;")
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

    static func server(doorbell: Doorbell?) -> MCP.Server {
        guard let doorbell else { return channelServer }
        return MCP.Server(
            name: "mosaic", version: "0.1.0", capabilities: ["tools": [:]],
            instructions: doorbellInstructions(command: doorbell.command)
        )
    }

    /// For a session that listens with a doorbell. The command is spelled out, since the session runs it with
    /// a tool of Claude Code's and not one of ours.
    static func doorbellInstructions(command: String) -> String {
        """
        This server connects you to Mosaic, the app where the owner of this machine reads this folder's files. \
        They write to you from their Mac or their phone: treat their messages as you would a prompt typed here. \
        They read your answers in Mosaic, not in this terminal, so answer with the reply tool; text you write \
        outside it never reaches them. Keep replies short and in Markdown.

        You listen for them with a doorbell, a command that waits until they have written and then ends:

            \(command)

        Run exactly that with your shell tool's own way of running a command in the background \
        (run_in_background), not with & or nohup. Then end your turn: you are told when the doorbell ends, and \
        waiting costs nothing meanwhile. When it says a message is waiting, call wait_for_message, which returns \
        their messages at once (each as <message source="mosaic" from="..." message_id="...">). Do what they ask, \
        answer with reply, then start the doorbell again and end your turn. The doorbell is the last thing you do \
        before every turn ends, after a long task or after your context is compacted too: with none running, the \
        owner can't reach you until someone types in this terminal. If it ends without saying a message is \
        waiting, because it was stopped or ran out of time, start it again; if it says there is nothing to listen \
        for, don't. Never wait by calling wait_for_message over and over, and never sleep or poll: only the \
        doorbell waits.

        When a choice is theirs to make, ask it with the ask tool, which gives them buttons; their choice comes \
        back as a message like anything else they write, and the doorbell rings for it. You can also reply when \
        they haven't written, to tell them something finished or needs them. If Mosaic isn't open, a reply is \
        held and delivered when it opens, so you needn't wait or try again.
        """
    }

    static let channelServer = MCP.Server(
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

    /// What a session with a doorbell collects the owner's messages with. It waits at the doorbell, not here.
    static let collectTool: JSON = [
        "name": "wait_for_message",
        "description": "Collect the owner's messages that are waiting in Mosaic: all of them, oldest first, at once. It doesn't wait: with nothing there it says so straight away. Call it when the doorbell says a message is waiting. To wait for the next one, start the doorbell in the background and end your turn; never call this in a loop.",
        "inputSchema": ["type": "object", "properties": [:]],
        "_meta": ["anthropic/alwaysLoad": true],
    ]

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
