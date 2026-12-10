#if os(iOS)
import SwiftUI

/// The first screen on a phone: every workspace, with its tabs listed under it. Choosing a tab shows it. The
/// bar at the bottom has a field that searches the commands, and what it finds takes the list's place.
struct PaneCompactHome<Route: PaneRoute, Content: View>: View {
    let chrome: PaneCompactChrome<Route, Content>
    let search: PaneCompactSearch<Route>
    @Binding var isSearching: Bool
    let addWorkspace: (@MainActor () -> Void)?
    let showSettings: (@MainActor () -> Void)?
    let run: (PaneCommand) -> Void
    let openTab: (UUID, String) -> Void
    let newTab: (String) -> Void

    private var store: PaneStore<Route> { chrome.store }

    var body: some View {
        let showsSearch = store.configuration.showsCommandPalette

        ZStack {
            if isSearching {
                PaneCompactSearchResults(search: search)
            } else {
                workspaces
            }
        }
        .toolbarVisibility(.hidden, for: .navigationBar)
        .modifier(PaneCompactHomeSearch(search: search, isSearching: $isSearching, isEnabled: showsSearch))
        .toolbar {
            // The settings are the app's, not a workspace's, so their button is here and not on a tab's screen.
            if let showSettings {
                ToolbarItem(placement: .bottomBar) {
                    Button("Settings", systemImage: "gear", action: showSettings)
                }
                if showsSearch {
                    ToolbarSpacer(.fixed, placement: .bottomBar)
                }
            }
            if showsSearch {
                DefaultToolbarItem(kind: .search, placement: .bottomBar)
                ToolbarSpacer(.fixed, placement: .bottomBar)
            } else {
                ToolbarSpacer(.flexible, placement: .bottomBar)
            }
            if let addWorkspace {
                ToolbarItem(placement: .bottomBar) {
                    Button("Add Workspace", systemImage: "plus", action: addWorkspace)
                }
            }
        }
    }

    private var workspaces: some View {
        List {
            ForEach(store.workspaces) { workspace in
                Section {
                    ForEach(workspace.tabs) { tab in
                        row(for: tab, in: workspace)
                    }
                } header: {
                    header(for: workspace)
                }
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(.compact)
        .overlay {
            if store.workspaces.isEmpty {
                ContentUnavailableView {
                    Label("No Workspaces", systemImage: "rectangle.stack")
                } actions: {
                    if let addWorkspace {
                        Button("Add Workspace", action: addWorkspace)
                    }
                }
            }
        }
    }

    // MARK: Workspaces

    /// A workspace's name, with its own commands and a button that starts a new tab in it.
    private func header(for workspace: Workspace<Route>) -> some View {
        let label = chrome.workspaceLabel(workspace.id)
        let actions = chrome.workspaceActions(workspace.id)

        return HStack(spacing: 8) {
            if let icon = label.icon {
                PaneIconView(icon, size: 22)
            }
            Text(label.title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.paneLabel)
                .lineLimit(1)
            Spacer(minLength: 8)
            if !actions.isEmpty {
                Menu {
                    ForEach(actions) { command in
                        PaneCompactMenuButton(command: command, run: run)
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("\(label.title) Options")
            }
            if store.configuration.showsTabs {
                Button {
                    newTab(workspace.id)
                } label: {
                    Image(systemName: "plus")
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("New Tab in \(label.title)")
            }
        }
        .font(.system(size: 17))
        .foregroundStyle(Color.paneSecondaryLabel)
        .buttonStyle(.plain)
        .textCase(nil)
        .padding(.trailing, -8)
    }

    // MARK: Tabs

    /// A tab: the icon and title it has in the tab bar, and how many panes it holds.
    private func row(for tab: PaneTab<Route>, in workspace: Workspace<Route>) -> some View {
        let description = tab.titlePane.map { chrome.description(of: $0) }

        return Button {
            openTab(tab.id, workspace.id)
        } label: {
            HStack(spacing: 12) {
                if let icon = description?.icon {
                    PaneIconView(icon, size: PaneCompactMetrics.rowIconSize)
                } else {
                    Image(systemName: description?.symbol ?? "square.dashed")
                        .foregroundStyle(Color.paneSecondaryLabel)
                        .frame(width: PaneCompactMetrics.rowIconSize, height: PaneCompactMetrics.rowIconSize)
                }
                Text(chrome.title(of: tab))
                    .foregroundStyle(Color.paneLabel)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                if !tab.isEmpty {
                    Text(tab.panes.count, format: .number)
                        .foregroundStyle(Color.paneTertiaryLabel)
                        .accessibilityLabel(tab.panes.count == 1 ? "1 pane" : "\(tab.panes.count) panes")
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.paneTertiaryLabel)
                    .accessibilityHidden(true)
            }
            .font(PaneCompactMetrics.rowFont)
            .frame(height: PaneCompactMetrics.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // The row sets its own height, so the list adds nothing above or below it.
        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        .swipeActions(edge: .trailing) {
            Button("Close", systemImage: "xmark", role: .destructive) {
                closeTab(tab.id, in: workspace.id)
            }
        }
    }

    /// Closes a tab of any workspace, leaving which workspace is selected as it was.
    private func closeTab(_ id: UUID, in workspaceID: String) {
        guard let index = store.state.workspaces.firstIndex(where: { $0.id == workspaceID }) else { return }
        store.state.workspaces[index].closeTab(id)
    }
}
/// The search field, where the app has a command palette to search.
private struct PaneCompactHomeSearch<Route: PaneRoute>: ViewModifier {
    let search: PaneCompactSearch<Route>
    @Binding var isSearching: Bool
    let isEnabled: Bool

    func body(content: Content) -> some View {
        if isEnabled {
            content.paneCompactSearchField(search, isPresented: $isSearching)
        } else {
            content
        }
    }
}
#endif
