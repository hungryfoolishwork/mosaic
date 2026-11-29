import Foundation
import Observation

/// The live state behind a `PanelsView`, and every action that changes it.
///
/// Actions that take an optional ID act on the current selection when it is nil: the selected tab or the
/// focused panel.
@MainActor
@Observable
public final class PanelStore<Route: PanelRoute> {

    /// The workspaces, tabs and panels. Save this to restore the window later.
    public var state: PanelState<Route>
    public var configuration: PanelConfiguration
    /// Whether the palette is showing over the panels. An empty tab shows the palette in place regardless.
    public var isPalettePresented = false

    /// The ID of the command whose prompt the palette is showing, when it is asking for a command's input.
    public var palettePromptID: String?

    /// The tab whose title is being edited in the tab bar.
    public internal(set) var renamingTabID: UUID?

    public init(state: PanelState<Route> = PanelState(), configuration: PanelConfiguration = PanelConfiguration()) {
        self.state = state
        self.configuration = configuration
    }

    // MARK: Reading

    public var workspaces: [Workspace<Route>] { state.workspaces }

    public var workspace: Workspace<Route>? {
        state.workspaces.first { $0.id == state.selectedWorkspaceID }
    }

    public var tab: PanelTab<Route>? { workspace?.selectedTab }

    public var focusedPanel: Panel<Route>? { tab?.focusedPanel }

    // MARK: Workspaces

    public func addWorkspace(_ id: String, select: Bool = true) {
        if !state.workspaces.contains(where: { $0.id == id }) {
            state.workspaces.append(Workspace(id: id))
        }
        if select || state.selectedWorkspaceID == nil {
            state.selectedWorkspaceID = id
        }
    }

    public func removeWorkspace(_ id: String) {
        state.workspaces.removeAll { $0.id == id }
        if state.selectedWorkspaceID == id {
            state.selectedWorkspaceID = state.workspaces.first?.id
        }
    }

    public func selectWorkspace(_ id: String) {
        guard state.selectedWorkspaceID != id, state.workspaces.contains(where: { $0.id == id }) else { return }
        state.selectedWorkspaceID = id
        dismissPalette()
        renamingTabID = nil
    }

    // MARK: Commands

    /// Runs a command. One that needs further input opens the palette on its prompt instead.
    public func run(_ command: PanelCommand) {
        guard command.isEnabled else { return }
        guard command.prompt != nil, configuration.showsCommandPalette else {
            command.action()
            return
        }
        palettePromptID = command.id
        isPalettePresented = !showsPaletteInPlace
    }

    /// Shows the palette over the panels, or hides it. Does nothing in an empty tab, where it is always showing.
    public func togglePalette() {
        guard configuration.showsCommandPalette, !showsPaletteInPlace else { return }
        if isPalettePresented {
            dismissPalette()
        } else {
            // A prompt left showing in a tab that has since been filled doesn't come back.
            palettePromptID = nil
            isPalettePresented = true
        }
    }

    public func dismissPalette() {
        isPalettePresented = false
        palettePromptID = nil
    }

    /// An empty tab, or a workspace without tabs, shows the palette where the panels would be.
    var showsPaletteInPlace: Bool {
        tab?.isEmpty ?? true
    }

    // MARK: Tabs

    /// Opens a tab and selects it. Without a route the tab starts empty and shows the command palette.
    public func newTab(_ route: Route? = nil) {
        guard configuration.showsTabs else {
            if let route { open(route) }
            return
        }
        ensureWorkspace()
        updateWorkspace { $0.addTab(PanelTab(route: route)) }
    }

    public func closeTab(_ id: UUID? = nil) {
        updateWorkspace { workspace in
            guard let id = id ?? workspace.selectedTabID else { return }
            workspace.closeTab(id)
        }
    }

    public func closeOtherTabs(keeping id: UUID) {
        updateWorkspace { $0.closeOtherTabs(keeping: id) }
    }

    public func selectTab(_ id: UUID) {
        guard workspace?.selectedTabID != id else { return }
        updateWorkspace { $0.selectTab(id) }
        dismissPalette()
    }

    public func selectNextTab() {
        updateWorkspace { $0.selectTab(offsetBy: 1) }
    }

    public func selectPreviousTab() {
        updateWorkspace { $0.selectTab(offsetBy: -1) }
    }

    public func moveTab(_ id: UUID, to index: Int) {
        updateWorkspace { $0.moveTab(id, to: index) }
    }

    /// Names a tab. An empty or nil title goes back to following the focused panel.
    public func renameTab(_ id: UUID, to title: String?) {
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        updateWorkspace { workspace in
            workspace.updateTab(id) { $0.customTitle = trimmed?.isEmpty == false ? trimmed : nil }
        }
    }

    /// Starts editing a tab's title in the tab bar.
    public func beginRenamingTab(_ id: UUID? = nil) {
        guard configuration.showsTabs, let id = id ?? workspace?.selectedTabID else { return }
        selectTab(id)
        renamingTabID = id
    }

