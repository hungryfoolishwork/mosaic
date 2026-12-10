import Foundation
import Testing
import MosaicProtocol
@testable import MosaicCore

@MainActor
@Suite struct AttachTests {

    @Test func attachListReadAndHearChanges() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "mosaic-check-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("hello".utf8).write(to: folder.appending(path: "a.md"))

        let host = WorkspaceHost(name: "Test Mac")
        let info = try await host.open(folder.path(percentEncoded: false))

        let (client, server) = PipeTransport.pair()
        Task { await HostConnection.serve(server, host: host, role: .guest) }

        let session = HostSession(deviceName: "Test Phone")
        try await session.attach(over: client)

        #expect(session.status == .attached)
        #expect(session.hostName == "Test Mac")
        #expect(session.workspaces.map(\.id) == [info.id])
        // A guest isn't told where the folder is.
        #expect(session.workspaces.first?.location == nil)

        #expect(try await session.list("", in: info.id).map(\.path) == ["a.md"])
        let chunk = try await session.read("a.md", in: info.id, offset: 1, length: 3)
        #expect(chunk.data == Data("ell".utf8) && chunk.size == 5)

        // A file longer than one read comes over whole, into a copy on this side.
        var big = Data(count: MosaicWire.maxChunkBytes * 2 + 500)
        for index in stride(from: 0, to: big.count, by: 4099) { big[index] = UInt8(index % 251) }
        try big.write(to: folder.appending(path: "big.bin"))
        let mirror = FileMirror(root: folder.deletingLastPathComponent().appending(path: "mirror-\(UUID().uuidString)"))
        let copy = try await mirror.fetch("big.bin") { offset, length in
            try await session.read("big.bin", in: info.id, offset: offset, length: length)
        }
        #expect(try Data(contentsOf: copy) == big)
        #expect(copy == mirror.url(for: "big.bin"))
        await mirror.forget(directlyIn: "")
        #expect(!FileManager.default.fileExists(atPath: copy.path(percentEncoded: false)))
        await mirror.forgetAll()

        await #expect(throws: HostError.noSuchWorkspace) {
            try await session.list("", in: "nope")
        }
        await #expect(throws: HostError.invalidPath) {
            try await session.list("../..", in: info.id)
        }

        await host.noteChanges(in: ["sub"], rescan: false, workspace: info.id)
        var events = session.events.makeAsyncIterator()
        guard case .changed(let workspace, let folders, let rescan)? = await events.next() else {
            Issue.record("expected a change")
            return
        }
        #expect(workspace == info.id && folders == ["sub"] && rescan == false)

        // Detaching fails what is waiting and ends the host's side.
        session.detach()
        #expect(session.status == .detached)
        await #expect(throws: SessionError.self) {
            try await session.list("", in: info.id)
        }
    }

    @Test func aHostThatGoesAwayDetachesTheSession() async throws {
        let host = WorkspaceHost(name: "Test Mac")
        let (client, server) = PipeTransport.pair()
        let serving = Task { await HostConnection.serve(server, host: host, role: .owner) }
        let session = HostSession(deviceName: "Test Phone")
        try await session.attach(over: client)

        await server.close()
        await serving.value
        for _ in 0..<100 where session.status != .detached {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(session.status == .detached)
    }

    @Test func aNewerClientIsRefused() async throws {
        let host = WorkspaceHost(name: "Test Mac")
        let (client, server) = PipeTransport.pair()
        Task { await HostConnection.serve(server, host: host, role: .guest) }
        try await client.send(Frame.request(id: 1, body: .hello(Hello(version: 99, deviceName: "Future"))).encoded())
        let reply = try Frame(#require(try await client.receive()))
        guard case .response(1, .failure(.unsupportedVersion(hostVersion: MosaicWire.version))) = reply else {
            Issue.record("expected a refusal, got \(reply)")
            return
        }
    }
}
