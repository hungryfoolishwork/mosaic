import Foundation
import Observation

/// A request for a pane's address field to take the keyboard. Each one is a new value, so asking twice for the
/// same pane is heard twice.
struct PaneAddressRequest: Equatable {
    var paneID: UUID
    var serial: Int
}

/// The live state behind a `PanesView`, and every action that changes it.
///
/// Actions that take an optional ID act on the current selection when it is nil: the selected tab or the
/// focused pane.
@MainActor
@Observable
public final class PaneStore<Route: PaneRoute> {

    /// The workspaces, tabs and panes. Save this to restore the window later.
    public var state: PaneState<Route>
    public var configuration: PaneConfiguration
    /// Which parts of a pane's title bar show. Every pane in every tab and workspace follows it, so a change
    /// shows in all of them at once. Save this to keep the person's choice.
    public var titleBarParts: PaneTitleBarParts
    /// Whether the palette is showing over the panes. An empty tab or pane shows the palette in place regardless.
    public var isPalettePresented = false

    /// The ID of the command whose prompt the palette is showing, when it is asking for a command's input.
    public var palettePromptID: String? {
        didSet {
            // What a prompt said goes with the prompt.
            if palettePromptID != oldValue { paletteRefusal = nil }
        }
    }

    /// What the prompt said when it refused the text typed into it, which the palette shows under its field.
    /// It is nil once that text is edited or the prompt is left, and for a prompt that refused without saying
    /// anything.
    public internal(set) var paletteRefusal: String?

    /// The tab whose title is being edited in the tab bar.
    public internal(set) var renamingTabID: UUID?

    /// The last time a pane's address field was asked to take the keyboard (`editAddress`).
    private(set) var addressRequest: PaneAddressRequest?

    /// The size of the area a tab's panes are laid out in, as the view last reported it. Floating panes are
    /// placed and kept inside it. Zero until the view has been on screen.
    @ObservationIgnored public var paneAreaSize: CGSize = .zero

    public init(
        state: PaneState<Route> = PaneState(), configuration: PaneConfiguration = PaneConfiguration(),
        titleBarParts: PaneTitleBarParts = PaneTitleBarParts()
    ) {
        self.state = state
        self.configuration = configuration
        self.titleBarParts = titleBarParts
    }

    // MARK: Reading

    public var workspaces: [Workspace<Route>] { state.workspaces }

    public var workspace: Workspace<Route>? {
        state.workspaces.first { $0.id == state.selectedWorkspaceID }
    }

    public var tab: PaneTab<Route>? { workspace?.selectedTab }

    public var focusedPane: Pane<Route>? { tab?.focusedPane }

    /// Whether there is a workspace to open things in, or one would be made on demand.
    public var hasWorkspace: Bool {
        !state.workspaces.isEmpty || configuration.defaultWorkspaceID != nil
    }

    /// Whether the tab bar is showing. A single tab has no bar when the top bar hides for one, except while its
    /// title is being edited there.
    var showsTabBar: Bool {
        guard configuration.showsTabs, let workspace, !workspace.tabs.isEmpty else { return false }
        return !configuration.hidesTopBarForSingleTab || workspace.tabs.count > 1 || renamingTabID != nil
    }

    /// Whether the top bar is showing. It goes while there is one tab and that tab has panes to fill the window.
    /// An empty tab keeps it, since there is no pane to take the window buttons.
    var showsTopBar: Bool {
        guard configuration.showsTopBar else { return false }
        guard configuration.showsTabs, configuration.hidesTopBarForSingleTab, !showsTabBar else { return true }
        return tab?.isEmpty ?? true
    }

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
    public func run(_ command: PaneCommand) {
        guard command.isEnabled else { return }
        guard command.prompt != nil, configuration.showsCommandPalette else {
            command.action()
            return
        }
        palettePromptID = command.id
        isPalettePresented = !showsPaletteInPlace
    }

