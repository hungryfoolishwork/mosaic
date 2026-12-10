# 002 — Talk to a folder's agent

This guide gives a folder's Claude Code session a place in Mosaic. When you finish, a session started in `~/Office/researcher` shows up in Mosaic as that folder's agent, and a pane lets you write to it, tap the answers it offers, and approve the tools it wants to use, from the Mac or from a paired phone.

The idea in one paragraph: the **agent is the folder**, not the session. `AGENTS.md` and the files beside it are what persist; sessions start and end. A session becomes the folder's agent by loading a small helper, `mosaic-agent`, as a Claude Code **channel**. The helper connects to the Mosaic **host** from guide 001 over a Unix socket, and the host keeps the conversation and serves it to every attached client. The pane is one more thing a client asks the host for, next to files.

**Do guide 001's steps 2 to 7 first.** This guide adds to the protocol, the host, `HostSession` and the `mosaic-host` program that those steps build. Steps 8 to 10 of that guide (Iroh, pairing, the phone) aren't needed here, and once they are done the phone gets agent chat with no further work.

## As built

Steps 1 to 7 were implemented in the repo on 2026-12-06. The code follows the guide, with these differences. Where a listing below and the code disagree, the code is the later one.

| The guide says | The code does | Why |
|---|---|---|
| `places(of:)` reads each open folder's `root` | It skips a workspace whose folder has gone missing | After guide 001 a folder's `root` is optional: a workspace stays open while its folder can't be found. |
| `open`, `close` and `reopen` each call `publishAgents()` | `publishFolders()` calls it | That one function already runs for all three, and for a folder that was found again somewhere else. |
| An approval's preview is what Claude Code sent | A Bash approval shows the command alone, when the arguments arrived whole (`AgentServer.preview(of:tool:)`) | Claude Code sends the arguments as JSON. In the first real run the card read `{ "command": "touch …", "description": "…" }`. |
| `AppState.chat(at:in:)` makes a chat on the app's one session | It makes it on the session of the workspace's host, and returns nil for a workspace that isn't showing | After guide 001 there is a session for each host. A `.message` event is taken only from the host its workspace belongs to. |
| `AgentChat.load()` replaces the messages with the answer | It also puts back whatever events arrived while the answer was on its way | The host sends answers and events from different tasks, so an event can overtake the answer that should have included it. |
| The pane shows the last 50 messages | `loadEarlier()` and a Show Earlier Messages button page back through `before` | The protocol already had the parameter. |
| `agentFolder(for:)` checks `entries(in:)` for `AGENTS.md` | `WorkspaceFiles.holdsAgentFile(in:)` checks the one file for a folder on this device, and the host's listing for one on another | Listing a whole folder for each level, each time the palette opens, is more reading than one name needs. A folder on a phone's own host is never an agent's by its `AGENTS.md`: sessions run on Macs. |
| Talk to Agent opens a split and floats it | It first brings forward a conversation that is already in the tab, and fills an empty pane where one has the focus | The guide named the second pane as the cost of not adding a floating target to PaneKit. This avoids it without one. |
| The command is in the palette | It is also behind the "•••" of the pane showing on a phone | The palette is a search there, and this is an action on what is showing. |
| A message that can't be sent is dropped | It stays in the field, with a line under the conversation saying why | You wrote it. |
| The field is disabled when the agent isn't running | When the agent's Mac can't be reached, a line says so in place of the field | A paired Mac that is asleep is a different thing from a session that has ended. |
| An agent's bubble is black at 3 percent | It is the label color at 3 percent, and at 10 percent in a dark window | Black on a dark pane doesn't show. |
| The pane takes its values from the `macOS/Message` component on every device | On a phone or a tablet it follows "Pane · Agent" and "Pane · Agent Keyboard" on the mocks' Mobile page: bubbles the size of the system's, the day in bold before the time, and a glass field the conversation scrolls under, with a button to send beside it while it is being written in | The mocks have a phone's pane now. The Mac's is as it was. |
| The phone's bar of back, dots and commands is always at the bottom of a tab | It goes while the keyboard is up (`PaneCompactTab`), for every kind of pane | The mock has the keyboard where the bar was, and a bar above the keys takes room from what is being written. |

What was run: the package's 23 tests, eight times in a row; the app's tests, with four new ones for the conversation; and step 6's table against a real session (Claude Code 2.1.337, Haiku 5.5) on 2026-12-06, every row of it, with the nudge. A trial `mosaic-host` printed the three lines step 7 expects.

What wasn't: the pane against a real session. That needs `make install-host`, which replaces the host that is running, and `make install-agent`. Nothing was tried from a phone. Step 8 is yours. Since then the pane has been used with a real session through the installed host, and the `agent-console` target and its folder are deleted, as step 7 says.

## Scope

