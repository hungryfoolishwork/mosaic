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

    /// What the prompt's field says before a name is typed, which is where it says the folder the item goes in.
    fileprivate func placeholder(in folder: String) -> String {
        switch self {
        case .file: "File name, in “\(folder)”"
        case .folder: "Folder name, in “\(folder)”"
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

    /// The reason as it is said to the person. It names the item and the folder, so it stays true while the
    /// name it is shown under is being changed.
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

/// A name the prompt for a new file or folder turned down, which the prompt comes back with.
struct NewItemRefusal: Equatable {
    var kind: NewItem
    /// What was typed, for the field to start with again.
    var typed: String
    /// Why nothing was made, or nil when all there is to say is that a name is needed.
    var reason: String?
    /// Counts the refusals. The palette puts a prompt's starting text in its field only when the prompt it
    /// shows changes, so a prompt that comes back is a different command as far as the palette can tell.
    var attempt: Int

    var commandID: String { "\(kind.commandID).\(attempt)" }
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
    /// item in the folder the focused pane is in (`newItemFolder(for:)`).
    ///
    /// Only a folder on this device can be written to, so a workspace on another device has neither command.
    var newItemCommands: [PaneCommand] {
        [newItemCommand(.file), newItemCommand(.folder)].compactMap { $0 }
    }

    /// The command that makes a new file or a new folder, or nil where nothing can be made.
    func newItemCommand(_ kind: NewItem) -> PaneCommand? {
        guard let files = workspace, files.isLocal else { return nil }
        // A name that was turned down counts for as long as the prompt it came back in is showing.
        let refusal = newItemRefusal.flatMap { $0.kind == kind && $0.commandID == panes.palettePromptID ? $0 : nil }
        return newItemCommand(kind, in: files, after: refusal)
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
    /// When nothing was made, the prompt comes back holding what was typed, over a line that says why.
    func makeNewItem(_ kind: NewItem, named typed: String, in folder: String) {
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
            // With no name there is nothing to keep, and nothing to say that the empty field doesn't.
            let refusal = NewItemRefusal(
                kind: kind, typed: error == .noName ? "" : typed,
                reason: error == .noName ? nil : error.reason(in: folderName(folder, in: files)),
                attempt: (newItemRefusal?.attempt ?? 0) + 1
            )
            newItemRefusal = refusal
            panes.run(newItemCommand(kind, in: files, after: refusal))
        }
    }

    /// Whether a file was made with New File since launch, and so is shown as text.
    func isNewFile(_ path: String) -> Bool {
        workspace.map { newFiles[$0.id]?.contains(path) == true } ?? false
    }

    /// - Parameter refusal: The name the prompt last turned down, when it is coming back from that.
    private func newItemCommand(_ kind: NewItem, in files: WorkspaceFiles, after refusal: NewItemRefusal?) -> PaneCommand {
        let folder = Self.newItemFolder(for: panes.focusedPane?.route)
        let icon = FileEntry.newItemIcon(kind)
        return PaneCommand(
            id: refusal?.commandID ?? kind.commandID, title: kind.title, icon: icon, shortcut: kind.shortcut,
            keywords: kind.keywords, isSuggested: true
        ) {
            // The palette lists what matches the text in its field, and lists a command that can't be run
            // when it matches. So the reason is a command that can't be run, found by the name that was
            // turned down: it shows under that name, and goes when the name is changed to something else.
            let reason = refusal?.reason.map { reason in
                PaneCommand(
                    id: "\(kind.commandID).refused", title: reason, icon: .symbol("exclamationmark.triangle"),
                    keywords: [refusal?.typed ?? ""], isEnabled: false, action: {}
                )
            }
            return PaneCommandPrompt(
                placeholder: kind.placeholder(in: self.folderName(folder, in: files)), text: refusal?.typed ?? "",
                sections: reason.map { [PaneCommandSection(commands: [$0])] } ?? []
            ) { typed in
                self.makeNewItem(kind, named: typed, in: folder)
            }
        }
    }

    /// What a folder is called. The workspace's own folder goes by the workspace's name.
    private func folderName(_ folder: String, in files: WorkspaceFiles) -> String {
        folder.isEmpty ? files.name : WorkspacePath.name(of: folder)
    }
}
