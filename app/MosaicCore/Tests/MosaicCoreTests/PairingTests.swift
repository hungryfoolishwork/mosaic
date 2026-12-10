import Foundation
import IrohLib
import Testing
import MosaicIroh
import MosaicProtocol
@testable import MosaicCore

/// Pairing and attaching over Iroh itself, between two endpoints on this machine. `presetMinimal()` talks to
/// nothing outside it, so the host is dialed at the address its endpoint reports and not found by its ID.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct PairingTests {

    @Test func aDeviceAttachesOnlyWhileItIsPaired() async throws {
        let scratch = FileManager.default.temporaryDirectory.appending(path: "mosaic-pairing-\(UUID().uuidString)")
        let folder = scratch.appending(path: "Folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        try Data("over iroh".utf8).write(to: folder.appending(path: "a.md"))

        let host = WorkspaceHost(name: "Mac")
        let info = try await host.open(folder.path(percentEncoded: false))
        let keyFile = scratch.appending(path: "Host/host.key")
        let desk = PairingDesk()
        let sharing = HostSharing(host: host, desk: desk, keyFile: keyFile, preset: presetMinimal())
        await host.share(through: sharing)
        // Nobody is paired, so nothing listens yet.
        await sharing.resume()
        #expect(!FileManager.default.fileExists(atPath: keyFile.path(percentEncoded: false)))

        // The Mac app, attached as the owner, is how a code is asked for.
        let (ownerEnd, hostEnd) = PipeTransport.pair()
        Task { await HostConnection.serve(hostEnd, host: host, role: .owner) }
        let owner = HostSession(deviceName: "Mac app")
        try await owner.attach(over: ownerEnd)
        let offer = try await owner.offerPairing()
        let hostNode = try await sharing.node()
        #expect(offer.hostID == hostNode.id)
        #expect(offer.hostName == "Mac")
        let mode = try #require(FileManager.default.attributesOfItem(atPath: keyFile.path(percentEncoded: false))[.posixPermissions] as? NSNumber)
        #expect(mode.intValue == 0o600)

        let phone = try await IrohNode(secretKey: nil, listens: false, preset: presetMinimal())
        let address = hostNode.endpoint.addr()
        let session = HostSession(deviceName: "Phone")

        // Not paired yet: the attach is refused.
        await #expect(throws: (any Error).self) { try await session.attach(over: try await phone.dial(address)) }
        #expect(try await !phone.pair(with: address, secret: "nope", deviceName: "Phone").accepted)
        let reply = try await phone.pair(with: address, secret: offer.secret, deviceName: "Phone")
        #expect(reply.accepted)
        #expect(reply.hostName == "Mac")
        // A code works once.
        #expect(try await !phone.pair(with: address, secret: offer.secret, deviceName: "Other").accepted)

        try await session.attach(over: try await phone.dial(address))
        #expect(session.hostName == "Mac")
        // A device from elsewhere is a guest: it reads, and isn't told where the folder is.
        #expect(session.workspaces.first?.location == nil)
        #expect(try await session.list("", in: info.id).map(\.path) == ["a.md"])
        #expect(try await session.read("a.md", in: info.id, offset: 0, length: 100).data == Data("over iroh".utf8))
        await #expect(throws: HostError.notAllowed) { try await session.offerPairing() }
        #expect(try await owner.devices().map(\.name) == ["Phone"])

        // The same key file gives the host the same ID at its next launch.
        #expect(HostKey.load(from: keyFile) == hostNode.secretKey)

        // Forgotten, the device's next attach is refused.
        try await owner.forget(device: phone.id)
        session.detach()
        await #expect(throws: (any Error).self) { try await session.attach(over: try await phone.dial(address)) }
        #expect(try await owner.devices().isEmpty)

        try await hostNode.endpoint.close()
        try await phone.endpoint.close()
    }
}
