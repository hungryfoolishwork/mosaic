import SwiftUI

/// A tabbed window of split panels with a workspace switcher and a command palette.
///
/// The view draws the chrome and you supply what goes in it: a view for each route, how a route is described
/// in the title bar and tabs, and any commands of your own for the palette.
///
/// ```swift
/// PanelsView(store) { route in
///     PanelDescription(route.title, icon: .symbol("doc"))
/// } content: { context in
///     DocumentView(context.route)
/// }
/// ```
///
/// Turn parts off through `PanelStore.configuration`. With the switcher and the tabs both off, the top bar goes
/// away and what is left is a split view whose panels each keep a history.
public struct PanelsView<Route: PanelRoute, Content: View>: View {
    private let store: PanelStore<Route>
    private let workspaceLabel: (String) -> PanelLabel
    private let describe: (Route) -> PanelDescription<Route>
    private let commands: () -> [PanelCommandSection]
    private let content: (PanelContext<Route>) -> Content

    /// - Parameters:
    ///   - store: The state to show and act on.
    ///   - workspaceLabel: The title and icon for a workspace ID. Defaults to showing the ID.
    ///   - commands: Your sections for the command palette, listed after the built-in shortcuts. Commands with
    ///     a shortcut respond to it whenever the window is active.
    ///   - describe: The title, icon and breadcrumb for a route.
    ///   - content: The view for a panel.
    public init(
        _ store: PanelStore<Route>,
        workspaceLabel: @escaping (String) -> PanelLabel = { PanelLabel($0) },
        commands: @escaping () -> [PanelCommandSection] = { [] },
        describe: @escaping (Route) -> PanelDescription<Route>,
        @ViewBuilder content: @escaping (PanelContext<Route>) -> Content
    ) {
        self.store = store
        self.workspaceLabel = workspaceLabel
        self.describe = describe
        self.commands = commands
        self.content = content
    }

    public var body: some View {
        let configuration = store.configuration
        let sections = sections

        VStack {
            if configuration.showsTopBar {
                PanelTopBar(store: store, workspaceLabel: workspaceLabel, tabTitle: title)
            }
            ZStack(alignment: .top) {
                tabs
                palette(sections)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .padding(PanelMetrics.gutter)
        .background(Color.panelGutter)
        .background { PanelShortcuts(commands: shortcutCommands(in: sections), run: store.run) }
        .ignoresSafeArea(.container, edges: configuration.extendsIntoTitleBar && configuration.showsTopBar ? .top : [])
        .focusedSceneValue(store)
    }

    // MARK: Tabs

    /// Every tab in the workspace stays in the hierarchy so switching tabs keeps each one's state. Only the
    /// selected tab is visible.
    @ViewBuilder
    private var tabs: some View {
        if let workspace = store.workspace {
            ZStack {
                ForEach(workspace.tabs) { tab in
                    let isSelected = tab.id == workspace.selectedTabID
                    PanelSplitView(store: store, tab: tab, isActive: isSelected, describe: describe, content: content)
                        .opacity(isSelected ? 1 : 0)
                        .allowsHitTesting(isSelected)
                        .accessibilityHidden(!isSelected)
                }
            }
            .id(workspace.id)
        }
    }

    private func title(for tab: PanelTab<Route>) -> String {
        if let title = tab.customTitle {
            return title
        }
        if let panel = tab.focusedPanel {
            return describe(panel.route).title
        }
        return store.configuration.newTabTitle
    }

    // MARK: Palette

    /// An empty tab shows the palette in place. Otherwise it floats over the panels while presented, and a
    /// click outside it dismisses it.
    @ViewBuilder
    private func palette(_ sections: [PanelCommandSection]) -> some View {
        let isInline = store.showsPaletteInPlace
        if store.configuration.showsCommandPalette, isInline || store.isPalettePresented {
            ZStack(alignment: .top) {
                if !isInline {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { store.dismissPalette() }
                }
                PanelCommandPalette(
                    sections: sections,
                    placeholder: store.configuration.palettePlaceholder,
                    isInline: isInline,
                    promptID: Binding { store.palettePromptID } set: { store.palettePromptID = $0 },
                    onDismiss: { store.dismissPalette() }
                )
                .padding(.top, PanelMetrics.paletteOffset)
                .padding(.horizontal, PanelMetrics.gutter)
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

    /// Everything the palette can run: the built-in commands, the app's sections, then ways to jump to another
    /// tab or workspace. The command that shows the palette is left out, since the palette is already showing.
    private var sections: [PanelCommandSection] {
        let builtIn = store.builtInCommands.filter { $0.id != PanelBuiltInCommand.commandPalette.commandID }
        var sections = [PanelCommandSection(commands: builtIn)]
        sections += commands()

        if store.configuration.showsTabs, let workspace = store.workspace, workspace.tabs.count > 1 {
            let commands = workspace.tabs.map { tab in
                PanelCommand(
                    id: "panelkit.tab.\(tab.id)", title: "Go to \(title(for: tab))", icon: .symbol("rectangle.on.rectangle"),
                    keywords: ["tab"], isEnabled: tab.id != workspace.selectedTabID
                ) { store.selectTab(tab.id) }
            }
            sections.append(PanelCommandSection("Tabs", commands: commands))
        }
        if store.configuration.showsSwitcher, store.workspaces.count > 1 {
            let commands = store.workspaces.map { workspace in
                let label = workspaceLabel(workspace.id)
                return PanelCommand(
                    id: "panelkit.workspace.\(workspace.id)", title: "Switch to \(label.title)", icon: label.icon,
                    keywords: ["workspace"], isEnabled: workspace.id != store.state.selectedWorkspaceID
                ) { store.selectWorkspace(workspace.id) }
            }
            sections.append(PanelCommandSection("Workspaces", commands: commands))
        }
        return sections
    }

    /// Every command that has a keyboard shortcut, including the one that shows the palette.
    private func shortcutCommands(in sections: [PanelCommandSection]) -> [PanelCommand] {
        sections.flatMap(\.commands) + [store.command(.commandPalette)].compactMap { $0 }
    }
}

/// Invisible buttons that give every command with a keyboard shortcut a way to fire while the window is active.
private struct PanelShortcuts: View {
    let commands: [PanelCommand]
    let run: (PanelCommand) -> Void

    var body: some View {
        ZStack {
            ForEach(commands.filter { $0.shortcut != nil }) { command in
                Button(command.title) { run(command) }
                    .keyboardShortcut(command.shortcut)
                    .disabled(!command.isEnabled)
            }
        }
        .buttonStyle(.plain)
        .frame(width: 0, height: 0)
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
