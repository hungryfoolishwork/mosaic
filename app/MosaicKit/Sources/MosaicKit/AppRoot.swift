import SwiftUI
import UniformTypeIdentifiers
import MosaicEditor
import MosaicProtocol
import PaneKit

public struct AppRoot: View {
    @Environment(AppState.self) private var state
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var isShowingSettings = false
    #endif
    /// Whether the host has had long enough to answer that its not answering is worth saying.
    @State private var hasWaitedForHost = false
    @Environment(\.scenePhase) private var scenePhase

    public init() {}

    public var body: some View {
        @Bindable var state = state

        panes
        #if os(iOS)
        .sheet(isPresented: $isShowingSettings) {
            NavigationStack {
                SettingsMain()
                    .navigationTitle("Settings")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button.done { isShowingSettings = false }
                        }
                    }
            }
        }
        #endif
        .overlay(alignment: .bottom) {
            if hasWaitedForHost, state.session.status != .attached {
                HostNotice()
            }
        }
        .task {
            // Reading a grammar takes about a second the first time, which the first file opened in the
            // editor would otherwise wait for.
            EditorConfig.warmUp()
        }
        .task {
            try? await Task.sleep(for: .seconds(2))
            hasWaitedForHost = true
        }
        .onChange(of: state.panes.titleBarParts) {
            state.saveTitleBarParts()
        }
        .modifier(PairingPrompt())
        #if os(iOS)
        // The system drops an app's connections soon after it leaves the screen.
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: state.resumeHosts()
            case .background: state.pauseHosts()
            default: break
            }
        }
        #endif
        .fileImporter(isPresented: $state.isChoosingWorkspace, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result {
                Task { await state.openWorkspace(at: url) }
            }
        }
        .fileDialogMessage("Choose a folder to open as a workspace.")
        .fileDialogConfirmationLabel("Open")
    }

    // MARK: Panes

    /// A phone shows one pane at a time. Anything wider gets the window of tabs and split panes.
    @ViewBuilder
    private var panes: some View {
        #if os(iOS)
        if horizontalSizeClass == .compact {
            PanesCompactView(
                state.panes, workspaceLabel: workspaceLabel, workspaceMenu: workspaceMenu,
                workspaceActions: workspaceActions, commands: { commands() + [settingsSection] },
                paneActions: paneActions, tabIcon: FileEntry.tabIcon, starters: starters,
                addWorkspace: { state.isChoosingWorkspace = true }, showSettings: { isShowingSettings = true },
                describe: describe, content: content
            )
        } else {
            window
        }
        #else
        window
        #endif
    }

    private var window: some View {
        #if os(iOS)
        // An iPad has no menu bar until a keyboard is attached, so the switcher's menu and the palette list
        // the settings.
        PanesView(
            state.panes, workspaceLabel: workspaceLabel, workspaceMenu: { workspaceMenu() + [settingsSection] },
            commands: { commands() + [settingsSection] }, tabIcon: FileEntry.tabIcon, describe: describe,
            content: content
        )
        #else
        PanesView(
            state.panes, workspaceLabel: workspaceLabel, workspaceMenu: workspaceMenu, commands: commands,
            tabIcon: FileEntry.tabIcon, describe: describe, content: content
        )
        #endif
    }

    @ViewBuilder
    private func content(_ context: PaneContext<Route>) -> some View {
        switch context.route {
        case .settings:
            SettingsMain()
        case .folder(let path):
            if let files = state.workspace {
                // A pane that goes somewhere else starts over, at the top.
                FolderView(files: files, path: path, context: context)
                    .id(path)
            }
        case .file(let path, let viewer):
            if let files = state.workspace {
                FileView(files: files, path: path, viewer: viewer, context: context)
                    .id(path)
            }
        case .agent(let folder):
            if let files = state.workspace, let chat = state.chat(at: folder, in: files.id) {
                AgentChatView(chat: chat, name: state.agentName(in: folder), context: context)
                    .id(folder)
            }
        case .web(let url):
            BrowserView(url: url, context: context)
        }
    }

    // MARK: Describing routes

    private func workspaceLabel(_ id: String) -> PaneLabel {
        // A workspace whose host can't be reached is still listed, as it was left.
        let icon = state.isAvailable(id) || !hasWaitedForHost ? FileEntry.workspaceIcon : FileEntry.unreachableWorkspaceIcon
        return PaneLabel(state.workspaces[id]?.name ?? id, icon: icon)
    }

    private func describe(_ route: Route) -> PaneDescription<Route> {
        switch route {
        case .settings:
            return PaneDescription("Settings", icon: .symbol("gear"), symbol: "gear")
        case .web(let url):
            // A page goes by what it calls itself once a browser has shown it, and by its site until then.
            let title = url.map { state.pageTitle(for: $0) ?? BrowserAddress.title(for: $0) } ?? "Browser"
            var description = PaneDescription<Route>(title, icon: FileEntry.browserIcon, symbol: "globe")
            // The title bar has the address where a file's would have its breadcrumb.
            description.address = PaneAddress<Route>(
                title: url.map(BrowserAddress.title) ?? "", text: url?.absoluteString ?? "",
                placeholder: BrowserAddress.placeholder
            ) { typed in
                BrowserAddress.url(for: typed).map { .web($0) }
            }
            // A browser that goes to another page is still the same browser, with the same page in it.
            description.contentID = "browser"
            return description
        case .agent(let folder):
            let name = state.agentName(in: folder)
            let icon = FileEntry.chatIcon
            guard let files = state.workspace, !folder.isEmpty else {
                return PaneDescription(name, icon: icon)
            }
            // The trail is the agent's folder and the folders it is in, as for a file in that folder.
            let ancestors = (WorkspacePath.ancestors(of: folder) + [folder]).map { ancestor in
                PaneCrumb(WorkspacePath.name(of: ancestor), icon: FileEntry.folderIcon, route: Route.folder(ancestor)) {
                    menuItems(beside: ancestor, in: files)
                }
            }
            return PaneDescription(name, icon: icon, ancestors: ancestors)
        case .folder(let path), .file(let path, _):
            let isFolder = if case .folder = route { true } else { false }
            let viewer: String? = if case .file(_, let viewer) = route { viewer } else { nil }
            let name = WorkspacePath.name(of: path)
            let missingIcon = isFolder ? FileEntry.missingFolderIcon : FileEntry.missingFileIcon
            let symbol = isFolder ? "folder" : "doc"
            guard let files = state.workspace else {
                return PaneDescription(name, icon: missingIcon, symbol: symbol)
            }

            // What is known of a file once its pane has looked at it: the name it gives itself, and how the
            // viewer showing it wants its pane to look.
            let info = isFolder ? nil : files.info(for: path)
            let shown = info.flatMap { state.shownFile(at: path, info: $0, viewer: viewer) }
            let style = shown?.viewer.paneStyle ?? .standard
            // A dark pane takes the white icons.
            let isProminent = style.colorScheme == .dark
            let type = info?.type ?? FileType(name: name)
            let foundIcon = isFolder
                ? FileEntry.folderIcon(isProminent: isProminent)
                : FileEntry.fileIcon(for: type, isProminent: isProminent)
            let icon = files.exists(path) ? foundIcon : missingIcon
            // The workspace's own folder goes by the workspace's name, and has nothing beside it to list.
            guard !path.isEmpty else {
                return PaneDescription(files.name, icon: icon, symbol: symbol)
            }
            // Each breadcrumb's menu lists what sits beside it, so any level can jump sideways.
            let ancestors = WorkspacePath.ancestors(of: path).map { ancestor in
                PaneCrumb(
                    WorkspacePath.name(of: ancestor), icon: FileEntry.folderIcon(isProminent: isProminent),
                    route: Route.folder(ancestor)
                ) {
                    menuItems(beside: ancestor, in: files)
                }
            }
            var description = PaneDescription(info?.title ?? name, icon: icon, symbol: symbol, ancestors: ancestors) {
                menuItems(beside: path, in: files, showing: isFolder ? nil : route)
            }
            description.colorScheme = style.colorScheme
            description.surface = style.surface
            return description
        }
    }

    /// Everything in the same folder as `path`, itself included. Read from disk as the menu opens.
    ///
    /// - Parameter shown: The route of the pane the menu is for, when that is a file. The file's item is
    ///   that route, with the pane's choice of viewer, so the menu opens on it as the item the pane is
    ///   showing, and choosing it changes nothing.
    private func menuItems(
        beside path: String, in files: WorkspaceFiles, showing shown: Route? = nil
    ) -> [PaneMenuItem<Route>] {
        menuItems(in: WorkspacePath.parent(of: path) ?? WorkspacePath.root, of: files, showing: shown)
    }

    /// A folder's contents as menu items. Folders get a submenu, read when it opens.
    private func menuItems(
        in folder: String, of files: WorkspaceFiles, showing shown: Route? = nil
    ) -> [PaneMenuItem<Route>] {
        (files.entries(in: folder) ?? []).map { entry in
            let isShown = entry.kind != .folder && shown?.workspacePath == entry.path
            var item = PaneMenuItem<Route>(entry.name, icon: entry.icon, route: isShown ? shown : entry.route)
            if entry.kind == .folder {
                item.children = { menuItems(in: entry.path, of: files) }
            }
            return item
        }
    }

    // MARK: Commands

    /// Mosaic's own sections in the command palette. Going up a folder and going to a file by name are listed
    /// with the palette's own ways of getting about, and what is done with workspaces with the workspaces to
    /// switch to. Between them are making a new file or folder, what the focused file can do, the agents, and
    /// what is at the top of the workspace. An empty tab or pane suggests the new file and folder, the agents
    /// and what is at the top. With no workspace open, it suggests opening one.
    private func commands() -> [PaneCommandSection] {
        var sections: [PaneCommandSection] = []
        var workspace = [openWorkspaceCommand]
        if let files = state.workspace {
            let enclosing = state.panes.focusedPane?.route.flatMap(enclosingFolder)
            // A folder on another device can't be searched, so its workspace has no Go to File.
            sections.append(PaneCommandSection(PaneCommandSection.navigationTitle, commands: [PaneCommand(
                id: "folder.enclosing", title: "Go to Enclosing Folder",
                shortcut: KeyboardShortcut(.upArrow, modifiers: .command), isEnabled: enclosing != nil,
                action: { if let enclosing { state.panes.open(enclosing) } }
            )] + [state.goToFileCommand].compactMap { $0 }))
            // A folder on another device can't be written to yet, so its workspace lists neither command.
            let new = state.newItemCommands
            if !new.isEmpty {
                sections.append(PaneCommandSection("Files", commands: new))
            }
            // What the focused pane's file can do depends on the viewer showing it.
            if let file = state.focusedFile {
                let commands = state.fileCommands(for: file)
                if !commands.isEmpty {
                    sections.append(PaneCommandSection(file.viewer.name, commands: commands))
                }
            }
            sections.append(PaneCommandSection("Browser", commands: state.browserCommands(typesInPalette: isCompact)))
            // With no agent to list, the command is still there to be found, and can't be run.
            let agents = agentCommands
            sections.append(PaneCommandSection("Agents", commands: agents.isEmpty ? [talkToAgentCommand] : agents))
            if !files.topLevel.isEmpty {
                let entries = files.topLevel.prefix(Self.suggestionLimit).map { entry in
                    PaneCommand(id: "open.\(entry.path)", title: entry.name, icon: entry.icon, isSuggested: true) {
                        state.panes.open(entry.route)
                    }
                }
                sections.append(PaneCommandSection(files.name, commands: entries))
            }
            workspace.append(PaneCommand(
                id: "workspace.folder", title: "Go to Workspace Folder", icon: FileEntry.folderIcon,
                keywords: ["top", "root"]
            ) {
                state.panes.open(.folder(WorkspacePath.root))
            })
            workspace.append(closeWorkspaceCommand)
        }
        sections.append(PaneCommandSection(PaneCommandSection.workspacesTitle, commands: workspace))
        if !state.recentWorkspaces.isEmpty {
            sections.append(PaneCommandSection("Recent Workspaces", commands: recentWorkspaceCommands))
        }
        return sections
    }

    /// The switcher's menu, below the open workspaces.
    private func workspaceMenu() -> [PaneCommandSection] {
        let general = [openWorkspaceCommand] + (state.workspace == nil ? [] : [closeWorkspaceCommand])
        var sections = [PaneCommandSection(commands: general)]
        if !state.recentWorkspaces.isEmpty {
            sections.append(PaneCommandSection("Recent", commands: recentWorkspaceCommands))
        }
        return sections
    }

    /// What the phone lists behind the "•••" beside a workspace's name.
    private func workspaceActions(_ id: String) -> [PaneCommand] {
        [PaneCommand(id: "workspace.close.\(id)", title: "Close Workspace", icon: .symbol("xmark")) {
            Task { await state.closeWorkspace(id) }
        }]
    }

    /// What the phone lists behind the "•••" of the pane that is showing: what its file or its web page can
    /// do, and the conversation with its folder's agent, when it has one.
    private func paneActions() -> [PaneCommand] {
        let talk = talkToAgentCommand
        let browser = state.focusedBrowser == nil ? [] : [state.openLocationCommand(typesInPalette: isCompact)]
        return (state.focusedFile.map(state.fileCommands) ?? []) + browser + state.pageCommands
            + (talk.isEnabled ? [talk] : [])
    }

    /// Whether the window is a phone's, which shows one pane at a time and has no title bars.
    private var isCompact: Bool {
        #if os(iOS)
        horizontalSizeClass == .compact
        #else
        false
        #endif
    }

    #if os(iOS)
    /// A phone has no menu bar to open the settings from. Its list of workspaces has a button for them, and
    /// its search lists them too.
    private var settingsSection: PaneCommandSection {
        PaneCommandSection("Mosaic", commands: [
            PaneCommand(id: "app.settings", title: "Settings", icon: .symbol("gear"), keywords: ["preferences"]) {
                isShowingSettings = true
            },
        ])
    }
    #endif

    /// What a new tab can start from on a phone: whatever is at the top of the workspace.
    private func starters() -> [PaneMenuItem<Route>] {
        (state.workspace?.topLevel ?? []).prefix(Self.suggestionLimit).map { entry in
            PaneMenuItem(entry.name, icon: entry.icon, route: entry.route)
        }
    }

    private var openWorkspaceCommand: PaneCommand {
        PaneCommand(
            id: "workspace.open", title: "New Workspace…", icon: FileEntry.newWorkspaceIcon,
            shortcut: KeyboardShortcut("o", modifiers: .command), keywords: ["open", "folder"], isSuggested: true
        ) {
            state.isChoosingWorkspace = true
        }
    }

    /// Opens the conversation with the agent of the folder the focused pane is in.
    private var talkToAgentCommand: PaneCommand {
        let folder = state.panes.focusedPane?.route.flatMap(state.agentFolder)
        return PaneCommand(
            id: "agent.talk", title: folder.map { "Talk to \(state.agentName(in: $0))" } ?? "Talk to Agent",
            icon: FileEntry.chatIcon, keywords: ["agent", "chat", "message", "claude"], isEnabled: folder != nil,
            action: { if let folder { state.talkToAgent(in: folder) } }
        )
    }

    /// Opens the conversation with each agent in the workspace, whatever the focused pane shows: the agent of
    /// the folder it is in first, then the rest. An empty tab suggests them, since a conversation is
    /// something to start one from.
    private var agentCommands: [PaneCommand] {
        state.agentFolders(from: state.panes.focusedPane?.route).map { folder in
            PaneCommand(
                id: "agent.talk.\(folder)", title: "Talk to \(state.agentName(in: folder))", icon: FileEntry.chatIcon,
                keywords: ["agent", "chat", "message", "claude", folder], isSuggested: true,
                action: { state.talkToAgent(in: folder) }
            )
        }
    }

    private var closeWorkspaceCommand: PaneCommand {
        PaneCommand(id: "workspace.close", title: "Close Workspace", icon: FileEntry.workspaceIcon) {
            Task { await state.closeWorkspace() }
        }
    }

    private var recentWorkspaceCommands: [PaneCommand] {
        state.recentWorkspaces.map { folder in
            PaneCommand(
                id: "workspace.recent.\(folder.id)", title: folder.name, icon: FileEntry.workspaceIcon,
                keywords: ["open", "workspace"], isSuggested: state.workspace == nil
            ) {
                Task { await state.reopenWorkspace(folder) }
            }
        }
    }

    /// The folder holding what a route shows, or nil at the top of the workspace.
    private func enclosingFolder(of route: Route) -> Route? {
        switch route {
        case .settings, .web: nil
        case .folder(let path), .file(let path, _): WorkspacePath.parent(of: path).map { .folder($0) }
        // The conversation is held in the agent's folder.
        case .agent(let folder): .folder(folder)
        }
    }

    /// The most top-level items the palette lists. A folder with more is browsed instead.
    private static let suggestionLimit = 100
}

