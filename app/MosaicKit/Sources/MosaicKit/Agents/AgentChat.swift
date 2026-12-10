import Foundation
import MosaicCore
import MosaicProtocol
import Observation

/// One conversation with a folder's agent, as a pane holds it.
///
/// The host has the conversation. This asks it for the newest part, and is told of every message that is new
/// or has changed since. What is written here is sent to the host and shown when the host says it is stored.
@MainActor
@Observable
public final class AgentChat {
    public let workspace: String
    /// The agent's folder, as a path in the workspace.
    public let path: String
    /// The part of the conversation that has been loaded, oldest first.
    public private(set) var messages: [ChatMessage] = []
    /// Whether the host may have messages from before the first one here.
    public private(set) var hasEarlier = false
    /// Whether the host has been asked for the conversation and has answered.
    public private(set) var isLoaded = false
    /// What is being written.
    public var draft = ""
    /// Why the last message wasn't sent. Nil once one is.
    public private(set) var failure: String?

    @ObservationIgnored private let session: any Session
    /// Goes up with each load, so an answer to an earlier one is dropped.
    @ObservationIgnored private var loads = 0
    /// What the host reported while a load was out. The answer may have been made before any of it.
    @ObservationIgnored private var arrived: [ChatMessage]?

    public init(workspace: String, path: String, session: any Session) {
        self.workspace = workspace
        self.path = path
        self.session = session
    }

    /// The key a conversation is kept under: the same as `AgentInfo.id`.
    static func id(workspace: String, path: String) -> String {
        "\(workspace)/\(path)"
    }

    /// The agent as its host lists it. Nil when no session has ever spoken for the folder.
    public var agent: AgentInfo? {
        session.agents.first { $0.workspace == workspace && $0.path == path }
    }

    /// Whether the agent's host can be asked anything right now.
    public var isReachable: Bool {
        session.status == .attached
    }

    /// Whether a session is there to read what is written.
    public var isRunning: Bool {
        isReachable && agent?.isRunning == true
    }

    /// A few words on what the session is doing, while it is doing something.
    public var activity: String? {
        isRunning ? agent?.activity : nil
    }

    /// The answers on offer: the newest message's, while nothing has been said since.
    public var choices: [String] {
        guard let last = messages.last, last.author == .agent, last.approval == nil else { return [] }
        return last.choices
    }

    // MARK: Reading

    /// Asks the host for the newest part of the conversation, which replaces what was here.
    public func load() async {
        loads += 1
        let load = loads
        arrived = []
        let history: [ChatMessage]
        do {
            history = try await session.history(of: path, in: workspace, before: nil, limit: Self.pageSize)
        } catch HostError.noSuchAgent {
            // A folder that says it is an agent's, where no session has yet spoken.
            history = []
        } catch {
            if load == loads { arrived = nil }
            return
        }
        guard load == loads else { return }
        messages = history
        hasEarlier = history.count >= Self.pageSize
        // An event can overtake the answer, so what came in the meantime goes on top of it.
        for message in arrived ?? [] { place(message) }
        arrived = nil
        isLoaded = true
    }

    /// Asks the host for the messages before the first one here.
    public func loadEarlier() async {
        guard hasEarlier, let first = messages.first else { return }
        let load = loads
        guard let earlier = try? await session.history(of: path, in: workspace, before: first.id, limit: Self.pageSize),
              load == loads else { return }
        hasEarlier = earlier.count >= Self.pageSize
        messages.insert(contentsOf: earlier.filter { message in !messages.contains { $0.id == message.id } }, at: 0)
    }

    /// Takes a message the host reported: a new one, or a newer version of one that is here.
    func note(_ message: ChatMessage) {
        arrived?.append(message)
        place(message)
    }

    private func place(_ message: ChatMessage) {
        if let place = messages.firstIndex(where: { $0.id == message.id }) {
            messages[place] = message
        } else {
            messages.append(message)
        }
    }

    // MARK: Writing

    /// Sends what is being written. It stays in the field when it couldn't be sent.
    public func sendDraft() async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft = ""
        let wasSent = await send(text)
        if !wasSent, draft.isEmpty {
            draft = text
        }
    }

    /// Writes to the agent. The message shows once the host has it.
    @discardableResult
    public func send(_ text: String) async -> Bool {
        do {
            // The same message also comes as an event. It replaces this one, so it shows once.
            note(try await session.say(text, to: path, in: workspace))
            failure = nil
            return true
        } catch HostError.agentNotRunning, HostError.noSuchAgent {
            failure = "No session is running to read that."
        } catch is SessionError {
            failure = "The Mac this agent is on can’t be reached."
        } catch {
            failure = "That couldn’t be sent."
        }
        return false
    }

    /// Answers an approval. The message changes when the host reports what was decided.
    public func decide(_ message: ChatMessage, allow: Bool) async {
        try? await session.decide(message.id, allow: allow, for: path, in: workspace)
    }

    /// How many messages are asked for at a time.
    static let pageSize = 50
}
