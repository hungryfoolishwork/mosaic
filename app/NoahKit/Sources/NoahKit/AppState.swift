#if os(iOS)
import UIKit
#endif
import Foundation
import NoahCore
import NoahProtocol
import PaneKit

@MainActor
@Observable
public final class AppState {

    public var router = Router()

    /// The window's workspaces, tabs and panes.
    public let panes: PaneStore<Route>

    /// The folders behind the open workspaces, by workspace ID. A workspace whose host can't be reached
    /// keeps its entry, so it is still listed, and reads from it fail until the host is back.
    public private(set) var workspaces: [String: WorkspaceFiles] = [:]

    /// This device's session with its own host, which has the folders on this device. On a Mac that is the
    /// host program, which is there whether or not this app is. On a phone, and in tests and previews, it is
    /// a host inside this process.
    public let session: HostSession

    /// The workspaces that were closed on this device's host, most recent first.
    public var recentWorkspaces: [WorkspaceInfo] { session.recents }

    /// Whether the picker for a new workspace's folder is showing.
    public var isChoosingWorkspace = false

    /// How Markdown files look when they are laid out for reading.
    public var markdownTheme: MarkdownTheme {
        didSet { defaults?.set(markdownTheme.id, forKey: Self.themeKey) }
    }

    /// The viewer the user chose for files of a type, by the type's ID. A type that isn't listed is shown by
    /// the viewer that suits it best.
    public var viewerChoices: [String: String] {
        didSet { defaults?.set(viewerChoices, forKey: Self.viewersKey) }
    }

    /// Which stream has the sound, and when streams are found again.
    let streams = StreamControls()

    /// The name the prompt for a new file or folder last turned down. It counts while the prompt it came back
    /// in is showing, and is left behind when that prompt goes.
    var newItemRefusal: NewItemRefusal?

    /// A folder that was just made, until the list in the pane it was made from has selected it.
    var newFolder: NewFolder?

    /// The files made with New File since launch, by workspace ID. Each is shown as text whatever viewer its
    /// type has, so it can be typed into: a new Markdown file would otherwise open as an empty page to read.
    /// Choosing a viewer for one takes it out. Nothing of this is saved, so the next launch shows the file as
    /// any other of its type.
    var newFiles: [String: Set<String>] = [:]

    /// The devices paired with this device's own host, which may attach to it from elsewhere.
    public private(set) var pairedDevices: [PairedDevice] = []

    /// Every folder this device's own host keeps an agent for, in an open workspace or not.
    public private(set) var agentFolders: [AgentFolder] = []

    /// The hosts on other devices that this one is paired with. Their workspaces are listed with its own.
    public private(set) var hosts: [KnownHost]

    /// What was open when the app last quit.
    public convenience init() {
        #if os(macOS)
        self.init(restoringFrom: Self.launchDefaults, home: .socket(NoahPaths.hostSocket))
        #else
        self.init(restoringFrom: .standard, home: .inProcess(layouts: LayoutStore(directory: NoahPaths.layouts)))
        #endif
    }

