#if os(iOS)
import SwiftUI

/// The selected workspace's tabs as cards in two columns, each a small picture of what it shows, above a list
/// of things a new tab can start from. Choosing a tab goes to it, and choosing from the list opens it in a new
/// tab.
///
/// `PaneCompactZoom` draws the selected tab's own panes over its card, so the tab that shrank into the card is
/// the one that grows back out of it. The card's picture is still under them, ready for when another tab is
/// chosen and the panes leave.
struct PaneCompactOverview<Route: PaneRoute, Content: View>: View {
    let chrome: PaneCompactChrome<Route, Content>
    @Binding var isShowingOverview: Bool
    /// Whether a tab was chosen and is about to grow out of its card. Until it does, its card shows its picture.
    @Binding var isOpening: Bool

    private var store: PaneStore<Route> { chrome.store }

    /// The space around and between the tabs' cards.
    private static var spacing: CGFloat { PaneCompactMetrics.margin }
    /// A card's height for each point of its width.
    private static var cardAspect: CGFloat { 248.0 / 177.0 }

    var body: some View {
        GeometryReader { proxy in
            let cardWidth = max(0, ((proxy.size.width - Self.spacing * 3) / 2).rounded(.down))
            let starters = chrome.starters().filter { $0.route != nil }

            ScrollViewReader { scroll in
                ScrollView {
                    VStack(spacing: 0) {
                        if let workspace = store.workspace, !workspace.tabs.isEmpty {
                            PaneCompactGrid(spacing: Self.spacing, rowSpacing: Self.spacing * 2) {
                                ForEach(workspace.tabs) { tab in
                                    card(
                                        for: tab, isSelected: tab.id == workspace.selectedTabID,
                                        width: cardWidth, screenWidth: proxy.size.width
                                    )
                                }
                            }
                            .padding(Self.spacing)
                        }
                        list(starters)
                    }
                }
                .allowsHitTesting(!isOpening)
                .animation(.snappy(duration: 0.25), value: store.workspace?.tabs.map(\.id))
                .onAppear {
                    // Starts with the selected tab's card in view, since that is where the tab shrinks to.
                    if let id = store.tab?.id { scroll.scrollTo(id, anchor: .center) }
                }
            }
        }
    }

