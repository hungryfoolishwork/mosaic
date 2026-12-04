#if os(iOS)
import SwiftUI

/// A tab on a phone: its focused pane filling the screen.
///
/// The bar at the top has the pane's title, which shows the workspace's tabs when tapped, and a menu of what
/// can be done with the pane and its tab. Showing the tabs shrinks the pane onto its card among them, and
/// choosing a card grows that tab's pane back out of it. The bar at the bottom switches between the tab's
/// panes, adds one, and shows the command palette. A swipe to either side also moves between the panes.
struct PaneCompactTab<Route: PaneRoute, Content: View>: View {
    let chrome: PaneCompactChrome<Route, Content>
    /// What the palette in an empty tab or pane can run.
    let sections: [PaneCommandSection]
    @Binding var isShowingOverview: Bool
    let run: (PaneCommand) -> Void
    let showPalette: () -> Void

    /// Whether the workspace's tabs are still drawn. They outlast `isShowingOverview` by long enough to fade
    /// under the pane that grows over them.
    @State private var isOverviewMounted = false
    /// Whether a tab chosen among the workspace's tabs is about to grow out of its card.
    @State private var isOpening = false
    /// Whether the map of the tab's panes is showing. It comes up when focus moves and goes again by itself.
    @State private var isShowingMap = false
    /// Counts the times the map was asked for, so each one restarts the wait before it goes.
    @State private var mapRequest = 0

    private var store: PaneStore<Route> { chrome.store }

