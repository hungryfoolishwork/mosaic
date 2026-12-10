import SwiftUI
import MosaicProtocol
import PaneKit

/// Go to File: finds a file or folder anywhere in the workspace by name or by path, and opens it in the
/// focused pane.
///
/// It is a prompt on the palette. Before anything is typed it lists the files that were open lately, going by
/// the panes' histories. What is typed is one of two things:
///
/// - A name, which is any text with no "/" in it. The best matches in the workspace's index are listed
///   (`WorkspaceIndex`), and each row has the folder its file is in beside the name, to tell one `README.md`
///   from another.
/// - A path from the top of the workspace, as in Finder's Go to Folder: `Books/World Brain/ch` is what matches
///   "ch" in `Books/World Brain`. What is directly in the folder comes first, and after it what is deeper
///   inside. A path that ends in "/" lists the folder itself, which is what return opens, and under it what
///   the folder's own list shows. The folder is read from the disk, so a path reaches into a folder the index
///   doesn't look inside. A path to no folder lists nothing.
///
/// Tab completes what is typed to the selected row's path, with a "/" after a folder's, so a few letters of a
/// name become a path and what is typed next is inside it.
///
/// A path stays inside the workspace. A "/" at its start is the top of the workspace and not of the disk,
/// ".." goes up a folder but not above the top, and "~" is a name like any other.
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
    /// The most of a folder's own list that is shown for a path ending at the folder. The rest are found by
    /// typing the start of a name.
    static let folderLimit = 200

    /// The `PaneCommand.id` of the row that opens what is at a path.
    static func resultID(_ path: String) -> String { "\(commandID).\(path)" }

    /// What was typed, read as a path: the folder it has got to, as typed, and after the last "/" what there
    /// is of a name in that folder. Nil for a text with no "/" in it, which is a name to find anywhere. White
    /// space before the path is not part of it, as a path that was pasted may have some.
    static func path(_ typed: String) -> (folder: String, name: String)? {
        let typed = typed.drop(while: \.isWhitespace)
        guard let slash = typed.lastIndex(of: "/") else { return nil }
        return (String(typed[..<slash]), String(typed[typed.index(after: slash)...]))
    }

    /// What Tab puts in the field for a row: its path from the top of the workspace. A folder's has a "/"
    /// after it, so that what is typed next is inside the folder, and the top of the workspace is "/" alone.
    static func completion(for route: Route) -> String? {
        guard let path = route.workspacePath else { return nil }
        guard case .folder = route else { return path }
        return path + "/"
    }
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
            keywords: ["open", "find", "search", "quick", "path"]
        ) {
            PaneCommandPrompt(placeholder: "File name or path", note: Self.goToFileNote(for: index), search: { typed in
                self.goToFileSections(for: typed, in: files)
            }, completes: true)
        }
    }

    /// What the prompt lists for what has been typed, in the order it lists it.
    func goToFileRows(for typed: String, in files: WorkspaceFiles) -> [PaneCommand] {
        goToFileSections(for: typed, in: files).flatMap(\.commands)
    }

    /// What the prompt lists for what has been typed: the files that were open lately when that is nothing,
    /// what a path leads to when it has a "/" in it, and otherwise the best matches in the index. A folder
    /// that a path ends at is a section of its own, above what is inside it.
    ///
    /// The index keeps what it found for the text it was last asked about, and the workspace keeps the folder
    /// the last path led to (`WorkspaceFiles.folder(typed:)`), so the palette asking again as it draws costs
    /// only the making of these few rows.
    func goToFileSections(for typed: String, in files: WorkspaceFiles) -> [PaneCommandSection] {
        let rows: [[PaneCommand]]
        if PaneCommandQuery(typed).isEmpty {
            rows = [recentFiles(in: files).map { path in
                // A file a pane has looked at is known by more than its name: a package says what it is.
                let type = files.info(for: path)?.type ?? FileType(name: WorkspacePath.name(of: path))
                return goToFileRow(.file(path), icon: FileEntry.fileIcon(for: type), in: files)
            }]
        } else if let path = GoToFile.path(typed) {
            rows = goToFileRows(at: path, in: files)
        } else {
            let found = files.index?.search(typed, limit: GoToFile.resultLimit) ?? []
            rows = [found.map { goToFileRow($0.route, icon: $0.icon, in: files) }]
        }
        return rows.filter { !$0.isEmpty }.map { PaneCommandSection(commands: $0) }
    }

    /// What is listed for a path (`GoToFile.path`), a section at a time. Nothing when it leads to no folder.
    ///
    /// For a path that ends at a folder, the folder itself and then what its own list shows, in that list's
    /// order. The folder is first so that it is the row typing selects, which makes return go to the path
    /// that was typed, as it does in Finder.
    ///
    /// For a path with the start of a name after the folder, what matches it: first what is directly in the
    /// folder, by name, the best match first and equal ones in the order of the folder's list, and then what
    /// is deeper inside, as the index ranks it by name and by path from the folder on. A name that is typed
    /// in full comes before any that only match it, so a whole path, as Tab leaves one, lists first what it
    /// is the path of.
    private func goToFileRows(at path: (folder: String, name: String), in files: WorkspaceFiles) -> [[PaneCommand]] {
        // Reading a revision has the palette drawn again when anything in the workspace changes, which is
        // when the path is read from the disk again: a folder may have appeared where it led nowhere.
        _ = files.revision(of: WorkspacePath.root)
        guard let folder = files.folder(typed: path.folder) else { return [] }

        let query = PaneCommandQuery(path.name)
        guard !query.isEmpty else {
            return [
                [goToFileRow(.folder(folder.path), icon: FileEntry.folderIcon, in: files)],
                folder.entries.prefix(GoToFile.folderLimit).map { goToFileRow($0.route, icon: $0.icon, in: files, under: folder.path) },
            ]
        }
        let inside = folder.entries.enumerated()
            .compactMap { offset, entry -> (entry: FileEntry, rank: Int, score: Int, offset: Int)? in
                guard let score = query.score(in: entry.name) else { return nil }
                let isWhole = entry.name.caseInsensitiveCompare(path.name) == .orderedSame
                return (entry, isWhole ? 1 : 0, score, offset)
            }
            .sorted { ($0.rank, $0.score, -$0.offset) > ($1.rank, $1.score, -$1.offset) }
            .prefix(GoToFile.resultLimit)
            .map(\.entry)
        let deeper = files.index?.search(path.name, limit: GoToFile.resultLimit - inside.count, below: folder.path) ?? []
        return [(inside + deeper).map { goToFileRow($0.route, icon: $0.icon, in: files, under: folder.path) }]
    }

    /// A row that opens a file or folder in the focused pane, as choosing it from the top of the workspace
    /// in the palette does: with the viewer the pane would give it. Tab completes what is typed to its path.
    ///
    /// - Parameter folder: The folder that was typed, for a row listed as something inside it. The field
    ///   says where that is, so the row says only how much further down it is (`goToFilePlace`).
    private func goToFileRow(
        _ route: Route, icon: PaneIcon, in files: WorkspaceFiles, under folder: String? = nil
    ) -> PaneCommand {
        let path = route.workspacePath ?? WorkspacePath.root
        // The top of the workspace has no name of its own in a path.
        let title = path.isEmpty ? files.name : WorkspacePath.name(of: path)
        var row = PaneCommand(id: GoToFile.resultID(path), title: title, icon: icon) {
            self.panes.open(route)
        }
        if let folder {
            row.detail = Self.goToFilePlace(path, under: folder)
        } else if !path.isEmpty {
            row.detail = Self.goToFilePlace(path, in: files.name)
        }
        row.completion = GoToFile.completion(for: route)
        return row
    }

    /// Where a file is, as its row says it beside its name: the path of the folder it is in, or the
    /// workspace's name for one at the top of the workspace.
    static func goToFilePlace(_ path: String, in workspace: String) -> String {
        let folder = WorkspacePath.parent(of: path) ?? WorkspacePath.root
        return folder.isEmpty ? workspace : folder
    }

    /// Where a file is below a folder that was typed, as its row says it beside its name: the rest of the
    /// path of the folder it is in, from the typed folder on. Nil for a file directly in the typed folder,
    /// whose row needs to say nothing the field doesn't.
    static func goToFilePlace(_ path: String, under folder: String) -> String? {
        let parent = WorkspacePath.parent(of: path) ?? WorkspacePath.root
        guard parent != folder else { return nil }
        return folder.isEmpty ? parent : String(parent.dropFirst(folder.count + 1))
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