    /// What was last saved to `defaults`, which changes are then saved back to.
    convenience init(restoringFrom defaults: UserDefaults, home: Home = .inProcess(), remote: RemoteHosts = .iroh) {
        func restored<Value: Decodable>(_ type: Value.Type, forKey key: String) -> Value? {
            defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) }
        }
        // A build from before there was a host kept the open folders itself. They are this device's own.
        let earlier = (restored([WorkspaceFolder].self, forKey: Self.foldersKey) ?? []).map { folder in
            let info = WorkspaceInfo(id: folder.id, name: folder.name, location: folder.url.path(percentEncoded: false))
            return (folder.id, KnownWorkspace(host: HostLink.homeID, info: info))
        }
        self.init(
            panes: restored(PaneState<Route>.self, forKey: Self.panesKey) ?? PaneState(),
            known: restored([String: KnownWorkspace].self, forKey: Self.knownKey) ?? Dictionary(uniqueKeysWithValues: earlier),
            hosts: restored([KnownHost].self, forKey: Self.hostsKey) ?? [],
            titleBarParts: restored(PaneTitleBarParts.self, forKey: Self.titleBarKey) ?? PaneTitleBarParts(),
            defaults: defaults, home: home, remote: remote
        )
    }

    /// - Parameters:
    ///   - state: A saved layout. Workspaces in it that aren't among `known` are dropped.
    ///   - known: The workspaces this device was showing, and the host each belongs to. They are listed
    ///     until their host says otherwise.
    ///   - hosts: The hosts on other devices that this one is paired with.
    ///   - titleBarParts: Which parts of a pane's title bar show. Everything, unless some were hidden.
    ///   - defaults: Where changes are saved for the next launch. Nil saves nothing.
    ///   - home: Where this device's own host is.
    ///   - remote: How hosts on other devices are reached.
    init(
        panes state: PaneState<Route> = PaneState(), known: [String: KnownWorkspace] = [:], hosts: [KnownHost] = [],
        titleBarParts: PaneTitleBarParts = PaneTitleBarParts(), defaults: UserDefaults?, home: Home = .inProcess(),
        remote: RemoteHosts = .iroh
    ) {
        var configuration = PaneConfiguration()
        configuration.palettePlaceholder = "Search"
        configuration.frostsBackground = true
        // Workspaces are folders the user opens, so there is none to fall back on.
        configuration.defaultWorkspaceID = nil

        // A workspace is kept while its host is one this device still knows, whether or not it can be reached.
        let known = known.filter { entry in
            entry.value.host == HostLink.homeID || hosts.contains { $0.id == entry.value.host }
        }
        var state = state
        state.workspaces.removeAll { known[$0.id] == nil }
        if !state.workspaces.contains(where: { $0.id == state.selectedWorkspaceID }) {
            state.selectedWorkspaceID = state.workspaces.first?.id
        }

        self.panes = PaneStore(state: state, configuration: configuration, titleBarParts: titleBarParts)
        self.defaults = defaults
        self.known = known.filter { entry in state.workspaces.contains { $0.id == entry.key } }
        self.hosts = hosts
        self.remote = remote
        self.markdownTheme = .named(defaults?.string(forKey: Self.themeKey))
        self.viewerChoices = Self.restoredViewerChoices(from: defaults)

        let session = HostSession(deviceName: Self.deviceName)
        self.session = session
        let dial: @Sendable () async throws -> any Transport
        switch home {
        case .inProcess(let layouts):
            // `UserDefaults` is safe to use from anywhere, and isn't marked as such.
            nonisolated(unsafe) let shared = defaults
            let host = WorkspaceHost(name: Self.deviceName, defaults: shared, layouts: layouts)
            self.localHost = host
            dial = {
                let (client, server) = PipeTransport.pair()
                Task { await HostConnection.serve(server, host: host, role: .owner) }
                return client
            }
        case .shared(let host):
            self.localHost = host
            dial = {
                let (client, server) = PipeTransport.pair()
                Task { await HostConnection.serve(server, host: host, role: .owner) }
                return client
            }
        case .socket(let path):
            self.localHost = nil
            dial = { try await SocketTransport.connect(to: path) }
        }

        // A host in this process, or on this Mac, is back within moments when it is back at all.
        let link = HostLink(id: HostLink.homeID, session: session, mirrors: nil, longestWait: .seconds(2), dial: dial)
        self.home = link
        add(link)
        for host in hosts {
            add(self.link(to: host))
        }

        // Every change to the layout is looked at, wherever it was made from. Changes made together, as one
        // command makes them, arrive as one.
        let panes = panes
        tasks.append(Task { [weak self] in
            for await _ in Observations({ panes.state }) {
                self?.panesChanged()
            }
        })
    }

    isolated deinit {
        for task in tasks { task.cancel() }
        for link in links.values { link.stop() }
    }

    // MARK: Hosts

    /// Where this device's own host is.
    enum Home {
        /// In this process, keeping its layouts in `layouts`, or in memory when that is nil. Its folders are
        /// kept in the same defaults as everything else.
        case inProcess(layouts: LayoutStore? = nil)
        /// A host made elsewhere in this process, which more than one window can then attach to.
        case shared(WorkspaceHost)
        /// The host program on this Mac, listening on the socket at a path.
        case socket(String)
    }

    /// A workspace this device was showing: enough to list it before its host has been heard from.
    struct KnownWorkspace: Hashable, Codable {
        /// The ID of the host it belongs to.
        var host: String
        var info: WorkspaceInfo
    }

    /// Whether this device's own host has been heard from since launch.
    public var isReady: Bool { home.hasAttached }

    /// Returns once this device's own host has said what is open. It never does while no host can be reached.
    public func ready() async {
        await wait { [home] in home.hasAttached }
    }

    /// The host a workspace belongs to.
    private func link(for workspace: String) -> HostLink? {
        known[workspace].flatMap { links[$0.host] }
    }

    /// A link to a host on another device. A sleeping Mac isn't dialed more than twice a minute.
    private func link(to host: KnownHost) -> HostLink {
        let remote = remote
        return HostLink(
            id: host.id, session: HostSession(deviceName: Self.deviceName),
            mirrors: remote.mirrors.appending(path: host.id, directoryHint: .isDirectory), longestWait: .seconds(30)
        ) {
            try await remote.dial(host.id)
        }
    }

    /// Takes on a host: lists what this device was showing of it, until it says what is open now, and starts
    /// attaching to it.
    private func add(_ link: HostLink) {
        links[link.id] = link
        for (id, workspace) in known where workspace.host == link.id && workspaces[id] == nil {
            workspaces[id] = WorkspaceFiles(info: workspace.info, session: link.session, mirror: link.mirror(for: id))
        }
        link.adopt = { [weak self] workspace, data in
            self?.adopt(data, for: workspace)
        }
        let session = link.session
        link.listening = Task { [weak self, weak link] in
            for await event in session.events {
                guard let self, let link else { return }
                self.handle(event, from: link)
            }
        }
        attach(link)
    }

    /// Keeps a host attached, dialing again whenever the connection is lost, until the link is paused.
    private func attach(_ link: HostLink) {
        guard link.attaching == nil else { return }
        let session = link.session
        link.attaching = Task { [weak self, weak link, longestWait = link.longestWait, dial = link.dial] in
            await session.stayAttached(longestWait: longestWait, dial: dial) { welcome in
                guard let self, let link else { return }
                self.attached(welcome, to: link)
            }
        }
    }

    /// Whether a host on another device can be reached right now.
    public func isAttached(_ host: KnownHost) -> Bool {
        links[host.id]?.session.status == .attached
    }

    /// Whether a workspace's host can be reached right now. Its files can't be listed or read while it can't.
    public func isAvailable(_ workspace: String) -> Bool {
        link(for: workspace)?.session.status == .attached
    }

    /// Spends a pairing code a host made, and attaches to that host from now on. Its workspaces are listed
    /// with this device's own.
    @discardableResult
    public func pair(_ code: PairingCode) async throws -> KnownHost {
        guard KnownHost.isValid(id: code.hostID), let name = try await remote.pair(code, Self.deviceName) else {
            throw PairingError.refused
        }
        let host = KnownHost(id: code.hostID, name: name)
        if let index = hosts.firstIndex(where: { $0.id == host.id }) {
            hosts[index] = host
        } else {
            hosts.append(host)
        }
        save(hosts, forKey: Self.hostsKey)
        if let link = links[host.id] {
            attach(link)
        } else {
            add(link(to: host))
        }
        return host
    }

    /// Stops attaching to a host on another device. Its workspaces leave the window and the copies of its
    /// files are deleted. The host still lists this device until it is removed there.
    public func forget(_ host: KnownHost) {
        guard host.id != HostLink.homeID, let link = links[host.id] else { return }
        link.stop()
        link.session.detach()
        links[host.id] = nil
        hosts.removeAll { $0.id == host.id }
        for (id, workspace) in known where workspace.host == host.id {
            remove(id)
        }
        if let mirrors = link.mirrors {
            try? FileManager.default.removeItem(at: mirrors)
        }
        save(hosts, forKey: Self.hostsKey)
        save(known, forKey: Self.knownKey)
        checkWaiters()
    }

    /// Attaches again to the hosts on other devices, when the app comes back to the screen.
    public func resumeHosts() {
        for host in hosts {
            links[host.id].map(attach)
        }
    }

    /// Lets go of the hosts on other devices, when the app leaves the screen. The system would drop the
    /// connections soon after anyway, and this way the window says so.
    public func pauseHosts() {
        for host in hosts {
            links[host.id]?.pause()
        }
    }

    /// Takes a workspace out of the window. Nothing is asked of its host.
    private func remove(_ id: String) {
        known[id] = nil
        workspaces[id] = nil
        settled[id] = nil
        newFiles[id] = nil
        chats = chats.filter { $0.value.workspace != id }
        panes.removeWorkspace(id)
    }

    /// The host's snapshot, taken straight after attaching.
    private func attached(_ welcome: Welcome, to link: HostLink) {
        link.hasAttached = true
        reconcile(welcome.workspaces, from: link)
        link.layouts.reset(to: welcome.layouts)
        // Whatever this device had listed came from an earlier attachment, or from none.
        for (id, files) in workspaces where known[id]?.host == link.id {
            files.noteChanges(in: [], rescan: true)
        }
        // What came between the snapshot and now follows it, in the order it came.
        let early = link.early
        link.early = []
        for event in early { handle(event, from: link) }
        // A conversation may have gone on while this device was away.
        for chat in chats.values where known[chat.workspace]?.host == link.id {
            Task { await chat.load() }
        }
        // Offers what the host has no layout for, and what changed here while it couldn't be reached.
        panesChanged()
        checkWaiters()
        // Only a host's owner is told who is paired with it, and this device owns only its own.
        if link === home {
            Task { [weak self, session = link.session] in
                guard let devices = try? await session.devices() else { return }
                self?.pairedDevices = devices
            }
            Task { [weak self, session = link.session] in
                guard let folders = try? await session.agentFolders() else { return }
                self?.agentFolders = folders
            }
        }
    }

    private func handle(_ event: Event, from link: HostLink) {
        // An event can be read before the snapshot it follows has been taken in. It waits for that.
        guard link.session.status == .attached else {
            link.early.append(event)
            return
        }
        switch event {
        case .workspaces(let infos):
            reconcile(infos, from: link)
        case .changed(let workspace, let folders, let rescan):
            workspaces[workspace]?.noteChanges(in: Set(folders), rescan: rescan)
        case .layout(let workspace, let layout):
            link.layouts.note(layout, for: workspace)
        case .recents:
            // The session keeps these itself.
            break
        case .devices(let devices):
            pairedDevices = devices
        case .agents:
            // The session keeps these itself.
            break
        case .message(let workspace, let path, let message):
            // A workspace is one host's, and only that host speaks for the agents in it.
            guard known[workspace]?.host == link.id else { break }
            chats[AgentChat.id(workspace: workspace, path: path)]?.note(message)
        case .agentFolders(let folders):
            // Only a host's owner is sent these, and this device owns only its own.
            if link === home { agentFolders = folders }
        }
        checkWaiters()
    }

    /// Makes the window's workspaces match what a host says it has open. Only that host's are touched.
    private func reconcile(_ infos: [WorkspaceInfo], from link: HostLink) {
        let open = Set(infos.map(\.id))
        for (id, workspace) in known where workspace.host == link.id && !open.contains(id) {
            remove(id)
        }
        for info in infos {
            // An ID that another host's workspace already has stays that host's.
            if let owner = known[info.id], owner.host != link.id { continue }
            known[info.id] = KnownWorkspace(host: link.id, info: info)
            if let files = workspaces[info.id] {
                files.update(info)
            } else {
                workspaces[info.id] = WorkspaceFiles(info: info, session: link.session, mirror: link.mirror(for: info.id))
            }
            // It arrives empty. Whoever opened it gives it a first tab, and everyone else is shown that one.
            if !panes.workspaces.contains(where: { $0.id == info.id }) {
                panes.addWorkspace(info.id, select: false)
            }
        }
        link.layouts.keep(only: open)
        save(known, forKey: Self.knownKey)
    }

    // MARK: Workspaces

    /// The folder behind the workspace that is showing.
    public var workspace: WorkspaceFiles? {
        panes.state.selectedWorkspaceID.flatMap { workspaces[$0] }
    }

    /// Opens a folder on this device as a workspace and shows what is in it. A folder that is already open is
    /// switched to. Returns the workspace's ID, or nil when the host didn't open it.
    @discardableResult
    public func openWorkspace(at picked: URL) async -> String? {
        let opened: WorkspaceInfo?
        if let localHost {
            await ready()
            // Access to a folder from the picker comes with the picker's own URL, which a host in this
            // process can be handed as it is.
            opened = try? await localHost.open(picked)
        } else {
            opened = try? await session.open(picked.standardizedFileURL.path(percentEncoded: false))
        }
        guard let opened else { return nil }
        await show(opened.id)
        return opened.id
    }

    /// Opens a recently closed workspace again.
    public func reopenWorkspace(_ workspace: WorkspaceInfo) async {
        guard let opened = try? await session.reopen(workspace.id) else { return }
        await show(opened.id)
    }

    /// Closes a workspace and its tabs, for every device showing it. Nothing on disk changes. Without an ID,
    /// closes the one that is showing.
    public func closeWorkspace(_ id: String? = nil) async {
        guard let id = id ?? panes.state.selectedWorkspaceID, let link = link(for: id) else { return }
        let session = link.session
        guard (try? await session.close(id)) != nil else { return }
        // The window follows what the host reports. That comes in events, after the answer or before it.
        await wait { [weak self] in
            (self?.workspaces[id] == nil && session.recents.contains { $0.id == id }) || session.status != .attached
        }
    }

    /// Switches to a workspace this device's host has just opened, and gives it something to show when it
    /// has nothing.
    private func show(_ id: String) async {
        let session = session
        await wait { [weak self] in
            (self?.workspaces[id] != nil && !session.recents.contains { $0.id == id }) || session.status != .attached
        }
        guard workspaces[id] != nil else { return }
        panes.selectWorkspace(id)
        if panes.workspace?.id == id, panes.workspace?.tabs.isEmpty == true {
            panes.open(.folder(WorkspacePath.root))
        }
    }

    /// Returns once `condition` holds. It is looked at again after everything a host reports.
    private func wait(until condition: @escaping @MainActor () -> Bool) async {
        guard !condition() else { return }
        await withCheckedContinuation { continuation in
            waiters.append((condition, continuation))
        }
    }

    private func checkWaiters() {
        let waiting = waiters
        waiters = []
        for waiter in waiting {
            if waiter.condition() {
                waiter.continuation.resume()
            } else {
                waiters.append(waiter)
            }
        }
    }

    // MARK: Agents

    /// The agents a workspace's host lists in it: every folder a session speaks for, or has spoken for.
    public func agents(in workspace: String) -> [AgentInfo] {
        link(for: workspace)?.session.agents.filter { $0.workspace == workspace } ?? []
    }

    /// The conversation with the agent in a folder, which stays the same one for as long as its workspace is
    /// showing. Nil for a workspace that isn't.
    public func chat(at path: String, in workspace: String) -> AgentChat? {
        let id = AgentChat.id(workspace: workspace, path: path)
        if let chat = chats[id] { return chat }
        guard let link = link(for: workspace) else { return nil }
        let chat = AgentChat(workspace: workspace, path: path, session: link.session)
        chats[id] = chat
        Task { await chat.load() }
        return chat
    }

    /// The folder of the agent to talk to from a route, in the workspace that is showing: the nearest folder
    /// at or above what the route shows that has an agent, running or not. A folder has one when a session
    /// has spoken for it, or when it holds an `AGENTS.md` and so could have one.
    public func agentFolder(for route: Route) -> String? {
        if case .agent(let folder) = route { return folder }
        guard let files = workspace, var folder = route.workspacePath else { return nil }
        if case .file = route { folder = WorkspacePath.parent(of: folder) ?? WorkspacePath.root }
        let agents = agents(in: files.id)
        // Sessions run on Macs, so a folder on a phone or a tablet is no agent's whatever it holds.
        let hostsSessions = Self.isMac || known[files.id]?.host != HostLink.homeID
        while true {
            if agents.contains(where: { $0.path == folder }) { return folder }
            if hostsSessions, files.holdsAgentFile(in: folder) { return folder }
            guard let parent = WorkspacePath.parent(of: folder) else { return nil }
            folder = parent
        }
    }

    /// The folders of the agents that can be talked to from wherever the focus is, in the workspace that is
    /// showing: the one for what a route shows, when it has one, then every one the host lists, those with a
    /// session running before those without.
    public func agentFolders(from route: Route?) -> [String] {
        guard let files = workspace else { return [] }
        let listed = agents(in: files.id)
        let folders = [route.flatMap(agentFolder)].compactMap { $0 }
            + listed.filter(\.isRunning).map(\.path) + listed.filter { !$0.isRunning }.map(\.path)
        var seen = Set<String>()
        return folders.filter { seen.insert($0).inserted }
    }

    /// What the agent in a folder is called: its folder's name, as a name is written.
    public func agentName(in folder: String) -> String {
        Self.agentName(for: folder.isEmpty ? workspace?.name ?? "Agent" : WorkspacePath.name(of: folder))
    }

    /// A folder's name as an agent's name is written, with a capital.
    static func agentName(for folder: String) -> String {
        folder.prefix(1).uppercased() + folder.dropFirst()
    }

    /// Forgets the agent this device's host keeps for a folder, and deletes its conversation. The folder is
    /// left as it is. The host refuses while a session is running there, and the list stays as it was.
    public func forgetAgent(_ agent: AgentFolder) async {
        try? await session.forgetAgent(in: agent.path)
    }

    /// Shows the conversation with a folder's agent, floating over the tab's other panes. One that is already
    /// in the tab is brought forward instead.
    public func talkToAgent(in folder: String) {
        let route = Route.agent(folder)
        if let open = panes.tab?.panes.first(where: { $0.route == route }) {
            panes.focus(open.id)
            return
        }
        // An empty pane is filled. Anything else keeps what it shows, and the conversation goes over it.
        guard panes.focusedPane?.isEmpty == false else {
            panes.open(route)
            return
        }
        panes.open(route, in: .split(.right))
        // A pane that is alone in its tab can't float, so there the conversation stays as the split.
        if panes.focusedPane?.route == route {
            panes.toggleFloating()
        }
    }

    private static var isMac: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }

    // MARK: Layout

    /// Called whenever the pane layout changes. What changed in how a workspace is arranged is offered to
    /// its host, for every other device showing it, and the layout is saved for this one.
    func panesChanged() {
        for workspace in panes.state.workspaces {
            // What is rearranged while the host can't be reached is offered when it is back, as long as
            // nobody else rearranged the workspace in the meantime.
            guard let link = link(for: workspace.id), link.session.status == .attached else { continue }
            let shared = workspace.shared
            guard shared != settled[workspace.id] else { continue }
            // A workspace nobody has arranged isn't claimed, with nothing, by a device that merely sees it.
            if shared.tabs.isEmpty, link.layouts.revision(of: workspace.id) == 0 { continue }
            guard let data = try? JSONEncoder().encode(shared) else { continue }
            settled[workspace.id] = shared
            link.layouts.offer(data, for: workspace.id)
        }
        savePanes()
    }

    /// Takes a workspace's arrangement from its host. Which tab is selected here, which pane has focus and
    /// the rest of how this device was looking at it stay as they were.
    private func adopt(_ data: Data, for id: String) {
        guard let arrangement = try? JSONDecoder().decode(Workspace<Route>.self, from: data),
              let index = panes.state.workspaces.firstIndex(where: { $0.id == id }) else { return }
        panes.state.workspaces[index].adopt(arrangement)
        // Recorded as a value, so the change this makes to the layout isn't offered straight back.
        settled[id] = panes.state.workspaces[index].shared
    }

    // MARK: Persistence

    /// Saves the pane layout shortly after it stops changing, so the window comes back as it was left. What is
    /// saved is this device's own: what it was looking at, and the arrangement to show until the host answers.
    public func savePanes() {
        guard defaults != nil else { return }
        saveDebouncer.run { [weak self] in
            self?.savePanesNow()
        }
    }

    func savePanesNow() {
        save(panes.state, forKey: Self.panesKey)
    }

    /// Saves which parts of a pane's title bar show, so the choice made from the bar's menu outlasts the launch.
    public func saveTitleBarParts() {
        save(panes.titleBarParts, forKey: Self.titleBarKey)
    }

    /// The saved choices of viewer. Showing Markdown as written used to be a setting of its own, and is read
    /// as the choice it now is when nothing newer was saved.
    private static func restoredViewerChoices(from defaults: UserDefaults?) -> [String: String] {
        if let saved = defaults?.dictionary(forKey: viewersKey) as? [String: String] {
            return saved
        }
        return defaults?.bool(forKey: sourceKey) == true ? [FileType.markdown.id: "text"] : [:]
    }

    private func save(_ value: some Encodable, forKey key: String) {
        guard let defaults, let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: key)
    }

    /// What this device calls itself to a host.
    static var deviceName: String {
        #if os(macOS)
        Host.current().localizedName ?? "Mac"
        #else
        UIDevice.current.name
        #endif
    }

    #if os(macOS)
    /// Where the app keeps its own settings. Launched with `NOAH_SUPPORT` set, to try a host that isn't the
    /// real one, it keeps them apart from the real ones too.
    private static var launchDefaults: UserDefaults {
        guard NoahPaths.isTrial else { return .standard }
        return UserDefaults(suiteName: NoahPaths.defaultsSuite + ".app") ?? .standard
    }
    #endif

    private static let panesKey = "panes.state"
    private static let titleBarKey = "panes.titleBar"
    /// Where a build from before there was a host kept the open folders. The host keeps them there now.
    private static let foldersKey = "workspaces.open"
    private static let knownKey = "workspaces.known"
    private static let hostsKey = "hosts.known"
    private static let themeKey = "markdown.theme"
    private static let viewersKey = "viewers.choices"
    private static let sourceKey = "markdown.showsSource"
    private let defaults: UserDefaults?
    private let saveDebouncer = Debouncer(delay: .milliseconds(500))

    /// The host in this process, when this device's own host is.
    @ObservationIgnored private let localHost: WorkspaceHost?
    @ObservationIgnored private let home: HostLink
    @ObservationIgnored private let remote: RemoteHosts
    /// Every host this device is attached to, or trying to be, by ID.
    @ObservationIgnored private var links: [String: HostLink] = [:]
    /// The workspaces being shown and the host each belongs to, by workspace ID. Saved, so they are listed at
    /// the next launch before any host has answered.
    @ObservationIgnored private var known: [String: KnownWorkspace]
    /// Each workspace's arrangement as it was last offered to its host or adopted from it.
    @ObservationIgnored private var settled: [String: Workspace<Route>] = [:]
    /// The conversations with agents that panes have asked for, by `AgentChat.id`.
    @ObservationIgnored private var chats: [String: AgentChat] = [:]
    @ObservationIgnored private var waiters: [(condition: @MainActor () -> Bool, continuation: CheckedContinuation<Void, Never>)] = []
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
}

