import Foundation

/// One entry in the switcher, for example a server, with its own set of tabs.
///
/// The ID is yours to choose, such as a host name. Its title and icon come from the `workspaceLabel` closure
/// you give `PanelsView`, so nothing about how it looks is stored here.
public struct Workspace<Route: PanelRoute>: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public private(set) var tabs: [PanelTab<Route>]
    public private(set) var selectedTabID: UUID?

    public init(id: String, tabs: [PanelTab<Route>] = []) {
        self.id = id
        self.tabs = tabs
        self.selectedTabID = tabs.first?.id
    }

    public var selectedTab: PanelTab<Route>? {
        selectedTabID.flatMap { tab($0) }
    }

    public func tab(_ id: UUID) -> PanelTab<Route>? {
        tabs.first { $0.id == id }
    }

    public func tab(containing panelID: UUID) -> PanelTab<Route>? {
        tabs.first { $0.panel(panelID) != nil }
    }

    // MARK: Tabs

    /// Inserts a tab after the selected one and selects it.
    public mutating func addTab(_ tab: PanelTab<Route>) {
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
    public mutating func updateTab<T>(_ id: UUID, _ body: (inout PanelTab<Route>) -> T) -> T? {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return nil }
        return body(&tabs[index])
    }
}

/// Everything the store keeps: the workspaces and which one is showing. Encode it to save and restore a window.
public struct PanelState<Route: PanelRoute>: Hashable, Codable, Sendable {
    public var workspaces: [Workspace<Route>]
    public var selectedWorkspaceID: String?

    public init(workspaces: [Workspace<Route>] = [], selectedWorkspaceID: String? = nil) {
        self.workspaces = workspaces
        self.selectedWorkspaceID = selectedWorkspaceID ?? workspaces.first?.id
    }
}