/// Says that this device's host can't be reached. The window still shows what it last had, and nothing in it
/// can be listed or rearranged for good until the host is back.
private struct HostNotice: View {
    var body: some View {
        VStack(spacing: 2) {
            Text("Mosaic’s host isn’t running")
                .fontWeight(.medium)
            #if os(macOS)
            Text("Start it with “make install-host”. Workspaces come back when it is running.")
                .foregroundStyle(.secondary)
            #endif
        }
        .font(.callout)
        .multilineTextAlignment(.center)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: .rect(cornerRadius: 12))
        .padding(16)
        .accessibilityElement(children: .combine)
    }
}

/// Mosaic's menu bar commands for the main window.
public struct AppCommands: Commands {
    private let state: AppState

    public init(_ state: AppState) {
        self.state = state
    }

    public var body: some Commands {
        // In the View menu: how the focused pane's file is shown, then what the viewer showing it has to
        // offer. A submenu can't be dimmed, so these are listed only while they apply.
        CommandGroup(before: .toolbar) {
            if let file = state.focusedFile {
                if file.viewers.count > 1 {
                    Picker("Show As", selection: Binding { file.viewer.id } set: { state.show(file, with: $0) }) {
                        ForEach(file.viewers, id: \.id) { viewer in
                            Text(viewer.name).tag(viewer.id)
                        }
                    }
                }
                file.viewer.erasedMenuItems(in: state)
                Divider()
            }
            // What the focused pane's web page can do.
            let page = state.pageCommands
            if !page.isEmpty {
                ForEach(page) { command in
                    Button(command.title) { state.panes.run(command) }
                        .keyboardShortcut(command.shortcut)
                }
                Divider()
            }
        }
        CommandGroup(replacing: .newItem) {
            Button("New Workspace…") { state.isChoosingWorkspace = true }
                .keyboardShortcut("o", modifiers: .command)
            Button("Close Workspace") { Task { await state.closeWorkspace() } }
                .disabled(state.workspace == nil)
            let location = state.openLocationCommand(typesInPalette: false)
            Button(location.title) { state.panes.run(location) }
                .keyboardShortcut(location.shortcut)
                .disabled(state.workspace == nil)
            if !state.recentWorkspaces.isEmpty {
                Menu("Open Recent") {
                    ForEach(state.recentWorkspaces) { folder in
                        Button(folder.name) { Task { await state.reopenWorkspace(folder) } }
                    }
                }
            }
        }
        PaneCommands<Route>()
    }
}
