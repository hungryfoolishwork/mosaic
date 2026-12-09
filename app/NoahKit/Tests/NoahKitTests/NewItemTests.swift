import Foundation
import NoahCore
import NoahProtocol
import PaneKit
import SwiftUI
import Testing

@testable import NoahKit

/// The name a new file or folder gets from what was typed. Nothing here touches the disk.
@Suite struct NewItemNameTests {

    @Test func aNameIsUsedAsTypedWithTheWhiteSpaceAroundItTakenOff() throws {
        #expect(try NewItemError.name(from: "notes.md") == "notes.md")
        #expect(try NewItemError.name(from: "  Reading list \n") == "Reading list")
        // No extension is added, and one that is typed is kept, whatever it is.
        #expect(try NewItemError.name(from: "notes") == "notes")
        #expect(try NewItemError.name(from: ".env") == ".env")
        #expect(try NewItemError.name(from: "a..b") == "a..b")
        #expect(try NewItemError.name(from: "…") == "…")
    }

    @Test(arguments: ["", " ", "\t\n  "])
    func aNameOfNothingIsRefused(typed: String) {
        #expect(throws: NewItemError.noName) { try NewItemError.name(from: typed) }
    }

    @Test(arguments: [".", "..", " .. "])
    func theFolderItselfAndTheOneAboveAreRefused(typed: String) {
        let name = typed.trimmingCharacters(in: .whitespaces)
        #expect(throws: NewItemError.reserved(name)) { try NewItemError.name(from: typed) }
    }

    @Test(arguments: ["a/b", "/a", "a/", "../a", "/", "Books/notes.md"])
    func aNameWithASlashIsRefused(typed: String) {
        #expect(throws: NewItemError.separator("/")) { try NewItemError.name(from: typed) }
    }

    @Test(arguments: ["a:b", ":", "10:30 notes"])
    func aNameWithAColonIsRefused(typed: String) {
        #expect(throws: NewItemError.separator(":")) { try NewItemError.name(from: typed) }
    }

    @Test func everyNameThatIsTakenStaysInsideItsFolder() throws {
        for typed in ["notes.md", " a b ", ".hidden", "~", "a\\b", "*"] {
            let name = try NewItemError.name(from: typed)
            let path = WorkspacePath.join("Books", name)
            #expect(WorkspacePath.parent(of: path) == "Books")
            #expect(WorkspacePath.url(for: path, in: URL(filePath: "/tmp/w", directoryHint: .isDirectory)) != nil)
        }
    }

    @Test func aReasonNamesTheItemAndTheFolder() {
        #expect(NewItemError.taken("notes.md").reason(in: "Books") == "“notes.md” is already in “Books”.")
        #expect(NewItemError.separator("/").reason(in: "Books") == "A name can’t have “/” in it.")
        #expect(NewItemError.reserved("..").reason(in: "Books") == "“..” can’t be used as a name.")
        #expect(NewItemError.noPermission.reason(in: "Books") == "“Books” can’t be written to.")
        #expect(NewItemError.noFolder.reason(in: "Books") == "“Books” isn’t there any more.")
        #expect(NewItemError.failed("The disk is full.").reason(in: "Books") == "The disk is full.")
    }
}