/// One host this device attaches to: the session with it, and its workspaces' layouts kept in step.
@MainActor
final class HostLink {
    /// This device's own host.
    static let homeID = "local"

    let id: String
    let session: HostSession
    let layouts: LayoutSync
    /// Where copies of this host's files are kept, a folder for each workspace. Nil for this device's own.
    let mirrors: URL?
    /// The longest wait between two tries at reaching the host.
    let longestWait: Duration
    let dial: @Sendable () async throws -> any Transport
    /// Reads what the host reports, for as long as the link lasts.
    var listening: Task<Void, Never>?
    /// Keeps the host attached. Nil while the link is paused.
    var attaching: Task<Void, Never>?
    /// Whether the host has been heard from since launch.
    var hasAttached = false
    /// Events that were read before the snapshot they follow was taken in.
    var early: [Event] = []
    /// Takes a layout the host has for a workspace.
    var adopt: ((_ workspace: String, _ data: Data) -> Void)? {
        get { relay.adopt }
        set { relay.adopt = newValue }
    }

    private let relay: Relay

    private final class Relay {
        var adopt: ((String, Data) -> Void)?
    }

    init(
        id: String, session: HostSession, mirrors: URL?, longestWait: Duration,
        dial: @escaping @Sendable () async throws -> any Transport
    ) {
        let relay = Relay()
        self.id = id
        self.session = session
        self.mirrors = mirrors
        self.longestWait = longestWait
        self.dial = dial
        self.relay = relay
        self.layouts = LayoutSync(session: session) { workspace, data in
            relay.adopt?(workspace, data)
        }
    }