    var body: some View {
        let tab = store.tab
        // Made here, not where they are placed, so moving them about doesn't make them again.
        let panes = panes(of: tab)

        ZStack {
            // Stays for as long as it takes to fade once the tabs are no longer showing.
            if isShowingOverview || isOverviewMounted {
                PaneCompactOverview(chrome: chrome, isShowingOverview: $isShowingOverview, isOpening: $isOpening)
                    .opacity(isShowingOverview ? 1 : 0)
                    .allowsHitTesting(isShowingOverview)
                    .accessibilityHidden(!isShowingOverview)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: isShowingOverview, initial: true) {
            if isShowingOverview { isOverviewMounted = true }
        }
        .task(id: isShowingOverview) {
            guard !isShowingOverview, isOverviewMounted else { return }
            try? await Task.sleep(for: .seconds(0.5))
            guard !Task.isCancelled else { return }
            isOverviewMounted = false
        }
        // The panes sit over the tabs, either filling the screen or shrunk onto the selected tab's card.
        .overlayPreferenceValue(PaneCompactSlotKey.self) { slot in
            GeometryReader { proxy in
                PaneCompactZoom(
                    slot: isShowingOverview ? slot.map { proxy[$0] } : nil,
                    isHidden: isShowingOverview && (tab == nil || isOpening),
                    size: proxy.size, insets: proxy.safeAreaInsets,
                    title: tab.map { chrome.title(of: $0) } ?? "",
                    open: { isShowingOverview = false },
                    close: { if let tab { store.closeTab(tab.id) } },
                    panes: panes
                )
            }
        }
        .background(Color.paneGutter, ignoresSafeAreaEdges: .all)
        .safeAreaBar(edge: .bottom, spacing: 0) {
            if isShowingOverview {
                PaneCompactWorkspacePicker(chrome: chrome, run: run)
            } else {
                paneBar(for: tab)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                title(for: tab)
            }
            .sharedBackgroundVisibility(.hidden)
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    menu(for: tab)
                } label: {
                    Label("Options", systemImage: "ellipsis")
                }
            }
        }
        .onChange(of: PaneCompactFocusKey(tab)) { old, new in
            // Moving between the panes of one tab shows where the new one sits among them.
            guard old.tabID == new.tabID, new.paneCount > 1, !isShowingOverview else { return }
            isShowingMap = true
            mapRequest += 1
        }
        .task(id: mapRequest) {
            guard isShowingMap else { return }
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            isShowingMap = false
        }
    }

    // MARK: Panes

    /// The tab's panes side by side, a screen each, in the order the switcher lists them. A swipe moves to the
    /// pane beside the one showing. Every pane stays in the hierarchy, so each keeps where it was scrolled to.
    @ViewBuilder
    private func panes(of tab: PaneTab<Route>?) -> some View {
        if let tab, !tab.isEmpty {
            PaneCompactPager(panes: orderedPanes(of: tab), focusedID: tab.focusedPaneID) { id in
                store.focus(id)
            } page: { pane in
                content(of: pane, in: tab, isFocused: pane.id == tab.focusedPaneID)
            }
            .id(tab.id)
        } else if store.configuration.showsCommandPalette {
            // An empty tab, or a workspace without one, starts from the palette.
            palette(placement: .tab, isActive: true)
                .id(tab?.id)
        }
    }

    @ViewBuilder
    private func content(of pane: Pane<Route>, in tab: PaneTab<Route>, isFocused: Bool) -> some View {
        if let route = pane.route {
            chrome.content(PaneContext(store: store, paneID: pane.id, tabID: tab.id, route: route, isFocused: isFocused))
                // Navigating gives the content a fresh identity, as pushing onto a navigation stack would.
                .id(route)
        } else if store.configuration.showsCommandPalette {
            palette(placement: .pane, isActive: isFocused)
        }
    }

    /// The palette where an empty tab or pane's content would be, at the bottom of the screen within reach.
    private func palette(placement: PaneCommandPalette.Placement, isActive: Bool) -> some View {
        PaneCommandPalette(
            sections: sections,
            placeholder: store.configuration.palettePlaceholder,
            placement: placement,
            isActive: isActive,
            isCompact: true,
            promptID: Binding {
                isActive ? store.palettePromptID : nil
            } set: { id in
                if isActive { store.palettePromptID = id }
            },
            onDismiss: { store.dismissPalette() }
        )
        .padding(.horizontal, PaneCompactMetrics.margin - 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    // MARK: Title

    /// The focused pane's title over the path that leads to it. Tapping it shows the workspace's tabs, and
    /// tapping it there goes back to the pane.
    private func title(for tab: PaneTab<Route>?) -> some View {
        let description = tab?.focusedPane.map { chrome.description(of: $0) }
        let title = description?.title ?? fallbackTitle(for: tab)
        let path = description?.ancestors.map(\.title).joined(separator: " › ") ?? ""
        let chevron = Image(systemName: "chevron.down")
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(.secondary)

        return Button {
            isShowingOverview.toggle()
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if path.isEmpty { chevron }
                }
                if !path.isEmpty {
                    HStack(spacing: 4) {
                        Text(path)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                        chevron
                    }
                }
            }
            .padding(.leading, 4)
            // The bar offers a title no room of its own, so it asks for what it needs, up to a limit.
            .frame(maxWidth: 220, alignment: .leading)
            .fixedSize()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(path.isEmpty ? title : "\(title), \(path)")
        .accessibilityHint(isShowingOverview ? "Shows the pane" : "Shows the tabs")
    }

    /// The title when there is no pane to name the screen after.
    private func fallbackTitle(for tab: PaneTab<Route>?) -> String {
        if tab != nil { return store.configuration.newTabTitle }
        return store.workspace.map { chrome.workspaceLabel($0.id).title } ?? ""
    }

    // MARK: Menu

    /// What can be done with the pane and its tab. The pane's history is here because the back button at the
    /// top leaves the tab.
    @ViewBuilder
    private func menu(for tab: PaneTab<Route>?) -> some View {
        ControlGroup {
            builtIn(.back, "Back", symbol: "chevron.left")
            builtIn(.forward, "Forward", symbol: "chevron.right")
        }
        Section {
            builtIn(.splitRight, "Split Right", symbol: "rectangle.split.2x1", leavesOverview: true)
            builtIn(.splitDown, "Split Down", symbol: "rectangle.split.1x2", leavesOverview: true)
        }
        Section {
            builtIn(.newTab, "New Tab", symbol: "plus", leavesOverview: true)
            builtIn(.renameTab, "Rename Tab", symbol: "pencil")
            builtIn(.closeTab, "Close Tab", symbol: "xmark")
        }
        Section {
            ForEach(chrome.paneActions()) { command in
                PaneCompactMenuButton(command: command, run: run)
            }
            if store.configuration.showsCommandPalette {
                Button("Commands", systemImage: "command", action: showPalette)
            }
        }
        Section {
            builtIn(.closePane, "Close Pane", symbol: "xmark", role: .destructive)
        }
    }

    /// A built-in command under the shorter title the menu has room for. Nil when its feature is off.
    @ViewBuilder
    private func builtIn(
        _ kind: PaneBuiltInCommand, _ title: String, symbol: String, role: ButtonRole? = nil,
        leavesOverview: Bool = false
    ) -> some View {
        if let command = store.command(kind) {
            PaneCompactMenuButton(command: command, title: title, symbol: symbol, role: role) { command in
                run(command)
                // What these make is in the tab, not among the tabs.
                if leavesOverview { isShowingOverview = false }
            }
        }
    }

    // MARK: Bottom bar

    /// The tab's panes in reading order, as the switcher lists them.
    private func orderedPanes(of tab: PaneTab<Route>) -> [Pane<Route>] {
        (tab.layout?.paneIDs ?? []).compactMap { tab.pane($0) }
    }

    private func paneBar(for tab: PaneTab<Route>?) -> some View {
        let panes = tab.map(orderedPanes) ?? []
        // The palette is already on screen in an empty tab or pane.
        let showsCommands = store.configuration.showsCommandPalette && !store.showsPaletteInPlace

        return ZStack {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    // A pane on its own has nothing to switch to.
                    if let tab, panes.count > 1 {
                        switcher(panes, in: tab)
                    }
                    if store.configuration.allowsSplits, tab?.focusedPane != nil {
                        Button {
                            store.split(.right)
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Color.paneLabel)
                                .frame(width: 32, height: 28)
                                .contentShape(Rectangle().inset(by: -8))
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .capsule)
                        .accessibilityLabel("New Pane")
                    }
                }
            }
            if showsCommands {
                Button(action: showPalette) {
                    Image(systemName: "command")
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(Color.paneLabel)
                        .frame(width: PaneCompactMetrics.barButtonSize, height: PaneCompactMetrics.barButtonSize)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("Commands")
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .frame(height: PaneCompactMetrics.barButtonSize)
        .padding(.horizontal, PaneCompactMetrics.barMargin)
        .offset(y: PaneCompactMetrics.barOffset)
        .overlay(alignment: .top) {
            if isShowingMap, let tab, panes.count > 1 {
                PaneCompactMap(tab: tab)
                    .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .bottom)))
                    // Sits just above the switcher.
                    .offset(y: PaneCompactMetrics.barOffset - PaneCompactMap<Route>.size.height - 4)
            }
        }
        .animation(.easeOut(duration: 0.2), value: isShowingMap)
    }

    /// One symbol for each of the tab's panes, the focused one marked. Tapping a symbol shows that pane.
    private func switcher(_ panes: [Pane<Route>], in tab: PaneTab<Route>) -> some View {
        HStack(spacing: 4) {
            ForEach(panes) { pane in
                let isFocused = pane.id == tab.focusedPaneID
                let description = chrome.description(of: pane)
                Button {
                    store.focus(pane.id)
                } label: {
                    PaneCompactSymbol(description: description)
                        .symbolVariant(isFocused ? .fill : .none)
                        .foregroundStyle(isFocused ? Color.paneLabel : Color.paneSecondaryLabel)
                        .frame(width: 24, height: 20)
                        .background {
                            if isFocused {
                                Capsule().fill(Color.primary.opacity(0.12))
                            }
                        }
                        // Taller than it looks, so a finger doesn't have to find a 20 point target.
                        .contentShape(Rectangle().inset(by: -8))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(description.title)
                .accessibilityAddTraits(isFocused ? .isSelected : [])
            }
        }
        .padding(4)
        .glassEffect(.regular.interactive(), in: .capsule)
    }
}