/// Files and folders really made, in a scratch folder open as a workspace.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct NewItemFilesTests {

    private func isFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    @Test func aFileIsMadeEmptyAtTheTopAndInASubfolder() async throws {
        let scratch = try Scratch()
        try scratch.makeFolder("Books/World Brain")
        let files = try await Opened(scratch.url).files

        #expect(try files.createFile(named: "notes.md", in: WorkspacePath.root) == "notes.md")
        #expect(try files.createFile(named: " Chapter 1.md ", in: "Books/World Brain") == "Books/World Brain/Chapter 1.md")
        #expect(try files.createFile(named: "LICENSE", in: "Books") == "Books/LICENSE")

        for path in ["notes.md", "Books/World Brain/Chapter 1.md", "Books/LICENSE"] {
            let url = scratch.url.appending(path: path)
            #expect(try Data(contentsOf: url).isEmpty)
            #expect(!isFolder(url))
        }
        #expect(files.entries(in: "Books")?.map(\.name) == ["World Brain", "LICENSE"])
    }

    @Test func aFolderIsMadeAtTheTopAndInASubfolder() async throws {
        let scratch = try Scratch()
        try scratch.makeFolder("Books")
        let files = try await Opened(scratch.url).files

        #expect(try files.createFolder(named: "Drafts", in: WorkspacePath.root) == "Drafts")
        #expect(try files.createFolder(named: "World Brain", in: "Books") == "Books/World Brain")

        #expect(isFolder(scratch.url.appending(path: "Drafts")))
        #expect(isFolder(scratch.url.appending(path: "Books/World Brain")))
        #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.url.appending(path: "Drafts").path(percentEncoded: false)).isEmpty)
        #expect(files.entries(in: WorkspacePath.root)?.map(\.name) == ["Books", "Drafts"])
    }

    @Test func nothingIsWrittenOverWhenTheNameIsTaken() async throws {
        let scratch = try Scratch()
        try scratch.write("kept", to: "notes.md")
        try scratch.write("inside", to: "Drafts/held.txt")
        let files = try await Opened(scratch.url).files

        // By a file or by a folder, whichever of the two is being made.
        #expect(throws: NewItemError.taken("notes.md")) { try files.createFile(named: "notes.md", in: "") }
        #expect(throws: NewItemError.taken("notes.md")) { try files.createFolder(named: "notes.md", in: "") }
        #expect(throws: NewItemError.taken("Drafts")) { try files.createFile(named: "Drafts", in: "") }
        #expect(throws: NewItemError.taken("Drafts")) { try files.createFolder(named: " Drafts ", in: "") }

        #expect(try String(contentsOf: scratch.url.appending(path: "notes.md"), encoding: .utf8) == "kept")
        #expect(!isFolder(scratch.url.appending(path: "notes.md")))
        #expect(try String(contentsOf: scratch.url.appending(path: "Drafts/held.txt"), encoding: .utf8) == "inside")
        #expect(files.entries(in: "")?.map(\.name) == ["Drafts", "notes.md"])
    }

    @Test func aLinkThatLeadsNowhereStillHasItsName() async throws {
        let scratch = try Scratch()
        let link = scratch.url.appending(path: "dangling.md")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: scratch.url.appending(path: "gone.md"))
        let files = try await Opened(scratch.url).files

        #expect(throws: NewItemError.taken("dangling.md")) { try files.createFile(named: "dangling.md", in: "") }
        #expect(throws: NewItemError.taken("dangling.md")) { try files.createFolder(named: "dangling.md", in: "") }
        #expect(!FileManager.default.fileExists(atPath: scratch.url.appending(path: "gone.md").path(percentEncoded: false)))
    }

    @Test func aNameThatCantBeUsedMakesNothing() async throws {
        let scratch = try Scratch()
        try scratch.makeFolder("Books")
        let files = try await Opened(scratch.url).files

        #expect(throws: NewItemError.noName) { try files.createFile(named: "  ", in: "Books") }
        #expect(throws: NewItemError.reserved("..")) { try files.createFolder(named: "..", in: "Books") }
        #expect(throws: NewItemError.separator("/")) { try files.createFile(named: "../escaped.md", in: "Books") }
        #expect(throws: NewItemError.separator("/")) { try files.createFolder(named: "a/b", in: "Books") }
        #expect(throws: NewItemError.separator(":")) { try files.createFile(named: "a:b", in: "Books") }

        #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.url.path(percentEncoded: false)) == ["Books"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.url.appending(path: "Books").path(percentEncoded: false)).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.url.deletingLastPathComponent().path(percentEncoded: false)) == ["Workspace"])
    }

    @Test func aFolderThatCantBeWrittenToOrIsGoneSaysSo() async throws {
        let scratch = try Scratch()
        try scratch.makeFolder("Locked")
        let locked = scratch.url.appending(path: "Locked").path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked) }
        let files = try await Opened(scratch.url).files

        #expect(throws: NewItemError.noPermission) { try files.createFile(named: "a.md", in: "Locked") }
        #expect(throws: NewItemError.noPermission) { try files.createFolder(named: "a", in: "Locked") }
        #expect(throws: NewItemError.noFolder) { try files.createFile(named: "a.md", in: "Nope") }
        #expect(throws: NewItemError.noFolder) { try files.createFolder(named: "a", in: "Nope") }
        #expect(try FileManager.default.contentsOfDirectory(atPath: locked).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: scratch.url.appending(path: "Nope").path(percentEncoded: false)))
    }

    @Test func theFolderIsSaidToHaveChangedAtOnceAndNothingElseIs() async throws {
        let scratch = try Scratch()
        try scratch.makeFolder("Books")
        let files = try await Opened(scratch.url).files
        let books = files.revision(of: "Books")
        let root = files.revision(of: "")

        // Before any word from whatever watches the folder, and where nothing does.
        try files.createFile(named: "a.md", in: "Books")
        #expect(files.revision(of: "Books") == books + 1)
        #expect(files.revision(of: "") == root)
        try files.createFolder(named: "Drafts", in: "")
        #expect(files.revision(of: "") == root + 1)
        #expect(await eventually { files.topLevel.map(\.name) == ["Books", "Drafts"] })

        // A name that is refused changes nothing, and says nothing has changed.
        #expect(throws: NewItemError.taken("a.md")) { try files.createFile(named: "a.md", in: "Books") }
        #expect(files.revision(of: "Books") == books + 1)
    }

    @Test func nothingIsMadeInAFolderOnAnotherDevice() async throws {
        let scratch = try Scratch()
        let copies = scratch.url.deletingLastPathComponent().appending(path: "Mirror", directoryHint: .isDirectory)
        let files = try await Opened(scratch.url, as: .guest, mirror: FileMirror(root: copies)).files

        #expect(throws: NewItemError.notLocal) { try files.createFile(named: "a.md", in: "") }
        #expect(throws: NewItemError.notLocal) { try files.createFolder(named: "a", in: "") }
        #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.url.path(percentEncoded: false)).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: copies.appending(path: "a.md").path(percentEncoded: false)))
    }
}

