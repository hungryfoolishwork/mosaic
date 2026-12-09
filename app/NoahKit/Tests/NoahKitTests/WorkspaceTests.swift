import Foundation
import NoahCore
import NoahProtocol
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

    @Test func aFolderOpensAsAFolderAndAnythingElseAsAFile() throws {
        let scratch = try Scratch()
        try scratch.write("", to: "Chapter 10.md")
        try scratch.makeFolder("Zebra")

        let entries = try FileEntry.list(in: "", root: scratch.url)
        #expect(entries.first?.route == .folder("Zebra"))
        #expect(entries.last?.route == .file("Chapter 10.md"))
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

/// A folder open on a host in this process, and its files as a window attached to that host reads them.
@MainActor
struct Opened {
    let host: WorkspaceHost
    let session: HostSession
    let files: WorkspaceFiles

    /// - Parameters:
    ///   - role: A guest isn't told where the folder is, as a phone isn't, and reads it from copies.
    ///   - mirror: Where a guest keeps those copies.
    init(_ url: URL, as role: Role = .owner, mirror: FileMirror? = nil) async throws {
        let host = WorkspaceHost(name: "Test Mac")
        try await host.open(url)
        let session = HostSession(deviceName: "Test")
        let (client, server) = PipeTransport.pair()
        Task { await HostConnection.serve(server, host: host, role: role) }
        let welcome = try await session.attach(over: client)
        self.host = host
        self.session = session
        self.files = WorkspaceFiles(info: try #require(welcome.workspaces.first), session: session, mirror: mirror)
    }
}

/// Waits for something that happens after a hop off the main thread, such as a load, a change on disk or
/// word from a host.
@MainActor
func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<200 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(25))
    }
    return condition()
}

