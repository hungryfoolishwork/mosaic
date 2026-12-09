import SwiftUI
import NoahProtocol
import PaneKit

/// Go to File: finds a file or folder anywhere in the workspace by name, and opens it in the focused pane.
///
/// It is a prompt on the palette. Before anything is typed it lists the files that were open lately, going by
/// the panes' histories. Typing lists the best matches in the workspace's index (`WorkspaceIndex`), and each
/// row has the folder its file is in beside the name, to tell one `README.md` from another.
enum GoToFile {
    /// The `PaneCommand.id` of the command.
    static let commandID = "file.goTo"
    static let title = "Go to File"
    /// ⌘P, beside the palette's own ⇧⌘P.
    static let shortcut = KeyboardShortcut("p", modifiers: .command)

    /// The most matches that are listed. The best come first, and typing more of a name brings it up.
    static let resultLimit = 50
    /// The most files that are listed before anything is typed.
    static let recentLimit = 20

    /// The `PaneCommand.id` of the row that opens what is at a path.
    static func resultID(_ path: String) -> String { "\(commandID).\(path)" }
}

extension AppState {

    /// Go to File, for the palette, or nil for a workspace with no index: one on another device, whose host
    /// lists a single folder for each request and so can't be searched.
    ///
    /// The command's prompt takes no text of its own, only a choice among what it finds, and what it finds
    /// depends on what is typed. So it is never a submenu, wherever commands are made into menus.
    var goToFileCommand: PaneCommand? {
        guard let files = workspace, let index = files.index else { return nil }
        // The folder is walked the first time the command is listed, which is when its workspace is first
        // shown. The index is then usually there by the time it is asked for.
        index.load(from: files.root)
        return PaneCommand(
            id: GoToFile.commandID, title: GoToFile.title, shortcut: GoToFile.shortcut,
            keywords: ["open", "find", "search", "quick"]
        ) {
            PaneCommandPrompt(placeholder: "File name", note: Self.goToFileNote(for: index), search: { typed in
                let rows = self.goToFileRows(for: typed, in: files)
                return rows.isEmpty ? [] : [PaneCommandSection(commands: rows)]
            })
        }
    }

    /// What the prompt lists for what has been typed: the files that were open lately when that is nothing,
    /// and otherwise the best matches in the index. The index keeps what it found for the text it was last
    /// asked about, so the palette asking again as it draws costs only the making of these few rows.
    func goToFileRows(for typed: String, in files: WorkspaceFiles) -> [PaneCommand] {
        guard !PaneCommandQuery(typed).isEmpty else {
            return recentFiles(in: files).map { path in
                // A file a pane has looked at is known by more than its name: a package says what it is.
                let type = files.info(for: path)?.type ?? FileType(name: WorkspacePath.name(of: path))
                return goToFileRow(.file(path), icon: FileEntry.fileIcon(for: type), in: files)
            }
        }
        let found = files.index?.search(typed, limit: GoToFile.resultLimit) ?? []
        return found.map { goToFileRow($0.route, icon: $0.icon, in: files) }
    }

    /// A row that opens a file or folder in the focused pane, as choosing it from the top of the workspace
    /// in the palette does: with the viewer the pane would give it.
    private func goToFileRow(_ route: Route, icon: PaneIcon, in files: WorkspaceFiles) -> PaneCommand {
        let path = route.workspacePath ?? WorkspacePath.root
        var row = PaneCommand(id: GoToFile.resultID(path), title: WorkspacePath.name(of: path), icon: icon) {
            self.panes.open(route)
        }
        row.detail = Self.goToFilePlace(path, in: files.name)
        return row
    }

    /// Where a file is, as its row says it beside its name: the path of the folder it is in, or the
    /// workspace's name for one at the top of the workspace.
    static func goToFilePlace(_ path: String, in workspace: String) -> String {
        let folder = WorkspacePath.parent(of: path) ?? WorkspacePath.root
        return folder.isEmpty ? workspace : folder
    }

    /// What the prompt says under its field about the search itself: that the folder is still being read, so
    /// nothing is found yet, or that it holds more than is searched.
    static func goToFileNote(for index: WorkspaceIndex) -> PaneLabel? {
        if !index.isLoaded { return PaneLabel("Reading the folder…") }
        if index.isTruncated { return PaneLabel("Searching the first \(index.count.formatted()) items only") }
        return nil
    }

    /// The files that were open lately in the workspace that is showing, the latest first, as far as the
    /// panes know: nothing keeps a list of them. A pane's history says what it showed and in what order, so
    /// the focused pane's comes first, going back from what it shows now and then forward. After that come
    /// what the other panes show, the focused tab's before the other tabs' and in each of those the pane that
    /// had the focus first, and then their histories.
    ///
    /// The file the focused pane is showing is left out, since opening it there would change nothing. So are
    /// folders, which a history is full of from the way to each file, and files that are gone.
    func recentFiles(in files: WorkspaceFiles) -> [String] {
        guard let workspace = panes.workspace else { return [] }
        let focused = workspace.selectedTab?.focusedPane
        let tabs = [workspace.selectedTab].compactMap { $0 } + workspace.tabs.filter { $0.id != workspace.selectedTabID }
        let others = tabs
            .flatMap { tab in [tab.focusedPane].compactMap { $0 } + tab.panes.filter { $0.id != tab.focusedPaneID } }
            .filter { $0.id != focused?.id }
        let routes = (focused.map(Self.earlierRoutes) ?? [])
            + others.compactMap(\.route)
            + others.flatMap(Self.earlierRoutes)

        var seen: Set<String> = []
        if case .file(let path, _) = focused?.route { seen.insert(path) }
        var recent: [String] = []
        for case .file(let path, _) in routes where seen.insert(path).inserted && files.exists(path) {
            recent.append(path)
            if recent.count == GoToFile.recentLimit { break }
        }
        return recent
    }

    /// What a pane showed before what it shows now, the latest first, and then what it has gone back from.
    private static func earlierRoutes(of pane: Pane<Route>) -> [Route] {
        let history = pane.history
        guard !history.entries.isEmpty else { return [] }
        return history.entries[..<history.index].reversed() + history.entries[(history.index + 1)...]
    }
}