/// New File and New Folder as the palette runs them: where the item goes, what the pane shows afterwards, and
/// what the prompt does with a name it can't use. The palette is not shown: a name is given to the prompt
/// through the store, which is what the palette's field does when Return is pressed.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct NewItemCommandTests {

    /// A workspace with a file at the top and one in a folder, showing the top of the workspace in one pane.
    private func open() async throws -> (state: AppState, scratch: Scratch) {
        let scratch = try Scratch()
        try scratch.write("one\n", to: "notes.txt")
        try scratch.write("# One\n", to: "Books/World Brain/Chapter 1.md")
        let state = AppState(defaults: nil)
        await state.openWorkspace(at: scratch.url)
        return (state, scratch)
    }

    /// Types a name into a command's prompt and presses Return.
    ///
    /// - Returns: Whether the prompt took the name.
    @discardableResult
    private func submit(_ name: String, to kind: NewItem, in state: AppState) throws -> Bool {
        let command = try #require(state.newItemCommand(kind))
        state.panes.run(command)
        return state.panes.submit(name, to: try #require(command.prompt?()))
    }

    private func exists(_ path: String, in scratch: Scratch) -> Bool {
        FileManager.default.fileExists(atPath: scratch.url.appending(path: path).path(percentEncoded: false))
    }

    @Test func anItemGoesInTheFolderThePaneIsIn() {
        #expect(AppState.newItemFolder(for: .folder("Books/World Brain")) == "Books/World Brain")
        #expect(AppState.newItemFolder(for: .folder("")) == "")
        #expect(AppState.newItemFolder(for: .file("Books/World Brain/Chapter 1.md")) == "Books/World Brain")
        #expect(AppState.newItemFolder(for: .file("notes.txt")) == "")
        // The conversation with a folder's agent is held in that folder.
        #expect(AppState.newItemFolder(for: .agent("Books")) == "Books")
        // An empty pane, no pane, and a pane that shows nothing of the workspace.
        #expect(AppState.newItemFolder(for: nil) == "")
        #expect(AppState.newItemFolder(for: .settings) == "")
    }

    /// What the prompt of a command says under its field about where the item goes.
    private func place(_ kind: NewItem, in state: AppState) -> String? {
        state.newItemCommand(kind)?.prompt?().note?.title
    }

    @Test func thePromptSaysWhichFolderUnderItsFieldForBoth() async throws {
        let (state, scratch) = try await open()
        try scratch.makeFolder("Notes/World Brain")
        #expect(state.newItemCommands.map(\.title) == ["New File", "New Folder"])
        #expect(state.newItemCommands.map(\.id) == ["file.new", "folder.new"])
        // The field's own words only ask for a name, so nothing is lost when one is typed.
        #expect(state.newItemCommand(.file)?.prompt?().placeholder == "File name")
        #expect(state.newItemCommand(.folder)?.prompt?().placeholder == "Folder name")

        /// Both commands say the same place, with the folder's icon.
        func expectPlace(_ place: String, sourceLocation: SourceLocation = #_sourceLocation) {
            for kind in [NewItem.file, .folder] {
                let note = state.newItemCommand(kind)?.prompt?().note
                #expect(note?.title == place, sourceLocation: sourceLocation)
                #expect(note?.icon != nil, sourceLocation: sourceLocation)
            }
        }

        // A pane showing the top of the workspace, which goes by the workspace's name.
        expectPlace("Workspace")
        // A pane showing a folder: the path from the top, which tells it from the other "World Brain".
        state.panes.open(.folder("Books/World Brain"))
        expectPlace("Books/World Brain")
        state.panes.open(.folder("Notes/World Brain"))
        expectPlace("Notes/World Brain")
        state.panes.open(.folder("Books"))
        expectPlace("Books")
        // A pane showing a file: the folder the file is in.
        state.panes.open(.file("Books/World Brain/Chapter 1.md"))
        expectPlace("Books/World Brain")
        state.panes.open(.file("notes.txt"))
        expectPlace("Workspace")
        // A pane showing an agent's conversation: the folder the agent is in.
        state.panes.open(.agent("Books"))
        expectPlace("Books")
        state.panes.open(.agent(""))
        expectPlace("Workspace")
        // A pane showing nothing of the workspace, an empty pane, and an empty tab: the top.
        state.panes.open(.settings)
        expectPlace("Workspace")
        state.panes.split(.right)
        #expect(state.panes.focusedPane?.route == nil)
        expectPlace("Workspace")
        state.panes.newTab()
        #expect(state.panes.focusedPane == nil)
        expectPlace("Workspace")
    }

    @Test func thePlaceStaysWhateverIsTypedAndWhenANameIsRefusedAndIsNotAResult() async throws {
        let (state, scratch) = try await open()
        // The folder is removed when its scratch goes.
        defer { withExtendedLifetime(scratch) {} }
        state.panes.open(.folder("Books/World Brain"))
        for kind in [NewItem.file, .folder] {
            let command = try #require(state.newItemCommand(kind))
            state.panes.run(command)
            let prompt = try #require(command.prompt?())
            #expect(prompt.note?.title == "Books/World Brain")
            // It is the prompt's own, which no typing changes. The palette lists and selects from the
            // prompt's choices, and there are none, so the arrow keys and Return have nothing of it to act on.
            #expect(prompt.sections.isEmpty)

            // A name that is refused leaves it where it was, with the reason beside it and not in its place.
            #expect(!state.panes.submit("Chapter 1.md", to: prompt))
            #expect(state.panes.paletteRefusal == "“Chapter 1.md” is already in “World Brain”.")
            #expect(place(kind, in: state) == "Books/World Brain")
            #expect(state.newItemCommand(kind)?.prompt?().sections.isEmpty == true)
            // So does a name of nothing, which is refused without a reason.
            #expect(!state.panes.submit("", to: prompt))
            #expect(state.panes.paletteRefusal == nil)
            #expect(place(kind, in: state) == "Books/World Brain")
            state.panes.dismissPalette()
        }
    }

    @Test func aNewFileFromAFolderGoesInThatFolderAndOpensInThePane() async throws {
        let (state, scratch) = try await open()
        state.panes.open(.folder("Books/World Brain"))
        let pane = try #require(state.panes.focusedPane?.id)

        try submit(" Chapter 2.md ", to: .file, in: state)
        #expect(try Data(contentsOf: scratch.url.appending(path: "Books/World Brain/Chapter 2.md")).isEmpty)
        #expect(state.panes.focusedPane?.id == pane)
        #expect(state.panes.focusedPane?.route == .file("Books/World Brain/Chapter 2.md", viewer: "text"))
        #expect(state.panes.tab?.panes.count == 1)
        #expect(!state.panes.isPalettePresented)
        // Going back is to the folder it was made from.
        state.panes.goBack()
        #expect(state.panes.focusedPane?.route == .folder("Books/World Brain"))
    }

    @Test func aNewFileFromAFileGoesBesideIt() async throws {
        let (state, scratch) = try await open()
        state.panes.open(.file("Books/World Brain/Chapter 1.md"))

        try submit("Chapter 2.md", to: .file, in: state)
        #expect(exists("Books/World Brain/Chapter 2.md", in: scratch))
        #expect(state.panes.focusedPane?.route == .file("Books/World Brain/Chapter 2.md", viewer: "text"))
    }

    @Test func aNewFileFromAnEmptyTabGoesAtTheTopOfTheWorkspace() async throws {
        let (state, scratch) = try await open()
        state.panes.newTab()
        #expect(state.panes.focusedPane == nil)

        try submit("inbox.md", to: .file, in: state)
        #expect(exists("inbox.md", in: scratch))
        #expect(state.panes.focusedPane?.route == .file("inbox.md", viewer: "text"))
    }

    @Test func aNewFileFromAnEmptyPaneFillsThatPane() async throws {
        let (state, scratch) = try await open()
        state.panes.open(.folder("Books"))
        state.panes.split(.right)
        let empty = try #require(state.panes.focusedPane)
        #expect(empty.route == nil)

        try submit("inbox.md", to: .file, in: state)
        #expect(exists("inbox.md", in: scratch))
        #expect(!exists("Books/inbox.md", in: scratch))
        #expect(state.panes.focusedPane?.id == empty.id)
        #expect(state.panes.focusedPane?.route == .file("inbox.md", viewer: "text"))
    }

    @Test func aNewFolderIsNotOpenedAndIsForItsPanesListToSelect() async throws {
        let (state, scratch) = try await open()
        state.panes.open(.folder("Books"))
        let pane = try #require(state.panes.focusedPane?.id)

        try submit("Drafts", to: .folder, in: state)
        #expect(exists("Books/Drafts", in: scratch))
        #expect(state.panes.focusedPane?.route == .folder("Books"))
        #expect(state.newFolder == NewFolder(pane: pane, path: "Books/Drafts"))
        // The pane's history has nothing new in it.
        state.panes.goBack()
        #expect(state.panes.focusedPane?.route == .folder(""))
    }

    @Test func aNewFolderFromAFileShowsTheFolderItWasMadeIn() async throws {
        let (state, scratch) = try await open()
        state.panes.open(.file("Books/World Brain/Chapter 1.md"))
        let pane = try #require(state.panes.focusedPane?.id)

        try submit("Notes", to: .folder, in: state)
        #expect(exists("Books/World Brain/Notes", in: scratch))
        #expect(state.panes.focusedPane?.route == .folder("Books/World Brain"))
        #expect(state.newFolder == NewFolder(pane: pane, path: "Books/World Brain/Notes"))
        state.panes.goBack()
        #expect(state.panes.focusedPane?.route == .file("Books/World Brain/Chapter 1.md"))
    }

    @Test func aNewFolderFromAnEmptyTabShowsTheTopOfTheWorkspace() async throws {
        let (state, scratch) = try await open()
        state.panes.newTab()

        try submit("Drafts", to: .folder, in: state)
        #expect(exists("Drafts", in: scratch))
        #expect(state.panes.focusedPane?.route == .folder(""))
        #expect(state.newFolder?.path == "Drafts")
        #expect(state.newFolder?.pane == state.panes.focusedPane?.id)
    }

    @Test func aNameThatIsTakenIsRefusedWithTheReasonAndThePromptStays() async throws {
        let (state, scratch) = try await open()

        #expect(try !submit("notes.txt", to: .file, in: state))
        #expect(try String(contentsOf: scratch.url.appending(path: "notes.txt"), encoding: .utf8) == "one\n")
        #expect(state.panes.focusedPane?.route == .folder(""))

        // The prompt is still up, as the command it was, with the reason for the palette to show under its field.
        #expect(state.panes.isPalettePresented)
        #expect(state.panes.palettePromptID == "file.new")
        #expect(state.panes.paletteRefusal == "“notes.txt” is already in “Workspace”.")
        let command = try #require(state.newItemCommand(.file))
        #expect(command.id == "file.new")
        // The prompt itself is as it was. The name stays in the palette's field, which was never cleared, and
        // the reason is not something to choose.
        let prompt = try #require(command.prompt?())
        #expect(prompt.text == "")
        #expect(prompt.sections.isEmpty)
        #expect(prompt.placeholder == "File name")
        #expect(prompt.note?.title == "Workspace")
        #expect(state.newItemCommand(.folder)?.id == "folder.new")

        // A second refusal gives its own reason, and a name that can be used ends it.
        #expect(!state.panes.submit("Books", to: prompt))
        #expect(state.panes.palettePromptID == "file.new")
        #expect(state.panes.paletteRefusal == "“Books” is already in “Workspace”.")
        #expect(!exists("Books/Books", in: scratch))
        #expect(state.panes.submit("notes 2.txt", to: prompt))
        #expect(exists("notes 2.txt", in: scratch))
        #expect(state.panes.focusedPane?.route == .file("notes 2.txt", viewer: "text"))
        #expect(!state.panes.isPalettePresented)
        #expect(state.panes.palettePromptID == nil)
        #expect(state.panes.paletteRefusal == nil)
    }

    @Test func leavingThePromptForgetsTheNameItTurnedDown() async throws {
        let (state, scratch) = try await open()
        // The folder is removed when its scratch goes.
        defer { withExtendedLifetime(scratch) {} }
        #expect(try !submit("a/b", to: .folder, in: state))
        #expect(state.panes.palettePromptID == "folder.new")
        #expect(state.panes.paletteRefusal == "A name can’t have “/” in it.")
        #expect(!exists("a", in: scratch))

        // Escape, and the command is asked for again.
        state.panes.dismissPalette()
        #expect(state.panes.paletteRefusal == nil)
        let command = try #require(state.newItemCommand(.folder))
        #expect(command.id == "folder.new")
        state.panes.run(command)
        #expect(state.panes.palettePromptID == "folder.new")
        #expect(state.panes.paletteRefusal == nil)
        #expect(command.prompt?().text == "")
        #expect(command.prompt?().sections.isEmpty == true)
    }

    @Test func returnWithNoNameLeavesThePromptAsking() async throws {
        let (state, scratch) = try await open()
        #expect(try !submit("   ", to: .file, in: state))

        // The prompt is as it was, with nothing said: the field's own words already ask for a name.
        #expect(state.panes.isPalettePresented)
        #expect(state.panes.palettePromptID == "file.new")
        #expect(state.panes.paletteRefusal == nil)
        let prompt = try #require(state.newItemCommand(.file)?.prompt?())
        #expect(prompt.text == "")
        #expect(prompt.sections.isEmpty)
        #expect(prompt.placeholder == "File name")
        #expect(prompt.note?.title == "Workspace")
        #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.url.path(percentEncoded: false)).sorted() == ["Books", "notes.txt"])
    }

    @Test func aFolderThatCantBeWrittenToIsSaidInThePrompt() async throws {
        let (state, scratch) = try await open()
        let books = scratch.url.appending(path: "Books").path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: books)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: books) }
        state.panes.open(.folder("Books"))

        #expect(try !submit("a.md", to: .file, in: state))
        #expect(state.panes.isPalettePresented)
        #expect(state.panes.palettePromptID == "file.new")
        #expect(state.panes.paletteRefusal == "“Books” can’t be written to.")
        #expect(state.panes.focusedPane?.route == .folder("Books"))
        #expect(!exists("Books/a.md", in: scratch))
    }

    @Test(arguments: [
        ("..", "“..” can’t be used as a name."),
        ("10:30 notes", "A name can’t have “:” in it."),
        ("../escaped", "A name can’t have “/” in it."),
        (" Books ", "“Books” is already in “Workspace”."),
    ])
    func everyNameThatCantBeUsedIsRefusedForBothWithItsReason(typed: String, reason: String) async throws {
        let (state, scratch) = try await open()
        for kind in [NewItem.file, .folder] {
            #expect(try !submit(typed, to: kind, in: state))
            #expect(state.panes.palettePromptID == kind.commandID)
            #expect(state.panes.paletteRefusal == reason)
            state.panes.dismissPalette()
        }
        // Nothing was made, in the folder or above it.
        #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.url.path(percentEncoded: false)).sorted() == ["Books", "notes.txt"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.url.deletingLastPathComponent().path(percentEncoded: false)) == ["Workspace"])
        #expect(state.panes.focusedPane?.route == .folder(""))
    }

    @Test func aNameIsRefusedInAnEmptyTabAndAnEmptyPaneWhereThePaletteIsInPlace() async throws {
        let (state, scratch) = try await open()
        state.panes.split(.right)
        let empty = try #require(state.panes.focusedPane?.id)
        #expect(try !submit("notes.txt", to: .file, in: state))
        #expect(!state.panes.isPalettePresented)
        #expect(state.panes.palettePromptID == "file.new")
        #expect(state.panes.paletteRefusal == "“notes.txt” is already in “Workspace”.")
        // Put right, the file fills the pane the name was asked for in.
        #expect(try submit("notes 2.txt", to: .file, in: state))
        #expect(state.panes.focusedPane?.id == empty)
        #expect(state.panes.focusedPane?.route == .file("notes 2.txt", viewer: "text"))
        #expect(state.panes.palettePromptID == nil)

        state.panes.newTab()
        #expect(try !submit("Books", to: .folder, in: state))
        #expect(!state.panes.isPalettePresented)
        #expect(state.panes.palettePromptID == "folder.new")
        #expect(state.panes.paletteRefusal == "“Books” is already in “Workspace”.")
        #expect(try submit("Drafts", to: .folder, in: state))
        #expect(exists("Drafts", in: scratch))
        #expect(state.panes.focusedPane?.route == .folder(""))
        #expect(state.panes.paletteRefusal == nil)
    }

    @Test func theShortcutsAreFindersAndNothingElseHasThem() async throws {
        let (state, scratch) = try await open()
        // The folder is removed when its scratch goes.
        defer { withExtendedLifetime(scratch) {} }
        #expect(state.newItemCommand(.file)?.shortcut == KeyboardShortcut("n", modifiers: .command))
        #expect(state.newItemCommand(.folder)?.shortcut == KeyboardShortcut("n", modifiers: [.command, .shift]))
        // The palette's own commands leave both alone.
        let taken = state.panes.builtInCommands.flatMap { [$0.shortcut].compactMap { $0 } + $0.alternateShortcuts }
        #expect(!taken.contains { $0.key == "n" })
    }

    @Test func aWorkspaceOnAnotherDeviceHasNeitherCommand() async throws {
        let world = try await PairedHostTests.World()
        let phone = AppState(defaults: nil, remote: world.macs.remote)
        try await phone.pair(world.code("studio1"))
        let studio = world.studioWorkspace.id
        #expect(await eventually { phone.isAvailable(studio) })
        phone.panes.selectWorkspace(studio)
        phone.panes.open(.folder(""))
        #expect(phone.workspace?.isLocal == false)

        #expect(phone.newItemCommands.isEmpty)
        #expect(phone.newItemCommand(.file) == nil)
        #expect(phone.newItemCommand(.folder) == nil)
        // Asked for anyway, as a pane's menu would, nothing is shown and nothing is made.
        phone.beginNewItem(.file, from: try #require(phone.panes.focusedPane?.id))
        #expect(!phone.panes.isPalettePresented)
        try phone.makeNewItem(.file, named: "made.md", in: "")
        #expect(!FileManager.default.fileExists(atPath: world.studioFolder.url.appending(path: "made.md").path(percentEncoded: false)))

        // Its own folder, on this device, has both.
        let own = try Scratch()
        try #require(await phone.openWorkspace(at: own.url))
        #expect(phone.workspace?.isLocal == true)
        #expect(phone.newItemCommands.map(\.title) == ["New File", "New Folder"])
    }

    @Test func withNoWorkspaceThereIsNeitherCommand() {
        let state = AppState(defaults: nil)
        #expect(state.newItemCommands.isEmpty)
    }

    // MARK: How a new file is shown

    /// The viewer showing the focused pane's file, once the file has been looked at.
    private func focusedViewer(in state: AppState) async throws -> String? {
        guard case .file(let path, _) = state.panes.focusedPane?.route else { return nil }
        try #require(await state.workspace?.inspect(path) != nil)
        return state.focusedFile?.viewer.id
    }

    @Test func aNewFileIsShownAsTextWhateverItsTypeAndOnlyInThePaneItWasMadeIn() async throws {
        let (state, scratch) = try await open()
        // The folder is removed when its scratch goes.
        defer { withExtendedLifetime(scratch) {} }
        // An empty Markdown file that was already there is a page to read, which can't be typed in.
        state.panes.open(.file("Books/World Brain/Chapter 1.md"))
        #expect(try await focusedViewer(in: state) == "markdown")

        for name in ["notes.md", "todo.txt", "LICENSE", "main.swift", "data.json"] {
            state.panes.open(.folder(""))
            try submit(name, to: .file, in: state)
            #expect(state.panes.focusedPane?.route == .file(name, viewer: "text"), "\(name)")
            #expect(try await focusedViewer(in: state) == "text", "\(name)")
        }
        // Every other Markdown file is shown as it was, and so is the new one opened anywhere else.
        state.panes.open(.file("Books/World Brain/Chapter 1.md"), in: .split(.right))
        #expect(try await focusedViewer(in: state) == "markdown")
        state.panes.open(.file("notes.md"), in: .newTab)
        #expect(try await focusedViewer(in: state) == "markdown")
    }

    @Test func withoutNewFileAnEmptyFileOpensAsItsTypeDoes() async throws {
        let (state, scratch) = try await open()
        try scratch.write("", to: "empty.md")
        try scratch.write("", to: "empty.txt")
        try scratch.write("", to: "empty")
        for (name, viewer) in [("empty.md", "markdown"), ("empty.txt", "text"), ("empty", "text")] {
            state.panes.open(.file(name))
            #expect(try await focusedViewer(in: state) == viewer, "\(name)")
        }
    }

    @Test func choosingAViewerForANewFileEndsItsBeingShownAsText() async throws {
        let (state, scratch) = try await open()
        // The folder is removed when its scratch goes.
        defer { withExtendedLifetime(scratch) {} }
        try submit("notes.md", to: .file, in: state)
        #expect(try await focusedViewer(in: state) == "text")
        let shown = try #require(state.focusedFile)
        // The reading view is still the one a Markdown file has by default.
        #expect(shown.viewers.first?.id == "markdown")

        state.show(shown, with: "markdown")
        #expect(state.focusedFile?.viewer.id == "markdown")
        // Nothing is left of the choice: the pane shows the file as one opened from a list is shown.
        #expect(state.panes.focusedPane?.route == .file("notes.md"))
    }

    @Test func aNewFileGoesWithItsPanesHistory() async throws {
        let (state, scratch) = try await open()
        // The folder is removed when its scratch goes.
        defer { withExtendedLifetime(scratch) {} }
        try submit("notes.md", to: .file, in: state)
        state.panes.open(.file("notes.txt"))
        #expect(try await focusedViewer(in: state) == "text")

        // Back to the new file is back to it as text, and forward again leaves it so.
        state.panes.goBack()
        #expect(state.panes.focusedPane?.route == .file("notes.md", viewer: "text"))
        #expect(try await focusedViewer(in: state) == "text")
        state.panes.goBack()
        #expect(state.panes.focusedPane?.route == .folder(""))
        state.panes.goForward()
        #expect(try await focusedViewer(in: state) == "text")
    }

    @Test func aNewFileIsStillTextAfterARelaunch() async throws {
        let suite = "NoahTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let scratch = try Scratch()

        let first = AppState(restoringFrom: defaults)
        try #require(await first.openWorkspace(at: scratch.url))
        try submit("notes.md", to: .file, in: first)
        #expect(try await focusedViewer(in: first) == "text")
        first.savePanesNow()

        let second = AppState(restoringFrom: defaults)
        await second.ready()
        #expect(second.panes.focusedPane?.route == .file("notes.md", viewer: "text"))
        #expect(try await focusedViewer(in: second) == "text")
    }

    @Test func aFileOfTheSameNameInAnotherWorkspaceIsShownAsItsTypeDoes() async throws {
        let (state, scratch) = try await open()
        // The folder is removed when its scratch goes.
        defer { withExtendedLifetime(scratch) {} }
        try submit("notes.md", to: .file, in: state)
        #expect(try await focusedViewer(in: state) == "text")

        let other = try Scratch()
        try other.write("# Other\n", to: "notes.md")
        try #require(await state.openWorkspace(at: other.url))
        state.panes.open(.file("notes.md"))
        #expect(try await focusedViewer(in: state) == "markdown")
    }
}