| In this guide | Left for later |
|---|---|
| A helper that makes a Claude Code session a folder's agent | Other harnesses (Codex, opencode). Wild's doorbell is the pattern for them. |
| Messages both ways, as whole messages in Markdown | The terminal's transcript, streaming text, tool output |
| Questions with buttons (the agent's `ask` tool) | Files and images in either direction |
| Tool approvals answered from Mosaic | Stopping a turn from Mosaic |
| A line saying what the session is doing | Unread marks and notifications |
| The conversation kept by the host, per folder, across sessions | Starting a session from Mosaic |
| A second socket on the host, for helpers | Telling a device that isn't attached that an agent wrote |
| A floating chat pane, opened from the folder you are in | Sending the file you are looking at along with a message |

Five decisions shape everything below.

**The folder is the agent.** A client addresses an agent the way it addresses a file: a workspace and a path. There is no agent ID and no session ID in the protocol. When you restart a session with `--continue`, or start a fresh one tomorrow, the pane and its history carry on.

**A channel, loaded when the session starts.** A channel is the one documented way to put a message into a live interactive session, and it is what Wild uses. The catch is that Claude Code registers channels when a session starts and documents no way to add one later, so "connect to a running session" really means "the session was started by `mosaic-claude`". The alternatives were checked against Claude Code 2.1.337 and its docs:

| Way in | Why not |
|---|---|
| Headless `claude -p` with streamed JSON | A process Mosaic would own, not the session in your terminal. Channels don't load under `-p`. |
| A background session (`claude --bg`) | No documented way to send it a message without a terminal. And it can't carry a development channel: see step 6. |
| Remote Control | Reaches claude.ai and the Claude apps only. No local API. |
| The cross-session messaging socket | Documented for a script posting to its own session. |

**The helper talks to the host, never to the app's windows.** That is what puts the phone in the conversation for free. It means one more door into the host: a second Unix socket, beside the one guide 001 opened for clients. And because that host is a program of its own, what an agent says is stored whether or not Mosaic's window is open.

**The host keeps the conversation, outside the folder.** One append-only file per agent under `~/Library/Application Support/Mosaic/agents/`. `~/Office` is a git repository, and a chat log doesn't belong in its history.

**The pane shows what the agent chose to send.** A session answers Mosaic with a `reply` tool. What you type in the terminal, and what it prints there, stay there. Claude Code's transcript files are documented as an internal format that changes between versions, so they aren't read.

One thing to know before you rely on it: channels are a research preview. A channel of your own needs `--dangerously-load-development-channels`, which shows a confirmation each time a session starts, and channels need a claude.ai or Console login (they aren't available through Bedrock, Google Cloud or Foundry).

Every code block marked **verified** was compiled with Swift 6 and exercised in a scratch package before it was written down, and is printed here exactly as it was compiled. The package's fourteen tests (nine from guide 001, five new) passed in six runs in a row. Step 6 was then run for real on this Mac on 2026-12-05: Claude Code 2.1.337 with Haiku 5.5, the helper loaded as a channel, and a console standing in for the host and the app. The helper was then run against `mosaic-host` itself, with `mosaic-host watch` printing what its session said. Blocks marked **sketch** are MosaicKit code that depends on how guide 001's steps 5 to 7 turned out in your hands, and were not compiled.

## What you'll end up with

```
app/MosaicCore/
├── Package.swift                        ← adds the MosaicAgent target and the mosaic-agent executable
├── Sources/
│   ├── MosaicProtocol/
│   │   ├── Agents.swift                 ← AgentInfo, ChatMessage, Approval, and the agent link's messages (new)
│   │   ├── Messages.swift               ← three requests, two responses, two events, version 2
│   │   └── Session.swift                ← agents, history, say, decide
│   ├── MosaicCore/
│   │   ├── ChatStore.swift              ← conversations on disk, a line for each message (new)
│   │   ├── MosaicPaths.swift              ← gains the helpers' socket and where conversations are
│   │   ├── WorkspaceHost.swift          ← holds a seat for each agent, and the store
│   │   ├── WorkspaceHost+Agents.swift   ← the helper's door and the client's door (new)
│   │   ├── HostConnection.swift         ← answers the three new requests
│   │   ├── Session.swift                ← HostSession gains agents, history, say, decide
│   │   └── AgentConnection.swift        ← the host's side of one helper (new)
│   ├── MosaicAgent/
│   │   ├── JSON.swift                   ← copied from Wild
│   │   ├── MCP.swift                    ← copied from Wild
│   │   ├── HostLink.swift               ← the helper's connection to the host (new)
│   │   ├── AgentServer.swift            ← the channel: messages in, reply and ask out, approvals (new)
│   │   └── Hooks.swift                  ← what the session is doing, and the nudge to answer (new)
│   ├── mosaic-host/main.swift             ← listens for helpers, and keeps the conversations
│   ├── mosaic-agent/main.swift            ← `mosaic-agent mcp` and `mosaic-agent hook` (new)
│   └── agent-console/main.swift         ← a throwaway chat client in the terminal (new, deleted at the end)
└── Tests/MosaicCoreTests/AgentTests.swift ← (new)

scripts/mosaic-claude                      ← starts Claude Code as the folder's agent (new)

app/MosaicKit/Sources/MosaicKit/
├── Agents/AgentChat.swift               ← one conversation, as a pane holds it (new)
├── Agents/AgentChatView.swift           ← bubbles, choices, approvals, the message field (new)
├── Router.swift                         ← Route.agent
├── AppRoot.swift                        ← shows the route, and the Talk to Agent command
└── AppState.swift                       ← passes messages to their conversations

~/Library/Application Support/Mosaic/
├── agent.sock                           ← where helpers find the host
└── agents/<hash>/chat.jsonl             ← one agent's conversation

~/.local/bin/mosaic-agent                  ← the helper, a Release build
~/.local/bin/mosaic-claude                 ← the launcher
```

Steps 1 to 3 are the host's half and are tested without Claude Code. Steps 4 and 5 are the helper. Step 6 runs a real session against a console, which is the point to stop and commit before any UI exists. Step 7 is the pane, and step 8 moves your Office agents over from Wild.

---

## Step 1 — Name the messages

Two conversations need words. A client asks the host about agents, which is more of the protocol you already have. And a helper tells the host what its session said, which is a new protocol: the **agent link**.

`MosaicProtocol/Agents.swift` (**verified**):

```swift
import Foundation

/// A folder with an agent in it. The folder is the agent: sessions start and end, and the conversation stays.
public struct AgentInfo: Identifiable, Hashable, Codable, Sendable {
    public var workspace: String
    /// The agent's folder, as a path in the workspace.
    public var path: String
    public var name: String
    /// Whether a session is connected and can be written to.
    public var isRunning: Bool
    /// A few words on what it is doing, while it is doing something.
    public var activity: String?

    public var id: String { "\(workspace)/\(path)" }

    public init(workspace: String, path: String, name: String, isRunning: Bool, activity: String? = nil) {
        self.workspace = workspace
        self.path = path
        self.name = name
        self.isRunning = isRunning
        self.activity = activity
    }
}

/// One entry in a conversation with an agent.
public struct ChatMessage: Identifiable, Hashable, Codable, Sendable {
    public enum Author: String, Codable, Sendable {
        case user
        case agent
    }

    public var id: String
    public var author: Author
    public var date: Date
    /// Markdown.
    public var text: String
    /// Answers the agent offers. Tapping one sends it as the next message.
    public var choices: [String]
    /// Set when this is the agent asking to use a tool.
    public var approval: Approval?

    public init(
        id: String = UUID().uuidString, author: Author, date: Date = .now, text: String,
        choices: [String] = [], approval: Approval? = nil
    ) {
        self.id = id
        self.author = author
        self.date = date
        self.text = text
        self.choices = choices
        self.approval = approval
    }
}

/// A tool the agent wants to use, and what was decided.
public struct Approval: Hashable, Codable, Sendable {
    public enum State: String, Codable, Sendable {
        case pending
        case allowed
        case denied
        /// Answered somewhere else, or the session moved on.
        case expired
    }

    public var tool: String
    /// The tool's arguments, as text to show.
    public var preview: String
    public var state: State

    public init(tool: String, preview: String, state: State = .pending) {
        self.tool = tool
        self.preview = preview
        self.state = state
    }
}

// MARK: The agent link

/// The first thing a helper says on the agent link.
public struct AgentHello: Codable, Sendable {
    public var version: Int
    /// The folder the session was started in, as an absolute path.
    public var folder: String

    public init(version: Int = MosaicWire.version, folder: String) {
        self.version = version
        self.folder = folder
    }
}

/// What a helper tells the host.
public enum AgentUp: Codable, Sendable {
    case hello(AgentHello)
    /// Something the agent wrote. Sent again after a reconnect until the host says it is stored.
    case said(ChatMessage)
    /// The session wants to use a tool. `id` is the session's own name for the request.
    case approval(id: String, tool: String, summary: String, preview: String)
    /// From a hook, on a connection of its own: what the session in `folder` is doing, or nil for nothing.
    case activity(folder: String, String?)
}

/// What the host tells a helper.
public enum AgentDown: Codable, Sendable {
    case welcome
    /// Another session already speaks for this folder, or the versions differ.
    case refused(String)
    case stored(id: String)
    case deliver(ChatMessage, from: String)
    case verdict(id: String, allow: Bool)
    /// The answer to a hook's note. `owesReply` says the owner wrote from Mosaic and nothing has been sent back.
    case noted(owesReply: Bool)
}
```

What to notice:

- **An agent has no ID of its own.** `workspace` and `path` are its address, the same pair every file request carries. A folder that sits inside two open workspaces is listed once in each.
- **A message's `id` is what lets it change.** An approval starts as `pending` and ends as something else. The host sends the message again with the same `id`, and every client replaces what it had. Nothing needs an "update" message of its own.
- **Choices and approvals ride on a message.** The conversation stays one ordered list, and a client that draws a message's text and ignores the rest still shows something sensible.
- **The agent link is its own protocol, not more cases on `Request`.** A helper and a viewer are different kinds of peer. A helper has no business listing files, and a paired phone must not be able to claim it is an agent. Guide 001 gave pairing its own ALPN for the same reason.
- **The helper picks the ID of what its agent says.** That makes "send it again if you aren't sure" safe: the host can tell it has seen a message before. Step 2 uses this.
- **`activity` names its folder.** Every other message arrives on a connection that already said hello. This one comes from a hook, which is a separate short-lived process with a connection of its own.

Then five additions to `MosaicProtocol/Messages.swift` (**verified**). The version goes up because an older client would not understand the new events, and `make install-host` is what brings the running host up to it:

```swift
public static let version = 2
```

```swift
public struct Welcome: Codable, Sendable {
    public var hostName: String
    public var workspaces: [WorkspaceInfo]
    /// Workspaces that were closed, most recent first.
    public var recents: [WorkspaceInfo]
    /// The layout of each open workspace that has one, by workspace ID.
    public var layouts: [String: Layout]
    public var agents: [AgentInfo]

    public init(
        hostName: String, workspaces: [WorkspaceInfo], recents: [WorkspaceInfo] = [], layouts: [String: Layout] = [:],
        agents: [AgentInfo] = []
    ) {
        self.hostName = hostName
        self.workspaces = workspaces
        self.recents = recents
        self.layouts = layouts
        self.agents = agents
    }
}
```

```swift
// In Request:
    /// The conversation with the agent in a folder, oldest first: the last `limit` messages before `before`.
    case history(workspace: String, path: String, before: String?, limit: Int)
    case say(workspace: String, path: String, text: String)
    case decide(workspace: String, path: String, message: String, allow: Bool)

// In Response:
    case messages([ChatMessage])
    case message(ChatMessage)

// In HostError:
    case noSuchAgent
    case agentNotRunning

// In Event:
    /// The agents in the open workspaces, in full, whenever one starts, stops or changes what it is doing.
    case agents([AgentInfo])
    /// A message that is new, or one that changed: the same `id` replaces what was there.
    case message(workspace: String, path: String, ChatMessage)
```

`.agents` carries the whole list every time, as `.workspaces` does. There are a handful of agents, and "replace your list" has no ordering bugs.

And four members on the `Session` protocol in `MosaicProtocol/Session.swift` (**verified**):

```swift
    /// The agents in the host's open workspaces, kept current while attached.
    var agents: [AgentInfo] { get }
    func history(of path: String, in workspace: String, before: String?, limit: Int) async throws -> [ChatMessage]
    @discardableResult
    func say(_ text: String, to path: String, in workspace: String) async throws -> ChatMessage
    func decide(_ message: String, allow: Bool, for path: String, in workspace: String) async throws
```

### Verify

```sh
swift build --package-path app/MosaicCore --target MosaicProtocol
```

It builds. The package as a whole does not until the end of step 2: the `switch` in `HostConnection.answer` is no longer exhaustive, and `HostSession` no longer conforms to `Session`. Both errors are the compiler listing your next edits.

---

## Step 2 — Give the host a seat for each agent

The host gets two new doors. Helpers come in by one to say what their sessions wrote. Clients come in by the other to read a conversation and add to it. Between the doors is a **seat** for each agent's folder: who speaks for it right now, what it is doing, and its conversation.

### Where conversations are kept

`MosaicCore/ChatStore.swift` (**verified**):

```swift
import CryptoKit
import Foundation
import MosaicProtocol

/// Conversations with agents, on the host's disk: a folder for each agent, a line of JSON for each message.
public struct ChatStore: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// A folder's path, spelled the one way every part of Mosaic spells it.
    public static func key(for folder: URL) -> String {
        let path = folder.resolvingSymlinksInPath().path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    /// The folders that have a conversation.
    public func folders() -> [String] {
        let items = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return items.compactMap { try? String(contentsOf: $0.appending(path: "folder"), encoding: .utf8) }
    }

    /// A folder's conversation, oldest first. A message that was written more than once is as it was last written.
    public func messages(for folder: String) -> [ChatMessage] {
        guard let data = try? Data(contentsOf: home(of: folder).appending(path: "chat.jsonl")) else { return [] }
        var messages: [ChatMessage] = []
        var places: [String: Int] = [:]
        for line in data.split(separator: UInt8(ascii: "\n")) {
            guard let message = try? JSONDecoder().decode(ChatMessage.self, from: line) else { continue }
            if let place = places[message.id] {
                messages[place] = message
            } else {
                places[message.id] = messages.count
                messages.append(message)
            }
        }
        return messages
    }

    /// Adds a message to the end of a folder's conversation, or a newer version of one already in it.
    public func append(_ message: ChatMessage, for folder: String) {
        let home = home(of: folder)
        let log = home.appending(path: "chat.jsonl")
        let files = FileManager.default
        if !files.fileExists(atPath: log.path(percentEncoded: false)) {
            try? files.createDirectory(at: home, withIntermediateDirectories: true)
            try? Data(folder.utf8).write(to: home.appending(path: "folder"))
            files.createFile(atPath: log.path(percentEncoded: false), contents: nil)
        }
        guard var line = try? JSONEncoder().encode(message), let handle = try? FileHandle(forWritingTo: log) else { return }
        defer { try? handle.close() }
        line.append(UInt8(ascii: "\n"))
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: line)
    }

    /// Where a folder's conversation is kept: named by a hash, since a path can't be a file name.
    private func home(of folder: String) -> URL {
        let hash = SHA256.hash(data: Data(folder.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: hash)
    }
}
```

What to notice:

- **The file only ever grows.** A message that changes is written again as a new line, and reading folds the lines by `id`: the last one wins and keeps the first one's place. No line is ever rewritten, so a crash mid-write can spoil at most the last line, and `messages(for:)` skips a line it can't decode.
- **`key(for:)` is the one spelling of a folder.** The helper sends the folder its session started in, the host works out the folder a client means from a workspace and a path, and the two have to come out as the same string. Both go through this function. It resolves symbolic links, which matters more than it looks: `/tmp/x` and `/private/tmp/x` are the same folder.
- **The directory is named by a hash.** A path can't be a file name. The `folder` file beside the log holds the path, and it is how `folders()` finds every agent that has ever said something, including ones that aren't running.
- **The reads and writes are synchronous.** They run inside the host actor. A line of JSON is small enough that this is fine, and it keeps "stored" and "announced" in one uninterrupted step.

Two more members in `MosaicCore/MosaicPaths.swift` (**verified**):

```swift
    /// The socket agents' helpers connect to.
    public static var agentSocket: String {
        support.appending(path: "agent.sock").path(percentEncoded: false)
    }

    public static var chats: URL {
        support.appending(path: "agents", directoryHint: .isDirectory)
    }
```

### The seat, and the two doors

`WorkspaceHost` gains two stored properties. An extension can't declare those, so these edits go in `WorkspaceHost.swift` itself:

| Edit | Why |
|---|---|
| Add `var seats: [String: AgentSeat] = [:]` and `let chats: ChatStore?` | The seats, by folder key. A nil store keeps conversations in memory, which is what tests want. |
| `init` takes `chats: ChatStore? = nil` as its last parameter, stores it, and makes an empty seat for each of `chats?.folders() ?? []` | An agent that has a conversation is listed even when nothing is running. |
| `attach` adds `agents: agents()` to the `Welcome` it builds | The snapshot has to include agents, for the reason it includes workspaces. |
| `open`, `close` and `reopen` call `publishAgents()` after publishing `.workspaces` | Which agents are visible depends on which folders are open. |

`MosaicCore/WorkspaceHost+Agents.swift` (**verified**):

```swift
import Foundation
import MosaicProtocol

/// A helper's connection, as the host holds it.
public struct AgentLink: Sendable {
    public let id = UUID()
    public let send: @Sendable (AgentDown) async -> Void

    public init(send: @escaping @Sendable (AgentDown) async -> Void) {
        self.send = send
    }
}

/// What the host keeps for one agent's folder.
struct AgentSeat {
    /// The session that speaks for the folder, while one is connected.
    var link: AgentLink?
    var activity: String?
    /// Approvals that are waiting: the session's ID for each request, by the ID of the message that shows it.
    var requests: [String: String] = [:]
    /// Whether the owner has written and the agent hasn't written back.
    var owesReply = false
    /// The conversation, once something has needed it.
    var log: [ChatMessage]?
}

extension WorkspaceHost {

    // MARK: The helper's door

    /// Seats a session as the agent for a folder. False when another session already has the seat.
    public func agentConnected(_ link: AgentLink, folder: String) -> Bool {
        guard seats[folder]?.link == nil else { return false }
        seats[folder, default: AgentSeat()].link = link
        publishAgents()
        return true
    }

    public func agentDisconnected(_ link: AgentLink, folder: String) {
        guard seats[folder]?.link?.id == link.id else { return }
        seats[folder]?.link = nil
        seats[folder]?.activity = nil
        expireApprovals(in: folder)
        publishAgents()
    }

    /// Something the agent wrote. A helper sends a message again when it isn't sure the first one arrived, so
    /// one that is already here is left alone.
    public func agentSaid(_ message: ChatMessage, folder: String) {
        guard !log(of: folder).contains(where: { $0.id == message.id }) else { return }
        var message = message
        message.author = .agent
        message.approval = nil
        seats[folder]?.owesReply = false
        record(message, in: folder)
    }

    /// The session wants to use a tool, and is waiting to be told whether it may.
    public func agentAsked(request: String, tool: String, summary: String, preview: String, folder: String) {
        let message = ChatMessage(author: .agent, text: summary, approval: Approval(tool: tool, preview: preview))
        seats[folder]?.requests[message.id] = request
        record(message, in: folder)
    }

    /// What the session is doing, from its hooks. Nil means its turn has ended, so nothing is waiting any more.
    ///
    /// - Returns: Whether the turn ended with the owner's message unanswered. That is said once for each
    ///   message, so a session that won't answer isn't asked forever.
    @discardableResult
    public func agentActivity(_ activity: String?, folder: String) -> Bool {
        guard seats[folder]?.link != nil else { return false }
        seats[folder]?.activity = activity
        publishAgents()
        guard activity == nil else { return false }
        expireApprovals(in: folder)
        let owesReply = seats[folder]?.owesReply ?? false
        seats[folder]?.owesReply = false
        return owesReply
    }

    // MARK: The client's door

    public func history(of path: String, in workspace: String, before: String?, limit: Int) throws -> [ChatMessage] {
        let log = log(of: try seat(at: path, in: workspace))
        let end = before.flatMap { id in log.firstIndex { $0.id == id } } ?? log.count
        return Array(log[..<end].suffix(min(max(limit, 0), 200)))
    }

    /// Stores what a client wrote and hands it to the session.
    public func say(_ text: String, from device: String, to path: String, in workspace: String) async throws -> ChatMessage {
        let folder = try seat(at: path, in: workspace)
        guard let link = seats[folder]?.link else { throw HostError.agentNotRunning }
        let text = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(16_000))
        guard !text.isEmpty else { throw HostError.unexpected }

        let message = ChatMessage(author: .user, text: text)
        record(message, in: folder)
        seats[folder]?.activity = "Reading your message"
        seats[folder]?.owesReply = true
        publishAgents()
        await link.send(.deliver(message, from: device))
        return message
    }

    /// Answers an approval. Only the first answer counts.
    public func decide(_ id: String, allow: Bool, for path: String, in workspace: String) async throws {
        let folder = try seat(at: path, in: workspace)
        guard let link = seats[folder]?.link else { throw HostError.agentNotRunning }
        guard let request = seats[folder]?.requests.removeValue(forKey: id),
              var message = log(of: folder).first(where: { $0.id == id }) else { return }
        message.approval?.state = allow ? .allowed : .denied
        record(message, in: folder)
        await link.send(.verdict(id: request, allow: allow))
    }

    // MARK: Agents and where they are

    /// Every agent whose folder is inside an open workspace.
    func agents() -> [AgentInfo] {
        seats.flatMap { folder, seat in
            places(of: folder).map { workspace, path in
                AgentInfo(
                    workspace: workspace, path: path, name: URL(filePath: folder).lastPathComponent,
                    isRunning: seat.link != nil, activity: seat.activity
                )
            }
        }
        .sorted { ($0.workspace, $0.path) < ($1.workspace, $1.path) }
    }

    func publishAgents() {
        let agents = agents()
        publish { _ in .agents(agents) }
    }

    /// Where a folder is in each open workspace that holds it.
    private func places(of folder: String) -> [(workspace: String, path: String)] {
        folders.compactMap { open in
            let root = ChatStore.key(for: open.root)
            if folder == root { return (open.info.id, WorkspacePath.root) }
            guard folder.hasPrefix(root + "/") else { return nil }
            return (open.info.id, String(folder.dropFirst(root.count + 1)))
        }
    }

    /// The folder a client means, when an agent has a seat there.
    private func seat(at path: String, in workspace: String) throws -> String {
        guard let url = WorkspacePath.url(for: path, in: try root(of: workspace)) else { throw HostError.invalidPath }
        let folder = ChatStore.key(for: url)
        guard seats[folder] != nil else { throw HostError.noSuchAgent }
        return folder
    }

    // MARK: The conversation

    private func log(of folder: String) -> [ChatMessage] {
        if let log = seats[folder]?.log { return log }
        let log = chats?.messages(for: folder) ?? []
        seats[folder]?.log = log
        return log
    }

    /// Stores a message, new or changed, and tells everyone attached.
    private func record(_ message: ChatMessage, in folder: String) {
        var log = log(of: folder)
        if let place = log.firstIndex(where: { $0.id == message.id }) {
            log[place] = message
        } else {
            log.append(message)
        }
        seats[folder]?.log = log
        chats?.append(message, for: folder)
        for place in places(of: folder) {
            publish { _ in .message(workspace: place.workspace, path: place.path, message) }
        }
    }

    private func expireApprovals(in folder: String) {
        guard let waiting = seats[folder]?.requests, !waiting.isEmpty else { return }
        seats[folder]?.requests = [:]
        for var message in log(of: folder) where waiting[message.id] != nil {
            message.approval?.state = .expired
            record(message, in: folder)
        }
    }
}
```

What to notice:

- **One session per folder.** `agentConnected` answers false when the seat is taken. Two sessions in one folder would each get every message and both answer.
- **The host decides who wrote a message.** `agentSaid` sets the author and clears any approval, whatever the helper sent. The helper is your own code today. It costs nothing to not trust it.
- **`say` refuses when nothing is running.** It would be easy to queue the message for the next session. But a message that waits a day and then runs is worse than one that was refused: you wrote it for the session you thought was there. Replies go the other way round (step 4 holds them), because an answer that arrives late is still an answer.
- **`decide` takes the request out before its first `await`.** Two devices can tap Allow and Deny in the same moment. Inside an actor, the code up to the first `await` runs without interruption, so exactly one of them finds the request. This is the same reasoning as `attach` in guide 001.
- **Numbers and text from a client are requests.** `history` clamps `limit`, and `say` trims and cuts the text.
- **`places(of:)` compares with a slash on the end.** Without it `/Office/research` would be taken for the parent of `/Office/researcher`.
- **Approvals expire when the turn ends.** Claude Code keeps its own dialog open in the terminal and takes whichever answer comes first, but it doesn't tell a channel when the terminal won. So a request can be stale. `agentActivity(nil)` is the session's Stop hook saying the turn is over, and by then nothing can still be waiting.
- **`owesReply`** is set when you write and cleared when the agent does. Step 5 uses what `agentActivity` returns.

### Serving clients

Three cases in `HostConnection.answer`, which now also takes the client's device name so the agent can be told who wrote (**verified**):

```swift
            case .history(let workspace, let path, let before, let limit):
                return .messages(try await host.history(of: path, in: workspace, before: before, limit: limit))
            case .say(let workspace, let path, let text):
                return .message(try await host.say(text, from: device, to: path, in: workspace))
            case .decide(let workspace, let path, let message, let allow):
                try await host.decide(message, allow: allow, for: path, in: workspace)
                return .done
```

The signature becomes `answer(_ request: Request, host: WorkspaceHost, role: Role, client: UUID, device: String)`, and the call in `serve` becomes `await answer(body, host: host, role: role, client: client, device: hello.deviceName)`.

In `HostSession` (**verified**), add `public private(set) var agents: [AgentInfo] = []`, set `agents = welcome.agents` beside `workspaces = welcome.workspaces` in `attach`, and add `if case .agents(let agents) = event { self.agents = agents }` beside the line that does the same for workspaces in `receive`. Then the three requests:

```swift
    public func history(of path: String, in workspace: String, before: String? = nil, limit: Int = 50) async throws -> [ChatMessage] {
        let request = Request.history(workspace: workspace, path: path, before: before, limit: limit)
        guard case .messages(let messages) = try await send(request) else { throw HostError.unexpected }
        return messages
    }

    @discardableResult
    public func say(_ text: String, to path: String, in workspace: String) async throws -> ChatMessage {
        guard case .message(let message) = try await send(.say(workspace: workspace, path: path, text: text)) else {
            throw HostError.unexpected
        }
        return message
    }

    public func decide(_ message: String, allow: Bool, for path: String, in workspace: String) async throws {
        _ = try await send(.decide(workspace: workspace, path: path, message: message, allow: allow))
    }
```

`.message` events need nothing here. They flow out of `events` like `.changed` does, and step 7 gives them to the conversation they belong to.

Guests can do all of this. That is the point, since the phone is a guest, but it does change what pairing grants: a paired device can now instruct an agent and approve its tools. The allowlist from guide 001 is what guards that. If you ever pair a device that isn't yours, refuse `say` and `decide` by role in `answer` first, as `open` already is.

### Tests

The helper's door is plain methods on the host, so a test can be the helper without any socket. A fake link collects what the host sends it. In `Tests/MosaicCoreTests/AgentTests.swift` (**verified**):

```swift
import Foundation
import Testing
import MosaicProtocol
@testable import MosaicCore

/// What a fake helper was sent, in order.
private final class Inbox: Sendable {
    let received: AsyncStream<AgentDown>
    private let continuation: AsyncStream<AgentDown>.Continuation

    init() {
        let (received, continuation) = AsyncStream<AgentDown>.makeStream()
        self.received = received
        self.continuation = continuation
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
private final class Office {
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
```

The fixture is a class that collects events in a task of its own, and the tests wait on what it collected. The obvious alternative, keeping `session.events.makeAsyncIterator()` in a property and calling `next()` on it, does not compile: Swift won't let you call a mutating async function on an actor-isolated property. Guide 001's scratch build hit the same error.

Make the link a stored `let`. A computed property would make a new `AgentLink`, with a new `id`, each time it is read, and `agentDisconnected` would never match the one that connected.

One test in full, as the pattern for the rest (**verified**):

```swift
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
}
```

The time limit matters. These tests wait for events, and a bug that drops one would otherwise hang the run for good.

| Test | What it pins down |
|---|---|
| `aMessageGoesBothWays` | No agent, then `.noSuchAgent`. A link connects and the agent is listed as running. A second link is turned away. `say` trims the text, reaches the link with the device's name, and comes back as an event. The agent's answer, sent twice, is stored once and is marked as the agent's. `history` pages with `before`. After the link goes, `say` throws `.agentNotRunning`. |
| `anApprovalIsAnsweredOnce` | Above. |
| `theConversationOutlivesTheSession` | With a `ChatStore` on disk, a second host over the same directory lists the agent as not running and has the messages, including an approval in its final state. |

### Verify

```sh
swift test --package-path app/MosaicCore
```

---

## Step 3 — Open a socket for helpers

Guide 001's host listens on one socket, for clients. Helpers get a second. Claude Code starts the helper as a child process of the session in your terminal, and that process has to find the host. It is not a client: it speaks the agent link, and it has no business listing files. Giving helpers a socket of their own means the kind of peer is settled by the door it came in through, before a single frame is read.

`SocketTransport` and `SocketListener` are guide 001's, unchanged. Two things from there matter more here. A connection to a path nothing listens on fails at once instead of waiting, which a hook depends on, since Claude Code waits for a hook before every tool. And the socket's mode of 600 is the whole of the authentication: anything running as you can claim to be a folder's agent, which is the same trust your shell has.

One thing the scratch build found the hard way: **a frame followed at once by a close can be lost.** A hook sends one frame and exits. About one run in three, the host's end of that connection failed with "Network is down" before it had read anything. So the rule everywhere on this socket is that whoever sent the last frame waits for the other side to hang up. You will see it twice below and once in step 5.

`MosaicCore/AgentConnection.swift` (**verified**):

```swift
import Foundation
import MosaicProtocol

/// The host's side of one connection on the agent link.
public enum AgentConnection {

    /// Serves a helper until either side closes, or takes the one note a hook came to leave.
    public static func serve(_ transport: any Transport, host: WorkspaceHost) async {
        defer { Task { await transport.close() } }
        guard let first = try? await transport.receive(), let opening = try? JSONDecoder().decode(AgentUp.self, from: first) else { return }

        switch opening {
        case .activity(let folder, let activity):
            let owesReply = await host.agentActivity(activity, folder: key(folder))
            await send(.noted(owesReply: owesReply), over: transport)
            // The hook hangs up once it has read that: a frame followed at once by a close can be lost.
            _ = try? await transport.receive()

        case .hello(let hello):
            let folder = key(hello.folder)
            let link = AgentLink { await send($0, over: transport) }
            guard hello.version == MosaicWire.version else {
                await refuse("This helper and Mosaic are different versions. Install the helper again.", link, transport)
                return
            }
            guard await host.agentConnected(link, folder: folder) else {
                await refuse("Another session is already the agent for this folder.", link, transport)
                return
            }
            await link.send(.welcome)

            while let data = try? await transport.receive() {
                guard let up = try? JSONDecoder().decode(AgentUp.self, from: data) else { continue }
                switch up {
                case .said(let message):
                    await host.agentSaid(message, folder: folder)
                    await link.send(.stored(id: message.id))
                case .approval(let id, let tool, let summary, let preview):
                    await host.agentAsked(request: id, tool: tool, summary: summary, preview: preview, folder: folder)
                case .hello, .activity:
                    break
                }
            }
            await host.agentDisconnected(link, folder: folder)

        case .said, .approval:
            break
        }
    }

    /// Says no, then waits for the helper to hang up.
    private static func refuse(_ why: String, _ link: AgentLink, _ transport: any Transport) async {
        await link.send(.refused(why))
        _ = try? await transport.receive()
    }

    private static func send(_ down: AgentDown, over transport: any Transport) async {
        guard let data = try? JSONEncoder().encode(down) else { return }
        try? await transport.send(data)
    }

    private static func key(_ folder: String) -> String {
        ChatStore.key(for: URL(filePath: folder, directoryHint: .isDirectory))
    }
}
```

What to notice:

- **The first frame says what kind of connection this is.** A `hello` opens a link that lasts as long as the session. An `activity` is a hook leaving a note.
- **`stored` goes back only after `agentSaid` returns.** By then the message is on disk. The helper keeps its copy until it hears this.
- **A refusal waits to be read.** `refuse` sends, then sits in `receive()` until the helper closes. So does the answer to a note.
- **The folder is spelled by the host.** Whatever the helper sent goes through `ChatStore.key` again.

### Verify

```sh
swift build --package-path app/MosaicCore
```

The socket's tests need something to connect to it, and that is the helper. They come at the end of step 4.

---

## Step 4 — Build the helper

`mosaic-agent` is two halves. One half is an MCP server on standard input and output, which is how Claude Code talks to any tool server. The other half is a client of the host's socket. In between it does very little: a message from the host becomes a channel event, and a tool call becomes a message to the host.

### The package

In `app/MosaicCore/Package.swift`:

```swift
    products: [
        .library(name: "MosaicCore", targets: ["MosaicCore"]),
        .library(name: "MosaicProtocol", targets: ["MosaicProtocol"]),
        .executable(name: "mosaic-agent", targets: ["mosaic-agent"]),
    ],
```

```swift
        .target(name: "MosaicAgent", dependencies: ["MosaicCore", "MosaicProtocol"]),
        .executableTarget(name: "mosaic-agent", dependencies: ["MosaicAgent", "MosaicCore"]),
        .executableTarget(name: "agent-console", dependencies: ["MosaicCore", "MosaicProtocol"]),
        .testTarget(name: "MosaicCoreTests", dependencies: ["MosaicCore", "MosaicAgent"]),
```

The apps link `MosaicCore` and `MosaicProtocol` and nothing else, so neither executable is built into them.

### MCP, from Wild

You have already written the MCP layer once. Copy it:

```sh
mkdir -p app/MosaicCore/Sources/MosaicAgent
cp ~/Work/projects/wild/app/WildCore/Sources/WildAgent/JSON.swift app/MosaicCore/Sources/MosaicAgent/
cp ~/Work/projects/wild/app/WildCore/Sources/WildAgent/MCP/MCP.swift app/MosaicCore/Sources/MosaicAgent/
```

Change the one string in `MCP.swift` that says `wild: stdin failed` to say `mosaic-agent`. Nothing else needs to change: the scratch build used these two files as they are in Wild today. Two things Wild learned by running are recorded in their comments and are worth rereading: Claude Code probes with `server/discover` on a newer protocol revision and won't register a channel that negotiates it, and lines must be split at a line feed only, since JSON may carry U+2028 inside a string.

### The link to the host

`MosaicAgent/HostLink.swift` (**verified**):

```swift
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
```

What to notice:

- **The outbox is what makes a reply safe to send into the dark.** `say` puts the message in the outbox first and sends it if it can. It leaves the outbox only when the host says `stored`. After any reconnect, everything still in it goes again, and step 2's check for a known `id` makes the repeat harmless. So an agent that finishes a job while the host is down, or being reinstalled, delivers its report when the host is back. The outbox is memory: it lasts as long as the session.
- **Approvals aren't held.** With no host there is nobody to ask, and the terminal's own dialog is still open.
- **The loop never gives up.** Half a second, doubling to five. Connecting to a path where nothing is listening costs almost nothing, and five seconds is how long Mosaic takes to notice a running agent after you open it.
- **`refusal` is kept for the agent to read.** A second session in the same folder still runs. Its `reply` tool tells it why nothing was sent.

### The channel

`MosaicAgent/AgentServer.swift` (**verified**):

```swift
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
                preview: params["input_preview"]?.string ?? ""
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
```

What to notice:

- **Two capabilities make it a channel.** `claude/channel` registers the listener for `notifications/claude/channel`. `claude/channel/permission` asks Claude Code to send each permission dialog here as well.
- **Events wait for the handshake.** Claude Code drops a channel event that arrives before `notifications/initialized`, without an error. `ready` and `waiting` cover a message that lands in that window.
- **`meta` keys are identifiers.** Each becomes an attribute on the `<channel>` tag the session sees. A key with a hyphen in it is dropped silently, which is why it is `message_id`.
- **`_meta: anthropic/alwaysLoad`.** Without it the tools can sit behind tool search, and the first answer of a session goes to the terminal, where you will never see it. Wild found this.
- **`reply` takes text and nothing else.** The agent doesn't choose who it writes to. A message that talks it into writing to someone else has nothing to work with.
- **A message that can't go is a result, not an error.** "Held until Mosaic opens" is something the agent should read and carry on from. Only a refusal is marked as an error.
- **Approvals pass straight through.** The request's ID is Claude Code's own, five letters. The host files it under a message ID and gives it back with the verdict, so the helper has nothing to remember.

`mosaic-agent/main.swift` (**verified**):

```swift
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
```

The `hook` case calls `Hooks`, which is step 5. Leave that case out until then.

Standard output is the protocol. One stray `print` anywhere in the helper, or in anything it links, corrupts the stream and the session drops the server. Diagnostics go to standard error.

`MOSAIC_SOCKET` and `MOSAIC_AGENT_FOLDER` exist so a test, or the console in step 6, can point the helper somewhere other than the real host.

Add `@testable import MosaicAgent` to the test file, and two tests:

| Test | What it pins down |
|---|---|
| `aHelperReachesTheHostOverTheSocket` | A `HostLink` is started with nothing listening, and the agent says something. Then a `SocketListener` starts on a path under `/tmp`, serving with `AgentConnection`, and the held message arrives as an event. A second link for the same folder gets a refusal that mentions another session. `say` reaches the first link's `onDeliver`. |
| `theServerIsAChannel` | An `AgentServer` whose `write` closure decodes each line, fed through a `Pipe`. `initialize` answers with both capabilities. After `notifications/initialized`, a `say` from the session comes out as `notifications/claude/channel` with the text, the message's ID and the device's name. A `tools/call` of `ask` reaches the session as a message with choices. A `permission_request` becomes an approval, and `decide` comes out as `notifications/claude/channel/permission` with Claude Code's own ID and `allow`. |

Give each test's socket a short path such as `"/tmp/mosaic-test-\(UUID().uuidString.prefix(8)).sock"`. The temporary directory's own path is long enough to push a socket's past the limit.

### Verify

```sh
swift test --package-path app/MosaicCore
```

Then drive the helper by hand, with a socket path nothing is listening on:

```sh
cd app/MosaicCore
printf '%s\n' \
  '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","clientInfo":{"name":"t"}}}' \
  '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
  '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"reply","arguments":{"text":"hi"}}}' \
  | MOSAIC_SOCKET=/nonexistent/x.sock swift run mosaic-agent mcp
```

After `swift run`'s own lines about building, two lines come back. The first has `"experimental":{"claude/channel":{},"claude/channel/permission":{}}` in it. The second is the tool's result: `Mosaic isn't open on this Mac. The message is held and will be delivered when it opens.` Then the process exits, because its input closed.

---

## Step 5 — Say what the session is doing

A message you send can take minutes to answer, and for those minutes the pane should say something. Claude Code's hooks know what the session is up to: one runs before every tool, one when a prompt arrives, one when a turn ends. Each is a command Claude Code runs, so `mosaic-agent hook <event>` is a second way to start the helper. It connects, leaves one note, and exits.

The Stop hook gets a second job. In the first real run for this guide, a fresh session answered its first message from Mosaic in the terminal and never called `reply`. From Mosaic that looks like silence. So when a turn ends with your message unanswered, the hook sends the session back to answer it.

`MosaicAgent/Hooks.swift` (**verified**):

```swift
import Foundation
import MosaicCore
import MosaicProtocol

/// What `mosaic-agent hook <event>` does. Claude Code runs it before each tool, when a prompt is typed and when
/// a turn ends, and it tells the host what the session is doing.
public enum Hooks {

    /// Leaves one note with the host, and returns what the hook should print for Claude Code, if anything.
    /// With no host to tell, it returns just the same: a hook must never hold the session up.
    public static func run(_ event: String, input: Data, socket: String, folder: String) async -> Data? {
        let input = try? JSONDecoder().decode(JSON.self, from: input)
        let activity: String?
        switch event {
        case "pre-tool-use":
            guard let status = status(tool: input?["tool_name"]?.string ?? "", input: input?["tool_input"]) else { return nil }
            activity = status
        case "prompt":
            activity = "Thinking"
        default:
            activity = nil
        }
        guard let note = try? JSONEncoder().encode(AgentUp.activity(folder: folder, activity)),
              let transport = try? await SocketTransport.connect(to: socket) else { return nil }
        try? await transport.send(note)
        // The host answers every note, and is given two seconds to.
        let answer = await withTaskGroup(of: Data?.self) { waiting in
            waiting.addTask { try? await transport.receive() }
            waiting.addTask {
                try? await Task.sleep(for: .seconds(2))
                return nil
            }
            let first = await waiting.next() ?? nil
            waiting.cancelAll()
            await transport.close()
            return first
        }
        guard event == "stop", input?["stop_hook_active"] != true, let answer,
              case .noted(owesReply: true)? = try? JSONDecoder().decode(AgentDown.self, from: answer) else { return nil }
        return try? JSONEncoder().encode(unansweredOutput)
    }

    /// Blocks the stop: Claude carries on with this as its next instruction.
    static let unansweredOutput: JSON = [
        "decision": "block",
        "reason": "The owner wrote to you from Mosaic and can't see this terminal. Send your answer with the reply tool.",
    ]

    /// A few words on what the session is about to do. Nil for a tool that isn't news: talking in Mosaic.
    static func status(tool: String, input: JSON?) -> String? {
        func file(_ key: String) -> String {
            input?[key]?.string.map { URL(filePath: $0).lastPathComponent } ?? "a file"
        }
        switch tool {
        case "Bash":
            if let description = input?["description"]?.string, !description.isEmpty { return description }
            let command = input?["command"]?.string?.split(whereSeparator: \.isNewline).first ?? ""
            return "Running \(command.prefix(60))"
        case "Edit", "MultiEdit", "Write": return "Editing \(file("file_path"))"
        case "Read": return "Reading \(file("file_path"))"
        case "Grep", "Glob": return "Searching"
        case "WebSearch": return "Searching the web"
        case "WebFetch": return "Reading \(input?["url"]?.string.flatMap { URL(string: $0)?.host() } ?? "the web")"
        case "Agent", "Task": return "Working with a subagent"
        case _ where tool.hasPrefix("mcp__mosaic__"): return nil
        default: return "Using \(tool)"
        }
    }
}
```

What to notice:

- **A hook is on the session's critical path.** Claude Code waits for it before every tool. So it returns nil the moment anything is missing, and it gives the host two seconds at most. Measured here, a hook takes 15 to 25 ms with the host there and 10 ms without.
- **`waiting.cancelAll()` is not optional.** A task group doesn't return until every child has finished. Without that line the two-second sleep always ran to the end, and every tool call in the session waited two seconds. The scratch build did exactly that before the line was added.
- **The hook reads an answer where it could have just closed.** That is the lost-frame rule from step 3, and it is also how the nudge gets back.
- **The nudge is said once for each message.** The host clears `owesReply` as it reports it, and the hook also stands down when Claude Code says a stop hook is already active. A session that is told to answer and declines is not asked again. That was tried: asked to answer "in the terminal only", the session got the nudge, explained why it wasn't replying, and stopped.
- **`{"decision": "block", "reason": …}` on a Stop hook** doesn't end anything. It keeps the turn going with the reason as the session's next instruction.
- **A prompt hook fires for channel messages too**, not only for what is typed in the terminal. That is why the status goes from "Reading your message", which the host sets as it delivers, to "Thinking".

Add the `hook` case to `main.swift` now. Then extend `aHelperReachesTheHostOverTheSocket`:

| Addition | What it pins down |
|---|---|
| `Hooks.run("pre-tool-use", …)` with a Bash call that has a description | Returns nil, and the session's `agents` shows that description as the activity. |
| `Hooks.run("stop", …)` after a `say` nobody answered | Returns output containing `"decision":"block"`, and the activity clears. |
| `Hooks.run("stop", …)` again | Returns nil. |

Run this test many times. The lost frame showed up in one run of three, never in one run alone:

```sh
for i in 1 2 3 4 5 6 7 8; do swift test --package-path app/MosaicCore 2>&1 | grep "Test run with"; done
```

### Verify

Eight lines, each ending `passed`. Then check a hook costs nothing when the host is away:

```sh
time (echo '{}' | MOSAIC_SOCKET=/nonexistent/x.sock swift run --package-path app/MosaicCore mosaic-agent hook stop)
```

`swift run` adds its own second or so. Run the built binary directly to see the real figure.

---

## Step 6 — Run a real session

This is the checkpoint the whole first half was for. A launcher starts Claude Code with the helper as a channel, and a throwaway console plays the host and the app together: it hosts a folder, listens on the socket, prints what the agent says and sends what you type. No UI exists yet, and everything except the UI is proven.

### The launcher

`scripts/mosaic-claude` (**verified**):

```sh
#!/bin/sh
# Starts Claude Code in the folder it's run from, as that folder's agent in Mosaic. The rest of the arguments go
# on to claude, so `mosaic-claude --continue` picks the folder's last conversation back up.
#
# The mosaic-agent helper beside this script serves the channel and runs the hooks that say what the session is
# doing. Claude Code hands its environment to both, so all they need is MOSAIC_AGENT, where the helper is, and
# MOSAIC_AGENT_FOLDER, the folder the session speaks for. The two Mosaic tools are allowed without asking: all
# they can do is write to you.

MOSAIC_AGENT=$(dirname "$(realpath "$0")")/mosaic-agent
if [ ! -x "$MOSAIC_AGENT" ]; then
    echo "mosaic-claude: mosaic-agent isn't beside this script" >&2
    exit 1
fi
export MOSAIC_AGENT
MOSAIC_AGENT_FOLDER=$(pwd -P)
export MOSAIC_AGENT_FOLDER

hooks='{"hooks":{
    "PreToolUse":[{"hooks":[{"type":"command","command":"\"$MOSAIC_AGENT\" hook pre-tool-use"}]}],
    "UserPromptSubmit":[{"hooks":[{"type":"command","command":"\"$MOSAIC_AGENT\" hook prompt"}]}],
    "Stop":[{"hooks":[{"type":"command","command":"\"$MOSAIC_AGENT\" hook stop"}]}]
}}'

exec claude \
    --mcp-config '{"mcpServers":{"mosaic":{"command":"${MOSAIC_AGENT}","args":["mcp"]}}}' \
    --settings "$hooks" \
    --dangerously-load-development-channels server:mosaic \
    --allowedTools mcp__mosaic__reply mcp__mosaic__ask \
    "$@"
```

What to notice:

- **`${MOSAIC_AGENT}` inside single quotes** is not for the shell. Claude Code expands environment variables in an MCP configuration itself.
- **`--mcp-config` and `--settings` are for this session only.** Nothing is written to your Claude Code settings, and no other session loads the server.
- **`--allowedTools` covers the two Mosaic tools.** Otherwise every reply raises a permission request, which the channel relays to you in Mosaic: a question about whether it may answer your question.
- **`pwd -P`** is the folder with symbolic links resolved, to match `ChatStore.key`.
- **Don't pass a prompt as a bare argument.** `--allowedTools` takes a list, and a word after it is read as another tool name. Put `--` first, as in `mosaic-claude -- "Good morning"`.

Install both pieces. Add to the `Makefile`:

```make
# The helper Claude Code runs, and the launcher that starts Claude Code with it.
.PHONY: install-agent
install-agent:
	swift build -c release --package-path app/MosaicCore --product mosaic-agent
	install -d $(HOME)/.local/bin
	install "$$(swift build -c release --package-path app/MosaicCore --show-bin-path)/mosaic-agent" $(HOME)/.local/bin/mosaic-agent
	install scripts/mosaic-claude $(HOME)/.local/bin/mosaic-claude
```

The Release build of the helper is 1.4 MB. `~/.local/bin` is already on your `PATH`.

### The console

`agent-console/main.swift` (**verified**):

```swift
import Foundation
import MosaicCore
import MosaicProtocol

// A throwaway: hosts one folder, listens for helpers, and is a chat client in the terminal.
//
//     agent-console <folder>
//
// A line you type goes to the first running agent. `@name words` picks one. `/allow` and `/deny` answer the
// newest approval that is waiting.

setlinebuf(stdout)
let folder = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory)
let environment = ProcessInfo.processInfo.environment
let socket = environment["MOSAIC_SOCKET"] ?? MosaicPaths.agentSocket
let chats = ChatStore(directory: URL(filePath: environment["MOSAIC_CHATS"] ?? NSTemporaryDirectory() + "agent-console"))

let host = WorkspaceHost(name: "Console", chats: chats)
let listener = try await SocketListener(path: socket) { transport in
    Task { await AgentConnection.serve(transport, host: host) }
}
let workspace = try await host.open(folder.path(percentEncoded: false))

let session = HostSession(deviceName: "Console")
let (client, server) = PipeTransport.pair()
Task { await HostConnection.serve(server, host: host, role: .owner) }
try await session.attach(over: client)
print("listening on \(socket)")
print("agents: \(session.agents.map { "\($0.name) \($0.isRunning ? "running" : "not running")" })")

var pendingApproval: (path: String, id: String)?

Task {
    for await event in session.events {
        switch event {
        case .agents(let agents):
            print("agents: " + agents.map { "\($0.name) \($0.isRunning ? "running" : "not running")\($0.activity.map { " (\($0))" } ?? "")" }.joined(separator: ", "))
        case .message(_, let path, let message):
            if let approval = message.approval {
                print("[\(path)] approval \(approval.state.rawValue): \(approval.tool): \(message.text) \(approval.preview)")
                pendingApproval = approval.state == .pending ? (path, message.id) : nil
            } else {
                let choices = message.choices.isEmpty ? "" : " " + message.choices.map { "[\($0)]" }.joined(separator: " ")
                print("[\(path)] \(message.author.rawValue): \(message.text)\(choices)")
            }
        default:
            break
        }
    }
}

for try await line in FileHandle.standardInput.bytes.lines {
    do {
        if line == "/allow" || line == "/deny", let pending = pendingApproval {
            try await session.decide(pending.id, allow: line == "/allow", for: pending.path, in: workspace.id)
        } else if line == "/history" {
            for agent in session.agents {
                let messages = try await session.history(of: agent.path, in: workspace.id)
                print("history of \(agent.name): \(messages.count) messages")
            }
        } else {
            var words = line
            var agent = session.agents.first { $0.isRunning }
            if line.hasPrefix("@"), let space = line.firstIndex(of: " ") {
                let name = line[line.index(after: line.startIndex)..<space]
                agent = session.agents.first { $0.name == name }
                words = String(line[line.index(after: space)...])
            }
            guard let agent else { print("no agent is running"); continue }
            try await session.say(words, to: agent.path, in: workspace.id)
        }
    } catch {
        print("failed: \(error)")
    }
}
listener.stop()
```

It is `mosaic-host` and the app in miniature: a `WorkspaceHost`, a `SocketListener` that hands each connection to `AgentConnection.serve`, and a `HostSession` attached over a pipe. It listens on a socket of its own, so the real host can stay running beside it. Step 7 gives the real host the same listener.

### Run it

Make a folder to play with, so nothing here touches `~/Office`:

```sh
mkdir -p /tmp/mosaic-try/tester
printf '# Tester\n\nYou are a test agent. Keep every answer to one short sentence.\n' > /tmp/mosaic-try/tester/AGENTS.md
```

In one terminal, the console, on a socket of its own:

```sh
make install-agent
MOSAIC_SOCKET=/tmp/mosaic-try/n.sock swift run --package-path app/MosaicCore agent-console /tmp/mosaic-try
```

In another, the session:

```sh
cd /tmp/mosaic-try/tester
MOSAIC_SOCKET=/tmp/mosaic-try/n.sock mosaic-claude --model haiku --permission-mode manual
```

Claude Code asks two things before it starts: whether you trust the folder, and to confirm the development channel. Then it prints `Channels (experimental) messages from server:mosaic inject directly in this session`. In both runs here that notice ended with `no MCP server configured with that name` while the channel worked, so ignore that part. The console prints `agents: tester running`.

Manual permission mode is for this test only, so that a command raises a dialog.

### Verify

Each row was run for this guide, and the right column is what happened.

| Type in the console | What you should see |
|---|---|
| `What is the capital of France?` | In the session: `← mosaic: What is the capital of France?`, then `Called mosaic`. In the console: `(Reading your message)`, `(Thinking)`, then `[tester] agent: The capital of France is **Paris**.` |
| `Ask me whether I want tea or coffee, using buttons.` | `[tester] agent: Would you like tea or coffee? [Tea] [Coffee]` |
| `Tea` | `[tester] agent: Tea it is.` A choice is an ordinary message. |
| `Run this exact shell command: touch made-by-agent.txt` | The terminal opens its permission dialog. The console prints `approval pending: Bash: Create empty file made-by-agent.txt…` with the command. |
| `/allow` | `approval allowed: …`, the dialog in the terminal closes by itself, the file exists, and the agent says so. |
| The same again with another file name, then `/deny` | `approval denied: …`, no file, and the agent says the command was denied. |
| Stop the console with Control-C. In the session's terminal, type `Use the reply tool to tell me: written while Mosaic was closed`. Start the console again. | The session says the message is held. On restart the console prints `agents: ["tester not running"]`, then `tester running`, then `[tester] agent: written while Mosaic was closed`. |
| `/history` | The count of everything above. The log is in the console's temporary folder, one line per message and one more for each approval that changed. |

Two things did not go to plan, and both are worth seeing for yourself.

**The first message of the first session was answered in the terminal.** Haiku wrote `4` and never called `reply`. The second message was answered properly. That is what the nudge in step 5 was built for. To watch it fire, send `As a test, answer this one in your terminal only and do not call the reply tool: what is 3+3?`. The session's terminal shows `Ran 1 stop hook` and the hook's sentence.

**A background session does not work.** `mosaic-claude --bg` starts, the helper connects, and the console says the agent is running. But a message sent to it goes nowhere, and the status stays at "Reading your message". The development flag needs an interactive session to show its confirmation, and without that Claude Code drops channel events silently. The helper can't tell. So an agent has to be started in a terminal, and "running" in Mosaic means "a helper is connected", which is not quite "can hear you".

The session used for these rows was built just before one last change (the `.done` response to `decide`), which the tests cover.

If all of that holds, commit. Then end the session with `/exit` and delete `/tmp/mosaic-try`.

---

## Step 7 — Put it in the app

The host's part of this step is **verified**. Everything in MosaicKit is a **sketch**: it sits on top of `AppState`, `WorkspaceFiles` and the event loop as guide 001's steps 5 to 7 left them, and those are yours now.

### The host listens

The host is `mosaic-host`, so that is where helpers connect. Three additions to `serve()` in `Sources/mosaic-host/main.swift` (**verified**: with these in, a helper started by hand in a folder of an open workspace was listed as running, and what it said was stored and published). Give the host a store:

```swift
    let host = WorkspaceHost(
        name: name, defaults: UserDefaults(suiteName: MosaicPaths.defaultsSuite), layouts: LayoutStore(directory: MosaicPaths.layouts),
        chats: ChatStore(directory: MosaicPaths.chats)
    )
```

Listen for helpers, after the clients' listener:

```swift
    let agents = try await SocketListener(path: MosaicPaths.agentSocket) { transport in
        Task { await AgentConnection.serve(transport, host: host) }
    }
```

And call `agents.stop()` beside `listener.stop()` in the `SIGTERM` handler, so neither socket file is left behind.

`watch` has two more events to print, and its `switch` won't compile without them:

```swift
            case .agents(let agents): print("agents: \(agents.map { "\($0.name) \($0.isRunning ? $0.activity ?? "running" : "not running")" })")
            case .message(_, let path, let message): print("message: [\(path)] \(message.author.rawValue): \(message.text)")
```

Then `make install-host`. From the run for this guide, with a session's helper started and stopped in a folder named `researcher`:

```
agents: ["researcher running"]
message: [researcher] agent: hello from the helper
agents: ["researcher not running"]
```

Nothing in the app listens for anything. `AppState` already attaches to this host, and agents arrive on the session it has. The phone's own in-process host gets no store and no listener: sessions run on Macs.

A helper that started before the host finds the socket within five seconds, and anything its agent wrote in the meantime arrives then.

### One conversation

A pane needs something to hold a conversation's messages and to send into it. `MosaicKit/Agents/AgentChat.swift`:

```swift
// Sketch.
import MosaicProtocol

@MainActor
@Observable
final class AgentChat {
    let workspace: String
    let path: String
    private(set) var messages: [ChatMessage] = []
    var draft = ""

    private let session: any Session

    init(workspace: String, path: String, session: any Session) {
        self.workspace = workspace
        self.path = path
        self.session = session
    }

    /// Nil when the folder has no agent the host knows of.
    var agent: AgentInfo? {
        session.agents.first { $0.workspace == workspace && $0.path == path }
    }

    /// The answers on offer: the newest message's, while nothing has been said since.
    var choices: [String] {
        guard let last = messages.last, last.author == .agent else { return [] }
        return last.choices
    }

    func load() async {
        messages = (try? await session.history(of: path, in: workspace, before: nil, limit: 50)) ?? []
    }

    /// Called for every `.message` event that names this conversation.
    func note(_ message: ChatMessage) {
        if let place = messages.firstIndex(where: { $0.id == message.id }) {
            messages[place] = message
        } else {
            messages.append(message)
        }
    }

    func send(_ text: String) async {
        guard let sent = try? await session.say(text, to: path, in: workspace) else { return }
        note(sent)
    }

    func decide(_ message: ChatMessage, allow: Bool) async {
        try? await session.decide(message.id, allow: allow, for: path, in: workspace)
    }
}
```

`send` calls `note` with what came back, and the same message also arrives as an event. `note` replaces by `id`, so it shows once. This is guide 001's rule again: ask the host, then render what the host says. The pane never appends its own text and hopes.

`AppState` keeps these by the agent's `id` and feeds them from the loop that already reads the session's events:

```swift
// Sketch.
private var chats: [String: AgentChat] = [:]

func chat(at path: String, in workspace: String) -> AgentChat {
    let id = "\(workspace)/\(path)"
    if let chat = chats[id] { return chat }
    let chat = AgentChat(workspace: workspace, path: path, session: session)
    chats[id] = chat
    Task { await chat.load() }
    return chat
}

// In the event loop:
case .message(let workspace, let path, let message):
    chats["\(workspace)/\(path)"]?.note(message)
case .agents:
    break   // `session.agents` is observable, and views read it directly.
```

A reattach is a fresh snapshot, so after one, call `load()` again on every chat that exists.

### Which agent

The pane opens for the folder you are in. Walk up from what the focused pane shows to the nearest folder with an agent:

```swift
// Sketch.
/// The folder of the agent for a route: the nearest one at or above it that has an agent, running or not.
func agentFolder(for route: Route) -> String? {
    guard let files = workspace, var folder = route.workspacePath else { return nil }
    if case .file = route { folder = WorkspacePath.parent(of: folder) ?? WorkspacePath.root }
    while true {
        let known = session.agents.contains { $0.workspace == files.id && $0.path == folder }
        let defined = files.entries(in: folder)?.contains { $0.name == "AGENTS.md" } ?? false
        if known || defined { return folder }
        guard let parent = WorkspacePath.parent(of: folder) else { return nil }
        folder = parent
    }
}
```

Use `entries(in:)` for the `AGENTS.md` check, not `exists(_:)`. After guide 001, `exists` answers true for a folder that hasn't been listed yet, so that pane titles don't flash, and here that would make every folder look like an agent.

Once open, the pane belongs to its agent. It doesn't follow focus. That is why the route carries the folder.

### The route, the command and the pane

| Where | Change |
|---|---|
| `Route` | `case agent(String)`, the agent's folder. `path` is `"agent/\(folder)"`. `workspacePath` returns nil for it: the pane shows a conversation, not the folder. |
| `AppRoot.describe` | `PaneDescription(name, icon: FileEntry.chatIcon, ancestors:)`, where the icon is the `Feature/Chat` image and `name` is the folder's name with its first letter capitalized ("Researcher"), and the ancestors are the folder and its parents, as for a file. That gives the `Office › researcher › Researcher` trail of your Agent Pane mock. |
| `AppRoot.content` | `case .agent(let folder): AgentChatView(chat: state.chat(at: folder, in: files.id), context: context).id(folder)` |
| `AppRoot.commands` | A `PaneCommand` with id `agent.talk`, titled "Talk to \(name)", enabled when `agentFolder(for:)` finds one for the focused pane. Its action is `state.panes.open(.agent(folder), in: .split(.right))` followed by `state.panes.toggleFloating()`. |
| `enclosingFolder(of:)` | `case .agent(let folder): .folder(folder)`, so ⌘↑ in the chat goes to the agent's folder. |

Opening in a split and then floating is two steps because `PaneOpenTarget` has no floating case. Adding `.floating` to PaneKit would be tidier, and it would let the command focus a chat that is already floating in the tab where today it opens a second one. A pane that is alone in its tab can't float, by the rule you settled, so there the chat stays as the split.

On the phone there is nothing to float: the chat is one more page in the tab's pager.

`MosaicKit/Agents/AgentChatView.swift`, with the values from the `macOS/Message` component in your Sketch file:

| Piece | How |
|---|---|
| The list | A `ScrollView` over a `LazyVStack(spacing: 8)` with 16 points of padding, and `.defaultScrollAnchor(.bottom)` so it opens at the newest message and stays there as messages arrive. |
| A message you sent | Trailing, at least 80 points in from the leading edge. Fill `#0088FF`, white text, corner radius 16, padding 8 by 12. |
| A message from the agent | Leading, at least 80 points in from the trailing edge. Fill black at 3 percent, text black at 85 percent, the same radius and padding. Render the text with `AttributedString(markdown:options:)` using `.inlineOnlyPreservingWhitespace`. A reply is a few sentences, and the full `MarkdownView` is more than a bubble needs. |
| A time between messages | Centered, small and secondary, above a message that comes more than fifteen minutes after the one before. |
| Choices | Under the list when `chat.choices` isn't empty: one button each, 4 points apart, fill `#0088FF` at 10 percent with `#0088FF` text. Tapping one calls `chat.send(choice)`. They go when anything is said after them, because `choices` looks only at the last message. |
| An approval | A message whose `approval` isn't nil. Show the tool's name, `message.text` as the summary, and `approval.preview` in a monospaced font with a line limit. While `state == .pending`, an Allow and a Deny button that call `chat.decide`. Otherwise a word for the state. |
| What it is doing | `chat.agent?.activity`, as a line of secondary text above the field while it isn't nil. |
| The field | `TextField("Message", text: $chat.draft, axis: .vertical)`, 36 points tall at rest. Return sends and clears. Disabled unless `chat.agent?.isRunning == true`. |
| Not running | In place of the field: "\(name) isn't running" and the command `mosaic-claude --continue` with a Copy button, using the `Pasteboard` helper. |

### Verify

```sh
make test
make run
make build-ios
```

Start a session with `mosaic-claude` in a folder inside an open workspace. Then in Mosaic:

| Do | See |
|---|---|
| Focus a file under that folder and run Talk to Agent | A floating pane titled with the folder's name, empty or with the earlier conversation. |
| Send a message | Your bubble at once, the activity line while it works, then the answer. |
| Ask it to offer you a choice | Buttons under the question. Tapping one sends it and they go. |
| Ask for something that needs approval | A card with Allow and Deny. Answer it at the terminal instead, and the card still says pending until the turn ends, then expired. |
| `/exit` the session | The field gives way to the "isn't running" line within a moment. Start it again with `mosaic-claude --continue` and the field is back, with the conversation above it. |
| Quit Mosaic, have the agent write something, open Mosaic | The message is there as soon as the pane loads. The host took it while the window was closed. |
| `launchctl bootout gui/$(id -u)/work.hungryfoolish.Mosaic.host`, have the agent write something, `make install-host` | The agent is listed as running again within five seconds of the host being back, and the message arrives with it. |

If guide 001's steps 8 to 10 are done, open the same chat on the phone and send from each device. Each sees the other's messages, since both are only rendering what the host reports.

Then delete the `agent-console` target and its folder. It has done its job.

---

## Step 8 — Move the Office agents over

Three of your four Office sessions run under `wild-claude` today. A session can load both channels, but then the agent has two conversations and each sees half, so this is a replacement.

For each of `assistant`, `manager` and `researcher`:

1. In its terminal, `/exit`.
2. In the same folder, `mosaic-claude --continue`. The session picks up the conversation it had, now with Mosaic's channel where Wild's was.
3. Confirm the development channel.

`bookkeeper` runs plain `claude`, so it has no channel at all. Start it the same way to give it one.

The session whose folder is `~/Office` itself would become the agent for the workspace's top folder, the one Talk to Agent finds when no folder below has an agent of its own. Leave it as plain `claude` if you don't want that.

Open `~/Office` as a workspace in Mosaic and run Talk to Agent from a file in each folder.

Two things to tidy once you trust it:

- **In Wild**, each of those agents now shows as offline for good. Removing one in Wild's settings deletes its account and takes the `.wild` file out of its folder.
- **`manager/AGENTS.md`** hands work to other sessions with `claude --bg`. Those sessions aren't agents in Mosaic and can't be, for the reason in step 6. Nothing there needs to change, but don't expect them in the pane.

Nothing is written into `~/Office` by any of this, so `.gitignore` needs no new line.

### Verify

`claude agents --json --cwd ~/Office` lists the sessions, and for each one that was started by `mosaic-claude`, Mosaic shows its folder's agent as running. Send each a message from the Mac and, if it is paired, from the phone.

---

## How it comes together

A message from the phone, and its answer:

```
phone                    Mac: mosaic-host                        Mac: terminal
─────                    ──────────────                        ─────────────
AgentChatView
  chat.send("…")
HostSession.say ──Iroh──▶ HostConnection.answer
                           WorkspaceHost.say
                             ChatStore.append                   (chat.jsonl grows)
                             publish .message ─────▶ every client, the phone included
                             link.send(.deliver) ─socket─▶ mosaic-agent: HostLink
                                                             AgentServer.deliver
                                                               notifications/claude/channel
                                                                        │ stdio
                                                                        ▼
                                                                  Claude Code session
                                                                  <channel source="mosaic" …>
                                                                        │
                           ◀─socket─ Hooks: "Thinking"  ◀── UserPromptSubmit hook
                           ◀─socket─ Hooks: "Reading notes.md" ◀── PreToolUse hook
                           publish .agents ────────▶ the activity line
                                                                        │
                                                             tools/call reply ◀──┘
                                                             HostLink.say (outbox)
                           AgentConnection ◀─socket─ .said
                           WorkspaceHost.agentSaid
                             ChatStore.append
                             publish .message ─────▶ every client
                           ──socket─▶ .stored          (outbox empties)
◀──Iroh── Event.message
AgentChat.note
                           ◀─socket─ Hooks: nil ◀── Stop hook
                             approvals expire, owesReply checked
```

The host is in the middle of every arrow. No client talks to a helper, and no helper knows how many clients there are. That is the property that made the phone free.

## What's next

- **Send what you are looking at.** A message could carry the focused file's path as a `meta` attribute, and a selection as a quote. The highlighted sentence in your mock is asking for this, and it is the thing a chat inside a file viewer can do that a chat app can't.
- **Links to files.** When a reply names a file in the workspace, make it open in a pane.
- **Unread marks and notifications.** The host knows which clients are attached when a message arrives, and it is running whether or not any are. Reaching a phone that isn't attached needs a push, which is its own project.
- **Start a session from Mosaic.** A background session can't carry the channel, but a terminal can. The host could ask Rex to open a tab running `mosaic-claude --continue` in the folder.
- **Stop from Mosaic.** Wild does this with the PreToolUse hook: a marker the hook sees, answered with a deny that ends the turn. The hook already talks to the host on every tool.
- **Approvals answered in the terminal.** They show as pending until the turn ends. A PostToolUse hook could settle them sooner.
- **Know when a session can't hear.** `claude agents --json --cwd` says which sessions are in a folder and whether each is interactive or background, which would let the pane say "running, but not started by `mosaic-claude`".
- **Files and images.** Wild's `send_file` is the pattern, and `FileMirror` is already how a phone gets a file from the host.
- **Other harnesses.** The helper's MCP half works with any client. Without a channel the agent has to collect its messages with a tool, and Wild's doorbell is how to do that without spending a turn a minute.
- **Gate chat by role**, before you pair a device that isn't yours.
- **Ship the helper inside Mosaic.app**, with a Copy Command in settings, so installing doesn't need the repository.
