import Foundation
import NoahCore
import NoahProtocol
import PaneKit
import Testing

@testable import NoahKit

/// A session's helper, as a host sees one: it takes the folder's seat and keeps what it is sent.
private final class Helper: Sendable {
    private actor Heard {
        var delivered: [String] = []
        var verdicts: [String] = []

        func take(_ down: AgentDown) {
            switch down {
            case .deliver(let message, let from): delivered.append("\(from): \(message.text)")
            case .verdict(let id, let allow): verdicts.append("\(id) \(allow ? "allow" : "deny")")
            default: break
            }
        }
    }

    private let heard: Heard
    /// Made once: the host tells one link from another by its ID.
    let link: AgentLink

    init() {
        let heard = Heard()
        self.heard = heard
        link = AgentLink { await heard.take($0) }
    }

    var delivered: [String] { get async { await heard.delivered } }
    var verdicts: [String] { get async { await heard.verdicts } }
}

@MainActor
@Suite(.timeLimit(.minutes(1))) struct AgentChatTests {

    /// A folder on a Mac with an agent's folder in it, open as a workspace on that Mac's host.
    struct Office {
        let folder: Scratch
        let host: WorkspaceHost
        let workspace: WorkspaceInfo
        /// The researcher's folder, as the host spells it.
        var researcher: String { ChatStore.key(for: folder.url.appending(path: "researcher")) }

        init() async throws {
            folder = try Scratch()
            try folder.write("# Researcher", to: "researcher/AGENTS.md")
            try folder.write("Notes", to: "researcher/notes.md")
            try folder.write("Read me", to: "readme.md")
            host = WorkspaceHost(name: "Studio")
            workspace = try await host.open(folder.url)
        }
    }

    @Test func theAgentToTalkToIsTheNearestOneAbove() async throws {
        let office = try await Office()
        let mac = AppState(defaults: nil, home: .shared(office.host))
        await mac.ready()
        mac.panes.selectWorkspace(office.workspace.id)

        // A folder that holds an AGENTS.md is an agent's, whether or not a session has ever run there.
        #expect(mac.agentFolder(for: .file("researcher/notes.md")) == "researcher")
        #expect(mac.agentFolder(for: .folder("researcher")) == "researcher")
        #expect(mac.agentFolder(for: .agent("researcher")) == "researcher")
        #expect(mac.agentFolder(for: .file("readme.md")) == nil)
        #expect(mac.agentFolder(for: .settings) == nil)
        #expect(mac.agentName(in: "researcher") == "Researcher")

        // A session started at the top of the workspace is the agent for everything with none nearer.
        let helper = Helper()
        #expect(await office.host.agentConnected(helper.link, folder: ChatStore.key(for: office.folder.url)))
        #expect(await eventually { mac.agents(in: office.workspace.id).map(\.path) == [""] })
        #expect(mac.agentFolder(for: .file("readme.md")) == "")
        #expect(mac.agentFolder(for: .file("researcher/notes.md")) == "researcher")
        #expect(mac.agentName(in: "") == "Workspace")
    }

    @Test func everyAgentCanBeTalkedToFromAnywhere() async throws {
        let office = try await Office()
        try office.folder.write("Sketches", to: "designer/sketch.md")
        let mac = AppState(defaults: nil, home: .shared(office.host))
        await mac.ready()
        mac.panes.selectWorkspace(office.workspace.id)

        // With no session anywhere, the only agent in reach is the one whose folder is being looked at.
        #expect(mac.agentFolders(from: nil).isEmpty)
        #expect(mac.agentFolders(from: .file("readme.md")).isEmpty)
        #expect(mac.agentFolders(from: .file("researcher/notes.md")) == ["researcher"])

        // An agent the host lists is in reach from an empty pane, and from a pane showing something else.
        let designer = Helper(), researcher = Helper()
        let folder = ChatStore.key(for: office.folder.url.appending(path: "designer"))
        #expect(await office.host.agentConnected(designer.link, folder: folder))
        #expect(await office.host.agentConnected(researcher.link, folder: office.researcher))
        #expect(await eventually { mac.agents(in: office.workspace.id).count == 2 })
        #expect(mac.agentFolders(from: nil) == ["designer", "researcher"])
        #expect(mac.agentFolders(from: .file("readme.md")) == ["designer", "researcher"])

        // The one for what is being looked at comes first, and is listed once.
        #expect(mac.agentFolders(from: .file("researcher/notes.md")) == ["researcher", "designer"])

        // One whose session has ended is still listed, after those that are running.
        await office.host.agentDisconnected(designer.link, folder: folder)
        #expect(await eventually { mac.agentFolders(from: nil) == ["researcher", "designer"] })

        // From an empty pane, the conversation fills it.
        mac.talkToAgent(in: "designer")
        #expect(mac.panes.tab?.panes.map(\.route) == [.agent("designer")])
    }

    @Test func theSettingsListEveryAgentTheHostKeeps() async throws {
        let office = try await Office()
        let mac = AppState(defaults: nil, home: .shared(office.host))
        await mac.ready()
        #expect(mac.agentFolders.isEmpty)

        // A session anywhere on the Mac is listed, in a workspace or not.
        let outside = try Scratch()
        let elsewhere = ChatStore.key(for: outside.url)
        let helper = Helper(), other = Helper()
        #expect(await office.host.agentConnected(helper.link, folder: office.researcher))
        #expect(await office.host.agentConnected(other.link, folder: elsewhere))
        #expect(await eventually { Set(mac.agentFolders.map(\.path)) == [office.researcher, elsewhere] })
        #expect(mac.agentFolders.allSatisfy { $0.status() == "Active" })

        // One that is running is kept. Once its session ends it can be forgotten.
        let researcher = try #require(mac.agentFolders.first { $0.path == office.researcher })
        await mac.forgetAgent(researcher)
        #expect(mac.agentFolders.count == 2)
        await office.host.agentDisconnected(helper.link, folder: office.researcher)
        #expect(await eventually { mac.agentFolders.first { $0.path == office.researcher }?.isRunning == false })
        await mac.forgetAgent(researcher)
        #expect(await eventually { mac.agentFolders.map(\.path) == [elsewhere] })
    }

    @Test func anAgentsStatusSaysWhenItWasLastActive() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 9)))
        let agent = { (hoursAgo: Double?, isRunning: Bool) in
            AgentFolder(
                path: "/Users/someone/Office/manager", name: "manager", isRunning: isRunning,
                lastActive: hoursAgo.map { now.addingTimeInterval(-$0 * 3600) }
            )
        }
        #expect(agent(30, true).status(now: now, calendar: calendar) == "Active")
        #expect(agent(nil, false).status(now: now, calendar: calendar) == nil)
        #expect(agent(2, false).status(now: now, calendar: calendar) == "Last active today")
        #expect(agent(12, false).status(now: now, calendar: calendar) == "Last active yesterday")
        // Further back it is the day, and the year too once that has changed.
        let earlier = try #require(agent(24 * 3, false).status(now: now, calendar: calendar))
        #expect(earlier.hasPrefix("Last active ") && earlier.contains("5") && !earlier.contains("2026"))
        #expect(agent(24 * 400, false).status(now: now, calendar: calendar)?.contains("2025") == true)
        #expect(AppState.agentName(for: "manager") == "Manager")
    }

    @Test func aConversationShowsWhatTheHostReports() async throws {
        let office = try await Office()
        let mac = AppState(defaults: nil, home: .shared(office.host))
        await mac.ready()
        let workspace = office.workspace.id
        mac.panes.selectWorkspace(workspace)
        mac.panes.open(.file("researcher/notes.md"))

        // The conversation floats over what was being looked at.
        mac.talkToAgent(in: "researcher")
        let tab = try #require(mac.panes.tab)
        #expect(tab.panes.map(\.route) == [.file("researcher/notes.md"), .agent("researcher")])
        #expect(tab.isFloating(try #require(tab.panes.last).id) && tab.focusedPane?.route == .agent("researcher"))

        // Nothing has been said, and no session is there to say anything to.
        let chat = try #require(mac.chat(at: "researcher", in: workspace))
        #expect(mac.chat(at: "researcher", in: workspace) === chat)
        #expect(await eventually { chat.isLoaded })
        #expect(chat.messages.isEmpty && chat.agent == nil && !chat.isRunning)
        chat.draft = "Anyone there?"
        await chat.sendDraft()
        #expect(chat.failure != nil && chat.draft == "Anyone there?" && chat.messages.isEmpty)

        let helper = Helper()
        #expect(await office.host.agentConnected(helper.link, folder: office.researcher))
        #expect(await eventually { chat.isRunning })

        // What is written shows once the host has it, and shows once.
        await chat.sendDraft()
        #expect(chat.failure == nil && chat.draft.isEmpty)
        #expect(await eventually { chat.activity == "Reading your message" })
        #expect(chat.messages.map(\.text) == ["Anyone there?"])
        #expect(await helper.delivered == ["\(AppState.deviceName): Anyone there?"])

        // The answers an agent offers are there until something is said after them.
        await office.host.agentSaid(ChatMessage(author: .agent, text: "Tea or coffee?", choices: ["Tea", "Coffee"]), folder: office.researcher)
        #expect(await eventually { chat.choices == ["Tea", "Coffee"] })
        await chat.send("Tea")
        #expect(chat.choices.isEmpty && chat.messages.map(\.text) == ["Anyone there?", "Tea or coffee?", "Tea"])

        // A tool the agent asks to use is a message that changes when it is answered.
        await office.host.agentAsked(request: "abcde", tool: "Bash", summary: "Boil the kettle", preview: "kettle on", folder: office.researcher)
        #expect(await eventually { chat.messages.last?.approval?.state == .pending })
        await chat.decide(try #require(chat.messages.last), allow: true)
        #expect(await eventually { chat.messages.last?.approval?.state == .allowed })
        #expect(chat.messages.count == 4)
        #expect(await helper.verdicts == ["abcde allow"])

        // Asking for the conversation again brings it forward, and doesn't open a second.
        mac.panes.focusNeighbor(.left)
        mac.talkToAgent(in: "researcher")
        #expect(mac.panes.tab?.panes.count == 2 && mac.panes.focusedPane?.route == .agent("researcher"))

        // The session ends, and the conversation is still there to read.
        await office.host.agentDisconnected(helper.link, folder: office.researcher)
        #expect(await eventually { !chat.isRunning && chat.agent?.isRunning == false })
        #expect(chat.messages.count == 4)

        await mac.closeWorkspace(workspace)
        #expect(mac.chat(at: "researcher", in: workspace) == nil)
    }

    @Test func aLongConversationIsReadAPageAtATime() async throws {
        let office = try await Office()
        let helper = Helper()
        _ = await office.host.agentConnected(helper.link, folder: office.researcher)
        for number in 1...(AgentChat.pageSize + 5) {
            await office.host.agentSaid(ChatMessage(author: .agent, text: "Message \(number)"), folder: office.researcher)
        }

        let mac = AppState(defaults: nil, home: .shared(office.host))
        await mac.ready()
        let chat = try #require(mac.chat(at: "researcher", in: office.workspace.id))
        #expect(await eventually { chat.isLoaded })
        #expect(chat.messages.count == AgentChat.pageSize && chat.hasEarlier)
        #expect(chat.messages.first?.text == "Message 6" && chat.messages.last?.text == "Message \(AgentChat.pageSize + 5)")

        await chat.loadEarlier()
        #expect(chat.messages.count == AgentChat.pageSize + 5 && !chat.hasEarlier)
        #expect(chat.messages.first?.text == "Message 1")
    }

    @Test func aPhoneAndAMacAreInOneConversation() async throws {
        let office = try await Office()
        let scratch = try Scratch()
        let macs = Macs(mirrors: scratch.url.appending(path: "Mirrors", directoryHint: .isDirectory))
        macs.add("studio1", office.host, name: "Studio")
        let workspace = office.workspace.id

        let mac = AppState(defaults: nil, home: .shared(office.host))
        await mac.ready()
        let phone = AppState(defaults: nil, remote: macs.remote)
        try await phone.pair(PairingCode(hostID: "studio1", hostName: "A Mac", secret: "good"))
        #expect(await eventually { phone.isAvailable(workspace) })
        phone.panes.selectWorkspace(workspace)

        // The phone goes by what the Mac lists, which it has to ask for.
        #expect(await eventually { phone.agentFolder(for: .file("researcher/notes.md")) == "researcher" })
        #expect(phone.agentFolder(for: .file("readme.md")) == nil)

        let helper = Helper()
        #expect(await office.host.agentConnected(helper.link, folder: office.researcher))
        let onPhone = try #require(phone.chat(at: "researcher", in: workspace))
        let onMac = try #require(mac.chat(at: "researcher", in: workspace))
        #expect(await eventually { onPhone.isRunning && onMac.isRunning })

        await onPhone.send("From the phone")
        await onMac.send("From the Mac")
        await office.host.agentSaid(ChatMessage(author: .agent, text: "Hello, both"), folder: office.researcher)
        let all = ["From the phone", "From the Mac", "Hello, both"]
        #expect(await eventually { onPhone.messages.map(\.text) == all && onMac.messages.map(\.text) == all })

        // What is said while the Mac can't be reached is there when it can be again.
        await macs.set("studio1", reachable: false)
        #expect(await eventually { !onPhone.isReachable })
        #expect(!onPhone.isRunning && onPhone.messages.count == 3)
        #expect(await onPhone.send("Into the dark") == false)
        await office.host.agentSaid(ChatMessage(author: .agent, text: "While you were away"), folder: office.researcher)
        await macs.set("studio1", reachable: true)
        #expect(await eventually { onPhone.messages.map(\.text) == all + ["While you were away"] })
        #expect(onPhone.isRunning)

        // Forgetting the Mac takes its workspaces away, and the conversations in them.
        phone.forget(try #require(phone.hosts.first))
        #expect(phone.chat(at: "researcher", in: workspace) == nil)
    }

    @Test func aStretchOfMessagesIsDatedTheWayTheDayIsSaid() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        calendar.locale = Locale(identifier: "en_US")
        func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int) throws -> Date {
            try #require(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour)))
        }
        // A Wednesday evening.
        let now = try date(2026, 12, 2, 20)
        func day(_ date: Date) -> String { AgentChatView.day(of: date, now: now, calendar: calendar) }

        #expect(day(try date(2026, 12, 2, 0)) == "Today")
        // The day is the calendar's, not the last twenty-four hours.
        #expect(day(try date(2026, 12, 1, 23)) == "Yesterday")
        #expect(day(try date(2026, 11, 30, 9)) == "Monday")
        #expect(day(try date(2026, 11, 26, 9)) == "Thursday")
        // A week back is the same weekday as today, so it takes the date.
        #expect(day(try date(2026, 11, 25, 9)) == "Wed, Nov 25")
        #expect(day(try date(2025, 12, 31, 9)) == "Wed, Dec 31, 2025")
    }
}
