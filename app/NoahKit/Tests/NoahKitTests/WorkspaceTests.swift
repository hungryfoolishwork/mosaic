import Foundation
import PaneKit
import Testing

@testable import NoahKit

/// A folder in the temporary directory that is removed when the test ends.
final class Scratch {
    let url: URL

    init() throws {
        // Events name real paths, so use one: the temporary directory sits behind a link.
        let base = URL(filePath: FileManager.default.temporaryDirectory.path(percentEncoded: false)).resolvingSymlinksInPath()
        url = base.appending(path: "NoahTests-\(UUID().uuidString)/Workspace", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    func write(_ text: String, to path: String) throws {
        try write(Data(text.utf8), to: path)
    }

    func write(_ data: Data, to path: String) throws {
        let file = url.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
    }

    func makeFolder(_ path: String) throws {
        try FileManager.default.createDirectory(at: url.appending(path: path), withIntermediateDirectories: true)
    }
}

@Suite struct WorkspacePathTests {

    @Test func namesAndParents() {
        #expect(WorkspacePath.name(of: "Books/World Brain/Chapter 1.md") == "Chapter 1.md")
        #expect(WorkspacePath.name(of: "") == "")
        #expect(WorkspacePath.parent(of: "Books/World Brain/Chapter 1.md") == "Books/World Brain")
        #expect(WorkspacePath.parent(of: "Books") == "")
        #expect(WorkspacePath.parent(of: "") == nil)
        #expect(WorkspacePath.join("", "Books") == "Books")
        #expect(WorkspacePath.join("Books", "Notes.md") == "Books/Notes.md")
    }

    @Test func ancestorsLeaveOutTheWorkspaceAndThePathItself() {
        #expect(WorkspacePath.ancestors(of: "Books/World Brain/Chapter 1.md") == ["Books", "Books/World Brain"])
        #expect(WorkspacePath.ancestors(of: "Books") == [])
        #expect(WorkspacePath.ancestors(of: "") == [])
    }

    @Test func pathsCannotLeaveTheWorkspace() {
        let root = URL(filePath: "/tmp/workspace", directoryHint: .isDirectory)
        #expect(WorkspacePath.url(for: "", in: root) == root)
        #expect(WorkspacePath.url(for: "a/b.md", in: root)?.path(percentEncoded: false) == "/tmp/workspace/a/b.md")
        #expect(WorkspacePath.url(for: "../secret", in: root) == nil)
        #expect(WorkspacePath.url(for: "a/../../secret", in: root) == nil)
        #expect(WorkspacePath.url(for: "/etc/passwd", in: root) == nil)
    }
}

@Suite struct FileEntryTests {

    @Test func listsFoldersFirstInFinderOrderWithoutHiddenFiles() throws {
        let scratch = try Scratch()
        try scratch.write("", to: "Chapter 10.md")
        try scratch.write("", to: "Chapter 2.md")
        try scratch.write("", to: "apple.txt")
        try scratch.write("", to: ".hidden")
        try scratch.makeFolder("Zebra")
        try scratch.makeFolder(".git")

        let entries = try FileEntry.list(in: "", root: scratch.url)
        #expect(entries.map(\.name) == ["Zebra", "apple.txt", "Chapter 2.md", "Chapter 10.md"])
        #expect(entries.map(\.kind) == [.folder, .file, .file, .file])
        #expect(entries.first?.route == .folder("Zebra"))
        #expect(entries.last?.route == .file("Chapter 10.md"))
    }

    @Test func entriesInAFolderCarryTheirWholePath() throws {
        let scratch = try Scratch()
        try scratch.write("", to: "Books/World Brain/Forward.md")

        #expect(try FileEntry.list(in: "Books", root: scratch.url).map(\.path) == ["Books/World Brain"])
        #expect(try FileEntry.list(in: "Books/World Brain", root: scratch.url).map(\.path) == ["Books/World Brain/Forward.md"])
    }

    @Test func aMissingFolderThrows() throws {
        let scratch = try Scratch()
        #expect(throws: (any Error).self) { try FileEntry.list(in: "Nope", root: scratch.url) }
        #expect(throws: (any Error).self) { try FileEntry.list(in: "..", root: scratch.url) }
    }

    @Test func formatsGoByExtension() {
        #expect(FileFormat(name: "Notes.md") == .prose)
        #expect(FileFormat(name: "App.SWIFT") == .code)
        #expect(FileFormat(name: "Package.resolved") == .config)
        #expect(FileFormat(name: "photo.jpeg") == .image)
        #expect(FileFormat(name: "Makefile") == .other)
        #expect(FileFormat(name: "Notes.md").isMonospaced == false)
        #expect(FileFormat(name: "Makefile").isMonospaced)
    }
}

@Suite struct FileContentsTests {

    @Test func readsText() throws {
        let scratch = try Scratch()
        try scratch.write("Héllo, wörld\n", to: "a.txt")
        #expect(FileContents.read(scratch.url.appending(path: "a.txt")) == .text("Héllo, wörld\n", isTruncated: false))
    }

    @Test func readsUTF16WithAByteOrderMark() throws {
        let scratch = try Scratch()
        try scratch.write("Hello".data(using: .utf16)!, to: "a.txt")
        #expect(FileContents.read(scratch.url.appending(path: "a.txt")) == .text("Hello", isTruncated: false))
    }

    @Test func cutsALongFileShort() throws {
        let scratch = try Scratch()
        try scratch.write(String(repeating: "é", count: 10), to: "a.txt")
        // The limit falls in the middle of a two-byte character, which becomes a replacement character.
        guard case .text(let text, let isTruncated) = FileContents.read(scratch.url.appending(path: "a.txt"), limit: 5) else {
            Issue.record("Expected text")
            return
        }
        #expect(isTruncated)
        #expect(text == "éé\u{FFFD}")
    }

    @Test func aFileOfExactlyTheLimitIsWhole() throws {
        let scratch = try Scratch()
        try scratch.write("12345", to: "a.txt")
        #expect(FileContents.read(scratch.url.appending(path: "a.txt"), limit: 5) == .text("12345", isTruncated: false))
    }

    @Test func binaryFilesAndFoldersAreUnsupported() throws {
        let scratch = try Scratch()
        try scratch.write(Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x01, 0x02]), to: "image.png")
        try scratch.makeFolder("Folder")
        #expect(FileContents.read(scratch.url.appending(path: "image.png")) == .unsupported)
        #expect(FileContents.read(scratch.url.appending(path: "Folder")) == .unsupported)
    }