    /// Gives a prompt the text typed into the palette, as Return does.
    ///
    /// When the prompt takes the text the palette is dismissed. When it refuses, the palette stays on the
    /// prompt and what the prompt said, if anything, is kept in `paletteRefusal`.
    ///
    /// - Returns: Whether the prompt took the text. False for a prompt that takes no text.
    @discardableResult
    public func submit(_ text: String, to prompt: PaneCommandPrompt) -> Bool {
        guard let submit = prompt.submit else { return false }
        let promptID = palettePromptID
        do {
            try submit(text)
        } catch let refusal as PaneCommandRefusal {
            paletteRefusal = refusal.message
            return false
        } catch {
            paletteRefusal = error.localizedDescription
            return false
        }
        // A prompt that went on to ask for something else has the palette for that.
        if palettePromptID == promptID {
            dismissPalette()
        }
        return true
    }

    /// Shows the palette over the panes, or hides it. Does nothing in an empty tab or pane, where it is always
    /// showing.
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

    /// An empty tab, or a workspace without tabs, shows the palette where the panes would be. An empty pane
    /// shows it where its content would be, and the focused one is the palette commands go to.
    var showsPaletteInPlace: Bool {
        guard let tab else { return true }
        return tab.isEmpty || tab.focusedPane?.isEmpty == true
    }

    // MARK: Tabs

    /// Opens a tab and selects it. Without a route the tab starts empty and shows the command palette.
    public func newTab(_ route: Route? = nil) {
        guard configuration.showsTabs else {
            if let route { open(route) }
            return
        }
        guard ensureWorkspace() else { return }
        updateWorkspace { $0.addTab(PaneTab(route: route)) }
    }