@MainActor
@Suite(.timeLimit(.minutes(1))) struct WorkspaceFilesTests {

    @Test func readsTheFolder() async throws {
        let scratch = try Scratch()
        try scratch.write("Hello", to: "Books/Notes.md")
        let files = try await Opened(scratch.url).files

        #expect(files.root == scratch.url.standardizedFileURL)
        #expect(files.name == "Workspace")
        #expect(files.isLocal)
        #expect(files.exists("Books/Notes.md"))
        #expect(!files.exists("Books/Nope.md"))
        #expect(files.entries(in: "Books")?.map(\.name) == ["Notes.md"])
        #expect(await files.loadEntries(in: "Nope") == nil)
        #expect(await files.inspect("Books/Notes.md") == FileInfo(type: .markdown, isText: true))
        #expect(await files.inspect("../outside.txt") == nil)
        #expect(await eventually { files.topLevel.map(\.name) == ["Books"] })
    }

    @Test func aFolderThatIsGoneReadsAsMissing() async throws {
        let scratch = try Scratch()
        let opened = try await Opened(scratch.url)
        let files = opened.files
        try FileManager.default.removeItem(at: scratch.url)

        #expect(files.entries(in: "") == nil)
        #expect(await files.inspect("a.txt") == nil)
        await #expect(throws: HostError.noSuchFile) { try await files.listEntries(in: "") }
    }

    @Test func aFolderThatCantBeReadSaysWhy() async throws {
        let scratch = try Scratch()
        try scratch.makeFolder("Locked")
        let locked = scratch.url.appending(path: "Locked")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path(percentEncoded: false))
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path(percentEncoded: false))
        }
        let opened = try await Opened(scratch.url)
        let files = opened.files

        // A folder that is there but closed to the host is told apart from one that is gone.
        await #expect(throws: HostError.noPermission) { try await files.listEntries(in: "Locked") }
        await #expect(throws: HostError.noSuchFile) { try await files.listEntries(in: "Nope") }
        #expect(await files.loadEntries(in: "Locked") == nil)
        #expect(!FolderView.ListingError(HostError.noPermission, isLocal: true).isMissing)
        #expect(FolderView.ListingError(HostError.noSuchFile, isLocal: true).isMissing)

        // And both from a host that can't be asked.
        opened.session.detach()
        await #expect(throws: SessionError.self) { try await files.listEntries(in: "") }
        #expect(FolderView.ListingError(SessionError.detached, isLocal: true).reason == "Noah’s host isn’t running.")
        #expect(!FolderView.ListingError(SessionError.detached, isLocal: false).isMissing)
    }

    @Test func aChangeRaisesOnlyTheRevisionOfTheFolderItIsIn() async throws {
        let scratch = try Scratch()
        let files = try await Opened(scratch.url).files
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

    @Test func aFolderOnAnotherDeviceIsReadFromCopies() async throws {
        let scratch = try Scratch()
        try scratch.write("# One", to: "Books/Notes.md")
        try scratch.write(#"{ "kind": "youtube", "id": "x", "name": "Cams" }"#, to: "cams.stream/config.json")
        try scratch.write("big", to: "cams.stream/extra.bin")
        let copies = scratch.url.deletingLastPathComponent().appending(path: "Mirror", directoryHint: .isDirectory)
        let opened = try await Opened(scratch.url, as: .guest, mirror: FileMirror(root: copies))
        let files = opened.files

        // A guest isn't told where the folder is. What it shows comes from its own copies.
        #expect(files.info.location == nil)
        #expect(!files.isLocal)
        #expect(files.root == copies)
        // Nothing has been listed, so a title doesn't show as missing, and a menu has nothing to list yet.
        #expect(files.exists("Books/Notes.md"))
        #expect(files.entries(in: "Books") == nil)

        #expect(await files.inspect("Books/Notes.md") == FileInfo(type: .markdown, isText: true))
        let copy = try #require(files.url(for: "Books/Notes.md"))
        #expect(try String(contentsOf: copy, encoding: .utf8) == "# One")
        #expect(files.entries(in: "Books")?.map(\.name) == ["Notes.md"])
        #expect(!files.exists("Books/Nope.md"))
        #expect(await files.inspect("Books/Nope.md") == nil)

        // One of Noah's packages names itself in its config, which is all of it that is copied.
        #expect(await files.inspect("cams.stream") == FileInfo(type: .stream, isText: false, title: "Cams"))
        #expect(!FileManager.default.fileExists(atPath: copies.appending(path: "cams.stream/extra.bin").path(percentEncoded: false)))

        // A change on the host puts the copy out of date, and the next look fetches it again.
        try scratch.write("# Two", to: "Books/Notes.md")
        files.noteChanges(in: ["Books"], rescan: false)
        await files.inspect("Books/Notes.md")
        #expect(try String(contentsOf: copy, encoding: .utf8) == "# Two")
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1))) struct AppStateWorkspaceTests {

    @Test func openingAFolderAddsAWorkspaceShowingIt() async throws {
        let scratch = try Scratch()
        let state = AppState(defaults: nil)
        #expect(state.workspace == nil)
        #expect(!state.panes.hasWorkspace)

        await state.openWorkspace(at: scratch.url)
        let files = try #require(state.workspace)
        #expect(files.name == "Workspace")
        #expect(state.panes.workspaces.map(\.id) == [files.id])
        #expect(state.panes.focusedPane?.route == .folder(""))
    }

    @Test func openingTheSameFolderAgainSwitchesToIt() async throws {
        let first = try Scratch()
        let second = try Scratch()
        let state = AppState(defaults: nil)
        await state.openWorkspace(at: first.url)
        let id = try #require(state.workspace?.id)
        await state.openWorkspace(at: second.url)
        #expect(state.workspace?.id != id)

        await state.openWorkspace(at: first.url)
        #expect(state.workspace?.id == id)
        #expect(state.panes.workspaces.count == 2)
    }

    @Test func closingAWorkspaceMakesItRecentAndReopeningBringsItBack() async throws {
        let scratch = try Scratch()
        let state = AppState(defaults: nil)
        await state.openWorkspace(at: scratch.url)
        let id = try #require(state.workspace?.id)

        await state.closeWorkspace()
        #expect(state.workspace == nil)
        #expect(state.panes.workspaces.isEmpty)
        #expect(state.recentWorkspaces.map(\.id) == [id])

        await state.reopenWorkspace(state.recentWorkspaces[0])
        #expect(state.workspace?.id == id)
        #expect(state.recentWorkspaces.isEmpty)
        #expect(state.panes.focusedPane?.route == .folder(""))
    }

    @Test func whatWasOpenComesBackOnTheNextLaunch() async throws {
        let suite = "NoahTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let open = try Scratch()
        let closed = try Scratch()

        let first = AppState(restoringFrom: defaults)
        await first.ready()
        #expect(first.workspace == nil)
        await first.openWorkspace(at: closed.url)
        await first.closeWorkspace()
        await first.openWorkspace(at: open.url)
        first.panes.open(.file("Notes.md"), in: .split(.right))
        first.savePanesNow()

        let second = AppState(restoringFrom: defaults)
        // It is listed as it was left before the host has said anything.
        #expect(second.workspace?.root == open.url.standardizedFileURL)
        #expect(second.panes.state == first.panes.state)
        await second.ready()
        #expect(second.workspace?.root == open.url.standardizedFileURL)
        #expect(second.workspace?.id == first.workspace?.id)
        #expect(second.panes.state == first.panes.state)
        #expect(second.panes.tab?.panes.map(\.route) == [.folder(""), .file("Notes.md")])
        #expect(second.recentWorkspaces.map(\.location) == [closed.url.path(percentEncoded: false)])
    }

    @Test func aBuildFromBeforeTheHostLeavesItsWorkspacesToThisOne() async throws {
        let suite = "NoahTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let scratch = try Scratch()
        // As that build saved them: the folders under one key, and a layout that names them under another.
        let folder = WorkspaceFolder(url: scratch.url)
        let saved = PaneState<Route>(workspaces: [Workspace(id: folder.id, tabs: [PaneTab(route: .file("Notes.md"))])])
        defaults.set(try JSONEncoder().encode([folder]), forKey: "workspaces.open")
        defaults.set(try JSONEncoder().encode(saved), forKey: "panes.state")

        let state = AppState(restoringFrom: defaults)
        await state.ready()
        #expect(state.workspace?.id == folder.id)
        #expect(state.workspace?.root == scratch.url.standardizedFileURL)
        #expect(state.panes.tab?.panes.map(\.route) == [.file("Notes.md")])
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
        defaults.set(Data(#"{"hidden":["pin","breadcrumb"]}"#.utf8), forKey: "panes.titleBar")

        let state = AppState(restoringFrom: defaults)
        #expect(!state.panes.titleBarParts.shows(.breadcrumb))
        #expect(state.panes.titleBarParts.shows(.navigation))

        // Saving from this build keeps the part it doesn't know hidden for the later one.
        state.panes.titleBarParts.toggle(.breadcrumb)
        state.saveTitleBarParts()
        #expect(AppState(restoringFrom: defaults).panes.titleBarParts.hidden == [PaneTitleBarPart(rawValue: "pin")])
    }

    @Test func aSavedLayoutKeepsOnlyWorkspacesTheHostHasOpen() async throws {
        let scratch = try Scratch()
        let gone = try Scratch()
        let host = WorkspaceHost(name: "Test Mac")
        let open = try await host.open(scratch.url)
        // A layout from before workspaces were folders, one for a workspace that was closed while this
        // window wasn't looking, and a folder the layout doesn't know yet.
        let closed = WorkspaceInfo(id: "closed", name: "Gone", location: gone.url.path(percentEncoded: false))
        let saved = PaneState<Route>(workspaces: [Workspace(id: "nathan.run"), Workspace(id: closed.id)])
        let known = [closed.id: AppState.KnownWorkspace(host: HostLink.homeID, info: closed)]
        let state = AppState(panes: saved, known: known, defaults: nil, home: .shared(host))

        // What this device was showing is listed until the host says otherwise.
        #expect(state.panes.workspaces.map(\.id) == [closed.id])
        #expect(state.workspace?.name == "Gone")
        await state.ready()
        #expect(state.panes.workspaces.map(\.id) == [open.id])
        #expect(state.workspace?.id == open.id)
    }

    #if os(macOS)
    @Test func changesOnDiskAreNoticed() async throws {
        let scratch = try Scratch()
        try scratch.write("One", to: "Books/Notes.md")
        let state = AppState(defaults: nil)
        await state.openWorkspace(at: scratch.url)
        let files = try #require(state.workspace)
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
        let state = AppState(defaults: nil)
        await state.openWorkspace(at: scratch.url)
        let files = try #require(state.workspace)
        try await Task.sleep(for: .milliseconds(500))

        let moved = scratch.url.deletingLastPathComponent().appending(path: "Renamed", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: scratch.url, to: moved)

        #expect(await eventually { files.root == moved.standardizedFileURL })
        #expect(files.name == "Renamed")
        #expect(try await files.listEntries(in: "").map(\.name) == ["Notes.md"])
    }
    #endif
}

/// Two windows on one host, as the Mac and a phone are: one arrangement, and each its own way of looking.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SharedLayoutTests {

    private func shared(_ state: AppState) -> [Workspace<Route>] {
        state.panes.workspaces.map(\.shared)
    }

    @Test func whatOneWindowArrangesTheOtherShows() async throws {
        let scratch = try Scratch()
        try scratch.write("", to: "a.md")
        try scratch.write("", to: "b.md")
        let host = WorkspaceHost(name: "Test Mac")
        let mac = AppState(defaults: nil, home: .shared(host))
        let phone = AppState(defaults: nil, home: .shared(host))
        await mac.ready()
        await phone.ready()

        // Opened in one window, a workspace appears in the other with the tab it was given.
        let id = try #require(await mac.openWorkspace(at: scratch.url))
        #expect(await eventually { phone.panes.tab?.panes.map(\.route) == [.folder("")] })
        #expect(phone.workspace?.id == id)

        mac.panes.open(.file("a.md"), in: .split(.right))
        mac.panes.open(.file("b.md"), in: .newTab)
        #expect(await eventually { self.shared(phone) == self.shared(mac) })
        #expect(phone.panes.workspace?.tabs.count == 2)
        // The phone is still on the tab it was on, with a pane of its own in focus.
        #expect(phone.panes.tab?.panes.map(\.route) == [.folder(""), .file("a.md")])
        #expect(phone.panes.tab?.id != mac.panes.tab?.id)

        // Looking around in one window moves nothing in the other, and tells the host nothing.
        let revision = await host.attach(as: .guest).welcome.layouts[id]?.revision
        let macFocus = mac.panes.focusedPane?.id
        phone.panes.focusNeighbor(.right)
        phone.panes.toggleExpanded()
        #expect(phone.panes.focusedPane?.route == .file("a.md"))
        try await Task.sleep(for: .milliseconds(300))
        #expect(mac.panes.focusedPane?.id == macFocus)
        #expect(mac.panes.tab?.expandedPaneID == nil)
        #expect(await host.attach(as: .guest).welcome.layouts[id]?.revision == revision)

        // What the phone rearranges, the Mac follows, each still looking at its own tab.
        phone.panes.closePane()
        #expect(await eventually { self.shared(mac) == self.shared(phone) })
        #expect(mac.panes.workspace?.tabs.first?.panes.map(\.route) == [.folder("")])
        #expect(mac.panes.tab?.panes.map(\.route) == [.file("b.md")])

        // Closed from either, it is gone from both.
        await phone.closeWorkspace(id)
        #expect(await eventually { mac.panes.workspaces.isEmpty })
        #expect(mac.recentWorkspaces.map(\.id) == [id])
    }

    @Test func aPanesChoiceOfViewerIsSharedAsWhatThePaneShowsIs() async throws {
        let scratch = try Scratch()
        try scratch.write("# A\n", to: "a.md")
        let host = WorkspaceHost(name: "Test Mac")
        let mac = AppState(defaults: nil, home: .shared(host))
        let phone = AppState(defaults: nil, home: .shared(host))
        await mac.ready()
        await phone.ready()
        let id = try #require(await mac.openWorkspace(at: scratch.url))
        #expect(await eventually { phone.workspace?.id == id })
        func viewers(in state: AppState) async throws -> [String?] {
            var viewers: [String?] = []
            for pane in state.panes.workspace?.tabs.first?.panes ?? [] {
                guard case .file(let path, let viewer) = pane.route else { continue }
                let info = try #require(await state.workspace?.inspect(path))
                viewers.append(state.shownFile(at: path, info: info, viewer: viewer)?.viewer.id)
            }
            return viewers
        }

        // One file in two panes on the Mac, read in the first and written in the second.
        mac.panes.open(.file("a.md"))
        mac.panes.open(.file("a.md"), in: .split(.right))
        await mac.workspace?.inspect("a.md")
        mac.show(try #require(mac.focusedFile), with: "text")
        #expect(mac.panes.tab?.panes.map(\.route) == [.file("a.md"), .file("a.md", viewer: "text")])

        // The phone has the two panes as pages, each shown as the Mac shows it.
        #expect(await eventually { self.shared(phone) == self.shared(mac) })
        #expect(phone.panes.tab?.panes.map(\.route) == [.file("a.md"), .file("a.md", viewer: "text")])
        #expect(try await viewers(in: phone) == ["markdown", "text"])
        // The host holds the choice in the layout it keeps for whoever attaches next.
        let held = try #require(await host.attach(as: .guest).welcome.layouts[id])
        let arrangement = try JSONDecoder().decode(Workspace<Route>.self, from: held.data)
        #expect(arrangement.tabs.first?.panes.map(\.route) == [.file("a.md"), .file("a.md", viewer: "text")])

        // A choice made on the phone is the page's, and the Mac follows it in that pane alone.
        let first = try #require(phone.panes.tab?.panes.first?.id)
        phone.panes.focus(first)
        phone.show(try #require(phone.focusedFile), with: "quicklook")
        #expect(await eventually { self.shared(mac) == self.shared(phone) })
        #expect(mac.panes.tab?.panes.map(\.route) == [.file("a.md", viewer: "quicklook"), .file("a.md", viewer: "text")])
        #expect(try await viewers(in: mac) == ["quicklook", "text"])
        // The Mac is still in the pane it was writing in.
        #expect(mac.panes.focusedPane?.route == .file("a.md", viewer: "text"))

        // A window that attaches later is shown the same.
        let later = AppState(defaults: nil, home: .shared(host))
        await later.ready()
        #expect(await eventually { self.shared(later) == self.shared(mac) })
        #expect(try await viewers(in: later) == ["quicklook", "text"])
    }

    @Test func aWindowAttachesToAHostInAnotherProcessAndAgainWhenItComesBack() async throws {
        let scratch = try Scratch()
        try scratch.write("", to: "a.md")
        // Short on purpose: the temporary directory's own path can push a socket's past its limit.
        let path = "/tmp/noah-test-\(UUID().uuidString.prefix(8)).sock"
        let host = WorkspaceHost(name: "Test Mac")
        let connections = Connections()
        func listen() async throws -> SocketListener {
            try await SocketListener(path: path) { transport in
                Task {
                    await connections.add(transport)
                    await HostConnection.serve(transport, host: host, role: .owner)
                }
            }
        }
        var listener = try await listen()
        let other = AppState(defaults: nil, home: .shared(host))

        let state = AppState(defaults: nil, home: .socket(path))
        await state.ready()
        let id = try #require(await state.openWorkspace(at: scratch.url))
        #expect(state.workspace?.root == scratch.url.standardizedFileURL)
        #expect(await eventually { other.panes.tab?.panes.map(\.route) == [.folder("")] })

        // The host goes away. The window keeps what it had, and what is rearranged meanwhile is kept too,
        // since nobody else rearranges the workspace before the host is back.
        listener.stop()
        await connections.closeAll()
        #expect(await eventually { state.session.status != .attached })
        #expect(state.workspace?.id == id)
        state.panes.open(.file("a.md"), in: .split(.right))

        listener = try await listen()
        #expect(await eventually { state.session.status == .attached })
        #expect(await eventually { other.panes.tab?.panes.map(\.route) == [.folder(""), .file("a.md")] })
        #expect(state.panes.tab?.panes.map(\.route) == [.folder(""), .file("a.md")])
        listener.stop()
    }
}

/// The connections a listener has accepted, so a test can drop them as a host that quit would.
actor Connections {
    private var transports: [any Transport] = []

    func add(_ transport: any Transport) { transports.append(transport) }

    func closeAll() async {
        for transport in transports { await transport.close() }
        transports = []
    }
}
