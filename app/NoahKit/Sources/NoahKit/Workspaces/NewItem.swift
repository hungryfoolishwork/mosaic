import SwiftUI
import NoahProtocol
import PaneKit

/// What New File and New Folder make.
enum NewItem: String, Sendable {
    case file
    case folder

    /// The `PaneCommand.id` of the command that makes one.
    var commandID: String { "\(rawValue).new" }

    var title: String {
        switch self {
        case .file: "New File"
        case .folder: "New Folder"
        }
    }

    /// ⌘N and ⇧⌘N, as in Finder.
    var shortcut: KeyboardShortcut {
        switch self {
        case .file: KeyboardShortcut("n", modifiers: .command)
        case .folder: KeyboardShortcut("n", modifiers: [.command, .shift])
        }
    }

    fileprivate var keywords: [String] {
        switch self {
        case .file: ["create", "add", "make", "note", "document"]
        case .folder: ["create", "add", "make", "directory"]
        }
    }

    /// What the prompt's field says before a name is typed.
    fileprivate var placeholder: String {
        switch self {
        case .file: "File name"
        case .folder: "Folder name"
        }
    }
}

/// Why a new file or folder wasn't made.
public enum NewItemError: Error, Equatable, Sendable {
    /// Nothing was typed but white space.
    case noName
    /// `.` and `..` are the folder itself and the one above it.
    case reserved(String)
    /// The name has a `/` or a `:` in it. Either would put the item somewhere other than the folder it was
    /// made in: `/` parts folders in a path, and Finder shows a `:` in a name as one.
    case separator(Character)
    /// Something with the name is already in the folder.
    case taken(String)
    /// The folder the item was to go in isn't there.
    case noFolder
    /// The folder may not be written to.
    case noPermission
    /// The workspace is on another device, where nothing can be made yet.
    case notLocal
    /// Anything else the disk said, in its own words.
    case failed(String)

    /// The name a new file or folder gets from what was typed: the same, with the white space around it taken
    /// off. No extension is added. Throws for a name that can't be used, which is every name that would lead
    /// out of the folder the item is made in.
    public static func name(from typed: String) throws -> String {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw NewItemError.noName }
        guard name != ".", name != ".." else { throw NewItemError.reserved(name) }
        if let separator = name.first(where: { $0 == "/" || $0 == ":" }) { throw NewItemError.separator(separator) }
        return name
    }

    /// The reason as it is said to the person. It names the item and the folder, so it says what is wrong
    /// on its own.
    ///
    /// - Parameter folder: What the folder the item was to go in is called.
    func reason(in folder: String) -> String {
        switch self {
        case .noName: "A name is needed."
        case .reserved(let name): "“\(name)” can’t be used as a name."
        case .separator(let separator): "A name can’t have “\(separator)” in it."
        case .taken(let name): "“\(name)” is already in “\(folder)”."
        case .noFolder: "“\(folder)” isn’t there any more."
        case .noPermission: "“\(folder)” can’t be written to."
        case .notLocal: "“\(folder)” is on another device."
        case .failed(let description): description
        }
    }
}

/// A folder that was just made, for the list in the pane it was made from to select once it lists it.
struct NewFolder: Equatable {
    var pane: UUID
    var path: String
}

extension AppState {

    /// The folder a new file or folder goes in when it is made from a pane showing `route`: the folder the
    /// pane shows, the folder holding the file it shows, or the folder its agent is in. From an empty pane,
    /// or from no pane at all, that is the top of the workspace.
    static func newItemFolder(for route: Route?) -> String {
        switch route {
        case .folder(let path): path
        case .file(let path): WorkspacePath.parent(of: path) ?? WorkspacePath.root
        case .agent(let folder): folder
        case .settings, nil: WorkspacePath.root
        }
    }

    /// New File and New Folder, for the palette. Each asks for a name in the palette's prompt, and makes the
    /// item in the folder the focused pane is in (`newItemFolder(for:)`). The prompt says which folder that
    /// is under its field, for as long as the name is being typed.
    ///
    /// Only a folder on this device can be written to, so a workspace on another device has neither command.
    var newItemCommands: [PaneCommand] {
        [newItemCommand(.file), newItemCommand(.folder)].compactMap { $0 }
    }

    /// The command that makes a new file or a new folder, or nil where nothing can be made.
    func newItemCommand(_ kind: NewItem) -> PaneCommand? {
        guard let files = workspace, files.isLocal else { return nil }
        let folder = Self.newItemFolder(for: panes.focusedPane?.route)
        return PaneCommand(
            id: kind.commandID, title: kind.title, icon: FileEntry.newItemIcon(kind), shortcut: kind.shortcut,
            keywords: kind.keywords, isSuggested: true
        ) {
            PaneCommandPrompt(
                placeholder: kind.placeholder,
                note: PaneLabel(Self.newItemPlace(folder, in: files.name), icon: FileEntry.folderIcon)
            ) { typed in
                try self.makeNewItem(kind, named: typed, in: folder)
            }
        }
    }

    /// Asks for the name of a new file or folder from a pane's own menu. The pane is given the focus first,
    /// so the item goes in the folder that pane shows.
    func beginNewItem(_ kind: NewItem, from pane: UUID) {
        panes.focus(pane)
        if let command = newItemCommand(kind) {
            panes.run(command)
        }
    }

    /// Makes a new file or folder with the name that was typed.
    ///
    /// A new file opens in the focused pane, as text to be typed into whatever its type's viewer is
    /// (`newFiles`). A new folder is not opened: the focused pane shows the folder it was made in, and its
    /// row there is the selected one.
    ///
    /// When nothing was made, the name is refused: the prompt stays, holding what was typed over a line that
    /// says why.
    func makeNewItem(_ kind: NewItem, named typed: String, in folder: String) throws(PaneCommandRefusal) {
        guard let files = workspace, files.isLocal else { return }
        do {
            switch kind {
            case .file:
                let path = try files.createFile(named: typed, in: folder)
                newFiles[files.id, default: []].insert(path)
                panes.open(.file(path))
            case .folder:
                let path = try files.createFolder(named: typed, in: folder)
                if panes.focusedPane?.route != .folder(folder) {
                    panes.open(.folder(folder))
                }
                newFolder = panes.focusedPane.map { NewFolder(pane: $0.id, path: path) }
            }
        } catch {
            let error = error as? NewItemError ?? .failed(error.localizedDescription)
            // With no name there is nothing to say that the empty field doesn't.
            throw PaneCommandRefusal(error == .noName ? nil : error.reason(in: folderName(folder, in: files)))
        }
    }

    /// Whether a file was made with New File since launch, and so is shown as text.
    func isNewFile(_ path: String) -> Bool {
        workspace.map { newFiles[$0.id]?.contains(path) == true } ?? false
    }

    /// Where a new item goes, as its prompt says it: the workspace's name for the workspace's own folder, and
    /// the path from there for a folder below it, which tells two folders of the same name apart.
    static func newItemPlace(_ folder: String, in workspace: String) -> String {
        folder.isEmpty ? workspace : folder
    }

    /// What a folder is called. The workspace's own folder goes by the workspace's name.
    private func folderName(_ folder: String, in files: WorkspaceFiles) -> String {
        folder.isEmpty ? files.name : WorkspacePath.name(of: folder)
    }
}
