import SwiftUI

/// The commands PaneKit provides itself. Use these to look up or change their shortcuts in `PaneKeymap`.
public enum PaneBuiltInCommand: String, CaseIterable, Sendable {
    case commandPalette
    case splitLeft
    case splitRight
    case splitUp
    case splitDown
    /// Evens out the tab's split, so that its panes come out the same size along each axis.
    case balancePanes
    case expandPane
    /// Lifts the focused pane out of the split to float over the others, or puts it back.
    case floatPane
    /// Puts the focused floating pane away as a chip at the bottom of the tab.
    case minimizePane
    case closePane
    case focusLeft
    case focusRight
    case focusUp
    case focusDown
    /// Gives the focus to the pane after the focused one in the tab, going around at the end.
    case nextPane
    /// Gives the focus to the pane before the focused one in the tab, going around at the start.
    case previousPane
    case movePaneLeft
    case movePaneRight
    case movePaneUp
    case movePaneDown
    case back
    case forward
    case newTab
    case closeTab
    case nextTab
    case previousTab
    case renameTab
}

extension PaneBuiltInCommand {
    /// The `PaneCommand.id` of the built-in command.
    public var commandID: String { "panekit.\(rawValue)" }

    /// The built-in commands as the palette lists them, under its headings. The command that shows the
    /// palette is left out, since the palette is already showing.
    static let paletteGroups: [(title: String, commands: [PaneBuiltInCommand])] = [
        (PaneCommandSection.panesTitle, [
            .splitLeft, .splitRight, .splitUp, .splitDown, .balancePanes,
            .expandPane, .floatPane, .minimizePane, .closePane,
            .nextPane, .previousPane, .focusLeft, .focusRight, .focusUp, .focusDown,
            .movePaneLeft, .movePaneRight, .movePaneUp, .movePaneDown,
        ]),
        (PaneCommandSection.tabsTitle, [.newTab, .closeTab, .renameTab, .nextTab, .previousTab]),
        (PaneCommandSection.navigationTitle, [.back, .forward]),
    ]
}

/// The keyboard shortcuts for the built-in commands. Assign nil to leave a command without one.
///
/// A command can answer to more than one shortcut. The one set here by subscript is shown beside the command,
/// and those under `alternates` work as well without being shown. Splitting right and down start with ⌘D and
/// ⇧⌘D as alternates.
public struct PaneKeymap: Sendable {
    private var shortcuts: [PaneBuiltInCommand: KeyboardShortcut]
    private var alternates: [PaneBuiltInCommand: [KeyboardShortcut]]

    public init() {
        shortcuts = [
            .commandPalette: KeyboardShortcut("p", modifiers: [.command, .shift]),
            .splitLeft: KeyboardShortcut(.leftArrow, modifiers: [.command, .shift]),
            .splitRight: KeyboardShortcut(.rightArrow, modifiers: [.command, .shift]),
            .splitUp: KeyboardShortcut(.upArrow, modifiers: [.command, .shift]),
            .splitDown: KeyboardShortcut(.downArrow, modifiers: [.command, .shift]),
            .balancePanes: KeyboardShortcut("=", modifiers: [.command, .control]),
            .expandPane: KeyboardShortcut(.return, modifiers: [.command, .shift]),
            .floatPane: KeyboardShortcut("/", modifiers: [.command, .shift]),
            .closePane: KeyboardShortcut("w", modifiers: .command),
            .focusLeft: KeyboardShortcut(.leftArrow, modifiers: [.command, .option]),
            .focusRight: KeyboardShortcut(.rightArrow, modifiers: [.command, .option]),
            .focusUp: KeyboardShortcut(.upArrow, modifiers: [.command, .option]),
            .focusDown: KeyboardShortcut(.downArrow, modifiers: [.command, .option]),
            .movePaneLeft: KeyboardShortcut(.leftArrow, modifiers: [.command, .control]),
            .movePaneRight: KeyboardShortcut(.rightArrow, modifiers: [.command, .control]),
            .movePaneUp: KeyboardShortcut(.upArrow, modifiers: [.command, .control]),
            .movePaneDown: KeyboardShortcut(.downArrow, modifiers: [.command, .control]),
            .nextPane: KeyboardShortcut("]", modifiers: .command),
            .previousPane: KeyboardShortcut("[", modifiers: .command),
            .back: KeyboardShortcut("[", modifiers: [.command, .option]),
            .forward: KeyboardShortcut("]", modifiers: [.command, .option]),
            .newTab: KeyboardShortcut("t", modifiers: .command),
            .closeTab: KeyboardShortcut("w", modifiers: [.command, .shift]),
            .nextTab: KeyboardShortcut("]", modifiers: [.command, .shift]),
            .previousTab: KeyboardShortcut("[", modifiers: [.command, .shift]),
            .renameTab: KeyboardShortcut("r", modifiers: [.command, .shift]),
        ]
        alternates = [
            .splitRight: [KeyboardShortcut("d", modifiers: .command)],
            .splitDown: [KeyboardShortcut("d", modifiers: [.command, .shift])],
        ]
    }

