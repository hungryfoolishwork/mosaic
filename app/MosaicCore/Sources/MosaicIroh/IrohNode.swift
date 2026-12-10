import Foundation
import IrohLib
import MosaicCore
import MosaicProtocol

public enum MosaicALPN {
    /// The main protocol. Only paired devices get past the handshake.
    public static let attach = Data("mosaic/1".utf8)
    /// One question and one answer, for a device holding a pairing code.
    public static let pair = Data("mosaic-pair/1".utf8)
}

public struct PairRequest: Codable, Sendable {
    public var secret: String
    public var deviceName: String
}

public struct PairReply: Codable, Sendable {
    public var accepted: Bool
    public var hostName: String
}

/// This device's place on the network: one endpoint, used to listen and to dial.
public final class IrohNode: Sendable {
    public let endpoint: Endpoint
    public let id: String

    /// - Parameters:
    ///   - secretKey: The 32 bytes saved from an earlier launch, or nil to make a new identity.
    ///   - listens: Whether other devices can attach to this one.
    ///   - preset: How peers are found. Tests pass `presetMinimal()`, which talks to nothing outside the machine.
    public init(secretKey: Data?, listens: Bool, preset: any Preset = presetN0()) async throws {
        endpoint = try await Endpoint.bind(options: EndpointOptions(
            preset: preset,
            secretKey: secretKey,
            alpns: listens ? [MosaicALPN.attach, MosaicALPN.pair] : []
        ))
        id = endpoint.id().description
    }

    /// Save this, and pass it back at the next launch to keep the same ID.
    public var secretKey: Data {
        endpoint.secretKey().toBytes()
    }

    // MARK: Dialing

    /// An ID is enough to dial: the preset's discovery finds where the host is now.
    public func address(of hostID: String) throws -> EndpointAddr {
        EndpointAddr(id: try EndpointId.fromString(s: hostID), relayUrl: nil, addresses: [])
    }

    public func dial(_ address: EndpointAddr) async throws -> IrohTransport {
        let connection = try await endpoint.connect(addr: address, alpn: MosaicALPN.attach)
        return IrohTransport(connection: connection, stream: try await connection.openBi())
    }

    public func pair(with address: EndpointAddr, secret: String, deviceName: String) async throws -> PairReply {
        let connection = try await endpoint.connect(addr: address, alpn: MosaicALPN.pair)
        defer { try? connection.close(errorCode: 0, reason: Data()) }
        let stream = try await connection.openBi()
        try await stream.send().writeAll(buf: JSONEncoder().encode(PairRequest(secret: secret, deviceName: deviceName)))
        try await stream.send().finish()
        return try JSONDecoder().decode(PairReply.self, from: try await stream.recv().readToEnd(sizeLimit: 4096))
    }

    // MARK: Listening

    /// Serves devices until the endpoint closes.
    /// - Parameters:
    ///   - isPaired: Whether a device's ID is on the allowlist.
    ///   - redeem: Spends a pairing secret for a device. True adds the device to the allowlist.
    public func listen(
        host: WorkspaceHost,
        isPaired: @escaping @Sendable (_ deviceID: String) async -> Bool,
        redeem: @escaping @Sendable (_ secret: String, _ deviceID: String, _ deviceName: String) async -> Bool
    ) async {
        while let incoming = await endpoint.acceptNext() {
            Task {
                guard let accepting = try? await incoming.accept(),
                      let alpn = try? await accepting.alpn(),
                      let connection = try? await accepting.connect() else { return }
                // The handshake proved the device holds the key behind this ID.
                let device = connection.remoteId().description

                switch alpn {
                case MosaicALPN.attach where await isPaired(device):
                    guard let stream = try? await connection.acceptBi() else { return }
                    let transport = IrohTransport(connection: connection, stream: stream)
                    await HostConnection.serve(transport, host: host, role: .guest)

                case MosaicALPN.pair:
                    guard let stream = try? await connection.acceptBi(),
                          let data = try? await stream.recv().readToEnd(sizeLimit: 4096),
                          let request = try? JSONDecoder().decode(PairRequest.self, from: data) else { return }
                    let accepted = await redeem(request.secret, device, request.deviceName)
                    if let reply = try? JSONEncoder().encode(PairReply(accepted: accepted, hostName: host.name)) {
                        try? await stream.send().writeAll(buf: reply)
                        try? await stream.send().finish()
                    }
                    // The device closes once it has read the answer.
                    _ = await connection.closed()

                default:
                    try? connection.close(errorCode: 1, reason: Data("not paired".utf8))
                }
            }
        }
    }
}
