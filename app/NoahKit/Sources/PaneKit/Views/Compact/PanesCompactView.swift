#if os(iOS)
import SwiftUI

/// The same workspaces, tabs and panes as `PanesView`, laid out for a phone.
///
/// A phone has room for one pane at a time. The first screen lists the workspaces and the tabs in each, above
/// a field that searches the commands.
/// Choosing a tab shows its focused pane. A swipe to either side, or a switcher at the bottom, reaches the
/// tab's other panes. Tapping the title shows the workspace's tabs as cards, above a list of things a new tab
/// can start from.
///
/// It reads and changes the same `PaneStore` as `PanesView`, so a layout made in one shows in the other. Use it
/// where the width is compact:
///
/// ```swift
/// if horizontalSizeClass == .compact {
///     PanesCompactView(store, describe: describe, content: content)
/// } else {
///     PanesView(store, describe: describe, content: content)
/// }
/// ```
///
/// The view brings its own navigation stack, so don't put it inside another.
public struct PanesCompactView<Route: PaneRoute, Content: View>: View {
    private let chrome: PaneCompactChrome<Route, Content>
    private let addWorkspace: (@MainActor () -> Void)?
    private let showSettings: (@MainActor () -> Void)?

    /// Whether a tab is showing over the list of workspaces.
    @State private var isShowingTab: Bool
    /// Whether the tab screen is showing the workspace's tabs instead of a pane.
    @State private var isShowingOverview = false
    /// What has been typed into the search field.
    @State private var query = ""
    /// What had focus when the search came up, to tell whether a command it ran went somewhere.
    @State private var focusBeforePalette: PaneCompactFocus<Route>?

    private var store: PaneStore<Route> { chrome.store }

    /// - Parameters:
    ///   - store: The state to show and act on.
    ///   - workspaceLabel: The title and icon for a workspace ID. Defaults to showing the ID.
    ///   - workspaceMenu: Commands listed in the workspace switcher below the workspaces, as in `PanesView`.
    ///   - workspaceActions: Commands for one workspace, given its ID, such as closing it. They are listed
    ///     behind the "•••" button beside the workspace's name.
    ///   - commands: Your sections for the command palette, listed with the built-in commands.
    ///   - paneActions: Your commands for the "•••" menu of the pane that is showing.
    ///   - tabIcon: The icon beside each tab the search lists to go to.
    ///   - starters: What a new tab can start from, such as the files at the top of a workspace. Listed below
    ///     the tabs in the tab overview, where choosing one opens it in a new tab.
    ///   - addWorkspace: Called by the "+" button below the list of workspaces. Without it there is no button.
    ///   - showSettings: Called by the gear button below the list of workspaces, for an app that has settings
    ///     to show. Without it there is no button.
    ///   - describe: The title, icon and breadcrumb for a route.
    ///   - content: The view for a pane.
    public init(
        _ store: PaneStore<Route>,
        workspaceLabel: @escaping (String) -> PaneLabel = { PaneLabel($0) },
        workspaceMenu: @escaping () -> [PaneCommandSection] = { [] },
        workspaceActions: @escaping (String) -> [PaneCommand] = { _ in [] },
        commands: @escaping () -> [PaneCommandSection] = { [] },
        paneActions: @escaping () -> [PaneCommand] = { [] },
        tabIcon: PaneIcon = .tab,
        starters: @escaping () -> [PaneMenuItem<Route>] = { [] },
        addWorkspace: (@MainActor () -> Void)? = nil,
        showSettings: (@MainActor () -> Void)? = nil,
        describe: @escaping (Route) -> PaneDescription<Route>,
        @ViewBuilder content: @escaping (PaneContext<Route>) -> Content
    ) {
        self.chrome = PaneCompactChrome(
            store: store, workspaceLabel: workspaceLabel, workspaceMenu: workspaceMenu,
            workspaceActions: workspaceActions, commands: commands, paneActions: paneActions, tabIcon: tabIcon,
            starters: starters, describe: describe, content: content
        )
        self.addWorkspace = addWorkspace
        self.showSettings = showSettings
        // Opens where the app was left: on the selected tab when there is one.
        _isShowingTab = State(initialValue: store.tab != nil)
    }

