import SwiftUI

/// A tabbed window of split panes with a workspace switcher and a command palette.
///
/// The view draws the chrome and you supply what goes in it: a view for each route, how a route is described
/// in the title bar and tabs, and any commands of your own for the palette.
///
/// ```swift
/// PanesView(store) { route in
///     PaneDescription(route.title, icon: .symbol("doc"))
/// } content: { context in
///     DocumentView(context.route)
/// }
/// ```
///
/// Turn parts off through `PaneStore.configuration`. With the switcher and the tabs both off, the top bar goes
/// away and what is left is a split view whose panes each keep a history.
///
/// On macOS the top bar also hides while a workspace has a single tab, and the pane in the top leading corner
/// takes the window buttons. See `PaneConfiguration.hidesTopBarForSingleTab`.
///
/// A phone has no room for a window of split panes. Use `PanesCompactView` there, which shows the same store
/// one pane at a time.
///
/// A pane can be lifted out of the split to float over the tab's other panes, where it is dragged by its title
/// bar and resized from its edges. A floating pane can be minimized to a chip below the panes. Where it floats
/// is part of `PaneStore.state`, so it is saved with the rest.
///
/// A right click on a pane's title bar brings up a menu that chooses which parts of the bar show, in every pane.
/// The choice is `PaneStore.titleBarParts`, which is yours to save alongside the store's state. See
/// `PaneConfiguration.allowsTitleBarCustomization`.
public struct PanesView<Route: PaneRoute, Content: View>: View {
    private let store: PaneStore<Route>
    private let workspaceLabel: (String) -> PaneLabel
    private let workspaceMenu: () -> [PaneCommandSection]
    private let tabIcon: PaneIcon
    private let describe: (Route) -> PaneDescription<Route>
    private let commands: () -> [PaneCommandSection]
    private let content: (PaneContext<Route>) -> Content

    @State private var windowControls = PaneWindowControls()

    /// - Parameters:
    ///   - store: The state to show and act on.
    ///   - workspaceLabel: The title and icon for a workspace ID. Defaults to showing the ID.
    ///   - workspaceMenu: Commands listed in the switcher's menu below the workspaces, such as ones that open
    ///     or close a workspace.
    ///   - commands: Your sections for the command palette, listed after the built-in shortcuts. Commands with
    ///     a shortcut respond to it whenever the window is active.
    ///   - tabIcon: The icon beside each tab the command palette lists to go to.
    ///   - describe: The title, icon and breadcrumb for a route.
    ///   - content: The view for a pane.
    public init(
        _ store: PaneStore<Route>,
        workspaceLabel: @escaping (String) -> PaneLabel = { PaneLabel($0) },
        workspaceMenu: @escaping () -> [PaneCommandSection] = { [] },
        commands: @escaping () -> [PaneCommandSection] = { [] },
        tabIcon: PaneIcon = .tab,
        describe: @escaping (Route) -> PaneDescription<Route>,
        @ViewBuilder content: @escaping (PaneContext<Route>) -> Content
    ) {
        self.store = store
        self.workspaceLabel = workspaceLabel
        self.workspaceMenu = workspaceMenu
        self.tabIcon = tabIcon
        self.describe = describe
        self.commands = commands
        self.content = content
    }

