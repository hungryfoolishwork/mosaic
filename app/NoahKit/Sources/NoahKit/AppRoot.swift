import SwiftUI
import UniformTypeIdentifiers
import PaneKit

public struct AppRoot: View {
    @Environment(AppState.self) private var state
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var isShowingSettings = false
    #endif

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
        .onChange(of: state.panes.state) {
            state.savePanes()
        }
        .onChange(of: state.panes.titleBarParts) {
            state.saveTitleBarParts()
        }
        .fileImporter(isPresented: $state.isChoosingWorkspace, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result {
                state.openWorkspace(at: url)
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
                paneActions: { [readingThemeCommand] }, starters: starters,
                addWorkspace: { state.isChoosingWorkspace = true }, describe: describe, content: content
            )
        } else {
            window
        }
        #else
        window
        #endif
    }

    private var window: some View {
        PanesView(
            state.panes, workspaceLabel: workspaceLabel, workspaceMenu: workspaceMenu, commands: commands,
            describe: describe, content: content
        )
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
        case .file(let path):
            if let files = state.workspace {
                FileView(files: files, path: path, context: context)
                    .id(path)
            }
        }
    }

    // MARK: Describing routes

    private func workspaceLabel(_ id: String) -> PaneLabel {
        PaneLabel(state.workspaces[id]?.name ?? id, icon: FileEntry.workspaceIcon)
    }

    private func describe(_ route: Route) -> PaneDescription<Route> {
        switch route {
        case .settings:
            return PaneDescription("Settings", icon: .symbol("gear"), symbol: "gear")
        case .folder(let path), .file(let path):
            let isFolder = if case .folder = route { true } else { false }
            let name = WorkspacePath.name(of: path)
            let missingIcon = isFolder ? FileEntry.missingFolderIcon : FileEntry.missingFileIcon
            let symbol = isFolder ? "folder" : "doc"
            guard let files = state.workspace else {
                return PaneDescription(name, icon: missingIcon, symbol: symbol)
            }

            let foundIcon = isFolder ? FileEntry.folderIcon : FileEntry.fileIcon(for: name)
            let icon = files.exists(path) ? foundIcon : missingIcon
            // The workspace's own folder goes by the workspace's name, and has nothing beside it to list.
            guard !path.isEmpty else {
                return PaneDescription(files.name, icon: icon, symbol: symbol)
            }
            // Each breadcrumb's menu lists what sits beside it, so any level can jump sideways.
            let ancestors = WorkspacePath.ancestors(of: path).map { ancestor in
                PaneCrumb(WorkspacePath.name(of: ancestor), icon: FileEntry.folderIcon, route: Route.folder(ancestor)) {
                    menuItems(beside: ancestor, in: files)
                }
            }
            return PaneDescription(name, icon: icon, symbol: symbol, ancestors: ancestors) {
                menuItems(beside: path, in: files)
            }
        }
    }

    /// Everything in the same folder as `path`, itself included. Read from disk as the menu opens.
    private func menuItems(beside path: String, in files: WorkspaceFiles) -> [PaneMenuItem<Route>] {
        menuItems(in: WorkspacePath.parent(of: path) ?? WorkspacePath.root, of: files)
    }

    /// A folder's contents as menu items. Folders get a submenu, read when it opens.
    private func menuItems(in folder: String, of files: WorkspaceFiles) -> [PaneMenuItem<Route>] {
        (files.entries(in: folder) ?? []).map { entry in
            var item = PaneMenuItem<Route>(entry.name, icon: entry.icon, route: entry.route)
            if entry.kind == .folder {
                item.children = { menuItems(in: entry.path, of: files) }
            }
            return item
        }
    }

    // MARK: Commands

    /// Noah's own sections in the command palette, after the built-in commands. An empty tab or pane suggests
    /// what is at the top of the workspace. With no workspace open, it suggests opening one.
    private func commands() -> [PaneCommandSection] {
        let files = state.workspace
        var general = [openWorkspaceCommand]
        if files != nil {
            let enclosing = state.panes.focusedPane?.route.flatMap(enclosingFolder)
            general.append(PaneCommand(
                id: "folder.enclosing", title: "Go to Enclosing Folder", icon: FileEntry.folderIcon,
                shortcut: KeyboardShortcut(.upArrow, modifiers: .command), isEnabled: enclosing != nil,
                action: { if let enclosing { state.panes.open(enclosing) } }
            ))
            general.append(closeWorkspaceCommand)
        }

        var sections = [PaneCommandSection(commands: general)]
        if let files, !files.topLevel.isEmpty {
            let entries = files.topLevel.prefix(Self.suggestionLimit).map { entry in
                PaneCommand(id: "open.\(entry.path)", title: entry.name, icon: entry.icon, isSuggested: true) {
                    state.panes.open(entry.route)
                }
            }
            sections.append(PaneCommandSection(files.name, commands: entries))
        }
        if !state.recentWorkspaces.isEmpty {
            sections.append(PaneCommandSection("Recent Workspaces", commands: recentWorkspaceCommands))
        }
        sections.append(PaneCommandSection("Markdown", commands: markdownCommands))
        return sections
    }

    /// Choosing "Reading Theme" lists the themes, with a tick beside the one in use.
    private var readingThemeCommand: PaneCommand {
        PaneCommand(
            id: "markdown.theme", title: "Reading Theme", icon: .symbol("textformat"),
            keywords: ["markdown", "font", "appearance"]
        ) {
            PaneCommandPrompt(placeholder: "Reading theme", sections: [
                PaneCommandSection(commands: MarkdownTheme.all.map { theme in
                    PaneCommand(
                        id: "markdown.theme.\(theme.id)", title: theme.name,
                        icon: .symbol(theme == state.markdownTheme ? "checkmark" : "textformat")
                    ) {
                        state.markdownTheme = theme
                    }
                }),
            ])
        }
    }

    private var markdownCommands: [PaneCommand] {
        let source = PaneCommand(
            id: "markdown.source", title: state.showsMarkdownSource ? "Hide Markdown Source" : "Show Markdown Source",
            icon: .symbol("chevron.left.forwardslash.chevron.right"), keywords: ["raw", "plain", "text"]
        ) {
            state.showsMarkdownSource.toggle()
        }
        return [readingThemeCommand, source]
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
            state.closeWorkspace(id)
        }]
    }

    #if os(iOS)
    /// A phone has no menu bar to open the settings from, so its search lists them.
    private var settingsSection: PaneCommandSection {
        PaneCommandSection("Noah", commands: [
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
            id: "workspace.open", title: "Open Workspace…", icon: FileEntry.workspaceIcon,
            shortcut: KeyboardShortcut("o", modifiers: .command), keywords: ["folder"], isSuggested: true
        ) {
            state.isChoosingWorkspace = true
        }
    }

    private var closeWorkspaceCommand: PaneCommand {
        PaneCommand(id: "workspace.close", title: "Close Workspace", icon: FileEntry.workspaceIcon) {
            state.closeWorkspace()
        }
    }

    private var recentWorkspaceCommands: [PaneCommand] {
        state.recentWorkspaces.map { folder in
            PaneCommand(
                id: "workspace.recent.\(folder.id)", title: folder.name, icon: FileEntry.workspaceIcon,
                keywords: ["open", "workspace"], isSuggested: state.workspace == nil
            ) {
                state.reopenWorkspace(folder)
            }
        }
    }

    /// The folder holding what a route shows, or nil at the top of the workspace.
    private func enclosingFolder(of route: Route) -> Route? {
        switch route {
        case .settings: nil
        case .folder(let path), .file(let path): WorkspacePath.parent(of: path).map { .folder($0) }
        }
    }

    /// The most top-level items the palette lists. A folder with more is browsed instead.
    private static let suggestionLimit = 100
}

/// Noah's menu bar commands for the main window.
public struct AppCommands: Commands {
    private let state: AppState

    public init(_ state: AppState) {
        self.state = state
    }

    public var body: some Commands {
        @Bindable var state = state

        // In the View menu.
        CommandGroup(before: .toolbar) {
            Picker("Reading Theme", selection: $state.markdownTheme) {
                ForEach(MarkdownTheme.all) { theme in
                    Text(theme.name).tag(theme)
                }
            }
            Toggle("Show Markdown Source", isOn: $state.showsMarkdownSource)
            Divider()
        }
        CommandGroup(replacing: .newItem) {
            Button("Open Workspace…") { state.isChoosingWorkspace = true }
                .keyboardShortcut("o", modifiers: .command)
            Button("Close Workspace") { state.closeWorkspace() }
                .disabled(state.workspace == nil)
            if !state.recentWorkspaces.isEmpty {
                Menu("Open Recent") {
                    ForEach(state.recentWorkspaces) { folder in
                        Button(folder.name) { state.reopenWorkspace(folder) }
                    }
                }
            }
        }
        PaneCommands<Route>()
    }
}