    public var body: some View {
        let sections = sections
        let search = PaneCompactSearch(store: store, sections: sections, query: $query)

        NavigationStack {
            PaneCompactHome(
                chrome: chrome, search: search, isSearching: isSearchingWorkspaces, addWorkspace: addWorkspace,
                showSettings: showSettings,
                run: run, openTab: openTab, newTab: newTab
            )
            .navigationDestination(isPresented: $isShowingTab) {
                PaneCompactTab(
                    chrome: chrome, search: search,
                    isShowingOverview: $isShowingOverview.animation(PaneCompactMetrics.zoom), run: run,
                    showPalette: showPalette
                )
            }
        }
        // Over a tab the search is a screen of its own. The list of workspaces has the field in its own bar.
        .fullScreenCover(isPresented: isSearchingTab) {
            PaneCompactSearchScreen(search: search)
        }
        .background { PaneShortcuts(commands: shortcutCommands(in: sections), run: run) }
        .focusedSceneValue(store)
        .onChange(of: store.tab == nil) { leaveWorkspaceWithoutTabs() }
        .onChange(of: isShowingOverview) { leaveWorkspaceWithoutTabs() }
        .onChange(of: isShowingTab) {
            if !isShowingTab { isShowingOverview = false }
        }
        .onChange(of: store.isPalettePresented) { followPalette() }
        .onChange(of: store.palettePromptID) {
            // A prompt starts from what it already has, such as a tab's name, and leaving one starts over.
            query = search.prompt?.text ?? ""
        }
        .onChange(of: query) {
            // What a prompt said was about the text as it was.
            if store.paletteRefusal != nil { store.paletteRefusal = nil }
        }
    }

    // MARK: Navigation

    private func openTab(_ tabID: UUID, in workspaceID: String) {
        store.selectWorkspace(workspaceID)
        store.selectTab(tabID)
        isShowingOverview = false
        isShowingTab = true
    }

    private func newTab(in workspaceID: String) {
        store.selectWorkspace(workspaceID)
        store.newTab()
        isShowingOverview = false
        isShowingTab = true
    }

    /// A workspace whose last tab has closed has no pane to show, so the tab screen gives way to the list. The
    /// overview stays, since it is also where a new tab is started.
    private func leaveWorkspaceWithoutTabs() {
        if store.tab == nil, isShowingTab, !isShowingOverview {
            isShowingTab = false
        }
    }

    /// A command run from the palette may open something or switch tabs. When it does, the screen follows, so
    /// what was asked for is what shows.
    private func followPalette() {
        if store.isPalettePresented {
            focusBeforePalette = PaneCompactFocus(store)
        } else if let before = focusBeforePalette {
            focusBeforePalette = nil
            query = ""
            guard PaneCompactFocus(store) != before, store.tab != nil else { return }
            withAnimation(PaneCompactMetrics.zoom) { isShowingOverview = false }
            isShowingTab = true
        }
    }

    // MARK: Search

    private var isSearching: Bool {
        store.configuration.showsCommandPalette && store.isPalettePresented
    }

    /// Whether the field below the list of workspaces is in use.
    private var isSearchingWorkspaces: Binding<Bool> {
        Binding {
            isSearching && !isShowingTab
        } set: { isPresented in
            if isPresented {
                showPalette()
            } else if !isShowingTab {
                store.dismissPalette()
            }
        }
    }

    /// Whether the search is showing over a tab.
    private var isSearchingTab: Binding<Bool> {
        Binding {
            isSearching && isShowingTab
        } set: { isPresented in
            if !isPresented { store.dismissPalette() }
        }
    }

    private func showPalette() {
        guard store.configuration.showsCommandPalette, !store.isPalettePresented else { return }
        store.palettePromptID = nil
        store.isPalettePresented = true
    }

    /// Runs a command. One that needs further input shows its prompt in the search field instead.
    private func run(_ command: PaneCommand) {
        guard command.isEnabled else { return }
        guard command.prompt != nil, store.configuration.showsCommandPalette else {
            command.action()
            return
        }
        store.palettePromptID = command.id
        store.isPalettePresented = true
    }

    // MARK: Commands

    /// The built-in commands a phone lists. Moving between panes is done with a swipe, and going back with the
    /// buttons at the bottom of a tab. There is no split to rearrange, or to expand a pane over.
    private static var builtInCommands: [PaneBuiltInCommand] {
        [.splitRight, .splitDown, .closePane, .newTab, .renameTab, .closeTab]
    }

    private var sections: [PaneCommandSection] {
        store.paletteSections(
            builtIn: Self.builtInCommands, commands: chrome.commands(), workspaceLabel: chrome.workspaceLabel,
            tabIcon: chrome.tabIcon, describe: chrome.describe
        )
    }

    /// Every command that has a keyboard shortcut, for when a keyboard is attached. Some are not listed in the
    /// search because the screen has a button for them.
    private func shortcutCommands(in sections: [PaneCommandSection]) -> [PaneCommand] {
        sections.flatMap(\.commands) + [.back, .forward, .commandPalette].compactMap(store.command)
    }
}

