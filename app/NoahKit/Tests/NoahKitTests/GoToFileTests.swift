import Foundation
import NoahCore
import NoahProtocol
import SwiftUI
import Testing

@testable import NoahKit
@testable import PaneKit

/// The index of a folder on disk: what is in it, where it stops, and how it follows the folder.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct WorkspaceIndexTests {

    /// An index of a scratch folder, once it has been walked.
    private func index(of scratch: Scratch, limit: Int = WorkspaceIndex.limit) async -> WorkspaceIndex {
        let index = WorkspaceIndex(limit: limit)
        index.load(from: scratch.url)
        await index.settle()
        return index
    }

    private func paths(in index: WorkspaceIndex) -> [String] {
        index.listing.entries.map(\.path)
    }

    private func link(_ path: String, to destination: String, in scratch: Scratch) throws {
        try FileManager.default.createSymbolicLink(
            at: scratch.url.appending(path: path), withDestinationURL: scratch.url.appending(path: destination)
        )
    }

    @Test func theIndexHoldsWhatTheFoldersListsShowAtAnyDepth() async throws {
        let scratch = try Scratch()
        try scratch.write("one", to: "notes.md")
        try scratch.write("# One", to: "Books/World Brain/Chapter 1.md")
        // What a folder's list hides.
        try scratch.write("hidden", to: "Books/.draft.md")
        try scratch.write("[core]", to: ".git/config")
        try scratch.write("built", to: ".build/debug/Noah.o")
        // Packages, which a list shows as one file: one of Noah's, and one of the system's.
        try scratch.write(#"{ "kind": "youtube", "id": "x", "name": "Cams" }"#, to: "cams.stream/config.json")
        try scratch.write("binary", to: "Tool.app/Contents/MacOS/tool")
        // What a tool fetched.
        try scratch.write("module.exports = 1", to: "node_modules/left-pad/index.js")
        try scratch.write("module.exports = 2", to: "Books/node_modules/right-pad/index.js")
        // Links to folders: one to a folder beside it, and one back up to the top.
        try link("Linked", to: "Books", in: scratch)
        try link("Books/Up", to: "", in: scratch)

        let index = await index(of: scratch)
        #expect(index.isLoaded && !index.isTruncated)
        #expect(Set(paths(in: index)) == [
            "notes.md", "Books", "Books/World Brain", "Books/World Brain/Chapter 1.md",
            "cams.stream", "Tool.app", "node_modules", "Books/node_modules", "Linked", "Books/Up",
        ])
        #expect(index.count == 10)

        // A package is one file, and a link to a folder is a folder that isn't gone into.
        let kinds = Dictionary(uniqueKeysWithValues: index.listing.entries.map { ($0.path, $0.kind) })
        #expect(kinds["cams.stream"] == .package && kinds["Tool.app"] == .package)
        #expect(kinds["Linked"] == .folder && kinds["Books/Up"] == .folder)
        #expect(kinds["node_modules"] == .folder && kinds["notes.md"] == .file)

        // What is nearest the top comes first, and each folder that was gone into is as its own list has it.
        let depths = paths(in: index).map { $0.split(separator: "/").count }
        #expect(depths == depths.sorted())
        for folder in ["", "Books", "Books/World Brain"] {
            let listed = try FileEntry.list(in: folder, root: scratch.url)
            #expect(index.listing.entries.filter { WorkspacePath.parent(of: $0.path) == folder } == listed, "\(folder)")
        }

        // None of what was left out is found, and what is in a folder at any depth is.
        #expect(index.search("draft").isEmpty && index.search("config").isEmpty && index.search("index.js").isEmpty)
        #expect(index.search("tool").map(\.path) == ["Tool.app"])
        #expect(index.search("chapter").map(\.path) == ["Books/World Brain/Chapter 1.md"])
    }

    @Test func whatIsPastTheCeilingIsLeftOutFromTheBottomUp() async throws {
        let scratch = try Scratch()
        for path in ["a.md", "b.md", "Deep/c.md", "Deep/d.md", "Deep/Deeper/e.md"] {
            try scratch.write("x", to: path)
        }
        let whole = await index(of: scratch)
        #expect(paths(in: whole) == ["Deep", "a.md", "b.md", "Deep/Deeper", "Deep/c.md", "Deep/d.md", "Deep/Deeper/e.md"])
        #expect(!whole.isTruncated)
        // A ceiling the folder just fits under leaves nothing out.
        #expect(!(await index(of: scratch, limit: 7)).isTruncated)

        // The top of the folder is kept whole, and the level below it as far as there is room.
        let capped = await index(of: scratch, limit: 4)
        #expect(paths(in: capped) == ["Deep", "a.md", "b.md", "Deep/Deeper"])
        #expect(capped.isTruncated && capped.count == 4 && capped.limit == 4)
        #expect(capped.search("a").map(\.path).contains("a.md"))
        #expect(capped.search("e.md").isEmpty)

        // What appears in a full index is left out too: it never grows past its ceiling.
        try scratch.write("x", to: "z.md")
        try scratch.write("x", to: "Deep/Deeper/f.md")
        capped.noteChanges(in: ["", "Deep/Deeper"], rescan: false, root: scratch.url)
        await capped.settle()
        #expect(capped.count == 4 && capped.isTruncated)
        #expect(capped.search("z.md").isEmpty && capped.search("f.md").isEmpty)

        // A ceiling of nothing holds nothing, and says so.
        let empty = await index(of: scratch, limit: 0)
        #expect(empty.isLoaded && empty.count == 0 && empty.isTruncated)
    }

    @Test func aChangeIsReadFromTheFolderItWasIn() async throws {
        let scratch = try Scratch()
        try scratch.write("one", to: "notes.md")
        try scratch.write("# One", to: "Books/World Brain/Chapter 1.md")
        try scratch.write("# Two", to: "Books/World Brain/Chapter 2.md")
        try scratch.write("[core]", to: ".git/config")
        let index = await index(of: scratch)
        let disk = FileManager.default
        func note(_ folders: Set<String>) async {
            index.noteChanges(in: folders, rescan: false, root: scratch.url)
            await index.settle()
        }

        // A file made in a folder the index has.
        try scratch.write("new", to: "Books/Fresh.md")
        #expect(index.search("fresh").isEmpty, "Nothing is read until the change is reported")
        await note(["Books"])
        #expect(index.search("fresh").map(\.path) == ["Books/Fresh.md"])

        // A folder made with things already in it, of which only the folder it was made in is reported.
        try scratch.write("deep", to: "Books/Shelf/Row/Deep.md")
        await note(["Books"])
        #expect(index.search("deep").map(\.path) == ["Books/Shelf/Row/Deep.md"])
        #expect(Set(paths(in: index)).isSuperset(of: ["Books/Shelf", "Books/Shelf/Row"]))

        // A file renamed.
        try disk.moveItem(at: scratch.url.appending(path: "notes.md"), to: scratch.url.appending(path: "jottings.md"))
        await note([""])
        #expect(index.search("notes").isEmpty)
        #expect(index.search("jottings").map(\.path) == ["jottings.md"])

        // A file deleted, and then a folder with everything in it.
        try disk.removeItem(at: scratch.url.appending(path: "Books/World Brain/Chapter 2.md"))
        await note(["Books/World Brain"])
        #expect(index.search("chapter").map(\.path) == ["Books/World Brain/Chapter 1.md"])
        try disk.removeItem(at: scratch.url.appending(path: "Books/Shelf"))
        await note(["Books", "Books/Shelf", "Books/Shelf/Row"])
        #expect(index.search("deep").isEmpty && index.search("shelf").isEmpty)
        #expect(Set(paths(in: index)) == ["jottings.md", "Books", "Books/Fresh.md", "Books/World Brain", "Books/World Brain/Chapter 1.md"])
        #expect(index.count == 5)

        // A change in a folder the index doesn't hold, as most are, leaves it as it was.
        let before = index.listing.entries
        try scratch.write("[core]\n", to: ".git/config")
        try scratch.write("x", to: ".git/objects/ab/cdef")
        await note([".git", ".git/objects", ".git/objects/ab", "Nowhere"])
        #expect(index.listing.entries == before)

        // After changes nobody reported, a rescan reads everything again.
        try scratch.write("late", to: "Books/World Brain/Zebra.md")
        try disk.removeItem(at: scratch.url.appending(path: "jottings.md"))
        #expect(index.search("zebra").isEmpty)
        index.noteChanges(in: [], rescan: true, root: scratch.url)
        await index.settle()
        #expect(index.search("zebra").map(\.path) == ["Books/World Brain/Zebra.md"])
        #expect(index.search("jottings").isEmpty)
    }

    @Test func aFolderIsNotReadUntilItsIndexIsAskedFor() async throws {
        let scratch = try Scratch()
        try scratch.write("one", to: "notes.md")
        let index = WorkspaceIndex()
        #expect(!index.isLoaded)

        // Word of a change doesn't start it.
        index.noteChanges(in: [""], rescan: false, root: scratch.url)
        index.noteChanges(in: [], rescan: true, root: scratch.url)
        await index.settle()
        #expect(!index.isLoaded && index.count == 0)
        #expect(index.search("notes").isEmpty)

        // Asking does, and asking again doesn't read it twice over.
        index.load(from: scratch.url)
        #expect(!index.isLoaded, "The walk is off the main thread, so it can't be done yet")
        index.load(from: scratch.url)
        await index.settle()
        #expect(index.isLoaded)
        #expect(index.search("notes").map(\.path) == ["notes.md"])
    }

    @Test func aWorkspacesIndexFollowsWhatIsMadeRenamedAndDeletedOnDisk() async throws {
        let scratch = try Scratch()
        try scratch.write("one", to: "notes.md")
        try scratch.write("# One", to: "Books/World Brain/Chapter 1.md")
        let state = AppState(defaults: nil)
        await state.openWorkspace(at: scratch.url)
        let files = try #require(state.workspace)
        let index = try #require(files.index)
        // Nothing is read for a workspace until its command is first listed.
        #expect(!index.isLoaded)
        _ = state.goToFileCommand
        await index.settle()
        #expect(index.search("chapter").map(\.path) == ["Books/World Brain/Chapter 1.md"])

        // Each change is heard of from the host, which watches the folder.
        let disk = FileManager.default
        try scratch.write("# Two", to: "Books/World Brain/Chapter 2.md")
        #expect(await eventually { index.search("chapter 2").map(\.path) == ["Books/World Brain/Chapter 2.md"] })

        try disk.moveItem(
            at: scratch.url.appending(path: "Books/World Brain/Chapter 2.md"),
            to: scratch.url.appending(path: "Books/World Brain/Epilogue.md")
        )
        #expect(await eventually { index.search("epilogue").map(\.path) == ["Books/World Brain/Epilogue.md"] })
        #expect(await eventually { index.search("chapter 2").isEmpty })

        try disk.removeItem(at: scratch.url.appending(path: "Books/World Brain/Epilogue.md"))
        #expect(await eventually { index.search("epilogue").isEmpty })

        // A file made from Noah itself is found at once, with no word from the host needed.
        try files.createFile(named: "made here.md", in: "Books")
        await index.settle()
        #expect(index.search("made here").map(\.path) == ["Books/made here.md"])
    }
}

