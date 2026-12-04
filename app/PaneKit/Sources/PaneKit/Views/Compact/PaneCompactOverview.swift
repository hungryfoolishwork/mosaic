#if os(iOS)
import SwiftUI

/// The selected workspace's tabs side by side, each a small picture of what it shows, above a list of things a
/// new tab can start from. Choosing a tab goes to it, and choosing from the list opens it in a new tab.
struct PaneCompactOverview<Route: PaneRoute, Content: View>: View {
    let chrome: PaneCompactChrome<Route, Content>
    @Binding var isShowingOverview: Bool

    private var store: PaneStore<Route> { chrome.store }

    /// The space around and between the tabs' cards. Two cards and a hint of the third fit across the screen.
    private static var spacing: CGFloat { PaneCompactMetrics.margin }
    private static var cardRadius: CGFloat { 22 }
    /// A card's height for each point of its width, close to the screen's own shape.
    private static var cardAspect: CGFloat { 280.0 / 177.0 }

    var body: some View {
        GeometryReader { proxy in
            let cardWidth = max(0, (proxy.size.width - Self.spacing * 3) / 2)
            let starters = chrome.starters().filter { $0.route != nil }

            ScrollView {
                VStack(spacing: 0) {
                    if let workspace = store.workspace, !workspace.tabs.isEmpty {
                        ScrollView(.horizontal) {
                            LazyHStack(alignment: .top, spacing: Self.spacing) {
                                ForEach(workspace.tabs) { tab in
                                    card(
                                        for: tab, isSelected: tab.id == workspace.selectedTabID,
                                        width: cardWidth, screenWidth: proxy.size.width
                                    )
                                }
                            }
                            .padding(Self.spacing)
                        }
                        .scrollIndicators(.hidden)
                        // Cards are clipped by the screen, not by the row, so their shadows show.
                        .scrollClipDisabled()
                    }
                    list(starters)
                }
            }
            .animation(.snappy(duration: 0.25), value: store.workspace?.tabs.map(\.id))
        }
    }

    // MARK: Tabs

    private func card(for tab: PaneTab<Route>, isSelected: Bool, width: CGFloat, screenWidth: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: Self.cardRadius, style: .continuous)
        let description = tab.titlePane.map { chrome.description(of: $0) }
        let title = chrome.title(of: tab)

        return VStack(spacing: 8) {
            Button {
                store.selectTab(tab.id)
                isShowingOverview = false
            } label: {
                thumbnail(of: tab, scale: screenWidth > 0 ? width / screenWidth : 1)
                    .frame(width: width, height: (width * Self.cardAspect).rounded())
                    .background(Color.paneSurface)
                    .clipShape(shape)
                    .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
                    .overlay {
                        shape.strokeBorder(isSelected ? Color.indigo : Color.paneSeparator, lineWidth: isSelected ? 3 : 1)
                    }
                    .contentShape(shape)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .overlay(alignment: .topTrailing) {
                Button {
                    store.closeTab(tab.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Color.paneLabel)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle().inset(by: -8))
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .padding(8)
                .accessibilityLabel("Close \(title)")
            }
            HStack(spacing: 4) {
                if let description {
                    PaneCompactSymbol(description: description, weight: .regular)
                        .foregroundStyle(Color.paneSecondaryLabel)
                }
                Text(title)
                    .foregroundStyle(Color.paneLabel)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .font(.system(size: 12))
            .frame(width: width)
            .accessibilityHidden(true)
        }
    }

    /// What the tab shows, drawn at the screen's width and scaled down to the card. It is the app's own view
    /// for the pane the tab is named after, so it is what choosing the tab will show.
    @ViewBuilder
    private func thumbnail(of tab: PaneTab<Route>, scale: CGFloat) -> some View {
        if let pane = tab.titlePane, let route = pane.route, scale > 0 {
            GeometryReader { proxy in
                chrome.content(PaneContext(store: store, paneID: pane.id, tabID: tab.id, route: route, isFocused: false))
                    .id(route)
                    .frame(width: proxy.size.width / scale, height: proxy.size.height / scale)
                    .scaleEffect(scale, anchor: .topLeading)
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        } else {
            Color.clear
        }
    }

    // MARK: Starters

    /// Every other row is shaded, so a name is easy to follow across.
    private func list(_ starters: [PaneMenuItem<Route>]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(starters.enumerated()), id: \.offset) { index, item in
                Button {
                    if let route = item.route {
                        store.newTab(route)
                        isShowingOverview = false
                    }
                } label: {
                    HStack(spacing: 12) {
                        if let icon = item.icon {
                            PaneIconView(icon, size: PaneCompactMetrics.rowIconSize)
                        }
                        Text(item.title)
                            .foregroundStyle(Color.paneLabel)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 0)
                    }
                    .font(PaneCompactMetrics.rowFont)
                    .padding(.horizontal, 12)
                    .frame(height: PaneCompactMetrics.rowHeight)
                    .background {
                        if !index.isMultiple(of: 2) {
                            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.04))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, PaneCompactMetrics.margin)
        .padding(.vertical, 8)
    }
}

/// The button at the bottom of the tab overview that names the workspace whose tabs are showing. Its menu
/// switches to another, and lists the app's commands for workspaces below them.
struct PaneCompactWorkspacePicker<Route: PaneRoute, Content: View>: View {
    let chrome: PaneCompactChrome<Route, Content>
    let run: (PaneCommand) -> Void

    private var store: PaneStore<Route> { chrome.store }

    var body: some View {
        let label = store.workspace.map { chrome.workspaceLabel($0.id) }
        let selection = Binding<String?> {
            store.state.selectedWorkspaceID
        } set: { id in
            if let id { store.selectWorkspace(id) }
        }

        Menu {
            Picker("Workspace", selection: selection) {
                ForEach(store.workspaces) { workspace in
                    Text(chrome.workspaceLabel(workspace.id).title).tag(Optional(workspace.id))
                }
            }
            ForEach(chrome.workspaceMenu()) { section in
                Section(section.title) {
                    ForEach(section.commands) { command in
                        PaneCompactMenuButton(command: command, run: run)
                    }
                }
            }
        } label: {
            HStack(spacing: 8) {
                if let icon = label?.icon {
                    PaneIconView(icon, size: 22)
                }
                Text(label?.title ?? "Workspaces")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Color.paneLabel)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.paneSecondaryLabel)
            }
            .padding(.leading, 14)
            .padding(.trailing, 16)
            .frame(height: 44)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .frame(height: PaneCompactMetrics.barButtonSize)
        .padding(.horizontal, PaneCompactMetrics.barMargin)
        .offset(y: PaneCompactMetrics.barOffset)
        .accessibilityLabel("Workspace")
        .accessibilityValue(label?.title ?? "")
    }
}
#endif