    @Test func aMissingFileIsMissing() throws {
        let scratch = try Scratch()
        #expect(FileContents.read(scratch.url.appending(path: "nope.txt")) == .missing)
    }
}

@MainActor
@Suite struct WorkspaceFilesTests {

    /// Waits for something that happens after a hop off the main thread, such as a load or a change on disk.
    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return condition()
    }

    @Test func readsTheFolder() async throws {
        let scratch = try Scratch()
        try scratch.write("Hello", to: "Books/Notes.md")
        let files = WorkspaceFiles(folder: WorkspaceFolder(url: scratch.url))

        #expect(files.root == scratch.url.standardizedFileURL)
        #expect(files.name == "Workspace")
        #expect(files.exists("Books/Notes.md"))
        #expect(!files.exists("Books/Nope.md"))
        #expect(files.entries(in: "Books")?.map(\.name) == ["Notes.md"])
        #expect(await files.loadEntries(in: "Nope") == nil)
        #expect(await files.loadContents(of: "Books/Notes.md") == .text("Hello", isTruncated: false))
        #expect(await files.loadContents(of: "../outside.txt") == .missing)
        #expect(await eventually { files.topLevel.map(\.name) == ["Books"] })
    }

    @Test func aFolderThatIsGoneHasNoRoot() async throws {
        let scratch = try Scratch()
        let folder = WorkspaceFolder(url: scratch.url.appending(path: "Gone", directoryHint: .isDirectory))
        let files = WorkspaceFiles(folder: folder)

        #expect(files.root == nil)
        #expect(files.entries(in: "") == nil)
        #expect(await files.loadContents(of: "a.txt") == .missing)
    }

    @Test func aFolderThatCantBeReadSaysWhy() async throws {
        let scratch = try Scratch()
        try scratch.makeFolder("Locked")
        let locked = scratch.url.appending(path: "Locked")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path(percentEncoded: false))
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path(percentEncoded: false))
        }
        let files = WorkspaceFiles(folder: WorkspaceFolder(url: scratch.url))

        // A folder that is there but closed to the app is told apart from one that is gone.
        await #expect { try await files.listEntries(in: "Locked") } throws: { error in
            (error as? CocoaError)?.code == .fileReadNoPermission
        }
        await #expect { try await files.listEntries(in: "Nope") } throws: { error in
            (error as? CocoaError)?.code == .fileReadNoSuchFile
        }
        #expect(await files.loadEntries(in: "Locked") == nil)
    }

    @Test func aPickedFolderIsReadUntilItsWorkspaceCloses() async throws {
        let scratch = try Scratch()
        try scratch.write("Hello", to: "Notes.md")
        let files = WorkspaceFiles(folder: WorkspaceFolder(url: scratch.url), access: FolderAccess(scratch.url))

        #expect(files.root == scratch.url.standardizedFileURL)
        #expect(try await files.listEntries(in: "").map(\.name) == ["Notes.md"])
        // A rescan that finds the folder where it was keeps reading it.
        files.noteChanges(in: [], rescan: true)
        #expect(files.root == scratch.url.standardizedFileURL)
        #expect(try await files.listEntries(in: "").map(\.name) == ["Notes.md"])
        files.close()
    }

    @Test func aChangeRaisesOnlyTheRevisionOfTheFolderItIsIn() throws {
        let scratch = try Scratch()
        let files = WorkspaceFiles(folder: WorkspaceFolder(url: scratch.url))
        let books = files.revision(of: "Books")
        let root = files.revision(of: "")

        files.noteChanges(in: ["Books"], rescan: false)
        #expect(files.revision(of: "Books") == books + 1)
        #expect(files.revision(of: "") == root)

        // A rescan means anything may have changed.
        files.noteChanges(in: [], rescan: true)
        #expect(files.revision(of: "Books") == books + 2)
        #expect(files.revision(of: "") == root + 1)
    }

    #if os(macOS)
    @Test func changesOnDiskAreNoticed() async throws {
        let scratch = try Scratch()
        try scratch.write("One", to: "Books/Notes.md")
        let files = WorkspaceFiles(folder: WorkspaceFolder(url: scratch.url))
        // Give the watcher a moment to start, so it sees the writes below.
        try await Task.sleep(for: .milliseconds(500))

        let books = files.revision(of: "Books")
        try scratch.write("Two", to: "Books/Notes.md")
        #expect(await eventually { files.revision(of: "Books") > books })

        let root = files.revision(of: "")
        try scratch.write("", to: "New.md")
        #expect(await eventually { files.revision(of: "") > root })
        #expect(await eventually { files.topLevel.map(\.name) == ["Books", "New.md"] })
    }

    @Test func aRenamedFolderIsFoundAgain() async throws {
        let scratch = try Scratch()
        try scratch.write("One", to: "Notes.md")
        var folder = WorkspaceFolder(url: scratch.url)

        let moved = scratch.url.deletingLastPathComponent().appending(path: "Renamed", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: scratch.url, to: moved)

        #expect(folder.resolve() == moved.standardizedFileURL)
        #expect(folder.name == "Renamed")
    }
    #endif
}