/// How what is typed ranks the entries of an index. These are values: nothing here is on disk.
@Suite struct GoToFileRankingTests {

    private func listing(_ files: [String], folders: [String] = []) -> WorkspaceIndex.Listing {
        WorkspaceIndex.Listing(folders.map { FileEntry(path: $0, kind: .folder) } + files.map { FileEntry(path: $0, kind: .file) })
    }

    private func found(_ typed: String, in listing: WorkspaceIndex.Listing, limit: Int = 50) -> [String] {
        listing.best(limit, matching: PaneCommandQuery(typed)).map(\.path)
    }

    @Test func aNameThatMatchesComesBeforeAPathThatDoes() {
        // In the order an index has them: the nearest the top first.
        let listing = listing(["notes.md", "other.md", "notes/a.md", "docs/footnotes.md", "archive/notes/2019.md", "deep/down/notes.md"])
        // The two named for it first, though one is listed last. They match equally, so the nearer the top
        // leads. Then the one whose path matches as well as their names do, then the path that matches less
        // well, then a name that only has it inside.
        #expect(found("notes", in: listing) == [
            "notes.md", "deep/down/notes.md", "notes/a.md", "archive/notes/2019.md", "docs/footnotes.md",
        ])
        #expect(found("NOTES", in: listing) == found("notes", in: listing))
        #expect(found("zzz", in: listing).isEmpty)
        #expect(found("", in: listing).isEmpty && found("  ", in: listing).isEmpty)
    }

    @Test func partOfAFoldersNameNarrowsToWhatIsInIt() {
        let listing = listing(
            ["notes.md", "Books/World Brain/Chapter 1.md", "Books/World Brain/Chapter 2.md", "Books/Other/Chapter 1.md"],
            folders: ["Books", "Books/World Brain", "Books/Other"]
        )
        // The folder itself, which is named for it, and then what is in it.
        #expect(found("brain", in: listing) == ["Books/World Brain", "Books/World Brain/Chapter 1.md", "Books/World Brain/Chapter 2.md"])
        // A folder and a name together find the one file, whichever chapter 1 is listed first.
        #expect(found("brain chapter 1", in: listing) == ["Books/World Brain/Chapter 1.md"])
        #expect(found("other/chap", in: listing) == ["Books/Other/Chapter 1.md"])
        // A name alone finds it in every folder.
        #expect(found("chapter 1", in: listing) == ["Books/World Brain/Chapter 1.md", "Books/Other/Chapter 1.md"])
    }

    @Test func ofTwoThatMatchEquallyAFileComesBeforeAFolder() {
        let listing = listing(["lib/app", "notes.md"], folders: ["src/app", "notes"])
        #expect(found("app", in: listing) == ["lib/app", "src/app"])
        // A folder named exactly what was typed is the closer match, and comes before a file that starts
        // with it.
        #expect(found("notes", in: listing) == ["notes", "notes.md"])
    }

    @Test func onlyTheBestAreListed() {
        let listing = listing(["notes.md", "page 7 notes.md"] + (1...200).map { "notes/page \($0).md" })
        let best = found("notes", in: listing, limit: 50)
        #expect(best.count == 50)
        #expect(best.first == "notes.md")
        // The rest are the first of those that match equally, in the order the index has them.
        #expect(Array(best.dropFirst()) == (1...49).map { "notes/page \($0).md" })
        #expect(found("page 7", in: listing, limit: 3) == ["page 7 notes.md", "notes/page 7.md", "notes/page 70.md"])
        #expect(found("notes", in: listing, limit: 0).isEmpty)
    }

    @Test func namesInOtherAlphabetsAndWithAccentsAreFound() {
        let listing = listing(["Re\u{301}sume\u{301}.md", "日本語/ノート.md", "ÉCOLE/plan.md"])
        #expect(found("r\u{E9}sum\u{E9}", in: listing) == ["Re\u{301}sume\u{301}.md"])
        #expect(found("ノート", in: listing) == ["日本語/ノート.md"])
        #expect(found("école", in: listing) == ["ÉCOLE/plan.md"])
        #expect(found("plan", in: listing) == ["ÉCOLE/plan.md"])
    }
}