/// Panes laid out side by side, one to a screen, with the focused pane showing. Swiping to another pane gives
/// it focus, and focus that moves some other way brings its pane into view.
private struct PaneCompactPager<Route: PaneRoute, Page: View>: View {
    let panes: [Pane<Route>]
    let focusedID: UUID?
    let focus: (UUID) -> Void
    @ViewBuilder let page: (Pane<Route>) -> Page

    @State private var position: ScrollPosition
    /// The pane the scroll view is resting on, or passing over.
    @State private var shownID: UUID?
    /// Whether the scroll view is on its way to the focused pane, as it is to begin with. The panes it passes
    /// on the way are not being chosen.
    @State private var isFollowingFocus = true

    init(
        panes: [Pane<Route>], focusedID: UUID?, focus: @escaping (UUID) -> Void,
        @ViewBuilder page: @escaping (Pane<Route>) -> Page
    ) {
        self.panes = panes
        self.focusedID = focusedID
        self.focus = focus
        self.page = page
        _position = State(initialValue: ScrollPosition(idType: UUID.self))
        _shownID = State(initialValue: panes.first?.id)
    }

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 0) {
                ForEach(panes) { pane in
                    page(pane)
                        .frame(maxHeight: .infinity)
                        .containerRelativeFrame(.horizontal)
                        .accessibilityHidden(pane.id != focusedID)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition($position)
        .scrollIndicators(.hidden)
        // A pane on its own has nowhere to be swiped to, and shouldn't pull away from the edge.
        .scrollDisabled(panes.count < 2)
        .onScrollGeometryChange(for: Int.self) { geometry in
            // Which pane fills most of the screen.
            let width = geometry.containerSize.width
            return width > 0 ? Int((geometry.contentOffset.x / width).rounded()) : 0
        } action: { _, index in
            guard panes.indices.contains(index) else { return }
            show(panes[index].id)
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            // Starts on the focused pane, not on the first. And each pane is as wide as the screen, so a new
            // width would leave the scroll view between two of them.
            guard let index = panes.firstIndex(where: { $0.id == focusedID }) else { return }
            isFollowingFocus = panes[index].id != shownID
            position.scrollTo(x: CGFloat(index) * width)
        }
        .onScrollPhaseChange { _, phase in
            // A finger on the screen takes over from wherever the scroll view was headed.
            if phase == .interacting { isFollowingFocus = false }
        }
        .onChange(of: focusedID) {
            guard let focusedID, focusedID != shownID else { return }
            isFollowingFocus = true
            withAnimation(.snappy(duration: 0.3)) { position.scrollTo(id: focusedID) }
        }
    }

    /// Notes the pane that has come into view, and gives it focus when it was swiped to.
    private func show(_ id: UUID) {
        shownID = id
        if id == focusedID {
            isFollowingFocus = false
        } else if !isFollowingFocus {
            focus(id)
        }
    }
}