@MainActor
@Suite struct AppStateWorkspaceTests {

    @Test func openingAFolderAddsAWorkspaceShowingIt() throws {
        let scratch = try Scratch()
        let state = AppState(defaults: nil)
        #expect(state.workspace == nil)
        #expect(!state.panes.hasWorkspace)

        state.openWorkspace(at: scratch.url)
        let files = try #require(state.workspace)
        #expect(files.name == "Workspace")
        #expect(state.panes.workspaces.map(\.id) == [files.id])
        #expect(state.panes.focusedPane?.route == .folder(""))
    }

    @Test func openingTheSameFolderAgainSwitchesToIt() throws {
        let first = try Scratch()
        let second = try Scratch()
        let state = AppState(defaults: nil)
        state.openWorkspace(at: first.url)
        let id = try #require(state.workspace?.id)
        state.openWorkspace(at: second.url)
        #expect(state.workspace?.id != id)

        state.openWorkspace(at: first.url)
        #expect(state.workspace?.id == id)
        #expect(state.panes.workspaces.count == 2)
    }

    @Test func closingAWorkspaceMakesItRecentAndReopeningBringsItBack() throws {
        let scratch = try Scratch()
        let state = AppState(defaults: nil)
        state.openWorkspace(at: scratch.url)
        let id = try #require(state.workspace?.id)

        state.closeWorkspace()
        #expect(state.workspace == nil)
        #expect(state.panes.workspaces.isEmpty)
        #expect(state.recentWorkspaces.map(\.id) == [id])

        state.reopenWorkspace(state.recentWorkspaces[0])
        #expect(state.workspace?.id == id)
        #expect(state.recentWorkspaces.isEmpty)
        #expect(state.panes.focusedPane?.route == .folder(""))
    }