#if os(macOS)
import AppKit

extension TextViewerTests {

    /// New File and New Folder in a window: the new file typed into, a name the palette's field keeps when it
    /// can't be used, the new folder's row selected, and the two in a folder list's menu.
    ///
    /// It is a part of `TextViewerTests` because it uses that suite's window, which only one test at a time
    /// can have.
    ///
    /// SwiftUI has one field editor for every window in the process, and a window that isn't the key window
    /// doesn't take it back. A palette shown here can take the typing from a test in another suite that is
    /// running in between, and lose its own to one. So only one test here types into the palette's field, and
    /// it waits for its turn (`waitForTurn`). It is the one that sees the field itself keep a name that is
    /// refused. What a refusal is otherwise is tested with no window, in `NewItemCommandTests` and PaneKit's
    /// `PanePromptRefusalTests`. The rest hand the name to the command's prompt, as the palette does when
    /// Return is pressed, without the palette being shown.
    @MainActor
    @Suite struct NewItems {

        /// A window on the workspace `TextViewerTests.host` makes, showing the top of it in one pane.
        private func host(showing route: Route = .folder(WorkspacePath.root)) async throws -> Hosted {
            let hosted = try await TextViewerTests().host(showing: route)
            try await hosted.settle()
            return hosted
        }

        /// Gives a name to a command's prompt, as the palette does when Return is pressed.
        private func submit(_ name: String, to kind: NewItem, in hosted: Hosted) throws {
            let submit = try #require(hosted.state.newItemCommand(kind)?.prompt?().submit)
            try submit(name)
        }