    /// Goes to a tab the way choosing its card should look: the pane grows out of that card. The change is made
    /// first and without animation, which puts the tab's panes on the card, out of sight. The growing starts
    /// a moment later, once they have been drawn there and have had time to load what they show.
    private func open(_ change: () -> Void) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            isOpening = true
            change()
        }
        Task {
            try? await Task.sleep(for: .milliseconds(80))
            isOpening = false
            isShowingOverview = false
        }
    }

    // MARK: Tabs

    private func card(for tab: PaneTab<Route>, isSelected: Bool, width: CGFloat, screenWidth: CGFloat) -> some View {
        let size = CGSize(width: width, height: (width * Self.cardAspect).rounded())
        // The pane choosing the tab will show, or the one it is named after while that one is empty.
        let pane = tab.focusedPane.flatMap { $0.route == nil ? nil : $0 } ?? tab.titlePane
        let description = pane.map { chrome.description(of: $0) }
        let title = chrome.title(of: tab)

        // The selected tab's panes are drawn over its card, and bring a shadow and buttons of their own.
        let isCovered = isSelected && !isOpening

        return VStack(spacing: 8) {
            thumbnail(of: pane, in: tab, scale: screenWidth > 0 ? width / screenWidth : 1)
                .frame(width: size.width, height: size.height)
                .clipShape(PaneCompactCardChrome.shape())
                .background { PaneCompactCardChrome.background(isRaised: !isCovered) }
                .overlay {
                    PaneCompactCardChrome(title: title, isSelected: isSelected) {
                        if isSelected {
                            isShowingOverview = false
                        } else {
                            open { store.selectTab(tab.id) }
                        }
                    } close: {
                        store.closeTab(tab.id)
                    }
                }
                .accessibilityHidden(isCovered)
                .anchorPreference(key: PaneCompactSlotKey.self, value: .bounds) { isSelected ? $0 : nil }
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
    /// for the pane, laid out as `PaneCompactZoom` lays out the selected tab's, so one can stand in for the
    /// other.
    @ViewBuilder
    private func thumbnail(of pane: Pane<Route>?, in tab: PaneTab<Route>, scale: CGFloat) -> some View {
        if let pane, let route = pane.route, scale > 0 {
            GeometryReader { proxy in
                chrome.content(PaneContext(
                    store: store, paneID: pane.id, tabID: tab.id, route: route, isFocused: false, isVisible: false
                ))
                    .id(chrome.describe(route).contentIdentity(of: route))
                    .frame(width: proxy.size.width / scale, height: proxy.size.height / scale)
                    .scaleEffect(scale, anchor: .topLeading)
                    .offset(y: PaneCompactMetrics.cardContentInset)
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
                        open { store.newTab(route) }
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
        .padding(.bottom, 8)
    }
}

/// Where the selected tab's card is among the others, for `PaneCompactZoom` to draw the tab over.
struct PaneCompactSlotKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

/// What every tab's card has over its picture: an outline, which is a ring on the selected tab, and a button
/// that closes the tab. Tapping anywhere else on the card goes to the tab.
struct PaneCompactCardChrome: View {
    let title: String
    let isSelected: Bool
    /// How round the corners are, which changes while a tab is on its way to or from its card.
    var radius: CGFloat = PaneCompactMetrics.cardRadius
    let open: () -> Void
    let close: () -> Void

    static func shape(radius: CGFloat = PaneCompactMetrics.cardRadius) -> RoundedRectangle {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
    }

    /// What a card stands on. Its shadow is cast by this shape, which costs less than casting one from
    /// whatever the card shows.
    static func background(radius: CGFloat = PaneCompactMetrics.cardRadius, isRaised: Bool = true) -> some View {
        shape(radius: radius)
            .fill(Color.paneSurface)
            .shadow(color: .black.opacity(isRaised ? 0.12 : 0), radius: 12, y: 4)
    }

    var body: some View {
        let shape = Self.shape(radius: radius)

        Button(action: open) {
            shape
                .strokeBorder(isSelected ? Color.indigo : Color.paneSeparator, lineWidth: isSelected ? 3 : 1)
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .overlay(alignment: .topTrailing) {
            Button(action: close) {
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
    }
}

/// Lays cards out in two columns of equal width, filling each row from the leading side.
private struct PaneCompactGrid: Layout {
    var spacing: CGFloat
    var rowSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 0
        let rows = CGFloat((subviews.count + 1) / 2)
        let height = rows * rowHeight(of: subviews, width: width) + max(0, rows - 1) * rowSpacing
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let column = columnWidth(in: bounds.width)
        let height = rowHeight(of: subviews, width: bounds.width)
        for (index, subview) in subviews.enumerated() {
            let origin = CGPoint(
                x: bounds.minX + CGFloat(index % 2) * (column + spacing),
                y: bounds.minY + CGFloat(index / 2) * (height + rowSpacing)
            )
            subview.place(at: origin, proposal: ProposedViewSize(width: column, height: height))
        }
    }

    private func columnWidth(in width: CGFloat) -> CGFloat {
        max(0, (width - spacing) / 2)
    }

    /// Every row is as tall as the tallest card.
    private func rowHeight(of subviews: Subviews, width: CGFloat) -> CGFloat {
        let proposal = ProposedViewSize(width: columnWidth(in: width), height: nil)
        return subviews.map { $0.sizeThatFits(proposal).height }.max() ?? 0
    }
}

/// The selected tab's panes, which fill the screen until the workspace's tabs are showing and then shrink onto
/// the tab's card. They are the same views throughout, so a pane comes back as it was left.
struct PaneCompactZoom<Panes: View>: View {
    /// Where the tab's card is in this view's space. Nil while the panes fill the space.
    let slot: CGRect?
    /// Whether the panes are out of sight: the tabs are showing, and either none is selected or the one just
    /// chosen is still showing its picture.
    let isHidden: Bool
    /// The space the panes fill, and how far it is from the screen's edges.
    let size: CGSize
    let insets: EdgeInsets
    /// The tab's title, for the card's buttons.
    let title: String
    let open: () -> Void
    let close: () -> Void
    let panes: Panes

    var body: some View {
        let isCard = slot != nil
        let box = slot ?? CGRect(origin: .zero, size: size)
        let scale = size.width > 0 ? box.width / size.width : 1
        let radius = isCard ? PaneCompactMetrics.cardRadius : 0
        // Filling the screen, the panes draw under the bars, so the card's edges start out at the screen's.
        let bleed = isCard ? EdgeInsets() : insets

        panes
            .frame(width: size.width, height: size.height)
            .background(Color.paneSurface, ignoresSafeAreaEdges: .all)
            .allowsHitTesting(!isCard)
            .accessibilityHidden(isCard)
            .scaleEffect(scale, anchor: .topLeading)
            .offset(y: isCard ? PaneCompactMetrics.cardContentInset : 0)
            .frame(width: box.width, height: box.height, alignment: .topLeading)
            .padding(bleed)
            .clipShape(PaneCompactCardChrome.shape(radius: radius))
            .background { PaneCompactCardChrome.background(radius: radius, isRaised: isCard) }
            .overlay {
                PaneCompactCardChrome(title: title, isSelected: true, radius: radius, open: open, close: close)
                    .opacity(isCard ? 1 : 0)
                    .allowsHitTesting(isCard)
                    .accessibilityHidden(!isCard)
            }
            .padding(EdgeInsets(top: -bleed.top, leading: -bleed.leading, bottom: -bleed.bottom, trailing: -bleed.trailing))
            .offset(x: box.minX, y: box.minY)
            .animation(PaneCompactMetrics.zoom, value: isCard)
            .opacity(isHidden ? 0 : 1)
            .allowsHitTesting(!isHidden)
            // The panes come into sight at once, even as they start to grow.
            .animation(nil, value: isHidden)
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
