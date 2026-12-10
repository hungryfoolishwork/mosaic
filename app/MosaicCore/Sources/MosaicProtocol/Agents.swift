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

/// A folder a host keeps an agent for, wherever it is on the host's disk: every one that has a conversation
/// or a session speaking for it, in an open workspace or not. Only an owner is told of these.
public struct AgentFolder: Identifiable, Hashable, Codable, Sendable {
    /// The folder's path on the host's disk.
    public var path: String
    public var name: String
    /// Whether a session is connected and can be written to.
    public var isRunning: Bool
    /// When something was last said in the conversation. Nil when nothing has been.
    public var lastActive: Date?

    public var id: String { path }

    public init(path: String, name: String, isRunning: Bool, lastActive: Date? = nil) {
        self.path = path
        self.name = name
        self.isRunning = isRunning
        self.lastActive = lastActive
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