        /// Waits until no other window in the process has text being edited, so that taking the field editor
        /// takes it from nobody. A window left over from a test that has ended may still have it, so the wait
        /// is a short one.
        private func waitForTurn(_ hosted: Hosted) async throws {
            func isTaken() -> Bool {
                NSApp.windows.contains { $0 !== hosted.window && ($0.firstResponder as? NSTextView)?.isEditable == true }
            }
            for _ in 0..<60 where isTaken() {
                try await Task.sleep(for: .milliseconds(50))
            }
        }

        /// Runs a command as its shortcut does, and waits for the palette's field, which is the only text field
        /// in the window.
        private func begin(_ kind: NewItem, in hosted: Hosted) async throws -> NSTextField {
            try await waitForTurn(hosted)
            hosted.panes.run(try #require(hosted.state.newItemCommand(kind)))
            func find(in view: NSView) -> NSTextField? {
                (view as? NSTextField) ?? view.subviews.lazy.compactMap(find).first
            }
            for _ in 0..<100 where hosted.window.contentView.flatMap(find) == nil {
                try await Task.sleep(for: .milliseconds(50))
            }
            let field = try #require(hosted.window.contentView.flatMap(find))
            try await hosted.settle()
            return field
        }

        /// Gives the palette's field the typing back when another suite's window took it, once that window
        /// is done, with the caret at the end as it was.
        ///
        /// - Returns: Whether the field was still being typed in, with nothing given back.
        private func resume(_ field: NSTextField, in hosted: Hosted) async throws -> Bool {
            guard field.currentEditor() == nil else { return true }
            try await waitForTurn(hosted)
            hosted.window.makeFirstResponder(field)
            field.currentEditor()?.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
            return false
        }

        /// Types into the palette's field.
        ///
        /// - Returns: Whether the field was still being typed in, with nothing given back.
        @discardableResult
        private func type(_ name: String, into field: NSTextField, in hosted: Hosted) async throws -> Bool {
            let kept = try await resume(field, in: hosted)
            try await hosted.type(name)
            return kept
        }

        /// Presses Return in the palette's field.
        ///
        /// - Returns: Whether the field was still being typed in, with nothing given back.
        @discardableResult
        private func pressReturn(in field: NSTextField, in hosted: Hosted) async throws -> Bool {
            let kept = try await resume(field, in: hosted)
            try await hosted.press(TextViewerTests.return)
            return kept
        }

        /// Waits for the list in the focused pane to have selected the folder that was just made.
        private func waitForSelection(in hosted: Hosted) async throws {
            for _ in 0..<100 where hosted.state.newFolder != nil {
                try await Task.sleep(for: .milliseconds(50))
            }
            #expect(hosted.state.newFolder == nil)
            try await hosted.settle()
        }

        @Test func aNewFileIsTypedIntoWithNoClickAndSaved() async throws {
            let hosted = try await host()
            try submit("draft.md", to: .file, in: hosted)

            // The file is there and empty, and nothing more is written until something is typed.
            #expect(hosted.onDisk("draft.md") == "")
            #expect(hosted.panes.focusedPane?.route == .file("draft.md", viewer: "text"))
            for _ in 0..<100 where !(hosted.window.firstResponder is NSTextView) {
                try await Task.sleep(for: .milliseconds(50))
            }
            // A Markdown file, in the editor all the same, with the caret in it and no click.
            let text = try #require(hosted.window.firstResponder as? NSTextView)
            #expect(text.isEditable)
            #expect(!text.isFieldEditor)
            #expect(text.string == "")
            try await hosted.settle()
            try await Task.sleep(for: .milliseconds(1300))
            #expect(hosted.onDisk("draft.md") == "")

            try await hosted.type("hello")
            #expect(text.string == "hello")
            try await hosted.waitForDisk("draft.md", toBe: "hello")
        }

        @Test func aNameTypedIntoThePaletteStaysInItsFieldWhenItIsTakenAndMakesTheFileOnceItIsPutRight() async throws {
            let hosted = try await host()
            let field = try await begin(.file, in: hosted)
            var kept = try await type("notes.txt", into: field, in: hosted)
            kept = try await pressReturn(in: field, in: hosted) && kept
            try await hosted.settle()

            #expect(hosted.onDisk("notes.txt") == "one\ntwo\n")
            #expect(hosted.panes.focusedPane?.route == .folder(""))
            #expect(hosted.panes.isPalettePresented)
            #expect(hosted.panes.palettePromptID == "file.new")
            #expect(hosted.panes.paletteRefusal == "“notes.txt” is already in “Workspace”.")
            // The same field, with the name as it was.
            #expect(field.window === hosted.window)
            #expect(field.stringValue == "notes.txt")
            // And still being typed in, which can be seen unless another suite's window has just taken the
            // typing, as it had if no editor is here and one is there.
            if kept, field.currentEditor() == nil {
                let isElsewhere = NSApp.windows.contains { $0 !== hosted.window && $0.firstResponder is NSTextView }
                #expect(isElsewhere, "The field stopped being typed in when its name was turned down")
            }

            // The caret is after the name. Return selects all of a field's text on a Mac, and if it were left
            // selected the next key would replace the name instead of adding to it.
            if let editor = field.currentEditor() {
                #expect(editor.selectedRange == NSRange(location: ("notes.txt" as NSString).length, length: 0))
            }

            // The reason is not a result: Down has nothing to select, and Return only asks again.
            try await hosted.press(TextViewerTests.down)
            try await pressReturn(in: field, in: hosted)
            try await hosted.settle()
            #expect(hosted.panes.palettePromptID == "file.new")
            #expect(hosted.panes.paletteRefusal == "“notes.txt” is already in “Workspace”.")
            #expect(field.stringValue == "notes.txt")
            #expect(hosted.panes.focusedPane?.route == .folder(""))

            // The name is put right where it stands, and the reason goes as soon as it is touched.
            try await type("2", into: field, in: hosted)
            try await hosted.settle()
            #expect(field.stringValue == "notes.txt2")
            #expect(hosted.panes.paletteRefusal == nil)
            #expect(hosted.panes.palettePromptID == "file.new")
            #expect(hosted.onDisk("notes.txt2") == nil)

            try await pressReturn(in: field, in: hosted)
            #expect(hosted.onDisk("notes.txt2") == "")
            #expect(hosted.panes.focusedPane?.route == .file("notes.txt2", viewer: "text"))
            #expect(!hosted.panes.isPalettePresented)

            // And the file is typed into, with no click.
            for _ in 0..<100 where (hosted.window.firstResponder as? NSTextView)?.isFieldEditor != false {
                try await Task.sleep(for: .milliseconds(50))
            }
            let text = try #require(hosted.window.firstResponder as? NSTextView)
            try await hosted.settle()
            try await hosted.type("hello")
            #expect(text.string == "hello")
            try await hosted.waitForDisk("notes.txt2", toBe: "hello")
        }

        @Test func aNewFoldersRowIsTheSelectedOne() async throws {
            let hosted = try await host()
            try submit("Archive", to: .folder, in: hosted)

            var isFolder: ObjCBool = false
            #expect(FileManager.default.fileExists(atPath: hosted.scratch.url.appending(path: "Archive").path(percentEncoded: false), isDirectory: &isFolder))
            #expect(isFolder.boolValue)
            #expect(hosted.panes.focusedPane?.route == .folder(""))
            // The list takes it as soon as it lists it.
            try await waitForSelection(in: hosted)

            // Return opens the selected row, which is how a test sees which row that is.
            try await hosted.press(TextViewerTests.return)
            #expect(hosted.panes.focusedPane?.route == .folder("Archive"))
        }

        @Test func aNewFolderFromAFileIsSelectedInTheFolderItWasMadeIn() async throws {
            let hosted = try await host(showing: .file("Drafts/held.txt"))
            _ = try await hosted.waitForEditor(showing: "held")
            try submit("Older", to: .folder, in: hosted)

            #expect(hosted.panes.focusedPane?.route == .folder("Drafts"))
            try await waitForSelection(in: hosted)
            try await hosted.press(TextViewerTests.return)
            #expect(hosted.panes.focusedPane?.route == .folder("Drafts/Older"))
        }

        @Test func aNewFolderFarDownALongListIsScrolledIntoView() async throws {
            let hosted = try await TextViewerTests().host(showing: .folder("Long")) { scratch in
                for number in 1...60 { try scratch.makeFolder("Long/Folder \(number)") }
            }
            /// The scroll view of the folder's list: the one in the window with the most to scroll.
            func list() -> NSScrollView? {
                func find(in view: NSView) -> [NSScrollView] {
                    (view as? NSScrollView).map { [$0] } ?? [] + view.subviews.flatMap(find)
                }
                return hosted.window.contentView.map(find)?.max {
                    ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0)
                }
            }
            for _ in 0..<100 where (list()?.documentView?.frame.height ?? 0) < 1000 {
                try await Task.sleep(for: .milliseconds(50))
            }
            let scroll = try #require(list())
            #expect(scroll.documentVisibleRect.minY == 0)

            // It sorts after every folder that was there, well below the bottom of the window.
            try submit("Zed", to: .folder, in: hosted)
            try await waitForSelection(in: hosted)
            for _ in 0..<40 where scroll.documentVisibleRect.minY == 0 {
                try await Task.sleep(for: .milliseconds(50))
            }
            let visible = scroll.documentVisibleRect
            let height = try #require(scroll.documentView?.frame.height)
            #expect(visible.minY > 0)
            #expect(visible.maxY > height - 60, "The last row is in view")

            try await hosted.press(TextViewerTests.return)
            #expect(hosted.panes.focusedPane?.route == .folder("Long/Zed"))
        }

