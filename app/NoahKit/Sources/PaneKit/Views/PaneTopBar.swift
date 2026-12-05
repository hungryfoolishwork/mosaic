import SwiftUI

/// The row at the top of the window: the workspace switcher, the tabs and the new tab button.
struct PaneTopBar<Route: PaneRoute>: View {
    let store: PaneStore<Route>
    let workspaceLabel: (String) -> PaneLabel
    let workspaceMenu: () -> [PaneCommandSection]
    let tabTitle: (PaneTab<Route>) -> String

    @Environment(PaneWindowControls.self) private var windowControls

    var body: some View {
        let configuration = store.configuration
        let tabs = store.workspace?.tabs ?? []

        HStack(spacing: 8) {
            if let frame = windowControls.frame {
                // Keeps the bar's content clear of the window buttons.
                Color.clear.frame(width: max(0, frame.maxX))
            }
            HStack(spacing: 4) {
                if configuration.showsSwitcher {
                    PaneSwitcher(store: store, workspaceLabel: workspaceLabel, menu: workspaceMenu)
                }
                if store.showsTabBar {
                    PaneTabBar(store: store, tabs: tabs, title: tabTitle)
                }
            }
            .layoutPriority(1)

            Spacer(minLength: 0)

            if configuration.showsTabs {
                HStack(spacing: 16) {
                    if configuration.showsCommandPalette {
                        PaneGlyphButton(symbol: "command", help: "Show Commands") {
                            store.togglePalette()
                        }
                    }
                    PaneGlyphButton(symbol: "plus", help: "New Tab", isEnabled: store.hasWorkspace) {
                        store.newTab()
                    }
                }
                .padding(.trailing, 12)
            }
        }
        .font(.pane)
        .frame(height: PaneMetrics.topBarHeight)
        // The bar is taller than the strip the system treats as the title bar, so its bare parts move the window
        // all the way down.
        .movesWindow(isEnabled: configuration.extendsIntoTitleBar)
        .onWindowControlsChange(
            leadingInset: configuration.extendsIntoTitleBar && configuration.alignsWindowControls
                ? PaneMetrics.barPadding : nil
        ) {
            windowControls.frame = $0
        }
    }
}

/// The current workspace's name and icon. Clicking it lists the workspaces to switch to, then the app's own
/// workspace commands.
private struct PaneSwitcher<Route: PaneRoute>: View {
    let store: PaneStore<Route>
    let workspaceLabel: (String) -> PaneLabel
    let menu: () -> [PaneCommandSection]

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