    public subscript(command: PaneBuiltInCommand) -> KeyboardShortcut? {
        get { shortcuts[command] }
        set { shortcuts[command] = newValue }
    }

    /// The other shortcuts that run a command. Removing a command's main shortcut leaves these in place.
    public subscript(alternates command: PaneBuiltInCommand) -> [KeyboardShortcut] {
        get { alternates[command] ?? [] }
        set { alternates[command] = newValue }
    }
}

extension PaneStore {

    /// The built-in commands that apply under the current configuration, grouped the way a menu would list them.
    public var builtInCommandGroups: [[PaneCommand]] {
        let groups: [[PaneBuiltInCommand]] = [
            [.commandPalette],
            [
                .splitLeft, .splitRight, .splitUp, .splitDown, .balancePanes,
                .expandPane, .floatPane, .minimizePane, .closePane,
            ],
            [.focusLeft, .focusRight, .focusUp, .focusDown, .nextPane, .previousPane],
            [.movePaneLeft, .movePaneRight, .movePaneUp, .movePaneDown],
            [.back, .forward],
            [.newTab, .closeTab, .nextTab, .previousTab, .renameTab],
        ]
        return groups
            .map { $0.compactMap(command) }
            .filter { !$0.isEmpty }
    }

    public var builtInCommands: [PaneCommand] {
        builtInCommandGroups.flatMap { $0 }
    }

