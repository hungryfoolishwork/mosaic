import Foundation
import Testing
import MosaicProtocol
@testable import MosaicAgent
@testable import MosaicCore

/// A session without a channel: the server queues what the owner writes, and a doorbell says when to collect it.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct DoorbellTests {

    /// A host with a helper's door, and a server in the researcher's folder that listens with a doorbell.
    @MainActor
    final class Session {
        let office: Office
        let socket = "/tmp/mosaic-test-\(UUID().uuidString.prefix(8)).sock"
        let doorbell: Doorbell
        let output = Output()
        private let input = Pipe()
        private let listener: SocketListener
        private var serving: Task<Void, Never>?
        private var asked = 100

        init() async throws {
            let office = try await Office()
            self.office = office
            let host = office.host
            listener = try await SocketListener(path: socket) { transport in
                Task { await AgentConnection.serve(transport, host: host) }
            }
            let files = SessionFiles(directory: office.root.appending(path: "session", directoryHint: .isDirectory))
            doorbell = Doorbell(files: files, command: "/usr/local/bin/mosaic agent doorbell")
            let server = AgentServer(link: HostLink(socket: socket, folder: office.folder), doorbell: doorbell, write: { [output] in output.write($0) })
            let reading = input.fileHandleForReading
            serving = Task { await server.run(input: reading) }
        }

        var files: SessionFiles { doorbell.files }

        func send(_ line: String) throws {
            try input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
        }

        /// The handshake, as Claude Code does it. Gives back the server's answer.
        func start() async throws -> JSON {
            try send(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","clientInfo":{"name":"test"}}}"#)
            let hello = try #require(await output.next { $0["id"] == 1 })
            try send(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
            await office.agents { $0.first?.isRunning == true }
            return hello
        }

        /// Calls a tool, and gives back the text of its result.
        func call(_ tool: String, _ arguments: String = "{}") async throws -> String {
            asked += 1
            let id = asked
            try send(#"{"jsonrpc":"2.0","id":\#(id),"method":"tools/call","params":{"name":"\#(tool)","arguments":\#(arguments)}}"#)
            let answer = try #require(await output.next { $0["id"] == .number(Double(id)) })
            guard case .array(let content)? = answer["result"]?["content"] else { return "" }
            return content.first?["text"]?.string ?? ""
        }

        /// What the owner writes, from the phone.
        @discardableResult
        func say(_ text: String) async throws -> ChatMessage {
            let message = try await office.session.say(text, to: "researcher", in: office.workspace.id)
            while !files.isWaiting { try await Task.sleep(for: .milliseconds(5)) }
            return message
        }

        /// Runs a hook as Claude Code would. Gives back why it blocked the turn's end, when it did.
        func hook(_ event: String, _ input: String = "{}") async -> String? {
            let output = await Hooks.run(event, input: Data(input.utf8), socket: socket, folder: office.folder, doorbell: doorbell)
            guard let output, let said = try? JSONDecoder().decode(JSON.self, from: output), said["decision"] == "block" else { return nil }
            return said["reason"]?.string
        }

        /// Closing its input is how a session ends.
        func end() async throws {
            try input.fileHandleForWriting.close()
            await serving?.value
            serving = nil
            listener.stop()
        }
    }

    @Test func theServerSaysHowToListenAndOffersTheToolToCollect() async throws {
        let session = try await Session()
        let hello = try await session.start()
        // Not a channel: Claude Code is asked for nothing it may not be able to give.
        #expect(hello["result"]?["capabilities"] == ["tools": [:]])
        #expect(hello["result"]?["instructions"]?.string?.contains("    /usr/local/bin/mosaic agent doorbell\n") == true)

        try session.send(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#)
        let tools = try #require(await session.output.next { $0["id"] == 2 })
        guard case .array(let listed)? = tools["result"]?["tools"] else {
            Issue.record("expected tools")
            return
        }
        #expect(listed.map { $0["name"] } == ["wait_for_message", "reply", "ask"])
        try await session.end()
    }

    @Test func aMessageWaitsUnderTheMarkerUntilItIsCollected() async throws {
        let session = try await Session()
        _ = try await session.start()
        #expect(session.files.isServing && !session.files.isWaiting)

        let first = try await session.say("Hello")
        let second = try await session.say("Is <this> \"it\"?")
        #expect(session.files.isWaiting)
        // Nothing is pushed into the session.
        try await Task.sleep(for: .milliseconds(50))
        #expect(!session.output.has { $0["method"] == "notifications/claude/channel" })

        let collected = try await session.call("wait_for_message")
        #expect(collected.hasPrefix("""
            <message source="mosaic" from="Test Phone" message_id="\(first.id)">
            Hello
            </message>

            <message source="mosaic" from="Test Phone" message_id="\(second.id)">
            Is <this> "it"?
            </message>
            """))
        #expect(collected.hasSuffix("start the doorbell again in the background and end your turn: /usr/local/bin/mosaic agent doorbell"))
        #expect(!session.files.isWaiting)

        // With nothing waiting it returns at once, and says what to do about listening.
        #expect(try await session.call("wait_for_message") == "No message is waiting. Start the doorbell in the background and end your turn: /usr/local/bin/mosaic agent doorbell")
        try await session.end()
    }

    @Test func theDoorbellRingsWhenAMessageArrives() async throws {
        let session = try await Session()
        _ = try await session.start()
        let doorbell = session.doorbell
        let waiting = Task { await doorbell.wait(interval: .milliseconds(10)) }
        while !session.files.doorbellArmed { try await Task.sleep(for: .milliseconds(5)) }

        // Only one waits: two would ring twice for one message.
        #expect(await doorbell.wait(interval: .milliseconds(10)) == .armed)
        #expect(try await session.call("wait_for_message") == "No message is waiting. The doorbell is running, so end your turn; it rings when one comes.")

        try await session.say("Hello")
        #expect(await waiting.value == .ring)
        #expect(!session.files.doorbellArmed)
        // One started after the message came rings at once.
        #expect(await doorbell.wait(interval: .seconds(30)) == .ring)
        try await session.end()
    }

    @Test func anAskIsAnsweredThroughTheDoorbell() async throws {
        let session = try await Session()
        _ = try await session.start()
        let asked = try await session.call("ask", #"{"question":"Tea or coffee?","choices":["Tea","Coffee"]}"#)
        #expect(asked == "Asked. Their answer arrives as a message: the doorbell rings for it.")
        let doorbell = session.doorbell
        let waiting = Task { await doorbell.wait(interval: .milliseconds(10)) }
        try await session.say("Tea")
        #expect(await waiting.value == .ring)
        #expect(try await session.call("wait_for_message").contains("\nTea\n"))
        try await session.end()
    }

    @Test func aDoorbellEndsWithTheSession() async throws {
        let session = try await Session()
        _ = try await session.start()
        let doorbell = session.doorbell
        let waiting = Task { await doorbell.wait(interval: .milliseconds(10)) }
        while !session.files.doorbellArmed { try await Task.sleep(for: .milliseconds(5)) }
        try await session.say("Hello")
        #expect(await waiting.value == .ring)
        _ = try await session.call("wait_for_message")

        let next = Task { await doorbell.wait(interval: .milliseconds(10)) }
        while !session.files.doorbellArmed { try await Task.sleep(for: .milliseconds(5)) }
        try await session.end()
        #expect(await next.value == .noServer)
        // A session that has gone leaves nothing waiting, and there is nothing to listen for.
        #expect(!session.files.isWaiting && !session.files.isServing)
        let (text, status) = await doorbell.run()
        #expect(status == 1 && text.contains("Don't start the doorbell again"))
    }

    @Test func aChannelHasNoDoorbell() async throws {
        let office = try await Office()
        let files = SessionFiles(directory: office.root.appending(path: "session", directoryHint: .isDirectory))
        #expect(await Doorbell(files: files, command: "mosaic agent doorbell").wait() == .noServer)
    }

    @Test func aTurnMayEndOnlyWithADoorbellRunning() async throws {
        let session = try await Session()
        _ = try await session.start()

        // Nothing is listening: the turn is sent back to start a doorbell, once.
        #expect(await session.hook("stop") == "You're listening for the owner's messages from Mosaic, and no doorbell is running. Start it in the background, then end your turn: /usr/local/bin/mosaic agent doorbell")
        #expect(await session.hook("stop") == nil)

        // With one running, the turn may end.
        let doorbell = session.doorbell
        let waiting = Task { await doorbell.wait(interval: .milliseconds(10)) }
        while !session.files.doorbellArmed { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await session.hook("stop") == nil)

        // It rang as the turn was ending: the turn is sent back to collect, and the host still knows the
        // owner is owed an answer.
        try await session.say("Hello")
        #expect(await waiting.value == .ring)
        #expect(try #require(await session.hook("stop")).contains("Call wait_for_message to read it"))
        _ = try await session.call("wait_for_message")
        #expect(try #require(await session.hook("stop")).contains("Send your answer with the reply tool"))

        // Answered, and ending again with nothing listening: back to start a doorbell.
        #expect(try await session.call("reply", #"{"text":"Hi"}"#) == "Sent.")
        #expect(try #require(await session.hook("stop", #"{"stop_hook_active":true}"#)).contains("no doorbell is running"))
        // A prompt typed in the terminal starts over.
        #expect(await session.hook("stop") == nil)
        #expect(await session.hook("prompt") == nil)
        #expect(try #require(await session.hook("stop")).contains("no doorbell is running"))
        try await session.end()
    }

    @Test func startingTheDoorbellIsNotAStatus() {
        #expect(Doorbell.command(for: "/Users/me/.local/bin/mosaic") == "/Users/me/.local/bin/mosaic agent doorbell")
        #expect(Doorbell.command(for: "/Users/me/My Tools/mosaic") == "'/Users/me/My Tools/mosaic' agent doorbell")
        #expect(Doorbell.command(for: "/Users/me/it's/mosaic") == #"'/Users/me/it'\''s/mosaic' agent doorbell"#)
        for command in ["/Users/me/.local/bin/mosaic agent doorbell", " '/Users/me/My Tools/mosaic' agent doorbell\n"] {
            #expect(Hooks.status(tool: "Bash", input: ["command": .string(command), "description": "Listen for messages"]) == nil)
        }
        #expect(Hooks.status(tool: "Bash", input: ["command": "mosaic status"]) == "Running mosaic status")
    }
}
