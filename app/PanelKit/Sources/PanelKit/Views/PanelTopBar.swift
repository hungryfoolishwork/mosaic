import SwiftUI

/// The row at the top of the window: the workspace switcher, the tabs and the new tab button.
struct PanelTopBar<Route: PanelRoute>: View {
    let store: PanelStore<Route>
    let workspaceLabel: (String) -> PanelLabel
    let tabTitle: (PanelTab<Route>) -> String

    /// The window's close, minimize and zoom buttons in the bar's coordinates, when the bar shares the title bar
    /// with them.
    @State private var windowControls: CGRect?

    var body: some View {
        let configuration = store.configuration
        let tabs = store.workspace?.tabs ?? []

        HStack(spacing: 8) {
            if let windowControls {
                // Keeps the bar's content clear of the window buttons.
                Color.clear.frame(width: max(0, windowControls.maxX))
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
                HStack(spacing: 16) {
                    if configuration.showsCommandPalette {
                        PanelGlyphButton(symbol: "command", help: "Show Commands") {
                            store.togglePalette()
                        }
                    }
                    PanelGlyphButton(symbol: "plus", help: "New Tab") {
                        store.newTab()
                    }
                }
                .padding(.trailing, 12)
            }
        }
        .font(.panel)
        .frame(height: PanelMetrics.topBarHeight)
        .onWindowControlsChange(leadingInset: configuration.extendsIntoTitleBar && configuration.alignsWindowControls ? PanelMetrics.topBarPadding : nil) {
            windowControls = $0
        }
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

/// The segmented row of tabs. Dragging a tab sideways moves it among the others.
private struct PanelTabBar<Route: PanelRoute>: View {
    let store: PanelStore<Route>
    let tabs: [PanelTab<Route>]
    let title: (PanelTab<Route>) -> String

    /// The drag in progress. It clears when the drag ends or is cancelled, and the tabs settle into place.
    @GestureState(resetTransaction: Transaction(animation: PanelTabDrag.settle)) private var drag: PanelTabDrag?
    /// The width of the row of tabs, which gives the distance from one tab to the next.
    @State private var rowWidth: CGFloat = 0

    /// A tab, or the gap before it. Gaps are identified by their place in the row, so they stay put while the
    /// tabs around them change places.
    private enum Slot: Identifiable {
        case separator(Int)
        case tab(Int, PanelTab<Route>)

        var id: SlotID {
            switch self {
            case .separator(let index): .separator(index)
            case .tab(_, let tab): .tab(tab.id)
            }
        }
    }

    private enum SlotID: Hashable {
        case separator(Int)
        case tab(UUID)
    }

    private var reorder: PanelTabReorder? {
        guard let drag, tabs.count > 1, rowWidth > 0,
              let current = tabs.firstIndex(where: { $0.id == drag.tabID })
        else { return nil }
        return PanelTabReorder(
            start: drag.startIndex, current: current, count: tabs.count,
            pitch: (rowWidth + 1) / CGFloat(tabs.count), translation: drag.translation
        )
    }

    var body: some View {
        let selectedID = store.workspace?.selectedTabID
        let reorder = reorder
        // The tabs in the order they appear, which differs from the stored order during a drag.
        let shown = reorder.map { reorder in
            var shown = tabs
            shown.insert(shown.remove(at: reorder.current), at: reorder.target)
            return shown
        } ?? tabs
        let slots = tabs.enumerated().flatMap { index, tab -> [Slot] in
            index > 0 ? [.separator(index), .tab(index, tab)] : [.tab(index, tab)]
        }

        HStack(spacing: 0) {
            ForEach(slots) { slot in
                switch slot {
                case .separator(let index):
                    // A separator only shows between two unselected tabs. The space is always kept so tabs
                    // don't shift when the selection changes.
                    let isVisible = shown[index].id != selectedID && shown[index - 1].id != selectedID
                    Rectangle()
                        .fill(isVisible ? Color.panelSeparator : .clear)
                        .frame(width: 1, height: 17)
                case .tab(let index, let tab):
                    let isDragged = drag?.tabID == tab.id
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
                    .offset(x: reorder?.offset(at: index) ?? 0)
                    .zIndex(isDragged ? 1 : 0)
                    // The dragged tab stays under the pointer. The others slide aside to show where it would land.
                    .animation(isDragged ? nil : PanelTabDrag.settle, value: reorder?.target)
                    .simultaneousGesture(
                        dragGesture(for: tab, at: index),
                        isEnabled: tabs.count > 1 && store.renamingTabID != tab.id
                    )
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { rowWidth = $0 }
        .padding(1)
        .background(Color.panelWell, in: RoundedRectangle(cornerRadius: 6))
        // The tabs sit in the title bar, where a drag would otherwise move the window.
        .blocksWindowDrag()
        .coordinateSpace(.named(PanelTabDrag.space))
    }

    /// Measured against the tab bar, which stays still, rather than the tab, which follows the pointer.
    private func dragGesture(for tab: PanelTab<Route>, at index: Int) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(PanelTabDrag.space))
            .onChanged { _ in
                // The tab being dragged is the one in front.
                if store.workspace?.selectedTabID != tab.id { store.selectTab(tab.id) }
            }
            .updating($drag) { value, state, _ in
                state = PanelTabDrag(
                    tabID: tab.id, startIndex: state?.startIndex ?? index, translation: value.translation.width
                )
            }
            .onEnded { value in
                guard rowWidth > 0, tabs.count > 1 else { return }
                let reorder = PanelTabReorder(
                    start: index, current: index, count: tabs.count,
                    pitch: (rowWidth + 1) / CGFloat(tabs.count), translation: value.translation.width
                )
                guard reorder.target != index else { return }
                withAnimation(PanelTabDrag.settle) {
                    store.moveTab(tab.id, to: reorder.target)
                }
            }
    }
}

/// Draws a tab's label as it is. The plain style dims a pressed label, and a tab stays pressed for as long as it
/// is being dragged.
private struct PanelTabButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

/// A tab being dragged along the tab bar.
private struct PanelTabDrag: Equatable {
    static let space = "PanelTabBar"
    static let settle = Animation.snappy(duration: 0.2)

    var tabID: UUID
    /// The tab's index when the drag began.
    var startIndex: Int
    var translation: CGFloat
}

/// Where the tabs sit while one of them is dragged along the tab bar.
///
/// The dragged tab is placed from where it started, so nothing jumps if the stored order changes under it: once
/// the tab has been moved to its target, every offset here comes out as the distance left to settle.
struct PanelTabReorder: Equatable {
    /// The dragged tab's index when the drag began.
    var start: Int
    /// The dragged tab's index now.
    var current: Int
    var count: Int
    /// The distance from one tab's leading edge to the next.
    var pitch: CGFloat
    var translation: CGFloat

    /// The dragged tab's leading edge, measured from the first tab's and kept within the bar.
    var position: CGFloat {
        min(max(CGFloat(start) * pitch + translation, 0), CGFloat(count - 1) * pitch)
    }

    /// The index the tab would land at if dropped now.
    var target: Int {
        pitch > 0 ? Int((position / pitch).rounded()) : current
    }

    /// How far the tab at `index` is drawn from where the row lays it out.
    func offset(at index: Int) -> CGFloat {
        if index == current { return position - CGFloat(current) * pitch }
        if current < index, index <= target { return -pitch }
        if target <= index, index < current { return pitch }
        return 0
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
    @State private var isHovering = false
    @State private var isHoveringClose = false
    @FocusState private var isEditing: Bool

    /// The room kept on each side of the title: the close button's box and the gap outside it. Keeping it on
    /// both sides centers the title in the tab.
    private let sideInset: CGFloat = 20

    /// The close button appears while the pointer is over the tab. Without a pointer, the selected tab shows it.
    private var showsClose: Bool {
        #if os(macOS)
        isHovering
        #else
        isSelected
        #endif
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            if isRenaming {
                editor
            } else {
                Button(action: onSelect) {
                    Text(title)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.horizontal, sideInset)
                        .frame(maxWidth: .infinity)
                        .frame(height: PanelMetrics.tabHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PanelTabButtonStyle())
                .simultaneousGesture(TapGesture(count: 2).onEnded(onBeginRename))

                if showsClose {
                    closeButton
                }
            }
        }
        .foregroundStyle(Color.panelLabel)
        .frame(minWidth: 56, idealWidth: PanelMetrics.tabWidth, maxWidth: PanelMetrics.tabWidth)
        .background {
            if isSelected {
                Color.clear.panelSurface(RoundedRectangle(cornerRadius: 5), outline: .raised)
            }
        }
        .onHover { isHovering = $0 }
        .contextMenu {
            Button("Rename…", action: onBeginRename)
            Divider()
            Button("Close Tab", action: onClose)
            Button("Close Other Tabs", action: onCloseOthers)
                .disabled(!canCloseOthers)
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var closeButton: some View {
        Button(action: onClose) {
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(isHoveringClose ? Color.panelSecondaryLabel : Color.panelTertiaryLabel)
                .frame(width: 16, height: 16)
                .background {
                    if isHoveringClose {
                        RoundedRectangle(cornerRadius: 4).fill(Color.panelWell)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.trailing, 4)
        .onHover { isHoveringClose = $0 }
        .help("Close Tab")
        .accessibilityLabel("Close Tab")
    }

    private var editor: some View {
        TextField("Tab Name", text: $draft)
            .textFieldStyle(.plain)
            .multilineTextAlignment(.center)
            .padding(.horizontal, sideInset)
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