    public var body: some View {
        let configuration = store.configuration
        let sections = sections
        let showsTopBar = store.showsTopBar
        // With the top bar hidden for a single tab, the panes reach the top of the window and stand in for it.
        let panesHoldWindowControls = configuration.showsTopBar && !showsTopBar && configuration.extendsIntoTitleBar

        VStack(spacing: PaneMetrics.gutter) {
            if showsTopBar {
                PaneTopBar(store: store, workspaceLabel: workspaceLabel, workspaceMenu: workspaceMenu, tabTitle: title)
            }
            ZStack(alignment: .top) {
                tabs(sections, holdWindowControls: panesHoldWindowControls)
                palette(sections)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .padding(PaneMetrics.gutter)
        .environment(windowControls)
        .background { PaneBackdrop(isFrosted: configuration.frostsBackground) }
        .background { PaneShortcuts(commands: shortcutCommands(in: sections), run: store.run) }
        .ignoresSafeArea(.container, edges: configuration.extendsIntoTitleBar && configuration.showsTopBar ? .top : [])
        .focusedSceneValue(store)
    }

    // MARK: Tabs

    /// Every tab in the workspace stays in the hierarchy so switching tabs keeps each one's state. Only the
    /// selected tab is visible.
    @ViewBuilder
    private func tabs(_ sections: [PaneCommandSection], holdWindowControls: Bool) -> some View {
        if let workspace = store.workspace {
            ZStack {
                ForEach(workspace.tabs) { tab in
                    let isSelected = tab.id == workspace.selectedTabID
                    PaneSplitView(
                        store: store, tab: tab, isActive: isSelected,
                        holdsWindowControls: holdWindowControls && isSelected, commands: sections,
                        describe: describe, content: content
                    )
                        .opacity(isSelected ? 1 : 0)
                        .allowsHitTesting(isSelected)
                        .accessibilityHidden(!isSelected)
                }
            }
            .id(workspace.id)
        }
    }

    private func title(for tab: PaneTab<Route>) -> String {
        store.title(of: tab, describe: describe)
    }

    // MARK: Palette

    /// An empty tab shows the palette in place. Otherwise it floats over the panes while presented, and a
    /// click outside it dismisses it. A focused empty pane shows its own palette, so nothing floats over it.
    @ViewBuilder
    private func palette(_ sections: [PaneCommandSection]) -> some View {
        let isInline = store.tab?.isEmpty ?? true
        let isFloating = store.isPalettePresented && !store.showsPaletteInPlace
        if store.configuration.showsCommandPalette, isInline || isFloating {
            ZStack(alignment: .top) {
                if !isInline {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { store.dismissPalette() }
                }
                PaneCommandPalette(
                    sections: sections,
                    placeholder: store.configuration.palettePlaceholder,
                    placement: isInline ? .tab : .floating,
                    promptID: Binding { store.palettePromptID } set: { store.palettePromptID = $0 },
                    refusal: Binding { store.paletteRefusal } set: { store.paletteRefusal = $0 },
                    onSubmit: { prompt, text in store.submit(text, to: prompt) },
                    onDismiss: { store.dismissPalette() }
                )
                .padding(.top, PaneMetrics.paletteOffset)
                .padding(.horizontal, PaneMetrics.gutter)
            }
            // A new tab or a new presentation starts with an empty field.
            .id(PaletteIdentity(tabID: store.tab?.id, isInline: isInline))
        }
    }

    private struct PaletteIdentity: Hashable {
        var tabID: UUID?
        var isInline: Bool
    }

    // MARK: Commands

    private var sections: [PaneCommandSection] {
        store.paletteSections(commands: commands(), workspaceLabel: workspaceLabel, tabIcon: tabIcon, describe: describe)
    }

    /// Every command that has a keyboard shortcut, including the one that shows the palette.
    private func shortcutCommands(in sections: [PaneCommandSection]) -> [PaneCommand] {
        sections.flatMap(\.commands) + [store.command(.commandPalette)].compactMap { $0 }
    }
}

extension PaneStore {

    /// A tab's title: the name the user gave it, or the title of the pane it is named after.
    func title(of tab: PaneTab<Route>, describe: (Route) -> PaneDescription<Route>) -> String {
        if let title = tab.customTitle {
            return title
        }
        if let route = tab.titlePane?.route {
            return describe(route).title
        }
        return configuration.newTabTitle
    }

    /// Everything the palette can run: the built-in commands under their headings, the app's sections, then
    /// ways to jump to another tab or workspace. The command that shows the palette is left out, since the
    /// palette is already showing.
    ///
    /// A section of the app's with the title of one already listed joins it. One titled
    /// `PaneCommandSection.workspacesTitle` goes last, ahead of the workspaces to switch to.
    ///
    /// - Parameter builtIn: The built-in commands to list, in order and under no heading. Nil lists them all,
    ///   under the palette's headings.
    func paletteSections(
        builtIn: [PaneBuiltInCommand]? = nil,
        commands: [PaneCommandSection],
        workspaceLabel: (String) -> PaneLabel,
        tabIcon: PaneIcon = .tab,
        describe: (Route) -> PaneDescription<Route>
    ) -> [PaneCommandSection] {
        var sections: [PaneCommandSection]
        if let builtIn {
            let listed = builtIn.filter { $0 != .commandPalette }.compactMap(command)
            sections = [PaneCommandSection(commands: listed)]
        } else {
            sections = PaneBuiltInCommand.paletteGroups
                .map { PaneCommandSection($0.title, commands: $0.commands.compactMap(command)) }
                .filter { !$0.commands.isEmpty }
        }

        var workspaceCommands: [PaneCommand] = []
        for section in commands {
            if section.title == PaneCommandSection.workspacesTitle {
                workspaceCommands += section.commands
            } else if !section.title.isEmpty, let index = sections.firstIndex(where: { $0.title == section.title }) {
                sections[index].commands += section.commands
            } else {
                sections.append(section)
            }
        }

        // A minimized pane takes no focus, so this is how the keyboard brings one back.
        if let tab, !tab.minimizedPanes.isEmpty {
            let commands = tab.minimizedPanes.map { pane in
                let description = pane.route.map(describe)
                return PaneCommand(
                    id: "panekit.restore.\(pane.id)", title: "Show \(description?.title ?? configuration.newPaneTitle)",
                    icon: description?.icon, keywords: ["minimized", "restore", "pane"]
                ) { self.restore(pane.id) }
            }
            sections.append(PaneCommandSection("Minimized", commands: commands))
        }

        if configuration.showsTabs, let workspace, workspace.tabs.count > 1 {
            let commands = workspace.tabs.map { tab in
                PaneCommand(
                    id: "panekit.tab.\(tab.id)", title: "Go to \(title(of: tab, describe: describe))",
                    icon: tabIcon, keywords: ["tab"], isEnabled: tab.id != workspace.selectedTabID
                ) { self.selectTab(tab.id) }
            }
            sections.append(PaneCommandSection(PaneCommandSection.tabsTitle, commands: commands))
        }
        if configuration.showsSwitcher, workspaces.count > 1 {
            workspaceCommands += workspaces.map { workspace in
                let label = workspaceLabel(workspace.id)
                return PaneCommand(
                    id: "panekit.workspace.\(workspace.id)", title: "Switch to \(label.title)", icon: label.icon,
                    keywords: ["workspace"], isEnabled: workspace.id != state.selectedWorkspaceID
                ) { self.selectWorkspace(workspace.id) }
            }
        }
        if !workspaceCommands.isEmpty {
            sections.append(PaneCommandSection(PaneCommandSection.workspacesTitle, commands: workspaceCommands))
        }
        return sections
    }
}

/// Invisible buttons that give every command with a keyboard shortcut a way to fire while the window is active.
/// A command with alternate shortcuts gets a button for each.
struct PaneShortcuts: View {
    let commands: [PaneCommand]
    let run: (PaneCommand) -> Void

    private struct Binding: Identifiable {
        let id: String
        let command: PaneCommand
        let shortcut: KeyboardShortcut
    }

    private var bindings: [Binding] {
        commands.flatMap { command in
            ([command.shortcut].compactMap { $0 } + command.alternateShortcuts).enumerated().map { index, shortcut in
                Binding(id: "\(command.id)#\(index)", command: command, shortcut: shortcut)
            }
        }
    }

    var body: some View {
        ZStack {
            ForEach(bindings) { binding in
                Button(binding.command.title) { run(binding.command) }
                    .keyboardShortcut(binding.shortcut)
                    .disabled(!binding.command.isEnabled)
            }
        }
        .buttonStyle(.plain)
        .frame(width: 0, height: 0)
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
