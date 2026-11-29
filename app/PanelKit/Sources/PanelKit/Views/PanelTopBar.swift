import SwiftUI

/// The row at the top of the window: the workspace switcher, the tabs and the new tab button.
struct PanelTopBar<Route: PanelRoute>: View {
    let store: PanelStore<Route>
    let workspaceLabel: (String) -> PanelLabel
    let tabTitle: (PanelTab<Route>) -> String

    /// The window's close, minimize and zoom buttons, when the bar shares the title bar with them.
    @State private var windowControls: CGRect?

    var body: some View {
        let configuration = store.configuration
        let tabs = store.workspace?.tabs ?? []

        HStack(spacing: 8) {
            if let windowControls {
                // Keeps the bar's content clear of the window buttons.
                Color.clear.frame(width: max(0, windowControls.maxX - leadingEdge))
            }
            HStack(spacing: 4) {
                if configuration.showsSwitcher {
                    PanelSwitcher(store: store, workspaceLabel: workspaceLabel)
                }
                if configuration.showsTabs, !tabs.isEmpty {
                    PanelTabBar(store: store, tabs: tabs, title: tabTitle)
                }
            }
            .layoutPriority(1)

            Spacer(minLength: 0)

            if configuration.showsTabs {
                PanelGlyphButton(symbol: "plus", help: "New Tab", width: 12) {
                    store.newTab()
                }
            }
        }
        .font(.panel)
        .padding(.horizontal, PanelMetrics.topBarPadding)
        .frame(height: PanelMetrics.topBarHeight)
        .onWindowControlsChange { windowControls = $0 }
        .padding(.top, verticalOffset)
    }

    /// Where the bar's content starts, measured from the window's leading edge.
    private var leadingEdge: CGFloat { PanelMetrics.gutter + PanelMetrics.topBarPadding }

    /// Moves the bar so its content lines up with the middle of the window buttons. The panels below follow,
    /// which keeps the gap under the bar the same.
    private var verticalOffset: CGFloat {
        guard let windowControls else { return 0 }
        let center = PanelMetrics.gutter + PanelMetrics.topBarHeight / 2
        return min(max(windowControls.midY - center, -PanelMetrics.gutter), PanelMetrics.gutter)
    }
}

/// The current workspace's name and icon. Clicking it lists the workspaces to switch to.
private struct PanelSwitcher<Route: PanelRoute>: View {
    let store: PanelStore<Route>
    let workspaceLabel: (String) -> PanelLabel

    var body: some View {
        let current = store.workspace.map { workspaceLabel($0.id) }
        let selection = Binding<String?>(
            get: { store.state.selectedWorkspaceID },
            set: { if let id = $0 { store.selectWorkspace(id) } }
        )

        Menu {
            Picker("Workspace", selection: selection) {
                ForEach(store.workspaces) { workspace in
                    Text(workspaceLabel(workspace.id).title).tag(Optional(workspace.id))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 4) {
                if let icon = current?.icon {
                    PanelIconView(icon)
                }
                Text(current?.title ?? "No Workspace")
                    .foregroundStyle(Color.panelLabel)
                    .lineLimit(1)
            }
            .padding(EdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 12))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Switch Workspace")
    }
}

/// The segmented row of tabs.
private struct PanelTabBar<Route: PanelRoute>: View {
    let store: PanelStore<Route>
    let tabs: [PanelTab<Route>]
    let title: (PanelTab<Route>) -> String

    var body: some View {
        let selectedID = store.workspace?.selectedTabID

        HStack(spacing: 0) {
            ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                if index > 0 {
                    // A separator only shows between two unselected tabs. The space is always kept so tabs
                    // don't shift when the selection changes.
                    let isVisible = tab.id != selectedID && tabs[index - 1].id != selectedID
                    Rectangle()
                        .fill(isVisible ? Color.panelSeparator : .clear)
                        .frame(width: 1, height: 17)
                }
                PanelTabItem(
                    title: title(tab),
                    isSelected: tab.id == selectedID,
                    isRenaming: store.renamingTabID == tab.id,
                    canCloseOthers: tabs.count > 1,
                    onSelect: { store.selectTab(tab.id) },
                    onBeginRename: { store.beginRenamingTab(tab.id) },
                    onRename: { newTitle in
                        // Leaving the title as it was keeps the tab following its focused panel.
                        if let newTitle, newTitle != title(tab) {
                            store.renameTab(tab.id, to: newTitle)
                        }
                        store.renamingTabID = nil
                    },
                    onClose: { store.closeTab(tab.id) },
                    onCloseOthers: { store.closeOtherTabs(keeping: tab.id) }
                )
            }
        }
        .padding(1)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
    }
}

private struct PanelTabItem: View {
    let title: String
    let isSelected: Bool
    let isRenaming: Bool
    let canCloseOthers: Bool
    let onSelect: () -> Void
    let onBeginRename: () -> Void
    /// Called with the new title, or nil when the edit was cancelled.
    let onRename: (String?) -> Void
    let onClose: () -> Void
    let onCloseOthers: () -> Void

    @State private var draft = ""
    @FocusState private var isEditing: Bool

    var body: some View {
        Group {
            if isRenaming {
                editor
            } else {
                Button(action: onSelect) {
                    Text(title)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.horizontal, 8)
                        .frame(maxWidth: .infinity)
                        .frame(height: PanelMetrics.tabHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .simultaneousGesture(TapGesture(count: 2).onEnded(onBeginRename))
            }
        }
        .foregroundStyle(.primary)
        .frame(minWidth: 40, idealWidth: PanelMetrics.tabWidth, maxWidth: PanelMetrics.tabWidth)
        .background {
            if isSelected {
                Color.clear.panelSurface(RoundedRectangle(cornerRadius: 5), isRaised: true)
            }
        }
        .contextMenu {
            Button("Rename…", action: onBeginRename)
            Divider()
            Button("Close Tab", action: onClose)
            Button("Close Other Tabs", action: onCloseOthers)
                .disabled(!canCloseOthers)
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var editor: some View {
        TextField("Tab Name", text: $draft)
            .textFieldStyle(.plain)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 8)
            .frame(height: PanelMetrics.tabHeight)
            .focused($isEditing)
            .onAppear {
                draft = title
                isEditing = true
            }
            .onSubmit { onRename(draft) }
            .onKeyPress(.escape) {
                onRename(nil)
                return .handled
            }
            .onChange(of: isEditing) { _, isEditing in
                // Clicking away keeps what was typed.
                if !isEditing { onRename(draft) }
            }
    }
}
