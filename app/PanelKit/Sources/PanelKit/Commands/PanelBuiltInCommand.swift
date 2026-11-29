import SwiftUI

/// The commands PanelKit provides itself. Use these to look up or change their shortcuts in `PanelKeymap`.
public enum PanelBuiltInCommand: String, CaseIterable, Sendable {
    case commandPalette
    case splitLeft
    case splitRight
    case splitUp
    case splitDown
    case expandPanel
    case closePanel
    case focusLeft
    case focusRight
    case focusUp
    case focusDown
    case movePanelLeft
    case movePanelRight
    case movePanelUp
    case movePanelDown
    case back
    case forward
    case newTab
    case closeTab
    case nextTab
    case previousTab
    case renameTab
}

extension PanelBuiltInCommand {
    /// The `PanelCommand.id` of the built-in command.
    public var commandID: String { "panelkit.\(rawValue)" }
}

/// The keyboard shortcuts for the built-in commands. Assign nil to leave a command without one.
public struct PanelKeymap: Sendable {
    private var shortcuts: [PanelBuiltInCommand: KeyboardShortcut]

    public init() {
        shortcuts = [
            .commandPalette: KeyboardShortcut("p", modifiers: [.command, .shift]),
            .splitLeft: KeyboardShortcut(.leftArrow, modifiers: [.command, .shift]),
            .splitRight: KeyboardShortcut(.rightArrow, modifiers: [.command, .shift]),
            .splitUp: KeyboardShortcut(.upArrow, modifiers: [.command, .shift]),
            .splitDown: KeyboardShortcut(.downArrow, modifiers: [.command, .shift]),
            .expandPanel: KeyboardShortcut(.return, modifiers: [.command, .shift]),
            .closePanel: KeyboardShortcut("w", modifiers: .command),
            .focusLeft: KeyboardShortcut(.leftArrow, modifiers: [.command, .option]),
            .focusRight: KeyboardShortcut(.rightArrow, modifiers: [.command, .option]),
            .focusUp: KeyboardShortcut(.upArrow, modifiers: [.command, .option]),
            .focusDown: KeyboardShortcut(.downArrow, modifiers: [.command, .option]),
            .movePanelLeft: KeyboardShortcut(.leftArrow, modifiers: [.command, .control]),
            .movePanelRight: KeyboardShortcut(.rightArrow, modifiers: [.command, .control]),
            .movePanelUp: KeyboardShortcut(.upArrow, modifiers: [.command, .control]),
            .movePanelDown: KeyboardShortcut(.downArrow, modifiers: [.command, .control]),
            .back: KeyboardShortcut("[", modifiers: .command),
            .forward: KeyboardShortcut("]", modifiers: .command),
            .newTab: KeyboardShortcut("t", modifiers: .command),
            .closeTab: KeyboardShortcut("w", modifiers: [.command, .shift]),
            .nextTab: KeyboardShortcut("]", modifiers: [.command, .shift]),
            .previousTab: KeyboardShortcut("[", modifiers: [.command, .shift]),
            .renameTab: KeyboardShortcut("r", modifiers: [.command, .shift]),
        ]
    }

    public subscript(command: PanelBuiltInCommand) -> KeyboardShortcut? {
        get { shortcuts[command] }
        set { shortcuts[command] = newValue }
    }
}

extension PanelStore {

    /// The built-in commands that apply under the current configuration, grouped the way a menu would list them.
    public var builtInCommandGroups: [[PanelCommand]] {
        let groups: [[PanelBuiltInCommand]] = [
            [.commandPalette],
            [.splitLeft, .splitRight, .splitUp, .splitDown, .expandPanel, .closePanel],
            [.focusLeft, .focusRight, .focusUp, .focusDown],
            [.movePanelLeft, .movePanelRight, .movePanelUp, .movePanelDown],
            [.back, .forward],
            [.newTab, .closeTab, .nextTab, .previousTab, .renameTab],
        ]
        return groups
            .map { $0.compactMap(command) }
            .filter { !$0.isEmpty }
    }