/// Go to File as the palette runs it: what its prompt lists before and after typing, what a row says and
/// opens, and where there is no such command. The palette is not shown.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct GoToFileCommandTests {

    /// A workspace with two files of one name, showing the top of the workspace in one pane, with its index
    /// read.
    private func open() async throws -> (state: AppState, scratch: Scratch, files: WorkspaceFiles) {
        let scratch = try Scratch()
        try scratch.write("# Top\n", to: "README.md")
        try scratch.write("one\n", to: "notes.txt")
        try scratch.write("# Books\n", to: "Books/README.md")
        try scratch.write("# One\n", to: "Books/World Brain/Chapter 1.md")
        try scratch.write("# Two\n", to: "Books/World Brain/Chapter 2.md")
        let state = AppState(defaults: nil)
        await state.openWorkspace(at: scratch.url)
        let files = try #require(state.workspace)
        _ = state.goToFileCommand
        await files.index?.settle()
        return (state, scratch, files)
    }

    /// What the command's prompt lists for what has been typed, as the palette asks it.
    private func rows(for typed: String, in state: AppState) throws -> [PaneCommand] {
        let search = try #require(state.goToFileCommand?.prompt?().search)
        return search(typed).flatMap(\.commands)
    }

    @Test func theCommandIsAPromptOnThePaletteThatCommandPOpens() async throws {
        let (state, scratch, _) = try await open()
        defer { withExtendedLifetime(scratch) {} }
        let command = try #require(state.goToFileCommand)
        #expect(command.id == "file.goTo" && command.title == "Go to File")
        #expect(command.shortcut == KeyboardShortcut("p", modifiers: .command))
        // Nothing else answers to ⌘P: the palette's own shortcut is ⇧⌘P.
        let taken = state.panes.builtInCommands.flatMap { [$0.shortcut].compactMap { $0 } + $0.alternateShortcuts }
            + state.newItemCommands.compactMap(\.shortcut)
        #expect(!taken.contains(KeyboardShortcut("p", modifiers: .command)))
        #expect(taken.contains(KeyboardShortcut("p", modifiers: [.command, .shift])))

        // Run from its shortcut or chosen from the palette, it is the palette on the command's prompt.
        state.panes.run(command)
        #expect(state.panes.isPalettePresented)
        #expect(state.panes.palettePromptID == "file.goTo")
    }

    @Test func theCommandCanNotBecomeASubmenu() async throws {
        let (state, scratch, _) = try await open()
        defer { withExtendedLifetime(scratch) {} }
        let command = try #require(state.goToFileCommand)
        // A prompt that only offers choices is a submenu wherever commands are made into menus. This one
        // searches, and has nothing to list that isn't found for what is typed.
        let prompt = try #require(command.prompt?())
        #expect(prompt.search != nil && prompt.submit == nil)
        #expect(prompt.sections.isEmpty)
        #expect(command.submenu == nil)

        // Not with files open lately to list either, which are the only choices it has before typing.
        state.panes.open(.file("notes.txt"))
        state.panes.open(.file("README.md"))
        #expect(try rows(for: "", in: state).map(\.title) == ["notes.txt"])
        #expect(state.goToFileCommand?.submenu == nil)
    }

    @Test func nothingIsListedBeforeTypingUntilAFileHasBeenOpen() async throws {
        let (state, scratch, files) = try await open()
        defer { withExtendedLifetime(scratch) {} }
        #expect(state.panes.focusedPane?.route == .folder(""))
        #expect(try rows(for: "", in: state).isEmpty)
        #expect(try rows(for: "   ", in: state).isEmpty)
        // Not even a section with nothing in it, which the palette would draw as an empty list.
        let search = try #require(state.goToFileCommand?.prompt?().search)
        #expect(search("").isEmpty)

        // Folders gone through on the way to a file are not files that were open.
        state.panes.open(.folder("Books"))
        state.panes.open(.folder("Books/World Brain"))
        #expect(try rows(for: "", in: state).isEmpty)
        // And the file the focused pane is showing is already open in it.
        state.panes.open(.file("Books/World Brain/Chapter 1.md"))
        #expect(state.recentFiles(in: files).isEmpty)
    }

    @Test func theFilesThatWereOpenLatelyAreListedBeforeTypingLatestFirst() async throws {
        let (state, scratch, files) = try await open()
        defer { withExtendedLifetime(scratch) {} }
        for path in ["notes.txt", "Books/README.md", "Books/World Brain/Chapter 1.md", "README.md"] {
            state.panes.open(.file(path))
        }
        // The focused pane's history, going back from what it shows.
        #expect(state.recentFiles(in: files) == ["Books/World Brain/Chapter 1.md", "Books/README.md", "notes.txt"])
        // Gone back from, a file is still one that was open: after the ones before where the pane is now.
        state.panes.goBack()
        state.panes.goBack()
        #expect(state.panes.focusedPane?.route == .file("Books/README.md"))
        #expect(state.recentFiles(in: files) == ["notes.txt", "Books/World Brain/Chapter 1.md", "README.md"])

        // From a pane beside it: what the other pane shows, then where that pane has been.
        state.panes.open(.file("Books/World Brain/Chapter 2.md"), in: .split(.right))
        #expect(state.recentFiles(in: files) == ["Books/README.md", "notes.txt", "Books/World Brain/Chapter 1.md", "README.md"])
        // And from another tab the same, each file once however many panes have shown it.
        state.panes.open(.file("notes.txt"), in: .newTab)
        #expect(state.recentFiles(in: files) == [
            "Books/World Brain/Chapter 2.md", "Books/README.md", "Books/World Brain/Chapter 1.md", "README.md",
        ])

        // The rows say which README is which, and a file that has since gone is not listed.
        try FileManager.default.removeItem(at: scratch.url.appending(path: "Books/World Brain/Chapter 1.md"))
        let rows = try rows(for: "", in: state)
        #expect(rows.map(\.title) == ["Chapter 2.md", "README.md", "README.md"])
        #expect(rows.map(\.detail) == ["Books/World Brain", "Books", "Workspace"])

        // Choosing one opens it in the focused pane.
        rows[1].action()
        #expect(state.panes.focusedPane?.route == .file("Books/README.md"))
    }

    @Test func typingFindsAFileAnywhereAndChoosingItOpensItInTheFocusedPane() async throws {
        let (state, scratch, _) = try await open()
        defer { withExtendedLifetime(scratch) {} }
        state.panes.open(.file("notes.txt"), in: .split(.right))
        let pane = try #require(state.panes.focusedPane?.id)
        let panes = state.panes.tab?.panes.count

        // Two files of one name, told apart by where they are: the workspace's name for its own folder.
        let readmes = try rows(for: "readme", in: state)
        #expect(readmes.map(\.title) == ["README.md", "README.md"])
        #expect(readmes.map(\.detail) == ["Workspace", "Books"])
        #expect(Set(readmes.map(\.id)).count == 2)

        // A file two folders down, by its name, by part of a folder's, and by both.
        #expect(try rows(for: "chapter 2", in: state).map(\.id) == ["file.goTo.Books/World Brain/Chapter 2.md"])
        #expect(try rows(for: "brain", in: state).map(\.title) == ["World Brain", "Chapter 1.md", "Chapter 2.md"])
        let chapter = try #require(try rows(for: "world ch 2", in: state).first)
        #expect(chapter.title == "Chapter 2.md" && chapter.detail == "Books/World Brain")
        #expect(chapter.prompt == nil && chapter.isEnabled)

        // Choosing it is what choosing a file at the top of the workspace is: the focused pane goes there,
        // with no viewer chosen for it, and can go back.
        chapter.action()
        #expect(state.panes.focusedPane?.id == pane)
        #expect(state.panes.focusedPane?.route == .file("Books/World Brain/Chapter 2.md"))
        #expect(state.panes.tab?.panes.count == panes)
        state.panes.goBack()
        #expect(state.panes.focusedPane?.route == .file("notes.txt"))

        // A folder is found too, and opens as a folder.
        let folder = try #require(try rows(for: "world brain", in: state).first)
        #expect(folder.title == "World Brain" && folder.detail == "Books")
        folder.action()
        #expect(state.panes.focusedPane?.route == .folder("Books/World Brain"))

        #expect(try rows(for: "no such file", in: state).isEmpty)
    }

    @Test func thePromptSaysWhenTheFolderIsStillBeingReadAndWhenItHoldsTooMuch() async throws {
        let scratch = try Scratch()
        for name in ["a.md", "b.md", "c.md"] { try scratch.write("x", to: name) }
        let state = AppState(defaults: nil)
        await state.openWorkspace(at: scratch.url)
        let index = try #require(state.workspace?.index)

        // The first listing of the command starts the walk, and until it is done there is nothing to find.
        let command = try #require(state.goToFileCommand)
        #expect(command.prompt?().note?.title == "Reading the folder…")
        #expect(try rows(for: "a", in: state).isEmpty)
        await index.settle()
        #expect(state.goToFileCommand?.prompt?().note == nil)
        #expect(try rows(for: "a", in: state).map(\.title) == ["a.md"])

        // An index that had to stop says how far it got.
        let capped = WorkspaceIndex(limit: 2)
        capped.load(from: scratch.url)
        await capped.settle()
        #expect(AppState.goToFileNote(for: capped)?.title == "Searching the first 2 items only")
    }

    @Test func aWorkspaceOnAnotherDeviceHasNoCommand() async throws {
        let world = try await PairedHostTests.World()
        let phone = AppState(defaults: nil, remote: world.macs.remote)
        try await phone.pair(world.code("studio1"))
        let studio = world.studioWorkspace.id
        #expect(await eventually { phone.isAvailable(studio) })
        phone.panes.selectWorkspace(studio)
        phone.panes.open(.folder(""))
        let files = try #require(phone.workspace)
        #expect(!files.isLocal)

        // Its host lists one folder for each request, so there is nothing to search and no command.
        #expect(files.index == nil)
        #expect(phone.goToFileCommand == nil)
        #expect(phone.goToFileRows(for: "a", in: files).isEmpty)

        // Its own folder, on this device, has it.
        let own = try Scratch()
        _ = try #require(await phone.openWorkspace(at: own.url))
        #expect(phone.workspace?.isLocal == true)
        #expect(phone.goToFileCommand?.title == "Go to File")
    }

    @Test func withNoWorkspaceThereIsNoCommand() {
        #expect(AppState(defaults: nil).goToFileCommand == nil)
    }
}