    // MARK: Panels

    /// Opens a route. `panelID` names the panel the request came from; without it the focused panel is used.
    public func open(_ route: Route, in target: PanelOpenTarget = .focusedPanel, from panelID: UUID? = nil) {
        var target = target
        if target == .newTab, !configuration.showsTabs { target = .focusedPanel }
        if case .split = target, !configuration.allowsSplits { target = .focusedPanel }

        ensureWorkspace()
        updateWorkspace { workspace in
            let tabID = panelID.flatMap { workspace.tab(containing: $0)?.id } ?? workspace.selectedTabID
            guard target != .newTab, let tabID, workspace.tab(tabID) != nil else {
                workspace.addTab(PanelTab(route: route))
                return
            }
            workspace.updateTab(tabID) { tab in
                guard let anchor = panelID ?? tab.focusedPanelID, tab.panel(anchor) != nil else {
                    tab.addPanel(route)
                    return
                }
                if case .split(let direction) = target {
                    tab.addPanel(route, beside: anchor, direction: direction)
                } else {
                    tab.updateHistory(of: anchor) { $0.push(route) }
                    tab.focus(anchor)
                }
            }
        }
    }

    /// Splits a panel, opening a second panel on the same route beside it.
    public func split(_ direction: SplitDirection, panel id: UUID? = nil) {
        guard configuration.allowsSplits else { return }
        updatePanel(id) { tab, panelID in
            guard let route = tab.panel(panelID)?.route else { return }
            tab.addPanel(route, beside: panelID, direction: direction)
        }
    }

    /// Closes a panel. With tabs on, closing a tab's last panel closes the tab.
    public func closePanel(_ id: UUID? = nil) {
        let closesEmptyTabs = configuration.showsTabs
        updateWorkspace { workspace in
            guard let panelID = id ?? workspace.selectedTab?.focusedPanelID,
                  let tabID = workspace.tab(containing: panelID)?.id
            else { return }
            workspace.updateTab(tabID) { $0.closePanel(panelID) }
            if closesEmptyTabs, workspace.tab(tabID)?.isEmpty == true {
                workspace.closeTab(tabID)
            }
        }
    }

    public func focus(_ id: UUID) {
        guard workspace?.tab(containing: id)?.focusedPanelID != id else { return }
        updatePanel(id) { tab, panelID in tab.focus(panelID) }
    }

    public func focusNeighbor(_ direction: SplitDirection) {
        updatePanel(nil) { tab, _ in tab.focusNeighbor(direction) }
    }

    /// Moves a panel one step in a direction within its tab. Without an ID, moves the focused panel.
    public func movePanel(_ id: UUID? = nil, toward direction: SplitDirection) {
        guard configuration.allowsSplits else { return }
        updatePanel(id) { tab, panelID in tab.movePanel(panelID, toward: direction) }
    }

    /// Moves a panel next to another panel in the same tab, as dropping it on that side of the panel does.
    public func movePanel(_ id: UUID, beside target: UUID, direction: SplitDirection) {
        guard configuration.allowsSplits else { return }
        updatePanel(id) { tab, panelID in tab.movePanel(panelID, beside: target, direction: direction) }
    }

    public func toggleExpanded(_ id: UUID? = nil) {
        guard configuration.allowsSplits else { return }
        updatePanel(id) { tab, panelID in tab.toggleExpanded(panelID) }
    }

    public func goBack(_ id: UUID? = nil) {
        updatePanel(id) { tab, panelID in tab.updateHistory(of: panelID) { $0.goBack() } }
    }

    public func goForward(_ id: UUID? = nil) {
        updatePanel(id) { tab, panelID in tab.updateHistory(of: panelID) { $0.goForward() } }
    }

    func resize(tab id: UUID, split: UUID, divider: Int, to share: Double, minimum: Double) {
        updateWorkspace { workspace in
            workspace.updateTab(id) { $0.resize(split: split, divider: divider, to: share, minimum: minimum) }
        }
    }

    // MARK: Private

    private func ensureWorkspace() {
        guard workspace == nil else { return }
        addWorkspace(state.workspaces.first?.id ?? configuration.defaultWorkspaceID)
    }

    private func updateWorkspace(_ body: (inout Workspace<Route>) -> Void) {
        guard let index = state.workspaces.firstIndex(where: { $0.id == state.selectedWorkspaceID }) else { return }
        body(&state.workspaces[index])
    }

    /// Runs `body` on the tab that holds a panel. A nil ID means the focused panel of the selected tab.
    private func updatePanel(_ id: UUID?, _ body: (inout PanelTab<Route>, UUID) -> Void) {
        updateWorkspace { workspace in
            guard let panelID = id ?? workspace.selectedTab?.focusedPanelID,
                  let tabID = workspace.tab(containing: panelID)?.id
            else { return }
            workspace.updateTab(tabID) { body(&$0, panelID) }
        }
    }
}