/// What the tab screen watches to tell when focus moved between panes of one tab.
private struct PaneCompactFocusKey: Equatable {
    var tabID: UUID?
    var paneID: UUID?
    var paneCount: Int

    init<Route>(_ tab: PaneTab<Route>?) {
        tabID = tab?.id
        paneID = tab?.focusedPaneID
        paneCount = tab?.panes.count ?? 0
    }
}

/// A small picture of how the tab's panes are split, with the focused pane filled in.
private struct PaneCompactMap<Route: PaneRoute>: View {
    let tab: PaneTab<Route>

    static var size: CGSize { CGSize(width: 96, height: 80) }
    private static var inset: CGFloat { 10 }

    var body: some View {
        let bounds = CGRect(origin: .zero, size: Self.size).insetBy(dx: Self.inset, dy: Self.inset)
        let frames = tab.layout?.arrangement(in: bounds, spacing: 3).frames ?? [:]

        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.dynamic(light: Color(white: 0.8), dark: Color(white: 0.3)))
            ForEach(tab.panes) { pane in
                if let frame = frames[pane.id] {
                    let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
                    shape
                        .fill(pane.id == tab.focusedPaneID ? Color.dynamic(light: .white, dark: Color(white: 0.85)) : .clear)
                        .overlay { shape.strokeBorder(Color.primary.opacity(0.25), lineWidth: 1) }
                        .frame(width: frame.width, height: frame.height)
                        .offset(x: frame.minX, y: frame.minY)
                }
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
#endif
