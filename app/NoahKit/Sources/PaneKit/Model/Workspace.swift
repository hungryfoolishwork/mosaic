import Foundation

/// One entry in the switcher, for example a server, with its own set of tabs.
///
/// The ID is yours to choose, such as a host name. Its title and icon come from the `workspaceLabel` closure
/// you give `PanesView`, so nothing about how it looks is stored here.
public struct Workspace<Route: PaneRoute>: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public private(set) var tabs: [PaneTab<Route>]
    public private(set) var selectedTabID: UUID?

    public init(id: String, tabs: [PaneTab<Route>] = []) {
        self.id = id
        self.tabs = tabs
        self.selectedTabID = tabs.first?.id
    }

    public var selectedTab: PaneTab<Route>? {
        selectedTabID.flatMap { tab($0) }
    }

    public func tab(_ id: UUID) -> PaneTab<Route>? {
        tabs.first { $0.id == id }
    }

    public func tab(containing paneID: UUID) -> PaneTab<Route>? {
        tabs.first { $0.pane(paneID) != nil }
    }

    // MARK: Tabs

    /// Inserts a tab after the selected one and selects it.
    public mutating func addTab(_ tab: PaneTab<Route>) {
        let selected = tabs.firstIndex { $0.id == selectedTabID }
        tabs.insert(tab, at: selected.map { $0 + 1 } ?? tabs.count)
        selectedTabID = tab.id
    }

    /// Removes a tab. If it was selected, the tab before it becomes selected, or the one after.
    public mutating func closeTab(_ id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs.remove(at: index)
        if selectedTabID == id {
            selectedTabID = tabs.isEmpty ? nil : tabs[max(index - 1, 0)].id
        }
    }

    public mutating func closeOtherTabs(keeping id: UUID) {
        guard tab(id) != nil else { return }
        tabs.removeAll { $0.id != id }
        selectedTabID = id
    }

    public mutating func selectTab(_ id: UUID) {
        guard tab(id) != nil else { return }
        selectedTabID = id
    }

    /// Selects the tab `offset` places from the selected one, wrapping around at either end.
    public mutating func selectTab(offsetBy offset: Int) {
        guard !tabs.isEmpty else { return }
        let current = tabs.firstIndex { $0.id == selectedTabID } ?? 0
        let count = tabs.count
        selectedTabID = tabs[((current + offset) % count + count) % count].id
    }

    public mutating func moveTab(_ id: UUID, to index: Int) {
        guard let current = tabs.firstIndex(where: { $0.id == id }) else { return }
        let tab = tabs.remove(at: current)
        tabs.insert(tab, at: min(max(index, 0), tabs.count))
    }

    @discardableResult
    public mutating func updateTab<T>(_ id: UUID, _ body: (inout PaneTab<Route>) -> T) -> T? {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return nil }
        return body(&tabs[index])
    }
}

/// Everything the store keeps: the workspaces and which one is showing. Encode it to save and restore a window.
public struct PaneState<Route: PaneRoute>: Hashable, Codable, Sendable {
    public var workspaces: [Workspace<Route>]
    public var selectedWorkspaceID: String?

    public init(workspaces: [Workspace<Route>] = [], selectedWorkspaceID: String? = nil) {
        self.workspaces = workspaces
        self.selectedWorkspaceID = selectedWorkspaceID ?? workspaces.first?.id
    }
}

// MARK: Sharing a workspace between clients

extension Workspace {

    /// The workspace as every client has it: its tabs in order, each as its own `shared` gives it. Which tab
    /// is selected is left out, since each client chooses its own.
    public var shared: Workspace {
        var workspace = self
        workspace.tabs = tabs.map(\.shared)
        workspace.selectedTabID = nil
        return workspace
    }

    /// Takes the tabs another client arranged, and keeps this client's selected tab and how it was looking
    /// at each tab.
    /// - Parameter arrangement: The other client's workspace, as its `shared` gave it.
    public mutating func adopt(_ arrangement: Workspace) {
        let mine = self
        tabs = arrangement.tabs.map { incoming in
            var tab = mine.tab(incoming.id) ?? incoming
            tab.adopt(incoming)
            return tab
        }
        if let selected = mine.selectedTabID, tab(selected) != nil { return }
        // The selected tab was closed somewhere else. As when it is closed here, the tab before it is next.
        let position = mine.tabs.firstIndex { $0.id == mine.selectedTabID } ?? 0
        let remains: (PaneTab<Route>) -> Bool = { [tabs] old in tabs.contains { $0.id == old.id } }
        selectedTabID = (mine.tabs[..<position].last(where: remains) ?? mine.tabs[position...].first(where: remains) ?? tabs.first)?.id
    }
}