/// What the phone's screens are given to draw with: the store, and the app's side of the chrome.
@MainActor
struct PaneCompactChrome<Route: PaneRoute, Content: View> {
    let store: PaneStore<Route>
    let workspaceLabel: (String) -> PaneLabel
    let workspaceMenu: () -> [PaneCommandSection]
    let workspaceActions: (String) -> [PaneCommand]
    let commands: () -> [PaneCommandSection]
    let paneActions: () -> [PaneCommand]
    let tabIcon: PaneIcon
    let starters: () -> [PaneMenuItem<Route>]
    let describe: (Route) -> PaneDescription<Route>
    let content: (PaneContext<Route>) -> Content

    func title(of tab: PaneTab<Route>) -> String {
        store.title(of: tab, describe: describe)
    }

    /// How a pane appears in the chrome. An empty pane has no route to describe, so it gets a stand-in title.
    func description(of pane: Pane<Route>) -> PaneDescription<Route> {
        pane.route.map(describe) ?? PaneDescription(store.configuration.newPaneTitle, symbol: "square.dashed")
    }
}

/// Where the store's focus is: the workspace, tab and pane, and what the pane shows.
private struct PaneCompactFocus<Route: PaneRoute>: Equatable {
    var workspaceID: String?
    var tabID: UUID?
    var paneID: UUID?
    var route: Route?

    @MainActor
    init(_ store: PaneStore<Route>) {
        workspaceID = store.state.selectedWorkspaceID
        tabID = store.tab?.id
        paneID = store.focusedPane?.id
        route = store.focusedPane?.route
    }
}

/// Sizes taken from the design mocks for a phone.
enum PaneCompactMetrics {
    /// The space between the screen's edge and what floats over the content.
    static let margin: CGFloat = 16
    /// The height of a row that opens something.
    static let rowHeight: CGFloat = 52
    static let rowIconSize: CGFloat = 24
    static let rowFont = Font.system(size: 16)
    /// The height of the round glass buttons at the bottom of the screen.
    static let barButtonSize: CGFloat = 48
    /// How far the bottom bar's buttons sit in from the sides of the screen.
    static let barMargin: CGFloat = 28
    /// How far the bottom bar sits below the safe area's edge, to line up with a system toolbar's buttons.
    static let barOffset: CGFloat = 6
    /// How round the corners of a tab's card are in the tab overview.
    static let cardRadius: CGFloat = 22
    /// How far down a card its picture starts, which keeps a first line clear of the close button.
    static let cardContentInset: CGFloat = 24
    /// How a tab moves between filling the screen and sitting in its card.
    static let zoom = Animation.snappy(duration: 0.35)
}

// MARK: Shared pieces

/// A command as a menu item. A command's icon shows when it is a symbol, which is what a menu can draw. One
/// that only asks for a choice is a submenu of the choices, with a tick beside the one in use.
struct PaneCompactMenuButton: View {
    let command: PaneCommand
    var title: String?
    var symbol: String?
    var role: ButtonRole?
    let run: (PaneCommand) -> Void

    var body: some View {
        if let sections = command.submenu {
            Menu {
                ForEach(sections) { section in
                    // A section with no title is set apart by a line alone.
                    if section.title.isEmpty {
                        Section { choices(in: section) }
                    } else {
                        Section(section.title) { choices(in: section) }
                    }
                }
            } label: {
                label
            }
            .disabled(!command.isEnabled)
        } else {
            Button(role: role) {
                run(command)
            } label: {
                label
            }
            .disabled(!command.isEnabled)
        }
    }

    private func choices(in section: PaneCommandSection) -> some View {
        ForEach(section.commands) { choice in
            if choice.isChosen {
                Toggle(choice.title, isOn: Binding { true } set: { _ in run(choice) })
            } else {
                PaneCompactMenuButton(command: choice, run: run)
            }
        }
    }

    @ViewBuilder
    private var label: some View {
        if let symbol = symbol ?? command.icon?.symbolName {
            Label(title ?? command.title, systemImage: symbol)
        } else {
            Text(title ?? command.title)
        }
    }
}

extension PaneIcon {

    /// The SF Symbol's name, for an icon that is one.
    var symbolName: String? {
        if case .symbol(let name, _) = source { name } else { nil }
    }
}

/// A route's symbol where the chrome draws in one color, or its icon when it has no symbol.
struct PaneCompactSymbol<Route: PaneRoute>: View {
    let description: PaneDescription<Route>
    var size: CGFloat = 12
    var weight: Font.Weight = .medium

    var body: some View {
        if let symbol = description.symbol ?? description.icon?.symbolName {
            Image(systemName: symbol)
                .font(.system(size: size, weight: weight))
        } else if let icon = description.icon {
            PaneIconView(icon, size: size + 4)
        }
    }
}
#endif