    /// Where copies of a workspace's files are kept. The workspace's ID is the host's to choose, so it is
    /// made safe to be a folder's name.
    func mirror(for workspace: String) -> FileMirror? {
        guard let mirrors, let name = workspace.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return nil }
        return FileMirror(root: mirrors.appending(path: name, directoryHint: .isDirectory))
    }

    /// Stops keeping the host attached. Ending the task ends the attachment.
    func pause() {
        attaching?.cancel()
        attaching = nil
    }

    /// Ends the link for good.
    func stop() {
        pause()
        listening?.cancel()
        listening = nil
    }
}

extension AppState {

    /// A window arranged like the design mocks: three tabs, the first split three ways, over a folder of
    /// sample files. Nothing is saved.
    public static var preview: AppState {
        let state = AppState(defaults: nil)
        Task { await state.showSample() }
        return state
    }

    /// `preview`, once its sample workspace is open and arranged.
    static func makePreview() async -> AppState {
        let state = AppState(defaults: nil)
        await state.showSample()
        return state
    }

    private func showSample() async {
        await openWorkspace(at: SampleWorkspace.make())
        let folder = "Books/World Brain"
        panes.open(.file("\(folder)/Forward.md"))
        panes.open(.folder(folder))
        panes.open(.file("\(folder)/Forward.md"))
        panes.open(.file("\(folder)/Chapter 1.md"), in: .split(.down))
        panes.open(.file("\(folder)/Chapter 2.md"), in: .split(.right))
        panes.focusNeighbor(.left)
        let first = panes.tab?.id
        panes.open(.file("\(folder)/Chapter 11.md"), in: .newTab)
        panes.open(.file("\(folder)/Chapter 21.md"), in: .newTab)
        if let first {
            panes.selectTab(first)
        }
    }
}