    @Test func whatWasOpenComesBackOnTheNextLaunch() throws {
        let suite = "NoahTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let open = try Scratch()
        let closed = try Scratch()

        let first = AppState(restoringFrom: defaults)
        #expect(first.workspace == nil)
        first.openWorkspace(at: closed.url)
        first.closeWorkspace()
        first.openWorkspace(at: open.url)
        first.panes.open(.file("Notes.md"), in: .split(.right))
        first.savePanesNow()

        let second = AppState(restoringFrom: defaults)
        #expect(second.workspace?.root == open.url.standardizedFileURL)
        #expect(second.workspace?.id == first.workspace?.id)
        #expect(second.panes.state == first.panes.state)
        #expect(second.panes.tab?.panes.map(\.route) == [.folder(""), .file("Notes.md")])
        #expect(second.recentWorkspaces.map(\.url) == [closed.url.standardizedFileURL])
    }

    @Test func theTitleBarsPartsComeBackOnTheNextLaunch() throws {
        let suite = "NoahTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let first = AppState(restoringFrom: defaults)
        #expect(first.panes.titleBarParts == PaneTitleBarParts(), "Everything shows until something is hidden")
        first.panes.titleBarParts.toggle(.navigation)
        first.panes.titleBarParts.toggle(.close)
        first.saveTitleBarParts()

        let second = AppState(restoringFrom: defaults)
        #expect(second.panes.titleBarParts.hidden == [.navigation, .close])
        second.panes.titleBarParts.toggle(.close)
        second.saveTitleBarParts()
        #expect(AppState(restoringFrom: defaults).panes.titleBarParts.hidden == [.navigation])
    }

    @Test func aSavedTitleBarPartThisBuildDoesNotKnowLeavesTheRestInPlace() throws {
        let suite = "NoahTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        // As a later build with a Float button might leave it.
        defaults.set(Data(#"{"hidden":["float","breadcrumb"]}"#.utf8), forKey: "panes.titleBar")

        let state = AppState(restoringFrom: defaults)
        #expect(!state.panes.titleBarParts.shows(.breadcrumb))
        #expect(state.panes.titleBarParts.shows(.navigation))

        // Saving from this build keeps the part it doesn't know hidden for the later one.
        state.panes.titleBarParts.toggle(.breadcrumb)
        state.saveTitleBarParts()
        #expect(AppState(restoringFrom: defaults).panes.titleBarParts.hidden == [PaneTitleBarPart(rawValue: "float")])
    }

    @Test func aSavedLayoutKeepsOnlyWorkspacesThatHaveAFolder() throws {
        let scratch = try Scratch()
        let folder = WorkspaceFolder(url: scratch.url)
        // A layout from before workspaces were folders, plus a folder the layout doesn't know yet.
        let saved = PaneState<Route>(workspaces: [Workspace(id: "nathan.run"), Workspace(id: "studio.local")])
        let state = AppState(panes: saved, folders: [folder], defaults: nil)

        #expect(state.panes.workspaces.map(\.id) == [folder.id])
        #expect(state.workspace?.id == folder.id)
    }
}
