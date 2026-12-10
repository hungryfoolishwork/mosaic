import Foundation
import Testing
import MosaicProtocol
@testable import MosaicCore

/// The connections a listener has accepted, so a test can drop them as a host that quit would.
actor Accepted {
    private var transports: [any Transport] = []
    func add(_ transport: any Transport) { transports.append(transport) }
    func closeAll() async {
        for transport in transports { await transport.close() }
        transports = []
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1))) struct SocketTests {

    @Test func aSessionStaysAttachedThroughARestart() async throws {
        // Short on purpose: the temporary directory's own path can push a socket's past its limit.
        let path = "/tmp/mosaic-test-\(UUID().uuidString.prefix(8)).sock"
        let host = WorkspaceHost(name: "Test Mac")
        let accepted = Accepted()
        func listen() async throws -> SocketListener {
            try await SocketListener(path: path) { transport in
                Task {
                    await accepted.add(transport)
                    await HostConnection.serve(transport, host: host, role: .owner)
                }
            }
        }

        // Nothing is listening yet, so the first tries fail.
        let session = HostSession(deviceName: "Test App")
        var welcomes = 0
        let staying = Task {
            await session.stayAttached(longestWait: .milliseconds(500)) {
                try await SocketTransport.connect(to: path)
            } attached: { _ in
                welcomes += 1
            }
        }
        try await Task.sleep(for: .milliseconds(400))
        #expect(session.status != .attached && welcomes == 0)

        var listener = try await listen()
        for _ in 0..<300 where welcomes < 1 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(session.status == .attached && welcomes == 1)
        #expect(session.workspaces.isEmpty)

        // The host quits, and comes back.
        listener.stop()
        await accepted.closeAll()
        for _ in 0..<300 where session.status == .attached { try await Task.sleep(for: .milliseconds(10)) }
        #expect(session.status != .attached)
        listener = try await listen()
        for _ in 0..<300 where welcomes < 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(session.status == .attached && welcomes == 2)

        staying.cancel()
        await staying.value
        #expect(session.status == .detached)
        listener.stop()
    }
}
