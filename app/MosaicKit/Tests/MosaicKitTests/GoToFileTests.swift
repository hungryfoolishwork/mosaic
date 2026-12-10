import Foundation
import MosaicCore
import MosaicProtocol
import SwiftUI
import Testing

@testable import MosaicKit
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
        try scratch.write("built", to: ".build/debug/Mosaic.o")
        // Packages, which a list shows as one file: one of Mosaic's, and one of the system's.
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

        // A file made from Mosaic itself is found at once, with no word from the host needed.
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

    @Test func belowAFolderOnlyWhatIsDeeperInsideItIsFoundByItsPathFromThere() {
        let listing = listing(
            [
                "chapter 0.md", "Books/chapter notes.md", "Books/World Brain/Chapter 1.md", "Books/World Brain/Chapter 2.md",
                "Books/Other/Chapter 1.md", "Books/Other/Deep/chapter 9.md", "Bookshelf/Rows/chapter 5.md", "Brain/Books/chapter 7.md",
            ],
            folders: ["Books", "Bookshelf", "Brain", "Books/World Brain", "Books/Other", "Bookshelf/Rows", "Brain/Books", "Books/Other/Deep"]
        )
        func below(_ folder: String, _ typed: String, limit: Int = 50) -> [String] {
            listing.best(limit, matching: PaneCommandQuery(typed), below: folder).map(\.path)
        }
        // Not what is directly in the folder, which its own list has, nor what is in a folder whose name
        // only starts the same or that has the same name somewhere else.
        #expect(below("Books", "chapter") == [
            "Books/World Brain/Chapter 1.md", "Books/World Brain/Chapter 2.md", "Books/Other/Chapter 1.md", "Books/Other/Deep/chapter 9.md",
        ])
        // The folder's own name earns nothing: the path is matched from the folder on.
        #expect(below("Books", "books").isEmpty)
        #expect(below("Books", "brain") == ["Books/World Brain/Chapter 1.md", "Books/World Brain/Chapter 2.md"])
        #expect(below("Books", "other/chap") == ["Books/Other/Chapter 1.md", "Books/Other/Deep/chapter 9.md"])
        #expect(below("Books", "deep") == ["Books/Other/Deep", "Books/Other/Deep/chapter 9.md"])
        // A folder inside a folder, in whatever case it is given.
        #expect(below("Books/Other", "chapter") == ["Books/Other/Deep/chapter 9.md"])
        #expect(below("books/OTHER", "chapter") == below("Books/Other", "chapter"))
        #expect(below("Books/Other/Deep", "chapter").isEmpty)
        #expect(below("Nowhere", "chapter").isEmpty)

        // Below the top of the workspace is everything but what is at the top.
        #expect(below("", "chapter 0").isEmpty)
        #expect(Set(below("", "chapter")) == Set(found("chapter", in: listing)).subtracting(["chapter 0.md"]))
        #expect(below("Books", "chapter", limit: 2) == ["Books/World Brain/Chapter 1.md", "Books/World Brain/Chapter 2.md"])
        #expect(below("Books", "").isEmpty && below("Books", "chapter", limit: 0).isEmpty)

        // With no folder given, the whole workspace is ranked as it was.
        #expect(listing.best(50, matching: PaneCommandQuery("chapter"), below: nil).map(\.path) == found("chapter", in: listing))
        #expect(found("chapter 0", in: listing) == ["chapter 0.md"])
    }

    @Test func aFolderWithAnAccentInItsNameIsLookedBelow() {
        let listing = listing(["E\u{301}cole/Notes/plan.md", "日本語/メモ/ノート.md"], folders: ["E\u{301}cole", "E\u{301}cole/Notes", "日本語", "日本語/メモ"])
        let below = { (folder: String, typed: String) in listing.best(50, matching: PaneCommandQuery(typed), below: folder).map(\.path) }
        #expect(below("E\u{301}cole", "plan") == ["E\u{301}cole/Notes/plan.md"])
        #expect(below("\u{C9}cole", "plan") == ["E\u{301}cole/Notes/plan.md"])
        #expect(below("日本語", "ノート") == ["日本語/メモ/ノート.md"])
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

/// Go to File given a path: what is listed for each kind of text with a "/" in it, what Tab completes to and
/// what return opens. The palette is not shown: the row it would select and the text Tab would put in its
/// field are worked out by the functions the palette uses.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct GoToPathTests {

    /// A workspace three folders deep, with things in it that a folder's list hides or the index doesn't look
    /// inside, showing the top of the workspace in one pane, with its index read.
    private func open() async throws -> (state: AppState, scratch: Scratch, files: WorkspaceFiles) {
        let scratch = try Scratch()
        try scratch.write("# Top\n", to: "README.md")
        try scratch.write("one\n", to: "notes.txt")
        try scratch.write("# Books\n", to: "Books/README.md")
        try scratch.write("x\n", to: "Books/chores.md")
        try scratch.write("hidden\n", to: "Books/.draft.md")
        try scratch.write("# One\n", to: "Books/World Brain/Chapter 1.md")
        try scratch.write("# Two\n", to: "Books/World Brain/Chapter 2.md")
        try scratch.write("x\n", to: "Books/World Brain/Notes/changes.md")
        try scratch.write("[core]\n", to: ".git/config")
        try scratch.write("module.exports = 1\n", to: "node_modules/left-pad/index.js")
        try scratch.write("{}\n", to: "node_modules/left-pad/package.json")
        try scratch.write("x\n", to: "node_modules/.bin/tool")
        try scratch.write(#"{ "kind": "youtube", "id": "x", "name": "Cams" }"#, to: "cams.stream/config.json")
        let state = AppState(defaults: nil)
        await state.openWorkspace(at: scratch.url)
        let files = try #require(state.workspace)
        _ = state.goToFileCommand
        await files.index?.settle()
        return (state, scratch, files)
    }

    /// What the command's prompt lists for what has been typed, a section at a time, as the palette asks it.
    private func sections(for typed: String, in state: AppState) throws -> [PaneCommandSection] {
        let search = try #require(state.goToFileCommand?.prompt?().search)
        return search(typed)
    }

    /// The paths of the rows listed for what has been typed, which their IDs end with.
    private func paths(for typed: String, in state: AppState) throws -> [String] {
        try sections(for: typed, in: state).flatMap(\.commands).map { String($0.id.dropFirst("file.goTo.".count)) }
    }

    /// The row return runs for what has been typed when no row was chosen with the arrow keys or the pointer.
    private func selected(for typed: String, in state: AppState) throws -> PaneCommand? {
        let sections = try sections(for: typed, in: state)
        let id = PaneCommandPalette.selection(nil, in: sections, isTyping: !typed.isEmpty)
        return sections.flatMap(\.commands).first { $0.id == id }
    }

    /// What Tab puts in the field for what has been typed: the completion of the row that was chosen, or
    /// with none chosen of the row typing selects. Nil when Tab changes nothing.
    private func tab(_ typed: String, chosen: String? = nil, in state: AppState) throws -> String? {
        let sections = try sections(for: typed, in: state)
        let id = PaneCommandPalette.selection(chosen.map(GoToFile.resultID), in: sections, isTyping: !typed.isEmpty)
        return PaneCommandPalette.completion(of: id, in: sections, replacing: typed)
    }

    @Test func whatIsTypedIsAPathOnceItHasASlashInIt() {
        #expect(GoToFile.path("readme") == nil && GoToFile.path("") == nil && GoToFile.path("world ch 2") == nil)
        #expect(GoToFile.path("~") == nil && GoToFile.path("..") == nil)
        let path = { (typed: String) in GoToFile.path(typed).map { [$0.folder, $0.name] } }
        #expect(path("Books/") == ["Books", ""])
        #expect(path("Books/World Brain/ch") == ["Books/World Brain", "ch"])
        #expect(path("/") == ["", ""] && path("/re") == ["", "re"])
        #expect(path("/Books/World Brain/") == ["/Books/World Brain", ""])
        // White space ahead of a path, as a pasted one may have, is not part of the first name in it.
        #expect(path("  Books/ch") == ["Books", "ch"] && path(" /") == ["", ""])
        #expect(path("Books/World Brain/ ch ") == ["Books/World Brain", " ch "])
    }

    @Test func aPathThatEndsAtAFolderListsTheFolderAndWhatItsOwnListShows() async throws {
        let (state, scratch, files) = try await open()
        defer { withExtendedLifetime(scratch) {} }

        // The folder itself, and apart from it what is directly inside: folders first, as its list has
        // them, and without what the list hides.
        let listed = try sections(for: "Books/", in: state)
        #expect(listed.map(\.title) == ["", ""])
        #expect(listed.map { $0.commands.map(\.title) } == [["Books"], ["World Brain", "chores.md", "README.md"]])
        #expect(try paths(for: "Books/", in: state).dropFirst() == FileEntry.list(in: "Books", root: scratch.url).map(\.path)[...])
        // The folder's row says where the folder is. A row inside it doesn't repeat what the field says.
        #expect(listed.map { $0.commands.map(\.detail) } == [[files.name], [nil, nil, nil]])
        #expect(Set(listed.flatMap(\.commands).map(\.id)).count == 4)

        // A folder inside a folder, which is said to be in the one holding it.
        let deeper = try sections(for: "Books/World Brain/", in: state)
        #expect(deeper.map { $0.commands.map(\.title) } == [["World Brain"], ["Notes", "Chapter 1.md", "Chapter 2.md"]])
        #expect(deeper.first?.commands.first?.detail == "Books")
        // Nothing here is ranked, so nothing from further down is brought up.
        #expect(try !paths(for: "Books/", in: state).contains("Books/World Brain/Chapter 1.md"))

        // A folder with nothing in it lists itself alone.
        try FileManager.default.createDirectory(at: scratch.url.appending(path: "Empty"), withIntermediateDirectories: false)
        files.noteChanges(in: [""], rescan: false)
        #expect(try sections(for: "Empty/", in: state).map { $0.commands.map(\.title) } == [["Empty"]])
        // White space after the "/" is no name yet.
        #expect(try paths(for: "Books/ ", in: state) == paths(for: "Books/", in: state))
    }

    @Test func textAfterTheLastSlashNarrowsToWhatMatchesInsideTheFolder() async throws {
        let (state, scratch, files) = try await open()
        defer { withExtendedLifetime(scratch) {} }

        // What is directly in the folder comes first, the folder before the file that matches as well, and
        // then what is deeper inside, which says how much further down it is.
        let found = try sections(for: "Books/ch", in: state)
        #expect(found.count == 1, "The folder itself is listed only for a path that ends at it")
        let rows = found.flatMap(\.commands)
        #expect(rows.map(\.title) == ["chores.md", "Chapter 1.md", "Chapter 2.md", "changes.md"])
        #expect(rows.map(\.detail) == [nil, "World Brain", "World Brain", "World Brain/Notes"])
        #expect(try paths(for: "Books/ch", in: state) == [
            "Books/chores.md", "Books/World Brain/Chapter 1.md", "Books/World Brain/Chapter 2.md", "Books/World Brain/Notes/changes.md",
        ])

        // Directly inside, the best match by name is first, and of equal ones the first in the folder's list.
        #expect(try paths(for: "Books/World Brain/ch", in: state) == [
            "Books/World Brain/Chapter 1.md", "Books/World Brain/Chapter 2.md", "Books/World Brain/Notes/changes.md",
        ])
        #expect(try paths(for: "Books/World Brain/chapter 2", in: state) == ["Books/World Brain/Chapter 2.md"])
        #expect(try paths(for: "Books/r", in: state).first == "Books/README.md")
        // A folder that matches is followed by what is in it, whose paths match as its name does.
        #expect(try paths(for: "Books/wor", in: state) == [
            "Books/World Brain", "Books/World Brain/Notes", "Books/World Brain/Chapter 1.md", "Books/World Brain/Chapter 2.md",
            "Books/World Brain/Notes/changes.md",
        ])
        // Part of the name of a folder further down finds what is in it, as it does anywhere.
        #expect(try paths(for: "Books/brain 2", in: state) == ["Books/World Brain/Chapter 2.md"])
        // The folder's own name is not part of what is matched, and nothing outside the folder is found.
        #expect(try paths(for: "Books/books", in: state).isEmpty)
        #expect(try paths(for: "Books/notes.txt", in: state).isEmpty)
        #expect(try paths(for: "Books/World Brain/readme", in: state).isEmpty)
        #expect(try paths(for: "Books/draft", in: state).isEmpty, "What the folder's list hides stays hidden")

        // A whole path, as Tab leaves one in the field, lists what it is the path of.
        #expect(try paths(for: "Books/World Brain/Chapter 1.md", in: state) == ["Books/World Brain/Chapter 1.md"])
        // That one comes first even when another name earns more for the same letters, as one does that
        // has each of them at the start of a word.
        try scratch.write("x", to: "Words/a-b-c-d-e-f")
        try scratch.write("x", to: "Words/abcdef")
        files.noteChanges(in: [""], rescan: false)
        #expect(PaneCommandQuery("abcdef").score(in: "a-b-c-d-e-f")! > PaneCommandQuery("abcdef").score(in: "abcdef")!)
        #expect(try paths(for: "Words/abcdef", in: state) == ["Words/abcdef", "Words/a-b-c-d-e-f"])
        #expect(try paths(for: "words/ABCDEF", in: state).first == "Words/abcdef")
        #expect(try paths(for: "Books/World Brain", in: state).first == "Books/World Brain")
    }

    @Test func aPathReachesIntoAFolderTheIndexDoesNotLookInside() async throws {
        let (state, scratch, files) = try await open()
        defer { withExtendedLifetime(scratch) {} }
        // The index has the folder and nothing in it.
        let index = try #require(files.index)
        #expect(index.search("node").map(\.path) == ["node_modules"])
        #expect(index.search("left-pad").isEmpty && index.search("index.js").isEmpty)

        // A path is read from the disk. What a list hides is hidden here too.
        #expect(try paths(for: "node_modules/", in: state) == ["node_modules", "node_modules/left-pad"])
        #expect(try paths(for: "node_modules/left-pad/", in: state) == [
            "node_modules/left-pad", "node_modules/left-pad/index.js", "node_modules/left-pad/package.json",
        ])
        #expect(try paths(for: "node_modules/left", in: state) == ["node_modules/left-pad"])
        #expect(try paths(for: "node_modules/left-pad/ind", in: state) == ["node_modules/left-pad/index.js"])
        #expect(try tab("node_modules/le", in: state) == "node_modules/left-pad/")
        // Only what is directly in the folder is found there, since nothing below it was read.
        #expect(try paths(for: "node_modules/index", in: state).isEmpty)

        // Tab gets there from a few letters, and the file opens.
        #expect(try tab("node", in: state) == "node_modules/")
        try #require(try selected(for: "node_modules/left-pad/pack", in: state)).action()
        #expect(state.panes.focusedPane?.route == .file("node_modules/left-pad/package.json"))

        // A folder the lists hide is not gone into, and a package is a file.
        #expect(try paths(for: ".git/", in: state).isEmpty)
        #expect(try paths(for: "node_modules/.bin/", in: state).isEmpty)
        #expect(try paths(for: "cams.stream/", in: state).isEmpty)
        #expect(try tab("cams", in: state) == "cams.stream")
    }

    @Test func aPathThatLeadsNowhereListsNothing() async throws {
        let (state, scratch, _) = try await open()
        defer { withExtendedLifetime(scratch) {} }
        let route = state.panes.focusedPane?.route
        for typed in ["Books/Nope/", "Books/Nope/ch", "Nope/", "Books/World/ch", "notes.txt/", "Books/README.md/x", "Books/World Brain/Chapter 1.md/"] {
            // Not even a section with nothing in it.
            #expect(try sections(for: typed, in: state).isEmpty, "\(typed)")
            // So no row is selected: return does nothing, and Tab has nothing to complete to.
            #expect(try selected(for: typed, in: state) == nil, "\(typed)")
            #expect(try tab(typed, in: state) == nil, "\(typed)")
        }
        #expect(state.panes.focusedPane?.route == route)
        // The prompt keeps Tab all the same, so the keyboard stays in its field.
        #expect(PaneCommandPalette.keepsTab(for: try #require(state.goToFileCommand?.prompt?())))
    }

    @Test func aPathIsMatchedWhateverItsCase() async throws {
        let (state, scratch, _) = try await open()
        defer { withExtendedLifetime(scratch) {} }
        #expect(try paths(for: "books/", in: state) == paths(for: "Books/", in: state))
        #expect(try paths(for: "BOOKS/world BRAIN/", in: state) == paths(for: "Books/World Brain/", in: state))
        #expect(try paths(for: "books/WORLD brain/CH", in: state) == paths(for: "Books/World Brain/ch", in: state))
        #expect(try paths(for: "books/ch", in: state) == paths(for: "Books/ch", in: state))
        // Tab puts the names in the field as the disk has them.
        #expect(try tab("books/", in: state) == "Books/")
        #expect(try tab("BOOKS/WORLD", in: state) == "Books/World Brain/")
        #expect(try tab("books/world brain/chapter 2", in: state) == "Books/World Brain/Chapter 2.md")
    }

    @Test func aPathStaysInsideTheWorkspace() async throws {
        let (state, scratch, files) = try await open()
        defer { withExtendedLifetime(scratch) {} }
        let top = try FileEntry.list(in: "", root: scratch.url).map(\.path)
        #expect(top == ["Books", "node_modules", "cams.stream", "notes.txt", "README.md"])

        // A "/" at the start is the top of the workspace, which is listed under the workspace's own name.
        let listed = try sections(for: "/", in: state)
        #expect(listed.map { $0.commands.map(\.title) }.first == [files.name])
        #expect(listed.first?.commands.first?.detail == nil)
        #expect(try paths(for: "/", in: state) == [""] + top)
        #expect(try paths(for: "/Books/", in: state) == paths(for: "Books/", in: state))
        #expect(try paths(for: "/books/world brain/ch", in: state) == paths(for: "Books/World Brain/ch", in: state))
        // A name after it is looked for at the top first, and then everywhere below.
        #expect(try paths(for: "/re", in: state).first == "README.md")
        #expect(try paths(for: "/re", in: state).contains("Books/README.md"))
        let chapter = try #require(try sections(for: "/chapter 1", in: state).first?.commands.first)
        #expect(chapter.title == "Chapter 1.md" && chapter.detail == "Books/World Brain")
        // It is never the top of the disk.
        #expect(try paths(for: "/Users/", in: state).isEmpty && paths(for: "/tmp/", in: state).isEmpty)
        #expect(try paths(for: scratch.url.path(percentEncoded: false) + "/", in: state).isEmpty)
        #expect(try paths(for: "//Books//World Brain//", in: state) == paths(for: "Books/World Brain/", in: state))

        // ".." goes back up a folder, and "." stays in one.
        #expect(try paths(for: "Books/World Brain/../", in: state) == paths(for: "Books/", in: state))
        #expect(try paths(for: "Books/../", in: state) == paths(for: "/", in: state))
        #expect(try paths(for: "Books/World Brain/../../no", in: state) == paths(for: "/no", in: state))
        #expect(try paths(for: "./Books/./ch", in: state) == paths(for: "Books/ch", in: state))
        #expect(try tab("Books/World Brain/../ch", in: state) == "Books/chores.md")
        // Above the top there is nothing, however the path goes on.
        for typed in ["../", "../Books/", "Books/../../", "Books/../../Workspace/", "../../etc/"] {
            #expect(try paths(for: typed, in: state).isEmpty, "\(typed)")
        }

        // "~" is a name like any other: no folder here has it, and alone it is a name to search for.
        #expect(try paths(for: "~/", in: state).isEmpty && paths(for: "~/Documents/", in: state).isEmpty)
        #expect(try paths(for: "~", in: state).isEmpty && paths(for: "..", in: state).isEmpty)
        try scratch.write("x", to: "~/home.md")
        files.noteChanges(in: [""], rescan: false)
        #expect(try paths(for: "~/", in: state) == ["~", "~/home.md"])

        // Every row that was listed is inside the workspace, and so is where Tab leads.
        for typed in ["/", "Books/../", "/re", "~/", "Books/World Brain/../ch"] {
            for row in try sections(for: typed, in: state).flatMap(\.commands) {
                let completion = try #require(row.completion)
                #expect(completion == "/" || (!completion.hasPrefix("/") && !completion.contains("..")), "\(typed): \(completion)")
            }
        }
    }

    @Test func tabCompletesToThePathOfTheSelectedRow() async throws {
        let (state, scratch, _) = try await open()
        defer { withExtendedLifetime(scratch) {} }

        // A name typed anywhere becomes the path of its best match: a folder's with a "/" after it, so that
        // what is typed next is inside it, and a file's with none.
        #expect(try tab("brain", in: state) == "Books/World Brain/")
        #expect(try tab("chapter 2", in: state) == "Books/World Brain/Chapter 2.md")
        #expect(try tab("readme", in: state) == "README.md")
        // A row chosen with the arrow keys or the pointer is completed to in place of the best match.
        let brain = try paths(for: "brain", in: state)
        #expect(brain.first == "Books/World Brain" && brain.dropFirst().contains("Books/World Brain/Chapter 2.md"))
        #expect(try tab("brain", chosen: "Books/World Brain/Chapter 2.md", in: state) == "Books/World Brain/Chapter 2.md")
        #expect(try tab("Books/", chosen: "Books/World Brain", in: state) == "Books/World Brain/")
        #expect(try tab("Books/", chosen: "Books/chores.md", in: state) == "Books/chores.md")

        // Each completion is a text the prompt lists something for, so one Tab follows another down a path.
        var typed = "bo"
        for expected in ["Books/", nil] {
            let completion = try tab(typed, in: state)
            #expect(completion == expected, "\(typed)")
            typed = completion ?? typed
        }
        // At a folder, the folder's own row is selected and the field already holds its path, so Tab waits
        // for a letter or an arrow key.
        #expect(try selected(for: "Books/", in: state)?.id == GoToFile.resultID("Books"))
        #expect(try tab("Books/w", in: state) == "Books/World Brain/")
        #expect(try tab("Books/World Brain/c", in: state) == "Books/World Brain/Chapter 1.md")
        // A whole path completes to itself, which is nothing to do.
        #expect(try tab("Books/World Brain/Chapter 1.md", in: state) == nil)
        #expect(try selected(for: "Books/World Brain/Chapter 1.md", in: state)?.completion == "Books/World Brain/Chapter 1.md")
        #expect(try tab("/", in: state) == nil)

        // Nothing matches, so there is nothing to complete to.
        #expect(try tab("no such file", in: state) == nil)
        #expect(try tab("Books/zzz", in: state) == nil)

        // The values a row is given, whatever it is.
        #expect(GoToFile.completion(for: .folder("Books/World Brain")) == "Books/World Brain/")
        #expect(GoToFile.completion(for: .file("Books/README.md")) == "Books/README.md")
        #expect(GoToFile.completion(for: .folder("")) == "/")
        // The prompt says that Tab completes, and searches as it did.
        let prompt = try #require(state.goToFileCommand?.prompt?())
        #expect(prompt.completes && prompt.search != nil && prompt.submit == nil)
        #expect(PaneCommandPalette.keepsTab(for: prompt))
        #expect(state.goToFileCommand?.submenu == nil)
    }

    @Test func tabOnAFileThatWasOpenLatelyCompletesToItsPath() async throws {
        let (state, scratch, files) = try await open()
        defer { withExtendedLifetime(scratch) {} }
        for path in ["notes.txt", "Books/World Brain/Chapter 1.md", "README.md"] {
            state.panes.open(.file(path))
        }
        #expect(state.recentFiles(in: files) == ["Books/World Brain/Chapter 1.md", "notes.txt"])
        #expect(try sections(for: "", in: state).flatMap(\.commands).map(\.completion) == ["Books/World Brain/Chapter 1.md", "notes.txt"])

        // Before anything is typed no row is selected, so Tab has nothing to complete to, as return has
        // nothing to run.
        #expect(try selected(for: "", in: state) == nil)
        #expect(try tab("", in: state) == nil)
        // On a row that was chosen it puts the file's path in the field, which then lists that file.
        #expect(try tab("", chosen: "Books/World Brain/Chapter 1.md", in: state) == "Books/World Brain/Chapter 1.md")
        #expect(try tab("", chosen: "notes.txt", in: state) == "notes.txt")
        #expect(try selected(for: "Books/World Brain/Chapter 1.md", in: state)?.id == GoToFile.resultID("Books/World Brain/Chapter 1.md"))
        #expect(try selected(for: "notes.txt", in: state)?.id == GoToFile.resultID("notes.txt"))
    }

    @Test func returnOpensTheSelectedRowWhichAtAFolderIsTheFolder() async throws {
        let (state, scratch, _) = try await open()
        defer { withExtendedLifetime(scratch) {} }
        let pane = try #require(state.panes.focusedPane?.id)

        // A path that ends at a folder goes to the folder, as Finder goes to the path that was typed.
        let folder = try #require(try selected(for: "Books/World Brain/", in: state))
        #expect(folder.title == "World Brain" && folder.isEnabled && folder.prompt == nil)
        folder.action()
        #expect(state.panes.focusedPane?.route == .folder("Books/World Brain"))
        #expect(state.panes.focusedPane?.id == pane && state.panes.tab?.panes.count == 1)
        try #require(try selected(for: "books/", in: state)).action()
        #expect(state.panes.focusedPane?.route == .folder("Books"))
        // The top of the workspace too.
        try #require(try selected(for: "/", in: state)).action()
        #expect(state.panes.focusedPane?.route == .folder(""))

        // With a name after the folder it opens the best match inside it: a file as a file.
        try #require(try selected(for: "Books/World Brain/chapter 2", in: state)).action()
        #expect(state.panes.focusedPane?.route == .file("Books/World Brain/Chapter 2.md"))
        try #require(try selected(for: "Books/wor", in: state)).action()
        #expect(state.panes.focusedPane?.route == .folder("Books/World Brain"))
        // One from deeper down, when nothing directly inside matches.
        try #require(try selected(for: "Books/chan", in: state)).action()
        #expect(state.panes.focusedPane?.route == .file("Books/World Brain/Notes/changes.md"))

        // A row inside the folder that the arrow keys chose is opened in place of the folder.
        let rows = try sections(for: "Books/", in: state)
        let down = PaneCommandPalette.selection(movedBy: 1, from: GoToFile.resultID("Books"), in: rows)
        #expect(down == GoToFile.resultID("Books/World Brain"))
        let last = PaneCommandPalette.selection(movedBy: -1, from: nil, in: rows)
        try #require(rows.flatMap(\.commands).first { $0.id == last }).action()
        #expect(state.panes.focusedPane?.route == .file("Books/README.md"))
        // Each can go back to the one before.
        state.panes.goBack()
        #expect(state.panes.focusedPane?.route == .file("Books/World Brain/Notes/changes.md"))

        // With no "/" it is the best match anywhere, as it was, and with nothing typed it is nothing.
        try #require(try selected(for: "chapter 1", in: state)).action()
        #expect(state.panes.focusedPane?.route == .file("Books/World Brain/Chapter 1.md"))
        #expect(try selected(for: "", in: state) == nil)
        #expect(try selected(for: "Books/Nope/", in: state) == nil)
    }

    @Test func textWithNoSlashIsRankedAcrossTheWorkspaceAsItWas() async throws {
        let (state, scratch, files) = try await open()
        defer { withExtendedLifetime(scratch) {} }
        let index = try #require(files.index)
        for typed in ["readme", "chapter", "brain", "world ch 2", "notes", "c", "node", "~", "..", "no such file"] {
            let rows = try sections(for: typed, in: state)
            // One section, of what the index ranks best, in its order.
            #expect(rows.count <= 1, "\(typed)")
            #expect(try paths(for: typed, in: state) == index.search(typed, limit: GoToFile.resultLimit).map(\.path), "\(typed)")
            // Each row says the folder its file is in, or the workspace's name at the top.
            for row in rows.flatMap(\.commands) {
                let path = String(row.id.dropFirst("file.goTo.".count))
                #expect(row.detail == AppState.goToFilePlace(path, in: files.name), "\(typed): \(path)")
            }
        }
        #expect(try paths(for: "chapter", in: state) == [
            "Books/World Brain/Chapter 1.md", "Books/World Brain/Chapter 2.md",
        ])
        // The same letters as a path from the top put what is at the top first.
        #expect(try paths(for: "readme", in: state) == ["README.md", "Books/README.md"])
        #expect(try paths(for: "/readme", in: state) == ["README.md", "Books/README.md"])
        #expect(try sections(for: "/readme", in: state).flatMap(\.commands).map(\.detail) == [nil, "Books"])
    }

    @Test func aFolderThatChangesIsReadAgain() async throws {
        let (state, scratch, files) = try await open()
        defer { withExtendedLifetime(scratch) {} }
        #expect(try paths(for: "Books/World Brain/", in: state).count == 4)

        // A file made from Mosaic is listed at once.
        try files.createFile(named: "Chapter 3.md", in: "Books/World Brain")
        #expect(try paths(for: "Books/World Brain/", in: state).contains("Books/World Brain/Chapter 3.md"))
        #expect(try paths(for: "Books/World Brain/chapter 3", in: state) == ["Books/World Brain/Chapter 3.md"])

        // One made behind its back is listed once the host, which watches the folder, has said so. That
        // goes for a folder the index doesn't look inside as well.
        try scratch.write("x", to: "Books/World Brain/Epilogue.md")
        try scratch.write("x", to: "node_modules/left-pad/README.md")
        #expect(await eventually { (try? paths(for: "Books/World Brain/ep", in: state)) == ["Books/World Brain/Epilogue.md"] })
        #expect(await eventually { (try? paths(for: "node_modules/left-pad/read", in: state)) == ["node_modules/left-pad/README.md"] })

        // A folder that appears where a path led nowhere is read then.
        #expect(try paths(for: "Shelf/", in: state).isEmpty)
        try scratch.write("x", to: "Shelf/row.md")
        #expect(await eventually { (try? paths(for: "Shelf/", in: state)) == ["Shelf", "Shelf/row.md"] })

        // A folder that is renamed is no longer where the path says.
        try FileManager.default.moveItem(at: scratch.url.appending(path: "Books/World Brain"), to: scratch.url.appending(path: "Books/Open Conspiracy"))
        #expect(await eventually { (try? paths(for: "Books/World Brain/", in: state))?.isEmpty == true })
        #expect(await eventually { (try? paths(for: "Books/open/", in: state))?.isEmpty == true })
        #expect(await eventually { (try? paths(for: "Books/Open Conspiracy/", in: state))?.count == 6 })
    }

    @Test func aLongFolderIsListedOnlySoFar() async throws {
        let scratch = try Scratch()
        for number in 1...(GoToFile.folderLimit + 5) { try scratch.write("x", to: "Many/page \(number).md") }
        let state = AppState(defaults: nil)
        await state.openWorkspace(at: scratch.url)
        let files = try #require(state.workspace)
        _ = state.goToFileCommand
        await files.index?.settle()

        // The folder, and the first of what is in it.
        let listed = try paths(for: "Many/", in: state)
        #expect(listed.count == 1 + GoToFile.folderLimit)
        #expect(listed.prefix(3) == ["Many", "Many/page 1.md", "Many/page 2.md"])
        // The rest are a few letters away.
        #expect(try paths(for: "Many/page 205", in: state) == ["Many/page 205.md"])
        #expect(try paths(for: "Many/page", in: state).count == GoToFile.resultLimit)
    }

    @Test func theFolderATypedPathLeadsToIsFoundInTheFoldersLists() async throws {
        let (_, scratch, files) = try await open()
        defer { withExtendedLifetime(scratch) {} }
        let folder = { (typed: String) in files.folder(typed: typed)?.path }
        #expect(folder("") == "" && folder("/") == "" && folder("Books") == "Books" && folder("/books/") == "Books")
        #expect(folder("books/WORLD BRAIN") == "Books/World Brain")
        #expect(folder("Books/World Brain/Notes/../..") == "Books")
        #expect(folder("..") == nil && folder("Books/../..") == nil)
        #expect(folder("Books/chores.md") == nil && folder("cams.stream") == nil && folder(".git") == nil)
        #expect(folder("Book") == nil && folder("Books ") == nil)
        #expect(files.folder(typed: "books")?.entries == (try FileEntry.list(in: "Books", root: scratch.url)))

        // Two folders whose names differ only in case, where the disk can hold both: each is found as typed.
        // Where it can't, the second is the first and the path leads there either way.
        try scratch.write("x", to: "Case/a.md")
        try? scratch.write("x", to: "case/b.md")
        files.noteChanges(in: [""], rescan: false)
        let both = (try FileEntry.list(in: "", root: scratch.url)).filter { $0.name.lowercased() == "case" }.map(\.name)
        for name in both { #expect(folder(name) == name) }
        #expect(folder("CASE").map(both.contains) == true)
    }

    @Test func aWorkspaceOnAnotherDeviceListsNothingForAPath() async throws {
        let world = try await PairedHostTests.World()
        let phone = AppState(defaults: nil, remote: world.macs.remote)
        try await phone.pair(world.code("studio1"))
        let studio = world.studioWorkspace.id
        #expect(await eventually { phone.isAvailable(studio) })
        phone.panes.selectWorkspace(studio)
        phone.panes.open(.folder(""))
        let files = try #require(phone.workspace)
        #expect(!files.isLocal)
        // It has no command to type a path into, and nothing is read for one.
        #expect(files.folder(typed: "") == nil)
        #expect(phone.goToFileSections(for: "/", in: files).isEmpty)
        #expect(phone.goToFileRows(for: "Books/", in: files).isEmpty)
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
    /// can have. See `NewItems` for what typing into the palette's field takes in a test. The arrow keys and
    /// Tab are pressed here as Return is, and get to the palette's field because the window hands them on
    /// itself (`TypingWindow`). What the palette does with each key, whatever it lists, is tested in
    /// PaneKit's `PaneCommandPaletteKeyTests`.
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

        @Test func theRowTheArrowKeysChoseIsTheFileReturnOpens() async throws {
            let hosted = try await TextViewerTests().host(showing: .folder(WorkspacePath.root))
            try await hosted.settle()
            let state = hosted.state
            let command = try #require(state.goToFileCommand)
            await state.workspace?.index?.settle()

            try await hosted.waitForTurn()
            hosted.panes.run(command)
            let field = try await hosted.waitForPaletteField()

            // A name that more than one file matches. Typing selects the best of them.
            try await hosted.resume(field)
            try await hosted.type("txt")
            try await hosted.settle()
            #expect(field.stringValue == "txt")
            let rows = state.goToFileRows(for: "txt", in: try #require(state.workspace))
            try #require(rows.count == 3)
            let chosen = try #require(rows[1].completion)
            #expect(rows[0].completion != chosen)

            // Down moves to the next, and that is the file return opens.
            try await hosted.resume(field)
            try await hosted.press(TextViewerTests.down)
            try await hosted.resume(field)
            try await hosted.press(TextViewerTests.return)
            #expect(hosted.panes.focusedPane?.route == .file(chosen))
            #expect(!hosted.panes.isPalettePresented)
            #expect(hosted.panes.tab?.panes.count == 1)
        }

        @Test func tabCompletesToTheRowTheArrowKeysChoseAndReturnOpensIt() async throws {
            let hosted = try await TextViewerTests().host(showing: .file("notes.txt"))
            try await hosted.settle()
            let state = hosted.state
            let command = try #require(state.goToFileCommand)
            await state.workspace?.index?.settle()

            try await hosted.waitForTurn()
            hosted.panes.run(command)
            let field = try await hosted.waitForPaletteField()

            // The best match for what is typed, which is the folder.
            try await hosted.resume(field)
            try await hosted.type("dr")
            try await hosted.settle()
            try await hosted.resume(field)
            try await hosted.press(TextViewerTests.tab)
            #expect(field.stringValue == "Drafts/")
            #expect(field.currentEditor() != nil, "Tab leaves the keyboard in the field")
            #expect(state.goToFileRows(for: "Drafts/", in: try #require(state.workspace)).map(\.title) == ["Drafts", "held.txt"])

            // The path selects the folder's own row. Down is the file in it, and Tab completes to that.
            try await hosted.resume(field)
            try await hosted.press(TextViewerTests.down)
            try await hosted.resume(field)
            try await hosted.press(TextViewerTests.tab)
            #expect(field.stringValue == "Drafts/held.txt")

            try await hosted.resume(field)
            try await hosted.press(TextViewerTests.return)
            #expect(hosted.panes.focusedPane?.route == .file("Drafts/held.txt"))
            #expect(!hosted.panes.isPalettePresented)
        }

        @Test func aPathTypedIntoThePromptOpensTheFolderItEndsAt() async throws {
            let hosted = try await TextViewerTests().host(showing: .file("notes.txt"))
            try await hosted.settle()
            let state = hosted.state
            let command = try #require(state.goToFileCommand)
            await state.workspace?.index?.settle()

            try await hosted.waitForTurn()
            hosted.panes.run(command)
            let field = try await hosted.waitForPaletteField()

            // The path in another case, with its "/". Typing selects the folder's own row, so return goes
            // to the folder and not to the first thing in it.
            try await hosted.resume(field)
            try await hosted.type("drafts/")
            try await hosted.settle()
            #expect(field.stringValue == "drafts/")
            #expect(state.goToFileRows(for: "drafts/", in: try #require(state.workspace)).map(\.title) == ["Drafts", "held.txt"])

            try await hosted.resume(field)
            try await hosted.press(TextViewerTests.return)
            #expect(hosted.panes.focusedPane?.route == .folder("Drafts"))
            #expect(!hosted.panes.isPalettePresented)
            #expect(hosted.panes.tab?.panes.count == 1)
        }
    }
}
#endif
