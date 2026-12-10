import Foundation
import Testing
import MosaicProtocol
@testable import MosaicCore

/// A folder in the temporary directory that is removed when the test ends.
final class Scratch {
    let url: URL

    init() throws {
        // Events name real paths, so use one: the temporary directory sits behind a link.
        let base = URL(filePath: FileManager.default.temporaryDirectory.path(percentEncoded: false)).resolvingSymlinksInPath()
        url = base.appending(path: "MosaicCoreTests-\(UUID().uuidString)/Workspace", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    func write(_ text: String, to path: String) throws {
        let file = url.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    func makeFolder(_ path: String) throws {
        try FileManager.default.createDirectory(at: url.appending(path: path), withIntermediateDirectories: true)
    }
}

/// What a client attached to a host has been sent, collected as it arrives.
actor Heard {
    private(set) var events: [Event] = []

    func add(_ event: Event) { events.append(event) }

    /// Waits for an event the test is expecting, and gives up after five seconds.
    func first<Value: Sendable>(_ pick: @Sendable (Event) -> Value?) async -> Value? {
        for _ in 0..<200 {
            if let value = events.lazy.compactMap(pick).first { return value }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return nil
    }

    func clear() { events = [] }
}

extension WorkspaceHost {

    /// Attaches and collects what follows.
    func listen(as role: Role) -> (welcome: Welcome, heard: Heard) {
        let (_, welcome, events) = attach(as: role)
        let heard = Heard()
        Task {
            for await event in events { await heard.add(event) }
        }
        return (welcome, heard)
    }
}

@Suite(.timeLimit(.minutes(1))) struct HostFolderTests {

    @Test func listsFoldersFirstInFinderOrderWithoutHiddenFiles() throws {
        let scratch = try Scratch()
        try scratch.write("", to: "Chapter 10.md")
        try scratch.write("", to: "Chapter 2.md")
        try scratch.write("", to: "apple.txt")
        try scratch.write("", to: ".hidden")
        try scratch.makeFolder("Zebra")
        try scratch.makeFolder(".git")
        try scratch.makeFolder("cams.stream")

        let entries = try FileEntry.list(in: "", root: scratch.url)
        #expect(entries.map(\.name) == ["Zebra", "apple.txt", "cams.stream", "Chapter 2.md", "Chapter 10.md"])
        // One of Mosaic's own packages is a folder on disk and is listed as one file.
        #expect(entries.map(\.kind) == [.folder, .file, .package, .file, .file])
        #expect(throws: (any Error).self) { try FileEntry.list(in: "Nope", root: scratch.url) }
        #expect(throws: (any Error).self) { try FileEntry.list(in: "..", root: scratch.url) }
    }

    @Test func aFolderThatCantBeReadSaysWhy() async throws {
        let scratch = try Scratch()
        try scratch.makeFolder("Locked")
        let locked = scratch.url.appending(path: "Locked").path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked) }
        let host = WorkspaceHost(name: "Test Mac")
        let workspace = try await host.open(scratch.url.path(percentEncoded: false))

        // A folder that is there but closed to the host is told apart from one that is gone.
        await #expect(throws: HostError.noPermission) { try await host.list("Locked", in: workspace.id) }
        await #expect(throws: HostError.noSuchFile) { try await host.list("Nope", in: workspace.id) }
        await #expect(throws: HostError.invalidPath) { try await host.list("../..", in: workspace.id) }
        await #expect(throws: HostError.noSuchFile) { try await host.read("Nope.md", in: workspace.id, offset: 0, length: 10) }
        await #expect(throws: HostError.noSuchWorkspace) { try await host.list("", in: "nope") }
    }

    @Test func foldersComeBackWithTheNextHost() async throws {
        let suite = "MosaicCoreTests-\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let open = try Scratch()
        let closed = try Scratch()

        let first = WorkspaceHost(name: "Test Mac", defaults: UserDefaults(suiteName: suite))
        let (welcome, heard) = await first.listen(as: .owner)
        #expect(welcome.workspaces.isEmpty && welcome.recents.isEmpty)
        let shut = try await first.open(closed.url.path(percentEncoded: false))
        try await first.close(shut.id)
        let kept = try await first.open(open.url.path(percentEncoded: false))
        // Opening the folder again gives the workspace it already is.
        #expect(try await first.open(open.url) == kept)
        #expect(await heard.first { if case .recents(let recents) = $0, !recents.isEmpty { recents } else { nil } }?.map(\.id) == [shut.id])

        let second = WorkspaceHost(name: "Test Mac", defaults: UserDefaults(suiteName: suite))
        let again = await second.listen(as: .owner).welcome
        #expect(again.workspaces == [kept])
        #expect(again.workspaces.first?.location == open.url.path(percentEncoded: false))
        #expect(again.recents.map(\.id) == [shut.id])
        #expect(try await second.list("", in: kept.id).isEmpty)

        // A closed workspace comes back as the one it was, whichever way it is opened.
        #expect(try await second.reopen(shut.id).id == shut.id)
        try await second.close(shut.id)
        #expect(try await second.open(closed.url.path(percentEncoded: false)).id == shut.id)
        await #expect(throws: HostError.noSuchWorkspace) { try await second.reopen(shut.id) }
        await #expect(throws: HostError.invalidPath) { try await second.open("relative/path") }
    }

    @Test func aBookmarkThatCantBeReadIsMadeAgain() throws {
        let scratch = try Scratch()
        // As a build that made its bookmarks another way left it: an ID, a place, and bytes that mean nothing here.
        let saved = try JSONEncoder().encode(["id": "kept", "url": scratch.url.absoluteString, "bookmark": Data("nonsense".utf8).base64EncodedString()])
        var folder = try JSONDecoder().decode(WorkspaceFolder.self, from: saved)

        #expect(folder.resolve() == scratch.url.standardizedFileURL)
        #expect(folder.id == "kept")

        #if os(macOS)
        // The bookmark it has now follows the folder.
        let moved = scratch.url.deletingLastPathComponent().appending(path: "Renamed", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: scratch.url, to: moved)
        #expect(folder.resolve() == moved.standardizedFileURL)
        #expect(folder.name == "Renamed")
        #endif
    }

    #if os(macOS)
    @Test func changesOnDiskAreToldToClients() async throws {
        let scratch = try Scratch()
        try scratch.write("One", to: "Books/Notes.md")
        let host = WorkspaceHost(name: "Test Mac")
        let workspace = try await host.open(scratch.url.path(percentEncoded: false))
        let heard = await host.listen(as: .guest).heard
        // Give the watcher a moment to start, so it sees the write below.
        try await Task.sleep(for: .milliseconds(500))

        try scratch.write("Two", to: "Books/Notes.md")
        let folders = await heard.first { event -> [String]? in
            if case .changed(workspace.id, let folders, false) = event { folders } else { nil }
        }
        #expect(folders == ["Books"])
    }

    @Test func aRenamedFolderIsFoundAgain() async throws {
        let scratch = try Scratch()
        try scratch.write("One", to: "Notes.md")
        let host = WorkspaceHost(name: "Test Mac")
        let workspace = try await host.open(scratch.url.path(percentEncoded: false))
        let heard = await host.listen(as: .owner).heard
        try await Task.sleep(for: .milliseconds(500))

        let moved = scratch.url.deletingLastPathComponent().appending(path: "Renamed", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: scratch.url, to: moved)

        // The watcher says the folder itself changed, the host finds it, and the owner is told where it is now.
        let found = await heard.first { event -> WorkspaceInfo? in
            if case .workspaces(let workspaces) = event { workspaces.first { $0.name == "Renamed" } } else { nil }
        }
        #expect(found?.id == workspace.id)
        #expect(found?.location == moved.path(percentEncoded: false))
        #expect(try await host.list("", in: workspace.id).map(\.name) == ["Notes.md"])

        // And it is still watched where it is now.
        await heard.clear()
        try Data("Two".utf8).write(to: moved.appending(path: "More.md"))
        #expect(await heard.first { if case .changed(_, let folders, false) = $0 { folders } else { nil } } == [""])
    }
    #endif

    @Test func framesSurviveTheWire() throws {
        let layout = Layout(revision: 3, data: Data("tabs".utf8))
        let frames: [Frame] = [
            .request(id: 1, body: .hello(Hello(deviceName: "Phone"))),
            .request(id: 2, body: .arrange(workspace: "w", data: layout.data, basedOn: 2)),
            .response(id: 2, body: .layout(layout, accepted: false)),
            .response(id: 3, body: .entries([FileEntry(path: "a/b.stream", kind: .package)])),
            .response(id: 4, body: .failure(.unsupportedVersion(hostVersion: 1))),
            .event(.changed(workspace: "w", folders: ["", "a"], rescan: true)),
            .event(.layout(workspace: "w", layout)),
        ]
        // JSON doesn't promise an order for keys, so both sides are written out with theirs sorted.
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        for frame in frames {
            #expect(try encoder.encode(Frame(frame.encoded())) == encoder.encode(frame))
        }
    }
}