        /// The titles in the menu a right click brings up at each height down the middle of the window, top
        /// first, with runs of the same menu counted once. Dividers are left out.
        private func menus(in hosted: Hosted) -> [[String]] {
            guard let frame = hosted.window.contentView?.superview else { return [] }
            var found: [[String]] = []
            for y in stride(from: frame.bounds.height - 60, to: 0, by: -8) {
                if let menu = menu(at: NSPoint(x: frame.bounds.midX, y: y), in: hosted) {
                    let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
                    if found.last != titles { found.append(titles) }
                }
            }
            return found
        }

        /// The menu a right click at a point brings up. AppKit asks the view under the pointer, then each
        /// view above it.
        private func menu(at point: NSPoint, in hosted: Hosted) -> NSMenu? {
            guard let frame = hosted.window.contentView?.superview else { return nil }
            let event = NSEvent.mouseEvent(
                with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: hosted.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            )
            var view = frame.hitTest(point)
            while let current = view, let event {
                if let menu = current.menu(for: event) { return menu }
                view = current.superview
            }
            return nil
        }

        @Test func aRowsMenuAndTheSpaceBelowTheRowsHaveBoth() async throws {
            let hosted = try await host()
            for _ in 0..<100 where menus(in: hosted).count < 2 {
                try await Task.sleep(for: .milliseconds(50))
            }
            #expect(menus(in: hosted) == [
                ["Open in New Tab", "Open to the Right", "Open Below", "New File…", "New Folder…"],
                ["New File…", "New Folder…"],
            ])
        }

        @Test func choosingNewFolderInTheMenuAsksForItsNameInThatPane() async throws {
            let hosted = try await host()
            // A second pane takes the focus, showing another folder.
            let first = try #require(hosted.panes.focusedPane?.id)
            hosted.panes.open(.folder("Drafts"), in: .split(.down))
            #expect(hosted.panes.focusedPane?.id != first)
            try await hosted.settle()
            for _ in 0..<100 where menus(in: hosted).isEmpty {
                try await Task.sleep(for: .milliseconds(50))
            }

            // The first pane is the upper one, so the first menu down the window is a row of its list.
            let frame = try #require(hosted.window.contentView?.superview)
            let row = stride(from: frame.bounds.height - 60, to: frame.bounds.height / 2, by: -8)
                .compactMap { self.menu(at: NSPoint(x: frame.bounds.midX, y: $0), in: hosted) }
                .first
            let item = try #require(row?.items.first { $0.title == "New Folder…" })
            // The palette comes up, and takes the typing.
            try await waitForTurn(hosted)
            NSApp.sendAction(try #require(item.action), to: item.target, from: item)
            try await hosted.settle()

            #expect(hosted.panes.focusedPane?.id == first)
            #expect(hosted.panes.palettePromptID == "folder.new")
            #expect(hosted.state.newItemCommand(.folder)?.prompt?().note?.title == "Workspace")
            hosted.panes.dismissPalette()
        }

        @Test func aFolderOnAnotherDeviceHasNeitherInItsMenus() async throws {
            let world = try await PairedHostTests.World()
            let phone = AppState(defaults: nil, remote: world.macs.remote)
            try await phone.pair(world.code("studio1"))
            let studio = world.studioWorkspace.id
            #expect(await eventually { phone.isAvailable(studio) })
            phone.panes.selectWorkspace(studio)
            phone.panes.open(.folder(""))
            let hosted = TextViewerTests().show(phone, scratch: world.scratch)

            for _ in 0..<100 where menus(in: hosted).isEmpty {
                try await Task.sleep(for: .milliseconds(50))
            }
            #expect(menus(in: hosted) == [["Open in New Tab", "Open to the Right", "Open Below"]])
        }
    }
}
#endif