    /// A built-in command, or nil when the configuration turns its feature off.
    public func command(_ kind: PaneBuiltInCommand) -> PaneCommand? {
        let tab = tab
        let pane = tab?.focusedPane
        let isFloating = pane.map { tab?.isFloating($0.id) == true } ?? false
        let tabCount = workspace?.tabs.count ?? 0

        func make(_ title: String, enabled: Bool = true, _ action: @escaping @MainActor () -> Void) -> PaneCommand {
            PaneCommand(
                id: kind.commandID, title: title,
                shortcut: configuration.keymap[kind], alternateShortcuts: configuration.keymap[alternates: kind],
                isEnabled: enabled, action: action
            )
        }

        switch kind {
        case .commandPalette:
            guard configuration.showsCommandPalette else { return nil }
            return make("Command Palette") { self.togglePalette() }

        case .splitLeft, .splitRight, .splitUp, .splitDown:
            guard configuration.allowsSplits else { return nil }
            let direction: SplitDirection
            let title: String
            switch kind {
            case .splitLeft: (direction, title) = (.left, "Split Pane Left")
            case .splitRight: (direction, title) = (.right, "Split Pane Right")
            case .splitUp: (direction, title) = (.up, "Split Pane Up")
            default: (direction, title) = (.down, "Split Pane Down")
            }
            // A floating pane isn't split.
            return make(title, enabled: pane != nil && !isFloating) {
                self.split(direction)
            }
        case .balancePanes:
            guard configuration.allowsSplits else { return nil }
            // Floating panes are outside the split, so they don't count toward there being something to balance.
            return make("Balance Panes", enabled: tab?.canBalancePanes == true) { self.balancePanes() }
        case .expandPane:
            guard configuration.allowsSplits else { return nil }
            let isExpanded = tab?.expandedPaneID != nil
            let canExpand = pane.map { tab?.canExpand($0.id) == true } ?? false
            return make(isExpanded ? "Restore Panes" : "Expand Pane", enabled: isExpanded || canExpand) {
                self.toggleExpanded()
            }
        case .floatPane:
            guard configuration.allowsSplits else { return nil }
            let canFloat = pane.map { tab?.canFloat($0.id) == true } ?? false
            return make(isFloating ? "Dock Pane" : "Float Pane", enabled: isFloating || canFloat) {
                self.toggleFloating()
            }
        case .minimizePane:
            guard configuration.allowsSplits else { return nil }
            return make("Minimize Pane", enabled: isFloating) { self.minimize() }

        case .closePane:
            // In an empty tab the shortcut closes the tab, so it doesn't fall through to closing the window.
            // An only tab that is empty leaves it to the window.
            let closesEmptyTab = configuration.showsTabs && tab?.isEmpty == true && tabCount > 1
            return make("Close Pane", enabled: pane != nil || closesEmptyTab) { self.closePane() }

        case .focusLeft, .focusRight, .focusUp, .focusDown:
            guard configuration.allowsSplits else { return nil }
            let direction: SplitDirection
            let title: String
            switch kind {
            case .focusLeft: (direction, title) = (.left, "Focus Pane Left")
            case .focusRight: (direction, title) = (.right, "Focus Pane Right")
            case .focusUp: (direction, title) = (.up, "Focus Pane Above")
            default: (direction, title) = (.down, "Focus Pane Below")
            }
            return make(title, enabled: focusNeighborID(direction) != nil) {
                self.focusNeighbor(direction)
            }

        case .nextPane, .previousPane:
            guard configuration.allowsSplits else { return nil }
            let hasOthers = (tab?.focusOrder.count ?? 0) > 1
            return kind == .nextPane
                ? make("Next Pane", enabled: hasOthers) { self.focusNextPane() }
                : make("Previous Pane", enabled: hasOthers) { self.focusPreviousPane() }

        case .movePaneLeft, .movePaneRight, .movePaneUp, .movePaneDown:
            guard configuration.allowsSplits else { return nil }
            let direction: SplitDirection
            let title: String
            switch kind {
            case .movePaneLeft: (direction, title) = (.left, "Move Pane Left")
            case .movePaneRight: (direction, title) = (.right, "Move Pane Right")
            case .movePaneUp: (direction, title) = (.up, "Move Pane Up")
            default: (direction, title) = (.down, "Move Pane Down")
            }
            let canMove = pane.map { tab?.canMovePane($0.id, toward: direction) == true } ?? false
            return make(title, enabled: canMove) {
                self.movePane(toward: direction)
            }

        case .back:
            return make("Back", enabled: pane?.history.canGoBack == true) { self.goBack() }
        case .forward:
            return make("Forward", enabled: pane?.history.canGoForward == true) { self.goForward() }

        case .newTab:
            guard configuration.showsTabs else { return nil }
            return make("New Tab", enabled: hasWorkspace) { self.newTab() }
        case .closeTab:
            guard configuration.showsTabs else { return nil }
            return make("Close Tab", enabled: tab != nil) { self.closeTab() }
        case .nextTab:
            guard configuration.showsTabs else { return nil }
            return make("Next Tab", enabled: tabCount > 1) { self.selectNextTab() }
        case .previousTab:
            guard configuration.showsTabs else { return nil }
            return make("Previous Tab", enabled: tabCount > 1) { self.selectPreviousTab() }
        case .renameTab:
            guard configuration.showsTabs else { return nil }
            guard let tab else {
                return make("Rename Tab", enabled: false) {}
            }
            guard configuration.showsCommandPalette else {
                return make("Rename Tab") { self.beginRenamingTab() }
            }
            // The new name is typed into the palette. An empty name goes back to following the focused pane.
            return PaneCommand(
                id: kind.commandID, title: "Rename Tab", shortcut: configuration.keymap[kind],
                alternateShortcuts: configuration.keymap[alternates: kind]
            ) {
                PaneCommandPrompt(placeholder: "Tab name") { self.renameTab(tab.id, to: $0) }
            }
        }
    }
}

/// Menu bar items for the built-in commands, acting on the window that has focus.
///
/// Add it to a scene with `.commands { PaneCommands<Route>() }`. The shortcuts work without it; this only
/// makes the commands visible in the menu bar.
public struct PaneCommands<Route: PaneRoute>: Commands {
    @FocusedValue(PaneStore<Route>.self) private var store

    private let title: String

    public init(_ title: String = "Panes") {
        self.title = title
    }

    public var body: some Commands {
        CommandMenu(title) {
            if let store {
                let groups = store.builtInCommandGroups
                ForEach(groups.indices, id: \.self) { index in
                    if index > 0 { Divider() }
                    ForEach(groups[index]) { command in
                        Button(command.title) { store.run(command) }
                            .keyboardShortcut(command.shortcut)
                            .disabled(!command.isEnabled)
                    }
                }
            }
        }
    }
}