            // Sections are identified by their place: untitled ones share an ID.
            ForEach(Array(menu().enumerated()), id: \.offset) { _, section in
                // An untitled section has no header. An empty title would still be given a row, left blank.
                if section.title.isEmpty {
                    Section { items(in: section) }
                } else {
                    Section(section.title) { items(in: section) }
                }
            }
        } label: {
            HStack(spacing: 4) {
                if let icon = current?.icon {
                    PaneIconView(icon)
                }
                Text(current?.title ?? "No Workspace")
                    .foregroundStyle(Color.paneLabel)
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

    private func items(in section: PaneCommandSection) -> some View {
        ForEach(section.commands) { command in
            Button(command.title) { store.run(command) }
                .disabled(!command.isEnabled)
        }
    }
}

/// The row of tabs in its well. Dragging a tab sideways moves it among the others.
///
/// Tabs are full width while there is room. With less, the selected tab stays full width so its title can be
/// read and the others share what is left. Once they would be too narrow to tell apart, the row scrolls.
private struct PaneTabBar<Route: PaneRoute>: View {
    let store: PaneStore<Route>
    let tabs: [PaneTab<Route>]
    let title: (PaneTab<Route>) -> String

    /// The drag in progress. It clears when the drag ends or is cancelled, and the tabs settle into place.
    @GestureState(resetTransaction: Transaction(animation: PaneTabDrag.settle)) private var drag: PaneTabDrag?

    /// A tab, or the gap before it. Gaps are identified by their place in the row, so they stay put while the
    /// tabs around them change places.
    private enum Slot: Identifiable {
        case separator(Int)
        case tab(Int, PaneTab<Route>)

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

    /// The well's border, which the row of tabs sits inside.
    private let inset: CGFloat = 1

    var body: some View {
        let selectedID = store.workspace?.selectedTabID
        let shape = RoundedRectangle(cornerRadius: PaneMetrics.tabRadius + inset)

        GeometryReader { proxy in
            let layout = PaneTabLayout(count: tabs.count, available: proxy.size.width - inset * 2)
            ScrollViewReader { scroll in
                ScrollView(.horizontal) {
                    row(layout, selectedID: selectedID)
                }
                .scrollIndicators(.hidden)
                .scrollDisabled(!layout.scrolls)
                .onChange(of: selectedID) { _, id in
                    guard let id else { return }
                    withAnimation(PaneTabDrag.settle) { scroll.scrollTo(SlotID.tab(id)) }
                }
                // The selected tab also stays in view when the bar is first laid out, resized, or gains or
                // loses a tab.
                .onChange(of: layout, initial: true) {
                    guard let selectedID else { return }
                    scroll.scrollTo(SlotID.tab(selectedID))
                }
                // Inset from the well, so a tab scrolled to either end shows whole.
                .padding(inset)
            }
            .scrollClipDisabled()
        }
        // As wide as the tabs at full width, or as much of that as the top bar has.
        .frame(maxWidth: PaneTabLayout.fullWidth(count: tabs.count) + inset * 2)
        .frame(height: PaneMetrics.tabHeight + inset * 2)
        .background(Color.paneWell, in: shape)
        .clipShape(shape)
        // The tabs sit in the title bar, where a drag would otherwise move the window.
        .blocksWindowDrag()
        .coordinateSpace(.named(PaneTabDrag.space))
    }

    private func row(_ layout: PaneTabLayout, selectedID: UUID?) -> some View {
        let reorder = reorder(layout, selectedID: selectedID)
        // The tabs in the order they appear, which differs from the stored order during a drag.
        let shown = reorder.map { reorder in
            var shown = tabs
            shown.insert(shown.remove(at: reorder.current), at: reorder.target)
            return shown
        } ?? tabs
        let slots = tabs.enumerated().flatMap { index, tab -> [Slot] in
            index > 0 ? [.separator(index), .tab(index, tab)] : [.tab(index, tab)]
        }

        return HStack(spacing: 0) {
            ForEach(slots) { slot in
                switch slot {
                case .separator(let index):
                    // A separator only shows between two unselected tabs. The space is always kept so tabs
                    // don't shift when the selection changes.
                    let isVisible = shown[index].id != selectedID && shown[index - 1].id != selectedID
                    Rectangle()
                        .fill(isVisible ? Color.paneSeparator : .clear)
                        .frame(width: PaneTabLayout.separator, height: 17)
                case .tab(let index, let tab):
                    let isSelected = tab.id == selectedID
                    let isDragged = drag?.tabID == tab.id
                    PaneTabItem(
                        title: title(tab),
                        width: isSelected ? layout.selectedWidth : layout.width,
                        isSelected: isSelected,
                        isCompact: layout.isCompact && !isSelected,
                        isRenaming: store.renamingTabID == tab.id,
                        canCloseOthers: tabs.count > 1,
                        onSelect: { store.selectTab(tab.id) },
                        onBeginRename: { store.beginRenamingTab(tab.id) },
                        onRename: { newTitle in
                            // Leaving the title as it was keeps the tab following its focused pane.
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
                    .animation(isDragged ? nil : PaneTabDrag.settle, value: reorder?.target)
                    .simultaneousGesture(
                        dragGesture(for: tab, at: index, layout: layout),
                        isEnabled: tabs.count > 1 && store.renamingTabID != tab.id
                    )
                }
            }
        }
        // Selecting a tab changes its width and its neighbors' along with it.
        .animation(PaneTabDrag.settle, value: selectedID)
    }

    private func reorder(_ layout: PaneTabLayout, selectedID: UUID?) -> PaneTabReorder? {
        guard let drag, tabs.count > 1, layout.available > 0,
              let current = tabs.firstIndex(where: { $0.id == drag.tabID })
        else { return nil }
        return PaneTabReorder(
            start: drag.startIndex, current: current, count: tabs.count,
            pitch: layout.width + PaneTabLayout.separator,
            span: (drag.tabID == selectedID ? layout.selectedWidth : layout.width) + PaneTabLayout.separator,
            translation: drag.translation
        )
    }

    /// Measured against the tab bar, which stays still, rather than the tab, which follows the pointer.
    private func dragGesture(for tab: PaneTab<Route>, at index: Int, layout: PaneTabLayout) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(PaneTabDrag.space))
            .onChanged { _ in
                // The tab being dragged is the one in front.
                if store.workspace?.selectedTabID != tab.id { store.selectTab(tab.id) }
            }
            .updating($drag) { value, state, _ in
                state = PaneTabDrag(
                    tabID: tab.id, startIndex: state?.startIndex ?? index, translation: value.translation.width
                )
            }
            .onEnded { value in
                guard layout.available > 0, tabs.count > 1 else { return }
                // Where the tab lands depends only on the width of the tabs it passes.
                let pitch = layout.width + PaneTabLayout.separator
                let reorder = PaneTabReorder(
                    start: index, current: index, count: tabs.count,
                    pitch: pitch, span: pitch, translation: value.translation.width
                )
                guard reorder.target != index else { return }
                withAnimation(PaneTabDrag.settle) {
                    store.moveTab(tab.id, to: reorder.target)
                }
            }
    }
}

/// How wide the tabs are in a tab bar of a given width.
struct PaneTabLayout: Equatable {
    static let separator: CGFloat = 1

    var count: Int
    /// The room for the tabs and the separators between them.
    var available: CGFloat

    /// The width of `count` tabs with none of them squeezed.
    static func fullWidth(count: Int) -> CGFloat {
        CGFloat(count) * PaneMetrics.tabWidth + CGFloat(max(count - 1, 0)) * separator
    }

    private var separators: CGFloat { CGFloat(max(count - 1, 0)) * Self.separator }

    /// Whether the tabs don't all fit at full width.
    var isCrowded: Bool { Self.fullWidth(count: count) > available }

    /// The selected tab's width. It stays full width for as long as the bar itself is that wide.
    var selectedWidth: CGFloat {
        min(PaneMetrics.tabWidth, max(available, PaneMetrics.minimumTabWidth))
    }

    /// The width of each tab that isn't selected: an equal share of what the selected tab leaves, down to the
    /// minimum.
    var width: CGFloat {
        guard isCrowded, count > 1 else { return PaneMetrics.tabWidth }
        let share = (available - selectedWidth - separators) / CGFloat(count - 1)
        return min(max(share, PaneMetrics.minimumTabWidth), PaneMetrics.tabWidth)
    }

    /// Whether the unselected tabs are too narrow to keep room for a close button beside their title.
    var isCompact: Bool { width < PaneMetrics.compactTabWidth }

    /// The width of the whole row.
    var contentWidth: CGFloat {
        count > 0 ? selectedWidth + CGFloat(count - 1) * width + separators : 0
    }

    /// Whether the row is wider than the bar, so it has to scroll.
    var scrolls: Bool { contentWidth > available + 0.5 }
}

/// Draws a tab's label as it is. The plain style dims a pressed label, and a tab stays pressed for as long as it
/// is being dragged.
private struct PaneTabButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

/// A tab being dragged along the tab bar.
private struct PaneTabDrag: Equatable {
    static let space = "PaneTabBar"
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
struct PaneTabReorder: Equatable {
    /// The dragged tab's index when the drag began.
    var start: Int
    /// The dragged tab's index now.
    var current: Int
    var count: Int
    /// The distance from one tab's leading edge to the next, for the tabs that aren't being dragged.
    var pitch: CGFloat
    /// The room the dragged tab takes up, which can be more than the others: its width and a separator.
    var span: CGFloat
    var translation: CGFloat

    /// The dragged tab's leading edge, measured from the first tab's and kept within the row. Every tab before
    /// it is one of the others, so its slots are a `pitch` apart.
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
        if current < index, index <= target { return -span }
        if target <= index, index < current { return span }
        return 0
    }
}

private struct PaneTabItem: View {
    let title: String
    let width: CGFloat
    let isSelected: Bool
    /// True for a tab squeezed by its neighbors. It gives its whole width to the title, and has no close button.
    let isCompact: Bool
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
    /// both sides centers the title in the tab. A compact tab only keeps the title off its edges.
    private var sideInset: CGFloat { isCompact ? 8 : 20 }

    /// The close button appears while the pointer is over the tab. Without a pointer, the selected tab shows it.
    private var showsClose: Bool {
        guard !isCompact else { return false }
        #if os(macOS)
        return isHovering
        #else
        return isSelected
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
                        .frame(height: PaneMetrics.tabHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PaneTabButtonStyle())
                .simultaneousGesture(TapGesture(count: 2).onEnded(onBeginRename))

                if showsClose {
                    closeButton
                }
            }
        }
        .foregroundStyle(Color.paneLabel)
        .frame(width: width)
        .background {
            if isSelected {
                Color.clear.paneSurface(RoundedRectangle(cornerRadius: PaneMetrics.tabRadius), outline: .focused)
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
                .foregroundStyle(isHoveringClose ? Color.paneSecondaryLabel : Color.paneTertiaryLabel)
                .frame(width: 16, height: 16)
                .background {
                    if isHoveringClose {
                        Circle().fill(Color.paneWell)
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
            .frame(height: PaneMetrics.tabHeight)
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