#if os(macOS)
import AppKit

extension TextViewerTests.Hosted {

    /// Waits until no other window in the process has text being edited, so that taking the field editor
    /// takes it from nobody. SwiftUI has one for every window, and a window that isn't key doesn't take it
    /// back. A window left over from a test that has ended may still have it, so the wait is a short one.
    func waitForTurn() async throws {
        func isTaken() -> Bool {
            NSApp.windows.contains { $0 !== window && ($0.firstResponder as? NSTextView)?.isEditable == true }
        }
        for _ in 0..<60 where isTaken() {
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Waits for the palette's field, which is the only text field in the window.
    func waitForPaletteField() async throws -> NSTextField {
        func find(in view: NSView) -> NSTextField? {
            (view as? NSTextField) ?? view.subviews.lazy.compactMap(find).first
        }
        for _ in 0..<100 where window.contentView.flatMap(find) == nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        let field = try #require(window.contentView.flatMap(find))
        try await settle()
        return field
    }

    /// Gives the palette's field the typing back when another suite's window took it, once that window is
    /// done, with the caret at the end as it was.
    func resume(_ field: NSTextField) async throws {
        guard field.currentEditor() == nil else { return }
        try await waitForTurn()
        window.makeFirstResponder(field)
        field.currentEditor()?.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
    }
}

extension TextViewerTests {

    /// Go to File in a window: ⌘P getting as far as the window from the editor, and a name typed into the
    /// palette opening its file.
    ///
    /// It is a part of `TextViewerTests` because it uses that suite's window, which only one test at a time
    /// can have. See `NewItems` for what typing into the palette's field takes in a test. The arrow keys are
    /// not pressed here: a key made up by a test doesn't reach the palette's field as an arrow key, so which
    /// row they choose is tested as values, in PaneKit's `PaneCommandSearchTests`.
    @MainActor
    @Suite struct GoToFiles {

        @Test func commandPGetsToTheWindowWhileTheCaretIsInTheText() async throws {
            let hosted = try await TextViewerTests().host()
            let text = try await hosted.waitForEditor(showing: "one")
            try await hosted.waitForCaret(in: text)

            // The editor keeps the arrows with ⌘ for itself. ⌘P it lets through, for the window's shortcuts.
            #expect(try await !hosted.isOffered(KeyboardShortcut(.upArrow, modifiers: .command)))
            #expect(try await hosted.isOffered(GoToFile.shortcut))
            #expect(text.string == "one\ntwo\n")
        }

        @Test func aNameTypedIntoThePromptOpensItsFileInTheFocusedPane() async throws {
            let hosted = try await TextViewerTests().host(showing: .folder(WorkspacePath.root))
            try await hosted.settle()
            let state = hosted.state
            let command = try #require(state.goToFileCommand)
            await state.workspace?.index?.settle()

            // Run as its shortcut runs it.
            try await hosted.waitForTurn()
            hosted.panes.run(command)
            let field = try await hosted.waitForPaletteField()
            #expect(hosted.panes.palettePromptID == "file.goTo")

            // A file one folder down, which the palette had no way to reach.
            try await hosted.resume(field)
            try await hosted.type("held")
            try await hosted.settle()
            #expect(field.stringValue == "held")
            #expect(state.goToFileRows(for: "held", in: try #require(state.workspace)).map(\.title) == ["held.txt"])

            try await hosted.resume(field)
            try await hosted.press(TextViewerTests.return)
            #expect(hosted.panes.focusedPane?.route == .file("Drafts/held.txt"))
            #expect(!hosted.panes.isPalettePresented)
            #expect(hosted.panes.tab?.panes.count == 1)
            // With the viewer the pane gives a text file, which is the editor.
            _ = try await hosted.waitForEditor(showing: "held")
        }
    }
}
#endif