    public func closeTab(_ id: UUID? = nil) {
        updateWorkspace { workspace in
            guard let id = id ?? workspace.selectedTabID else { return }
            workspace.closeTab(id)
        }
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

    /// Names a tab. An empty or nil title goes back to following the focused pane.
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

    // MARK: Panes

    /// Opens a route. `paneID` names the pane the request came from; without it the focused pane is used.
    public func open(_ route: Route, in target: PaneOpenTarget = .focusedPane, from paneID: UUID? = nil) {
        var target = target
        if target == .newTab, !configuration.showsTabs { target = .focusedPane }
        if case .split = target, !configuration.allowsSplits { target = .focusedPane }

        guard ensureWorkspace() else { return }
        updateWorkspace { workspace in
            let tabID = paneID.flatMap { workspace.tab(containing: $0)?.id } ?? workspace.selectedTabID
            guard target != .newTab, let tabID, workspace.tab(tabID) != nil else {
                workspace.addTab(PaneTab(route: route))
                return
            }
            workspace.updateTab(tabID) { tab in
                guard let anchor = paneID ?? tab.focusedPaneID, tab.pane(anchor) != nil else {
                    tab.addPane(route)
                    return
                }
                if case .split(let direction) = target {
                    // Beside a floating pane this goes into the split instead, since a floating pane has no
                    // split of its own.
                    tab.addPane(route, beside: anchor, direction: direction)
                } else {
                    tab.updateHistory(of: anchor) { $0.push(route) }
                    tab.focus(anchor)
                }
            }
        }
    }

    /// Splits a pane, opening a second pane beside it. The new pane starts empty and shows the command palette.
    /// With the palette off there would be nothing to fill it from, so it repeats the first pane's route.
    public func split(_ direction: SplitDirection, pane id: UUID? = nil) {
        guard configuration.allowsSplits else { return }
        let startsEmpty = configuration.showsCommandPalette
        var didSplit = false
        updatePane(id) { tab, paneID in
            // A floating pane isn't split.
            guard let pane = tab.pane(paneID), !tab.isFloating(paneID) else { return }
            tab.addPane(startsEmpty ? nil : pane.route, beside: paneID, direction: direction)
            didSplit = true
        }
        if startsEmpty, didSplit {
            dismissPalette()
        }
    }

    /// Closes a pane. With tabs on, closing a tab's last pane closes the tab. Without an ID this closes the
    /// focused pane, or the selected tab when it is empty and so has no pane to close.
    public func closePane(_ id: UUID? = nil) {
        let closesEmptyTabs = configuration.showsTabs
        updateWorkspace { workspace in
            if id == nil, closesEmptyTabs, let tab = workspace.selectedTab, tab.isEmpty {
                workspace.closeTab(tab.id)
                return
            }
            guard let paneID = id ?? workspace.selectedTab?.focusedPaneID,
                  let tabID = workspace.tab(containing: paneID)?.id
            else { return }
            workspace.updateTab(tabID) { $0.closePane(paneID) }
            if closesEmptyTabs, workspace.tab(tabID)?.isEmpty == true {
                workspace.closeTab(tabID)
            }
        }
    }

    public func focus(_ id: UUID) {
        guard let tab = workspace?.tab(containing: id), tab.focusedPaneID != id || tab.float(id)?.isMinimized == true else {
            return
        }
        updatePane(id) { tab, paneID in tab.focus(paneID) }
    }

    public func focusNeighbor(_ direction: SplitDirection) {
        let bounds = paneBounds
        updatePane(nil) { tab, _ in tab.focusNeighbor(direction, in: bounds, spacing: PaneMetrics.gutter) }
    }

    /// Gives the focus to the pane after the focused one in the tab, going around at the end.
    public func focusNextPane() {
        updatePane(nil) { tab, _ in tab.focusPane(offsetBy: 1) }
    }

    /// Gives the focus to the pane before the focused one in the tab, going around at the start.
    public func focusPreviousPane() {
        updatePane(nil) { tab, _ in tab.focusPane(offsetBy: -1) }
    }

    /// The pane focus would go to from the focused one in a direction, floating panes included.
    func focusNeighborID(_ direction: SplitDirection) -> UUID? {
        guard let tab, let id = tab.focusedPaneID else { return nil }
        return tab.neighbor(of: id, toward: direction, in: paneBounds, spacing: PaneMetrics.gutter)
    }

    /// Moves a pane one step in a direction within its tab. Without an ID, moves the focused pane.
    public func movePane(_ id: UUID? = nil, toward direction: SplitDirection) {
        guard configuration.allowsSplits else { return }
        updatePane(id) { tab, paneID in tab.movePane(paneID, toward: direction) }
    }

    /// Moves a pane next to another pane in the same tab, as dropping it on that side of the pane does.
    public func movePane(_ id: UUID, beside target: UUID, direction: SplitDirection) {
        guard configuration.allowsSplits else { return }
        updatePane(id) { tab, paneID in tab.movePane(paneID, beside: target, direction: direction) }
    }

    public func toggleExpanded(_ id: UUID? = nil) {
        guard configuration.allowsSplits else { return }
        updatePane(id) { tab, paneID in tab.toggleExpanded(paneID) }
    }

    // MARK: Floating panes

    /// Lifts a pane out of the split to float over the tab's other panes, or puts a floating pane back in the
    /// split. A pane that is alone in the split stays there.
    public func toggleFloating(_ id: UUID? = nil) {
        guard configuration.allowsSplits else { return }
        let bounds = paneBounds
        updatePane(id) { tab, paneID in
            if tab.isFloating(paneID) {
                tab.dockPane(paneID)
            } else {
                tab.floatPane(paneID, in: bounds)
            }
        }
    }

    /// Puts a floating pane away as a chip at the bottom of the tab. Only a floating pane can be minimized.
    public func minimize(_ id: UUID? = nil) {
        updatePane(id) { tab, paneID in tab.minimizePane(paneID) }
    }

    /// Brings a minimized pane back to where it was floating, and focuses it.
    public func restore(_ id: UUID) {
        updatePane(id) { tab, paneID in tab.focus(paneID) }
    }

    /// Moves or resizes a floating pane, keeping it inside the tab's area.
    func setFloatFrame(_ frame: CGRect, of id: UUID) {
        let bounds = paneBounds
        updatePane(id) { tab, paneID in tab.setFloatFrame(frame, of: paneID, in: bounds) }
    }

    /// The area a tab's panes are laid out in, or a stand-in for it before the view has reported one.
    var paneBounds: CGRect {
        paneAreaSize.width > 0 && paneAreaSize.height > 0 ? CGRect(origin: .zero, size: paneAreaSize) : PaneTab<Route>.assumedBounds
    }

    public func goBack(_ id: UUID? = nil) {
        updatePane(id) { tab, paneID in tab.updateHistory(of: paneID) { $0.goBack() } }
    }

    public func goForward(_ id: UUID? = nil) {
        updatePane(id) { tab, paneID in tab.updateHistory(of: paneID) { $0.goForward() } }
    }

    /// Sends a pane to another route, adding to its history, and leaves the focus where it is. For a pane that
    /// went somewhere by itself, as a web page does when a link in it is followed. `open` is for a route the
    /// person asked for, and brings the pane forward. Pushing the route the pane already shows does nothing.
    public func pushRoute(_ route: Route, in id: UUID? = nil) {
        updatePane(id) { tab, paneID in tab.updateHistory(of: paneID) { $0.push(route) } }
    }

    /// Starts typing in the field in a pane's title bar (`PaneAddress`), with what it holds selected. Without
    /// an ID, in the focused pane's. Nothing happens for a pane with no such field, or with a title bar too
    /// narrow to show it.
    public func editAddress(of id: UUID? = nil) {
        guard let id = id ?? focusedPane?.id else { return }
        addressRequest = PaneAddressRequest(paneID: id, serial: (addressRequest?.serial ?? 0) + 1)
    }

    /// Swaps what a pane shows for another route without adding to its history, for when the pane hasn't gone
    /// anywhere: what it shows was renamed, or is being shown another way. Back and forward lead where they
    /// did, and going back to the entry later finds the route it was left with.
    public func replaceRoute(_ route: Route, in id: UUID? = nil) {
        updatePane(id) { tab, paneID in tab.updateHistory(of: paneID) { $0.replaceCurrent(with: route) } }
    }

    func resize(tab id: UUID, split: UUID, divider: Int, to share: Double, minimum: Double) {
        updateWorkspace { workspace in
            workspace.updateTab(id) { $0.resize(split: split, divider: divider, to: share, minimum: minimum) }
        }
    }

    /// Evens out a tab's split, so that its panes come out the same size along each axis. Without an ID this
    /// balances the selected tab. Floating, minimized and expanded panes stay as they are.
    public func balancePanes(tab id: UUID? = nil) {
        guard configuration.allowsSplits else { return }
        updateWorkspace { workspace in
            guard let id = id ?? workspace.selectedTabID else { return }
            workspace.updateTab(id) { $0.balancePanes() }
        }
    }

    /// Evens out the two sides of one divider, which is what a double click on it does.
    func balance(tab id: UUID, split: UUID, divider: Int) {
        updateWorkspace { workspace in
            workspace.updateTab(id) { $0.balance(split: split, divider: divider) }
        }
    }

    // MARK: Private

    /// Selects a workspace when none is, creating the default one if there are none. False when there is
    /// nothing to select and no default to create.
    private func ensureWorkspace() -> Bool {
        guard workspace == nil else { return true }
        guard let id = state.workspaces.first?.id ?? configuration.defaultWorkspaceID else { return false }
        addWorkspace(id)
        return true
    }

    private func updateWorkspace(_ body: (inout Workspace<Route>) -> Void) {
        guard let index = state.workspaces.firstIndex(where: { $0.id == state.selectedWorkspaceID }) else { return }
        body(&state.workspaces[index])
    }

    /// Runs `body` on the tab that holds a pane. A nil ID means the focused pane of the selected tab.
    private func updatePane(_ id: UUID?, _ body: (inout PaneTab<Route>, UUID) -> Void) {
        updateWorkspace { workspace in
            guard let paneID = id ?? workspace.selectedTab?.focusedPaneID,
                  let tabID = workspace.tab(containing: paneID)?.id
            else { return }
            workspace.updateTab(tabID) { body(&$0, paneID) }
        }
    }
}
