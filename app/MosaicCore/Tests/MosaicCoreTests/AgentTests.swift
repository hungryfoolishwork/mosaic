import Foundation
import Synchronization
import Testing
import MosaicProtocol
@testable import MosaicAgent
@testable import MosaicCore

/// What a fake helper was sent, in order.
private final class Inbox: Sendable {
    let received: AsyncStream<AgentDown>

    init() {
        let (received, continuation) = AsyncStream<AgentDown>.makeStream()
        self.received = received
        link = AgentLink { continuation.yield($0) }
    }

    let link: AgentLink

    func next() async -> AgentDown? {
        var iterator = received.makeAsyncIterator()
        return await iterator.next()
    }
}

/// A host with one workspace that has a `researcher` folder in it, and a session attached to it.
@MainActor
final class Office {
    let root: URL
    let host: WorkspaceHost
    let workspace: WorkspaceInfo
    let session: HostSession
    private var messages: [ChatMessage] = []
    private var read = 0
    /// The researcher's folder, as the host spells it.
    var folder: String { ChatStore.key(for: root.appending(path: "researcher")) }

    init(chats: ChatStore? = nil, root: URL? = nil) async throws {
        let root = root ?? FileManager.default.temporaryDirectory.appending(path: "mosaic-office-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appending(path: "researcher"), withIntermediateDirectories: true)
        self.root = root
        let host = WorkspaceHost(name: "Test Mac", chats: chats)
        self.host = host
        workspace = try await host.open(root.path(percentEncoded: false))
        let (client, server) = PipeTransport.pair()
        Task { await HostConnection.serve(server, host: host, role: .guest) }
        let session = HostSession(deviceName: "Test Phone")
        self.session = session
        try await session.attach(over: client)
        Task { [weak self] in
            for await event in session.events {
                if case .message(_, _, let message) = event { self?.messages.append(message) }
            }
        }
    }

    /// The next message event the session hears.
    func nextMessage() async -> ChatMessage? {
        while messages.count <= read {
            guard (try? await Task.sleep(for: .milliseconds(5))) != nil else { return nil }
        }
        read += 1
        return messages[read - 1]
    }

    /// Waits for the session's list of agents to be what `matches` looks for.
    @discardableResult
    func agents(where matches: ([AgentInfo]) -> Bool) async -> [AgentInfo] {
        while !matches(session.agents) {
            guard (try? await Task.sleep(for: .milliseconds(5))) != nil else { return [] }
        }
        return session.agents
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1))) struct AgentTests {

    @Test func anApprovalIsAnsweredOnce() async throws {
        let office = try await Office()
        let inbox = Inbox()
        _ = await office.host.agentConnected(inbox.link, folder: office.folder)

        await office.host.agentAsked(request: "abcde", tool: "Bash", summary: "List the files", preview: "ls", folder: office.folder)
        let asked = try #require(await office.nextMessage())
        #expect(asked.approval == Approval(tool: "Bash", preview: "ls", state: .pending))

        try await office.session.decide(asked.id, allow: true, for: "researcher", in: office.workspace.id)
        guard case .verdict("abcde", true)? = await inbox.next() else {
            Issue.record("expected a verdict")
            return
        }
        #expect(await office.nextMessage()?.approval?.state == .allowed)
        // A second answer goes nowhere.
        try await office.session.decide(asked.id, allow: false, for: "researcher", in: office.workspace.id)

        // A request nobody answered here is over when the turn ends.
        await office.host.agentAsked(request: "fghij", tool: "Write", summary: "Write notes.md", preview: "notes.md", folder: office.folder)
        let second = try #require(await office.nextMessage())
        await office.host.agentActivity(nil, folder: office.folder)
        let expired = await office.nextMessage()
        #expect(expired?.id == second.id && expired?.approval?.state == .expired)

        let history = try await office.session.history(of: "researcher", in: office.workspace.id)
        #expect(history.compactMap(\.approval?.state) == [.allowed, .expired])
    }

    @Test func aMessageGoesBothWays() async throws {
        let office = try await Office()
        let workspace = office.workspace.id
        #expect(office.session.agents.isEmpty)
        await #expect(throws: HostError.noSuchAgent) {
            try await office.session.say("Hello", to: "researcher", in: workspace)
        }

        let inbox = Inbox()
        #expect(await office.host.agentConnected(inbox.link, folder: office.folder))
        let agents = await office.agents { $0.first?.isRunning == true }
        #expect(agents == [AgentInfo(workspace: workspace, path: "researcher", name: "researcher", isRunning: true)])
        // One session speaks for a folder.
        #expect(await office.host.agentConnected(Inbox().link, folder: office.folder) == false)

        let sent = try await office.session.say("  What is new?\n", to: "researcher", in: workspace)
        #expect(sent.text == "What is new?" && sent.author == .user)
        guard case .deliver(let delivered, let from)? = await inbox.next() else {
            Issue.record("expected a delivery")
            return
        }
        #expect(delivered == sent && from == "Test Phone")
        #expect(await office.nextMessage() == sent)
        await office.agents { $0.first?.activity == "Reading your message" }

        // The helper sends an answer again when it isn't sure the first arrived, and claims what it likes.
        let answer = ChatMessage(author: .user, text: "Nothing yet.", approval: Approval(tool: "Bash", preview: "ls"))
        await office.host.agentSaid(answer, folder: office.folder)
        await office.host.agentSaid(answer, folder: office.folder)
        let heard = try #require(await office.nextMessage())
        #expect(heard.id == answer.id && heard.author == .agent && heard.approval == nil)

        let third = try await office.session.say("Thanks", to: "researcher", in: workspace)
        #expect(await office.nextMessage() == third)
        let all = try await office.session.history(of: "researcher", in: workspace)
        #expect(all.map(\.text) == ["What is new?", "Nothing yet.", "Thanks"])
        let earlier = try await office.session.history(of: "researcher", in: workspace, before: third.id, limit: 1)
        #expect(earlier.map(\.id) == [answer.id])
        // A folder with no agent in it has no conversation, and neither does one outside the workspace.
        await #expect(throws: HostError.noSuchAgent) {
            try await office.session.history(of: "", in: workspace)
        }
        await #expect(throws: HostError.invalidPath) {
            try await office.session.history(of: "../researcher", in: workspace)
        }

        await office.host.agentDisconnected(inbox.link, folder: office.folder)
        await office.agents { $0.first?.isRunning == false }
        await #expect(throws: HostError.agentNotRunning) {
            try await office.session.say("Still there?", to: "researcher", in: workspace)
        }
    }

    @Test func anAgentIsListedWhereItsFolderIsOpen() async throws {
        let office = try await Office()
        // A folder whose name starts with the workspace's isn't inside it.
        let beside = office.root.deletingLastPathComponent().appending(path: office.root.lastPathComponent + "-2")
        try FileManager.default.createDirectory(at: beside, withIntermediateDirectories: true)
        #expect(await office.host.agentConnected(Inbox().link, folder: ChatStore.key(for: beside)))
        #expect(await office.host.agentConnected(Inbox().link, folder: ChatStore.key(for: office.root)))
        let agents = await office.agents { !$0.isEmpty }
        #expect(agents.map(\.path) == [""])

        // The same folder, opened as a workspace of its own, lists its agent there too.
        let inbox = Inbox()
        #expect(await office.host.agentConnected(inbox.link, folder: office.folder))
        let inner = try await office.host.open(office.root.appending(path: "researcher").path(percentEncoded: false))
        let both = await office.agents { $0.count == 3 }
        #expect(Set(both.map(\.id)) == ["\(office.workspace.id)/", "\(office.workspace.id)/researcher", "\(inner.id)/"])

        // And is gone from the list when its workspaces close, though its session is still there.
        try await office.host.close(inner.id)
        try await office.host.close(office.workspace.id)
        await office.agents { $0.isEmpty }
    }

    @Test func theConversationOutlivesTheSession() async throws {
        let store = ChatStore(directory: FileManager.default.temporaryDirectory.appending(path: "mosaic-chats-\(UUID().uuidString)"))
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let office = try await Office(chats: store)
        let inbox = Inbox()
        _ = await office.host.agentConnected(inbox.link, folder: office.folder)

        try await office.session.say("Remember this", to: "researcher", in: office.workspace.id)
        await office.host.agentSaid(ChatMessage(author: .agent, text: "Noted."), folder: office.folder)
        await office.host.agentAsked(request: "abcde", tool: "Bash", summary: "List the files", preview: "ls", folder: office.folder)
        _ = await office.nextMessage()
        _ = await office.nextMessage()
        let asked = try #require(await office.nextMessage())
        try await office.session.decide(asked.id, allow: false, for: "researcher", in: office.workspace.id)
        #expect(await office.nextMessage()?.approval?.state == .denied)

        // Another host, as after a restart, over what the first one stored.
        let later = try await Office(chats: store, root: office.root)
        #expect(later.session.agents.map(\.isRunning) == [false])
        let history = try await later.session.history(of: "researcher", in: later.workspace.id)
        #expect(history.map(\.text) == ["Remember this", "Noted.", "List the files"])
        #expect(history.last?.approval == Approval(tool: "Bash", preview: "ls", state: .denied))
        #expect(store.folders() == [office.folder])
    }

    @Test func anOwnerListsEveryAgentAndForgetsOne() async throws {
        let store = ChatStore(directory: FileManager.default.temporaryDirectory.appending(path: "mosaic-chats-\(UUID().uuidString)"))
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let office = try await Office(chats: store)
        let (client, server) = PipeTransport.pair()
        Task { await HostConnection.serve(server, host: office.host, role: .owner) }
        let owner = HostSession(deviceName: "Test Mac")
        try await owner.attach(over: client)

        // An agent is listed whether or not its folder is in a workspace, and only to the host's owner.
        let outside = FileManager.default.temporaryDirectory.appending(path: "mosaic-outside-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let elsewhere = ChatStore.key(for: outside)
        let inbox = Inbox()
        #expect(await office.host.agentConnected(inbox.link, folder: office.folder))
        #expect(await office.host.agentConnected(Inbox().link, folder: elsewhere))
        var folders = try await owner.agentFolders()
        #expect(Set(folders.map(\.path)) == [office.folder, elsewhere])
        #expect(folders.allSatisfy { $0.isRunning && $0.lastActive == nil })
        await #expect(throws: HostError.notAllowed) { try await office.session.agentFolders() }
        await #expect(throws: HostError.notAllowed) { try await office.session.forgetAgent(in: office.folder) }

        // Something said in a conversation is when its agent was last active.
        try await office.session.say("Hello", to: "researcher", in: office.workspace.id)
        folders = try await owner.agentFolders()
        #expect(folders.first { $0.path == office.folder }?.lastActive != nil)
        #expect(folders.first { $0.path == elsewhere }?.lastActive == nil)

        // An agent whose session is running is kept. Once the session ends it can go, and its
        // conversation goes with it.
        await #expect(throws: HostError.notAllowed) { try await owner.forgetAgent(in: office.folder) }
        await office.host.agentDisconnected(inbox.link, folder: office.folder)
        #expect(store.folders() == [office.folder])
        try await owner.forgetAgent(in: office.folder)
        #expect(try await owner.agentFolders().map(\.path) == [elsewhere])
        #expect(store.folders().isEmpty)
        await office.agents { $0.isEmpty }
        await #expect(throws: HostError.noSuchAgent) {
            try await office.session.history(of: "researcher", in: office.workspace.id)
        }
        await #expect(throws: HostError.noSuchAgent) { try await owner.forgetAgent(in: office.folder) }
    }

    @Test func aHelperReachesTheHostOverTheSocket() async throws {
        let office = try await Office()
        // Short on purpose: the temporary directory's own path can push a socket's past its limit.
        let path = "/tmp/mosaic-test-\(UUID().uuidString.prefix(8)).sock"

        // Nothing is listening, so what the agent says is held.
        let link = HostLink(socket: path, folder: office.folder)
        let linking = Task { await link.run() }
        try await Task.sleep(for: .milliseconds(50))
        await link.say(ChatMessage(author: .agent, text: "Written while Mosaic was closed"))
        #expect(!link.isConnected)

        let host = office.host
        let listener = try await SocketListener(path: path) { transport in
            Task { await AgentConnection.serve(transport, host: host) }
        }
        #expect(await office.nextMessage()?.text == "Written while Mosaic was closed")
        await office.agents { $0.first?.isRunning == true }
        #expect(link.isConnected)

        // A second session in the folder is told why it isn't the agent.
        let second = HostLink(socket: path, folder: office.folder)
        let secondLinking = Task { await second.run() }
        while second.refusal == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(second.refusal?.contains("Another session") == true && !second.isConnected)
        secondLinking.cancel()

        var delivered: [String] = []
        link.onDeliver = { message, from in delivered.append("\(from): \(message.text)") }
        try await office.session.say("Hello", to: "researcher", in: office.workspace.id)
        while delivered.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(delivered == ["Test Phone: Hello"])

        // The session's hooks say what it is doing.
        let tool = Data(#"{"tool_name":"Bash","tool_input":{"command":"ls -la","description":"List the files"}}"#.utf8)
        #expect(await Hooks.run("pre-tool-use", input: tool, socket: path, folder: office.folder) == nil)
        await office.agents { $0.first?.activity == "List the files" }
        // Talking in Mosaic isn't news, and takes no note to the host.
        let reply = Data(#"{"tool_name":"mcp__mosaic__reply","tool_input":{"text":"Hi"}}"#.utf8)
        #expect(await Hooks.run("pre-tool-use", input: reply, socket: "/nonexistent/x.sock", folder: office.folder) == nil)

        // The turn ends with the owner's message unanswered: the session is sent back to answer it, once.
        let stopped = await Hooks.run("stop", input: Data("{}".utf8), socket: path, folder: office.folder)
        #expect(stopped.map { String(decoding: $0, as: UTF8.self) }?.contains(#""decision":"block""#) == true)
        await office.agents { $0.first?.isRunning == true && $0.first?.activity == nil }
        #expect(await Hooks.run("stop", input: Data("{}".utf8), socket: path, folder: office.folder) == nil)

        // A hook costs the session nothing when there is no host.
        let before = ContinuousClock.now
        #expect(await Hooks.run("stop", input: Data("{}".utf8), socket: "/nonexistent/x.sock", folder: office.folder) == nil)
        #expect(ContinuousClock.now - before < .seconds(1))

        linking.cancel()
        await linking.value
        await office.agents { $0.first?.isRunning == false }
        listener.stop()
    }

    @Test func theServerIsAChannel() async throws {
        let office = try await Office()
        let path = "/tmp/mosaic-test-\(UUID().uuidString.prefix(8)).sock"
        let host = office.host
        let listener = try await SocketListener(path: path) { transport in
            Task { await AgentConnection.serve(transport, host: host) }
        }
        defer { listener.stop() }

        // The server's standard input and output, as Claude Code holds them.
        let input = Pipe()
        let output = Output()
        let server = AgentServer(link: HostLink(socket: path, folder: office.folder), write: { output.write($0) })
        let serving = Task { await server.run(input: input.fileHandleForReading) }
        func send(_ line: String) throws {
            try input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
        }

        try send(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","clientInfo":{"name":"test"}}}"#)
        let hello = try #require(await output.next { $0["id"] == 1 })
        #expect(hello["result"]?["capabilities"]?["experimental"] == ["claude/channel": [:], "claude/channel/permission": [:]])
        #expect(hello["result"]?["serverInfo"]?["name"] == "mosaic")
        try send(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        await office.agents { $0.first?.isRunning == true }

        // What the owner writes arrives in the session as a channel event.
        let said = try await office.session.say("Hello", to: "researcher", in: office.workspace.id)
        let event = try #require(await output.next { $0["method"] == "notifications/claude/channel" })
        #expect(event["params"]?["content"] == "Hello")
        #expect(event["params"]?["meta"] == ["from": "Test Phone", "message_id": .string(said.id)])
        #expect(await office.nextMessage() == said)

        // The session's tools are how it answers.
        try send(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#)
        let tools = try #require(await output.next { $0["id"] == 2 })
        guard case .array(let listed)? = tools["result"]?["tools"] else {
            Issue.record("expected tools")
            return
        }
        #expect(listed.map { $0["name"] } == ["reply", "ask"])

        try send(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"ask","arguments":{"question":"Tea or coffee?","choices":["Tea","Coffee"]}}}"#)
        let asked = try #require(await office.nextMessage())
        #expect(asked.author == .agent && asked.text == "Tea or coffee?" && asked.choices == ["Tea", "Coffee"])
        let result = try #require(await output.next { $0["id"] == 3 })
        #expect(result["result"]?["isError"] == false)
        try send(#"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"ask","arguments":{"question":"Tea?","choices":[]}}}"#)
        #expect(try #require(await output.next { $0["id"] == 4 })["error"]?["code"] == -32602)

        // A permission dialog comes here as well, and the answer goes back under Claude Code's own ID.
        try send(#"{"jsonrpc":"2.0","method":"notifications/claude/channel/permission_request","params":{"request_id":"abcde","tool_name":"Bash","description":"List the files","input_preview":"ls"}}"#)
        let approval = try #require(await office.nextMessage())
        #expect(approval.text == "List the files" && approval.approval == Approval(tool: "Bash", preview: "ls"))
        try await office.session.decide(approval.id, allow: true, for: "researcher", in: office.workspace.id)
        let verdict = try #require(await output.next { $0["method"] == "notifications/claude/channel/permission" })
        #expect(verdict["params"] == ["request_id": "abcde", "behavior": "allow"])

        // A shell command is shown as the command, where Claude Code sent the whole of it.
        let whole = #"{ "command": "ls -la", "description": "List the files" }"#
        #expect(AgentServer.preview(of: whole, tool: "Bash") == "ls -la")
        #expect(AgentServer.preview(of: #"{ "command": "ls -la", "descr"#, tool: "Bash") == #"{ "command": "ls -la", "descr"#)
        #expect(AgentServer.preview(of: #"{"file_path":"a.md","content":"x"}"#, tool: "Write") == #"{"file_path":"a.md","content":"x"}"#)

        // Closing its input is how a session ends, and the folder's seat is free again.
        try input.fileHandleForWriting.close()
        await serving.value
        await office.agents { $0.first?.isRunning == false }
    }
}

/// What a server wrote to its standard output, a message for each line.
final class Output: Sendable {
    private let lines = Mutex<[JSON]>([])

    func write(_ data: Data) {
        guard let message = try? JSONDecoder().decode(JSON.self, from: data) else { return }
        lines.withLock { $0.append(message) }
    }

    /// Whether a message that matches has been written and not given out.
    func has(where matches: (JSON) -> Bool) -> Bool {
        lines.withLock { $0.contains(where: matches) }
    }

    /// The first message that matches, once it has been written. Each message is given out once.
    func next(where matches: @Sendable (JSON) -> Bool) async -> JSON? {
        while true {
            let found = lines.withLock { lines -> JSON? in
                guard let index = lines.firstIndex(where: matches) else { return nil }
                return lines.remove(at: index)
            }
            if let found { return found }
            guard (try? await Task.sleep(for: .milliseconds(5))) != nil else { return nil }
        }
    }
}