    public var builtInCommands: [PanelCommand] {
        builtInCommandGroups.flatMap { $0 }
    }

    /// A built-in command, or nil when the configuration turns its feature off.
    public func command(_ kind: PanelBuiltInCommand) -> PanelCommand? {
        let tab = tab
        let panel = tab?.focusedPanel
        let panelCount = tab?.panels.count ?? 0
        let tabCount = workspace?.tabs.count ?? 0

        func make(_ title: String, enabled: Bool = true, _ action: @escaping @MainActor () -> Void) -> PanelCommand {
            PanelCommand(
                id: kind.commandID, title: title,
                shortcut: configuration.keymap[kind], isEnabled: enabled, action: action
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
            case .splitLeft: (direction, title) = (.left, "Split Panel Left")
            case .splitRight: (direction, title) = (.right, "Split Panel Right")
            case .splitUp: (direction, title) = (.up, "Split Panel Up")
            default: (direction, title) = (.down, "Split Panel Down")
            }
            return make(title, enabled: panel != nil) {
                self.split(direction)
            }
        case .expandPanel:
            guard configuration.allowsSplits else { return nil }
            let isExpanded = tab?.expandedPanelID != nil
            return make(isExpanded ? "Restore Panels" : "Expand Panel", enabled: panelCount > 1) {
                self.toggleExpanded()
            }

        case .closePanel:
            return make("Close Panel", enabled: panel != nil) { self.closePanel() }

        case .focusLeft, .focusRight, .focusUp, .focusDown:
            guard configuration.allowsSplits else { return nil }
            let direction: SplitDirection
            let title: String
            switch kind {
            case .focusLeft: (direction, title) = (.left, "Focus Panel Left")
            case .focusRight: (direction, title) = (.right, "Focus Panel Right")
            case .focusUp: (direction, title) = (.up, "Focus Panel Above")
            default: (direction, title) = (.down, "Focus Panel Below")
            }
            let hasNeighbor = panel.flatMap { tab?.layout?.neighbor(of: $0.id, toward: direction) } != nil
            return make(title, enabled: hasNeighbor && tab?.expandedPanelID == nil) {
                self.focusNeighbor(direction)
            }

        case .movePanelLeft, .movePanelRight, .movePanelUp, .movePanelDown:
            guard configuration.allowsSplits else { return nil }
            let direction: SplitDirection
            let title: String
            switch kind {
            case .movePanelLeft: (direction, title) = (.left, "Move Panel Left")
            case .movePanelRight: (direction, title) = (.right, "Move Panel Right")
            case .movePanelUp: (direction, title) = (.up, "Move Panel Up")
            default: (direction, title) = (.down, "Move Panel Down")
            }
            let canMove = panel.map { tab?.canMovePanel($0.id, toward: direction) == true } ?? false
            return make(title, enabled: canMove) {
                self.movePanel(toward: direction)
            }

        case .back:
            return make("Back", enabled: panel?.history.canGoBack == true) { self.goBack() }
        case .forward:
            return make("Forward", enabled: panel?.history.canGoForward == true) { self.goForward() }

        case .newTab:
            guard configuration.showsTabs else { return nil }
            return make("New Tab") { self.newTab() }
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
            // The new name is typed into the palette. An empty name goes back to following the focused panel.
            return PanelCommand(
                id: kind.commandID, title: "Rename Tab", shortcut: configuration.keymap[kind]
            ) {
                PanelCommandPrompt(placeholder: "Tab name") { self.renameTab(tab.id, to: $0) }
            }
        }
    }
}

/// Menu bar items for the built-in commands, acting on the window that has focus.
///
/// Add it to a scene with `.commands { PanelCommands<Route>() }`. The shortcuts work without it; this only
/// makes the commands visible in the menu bar.
public struct PanelCommands<Route: PanelRoute>: Commands {
    @FocusedValue(PanelStore<Route>.self) private var store

    private let title: String

    public init(_ title: String = "Panels") {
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
