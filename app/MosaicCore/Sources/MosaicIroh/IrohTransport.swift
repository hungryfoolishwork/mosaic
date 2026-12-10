import Foundation
import IrohLib
import MosaicProtocol

/// Frames over one bidirectional stream: a four-byte length, then the frame.
public actor IrohTransport: Transport {
    private let connection: Connection
    private let outgoing: SendStream
    private let incoming: RecvStream
    private var lastSend: Task<Void, any Error>?

    public init(connection: Connection, stream: BiStream) {
        self.connection = connection
        self.outgoing = stream.send()
        self.incoming = stream.recv()
    }

    public func send(_ frame: Data) async throws {
        guard frame.count <= MosaicWire.maxFrameBytes else { throw TransportError.frameTooLarge(frame.count) }
        var packet = withUnsafeBytes(of: UInt32(frame.count).bigEndian) { Data($0) }
        packet.append(frame)

        // An actor lets the next send start while this one waits on the network, so each waits for the one before.
        let previous = lastSend
        let outgoing = outgoing
        let task = Task {
            _ = try? await previous?.value
            try await outgoing.writeAll(buf: packet)
        }
        lastSend = task
        try await task.value
    }

    public func receive() async throws -> Data? {
        // The stream ending between frames is a clean close, which the read reports by throwing.
        guard let header = try? await incoming.readExact(size: 4) else { return nil }
        let length = header.reduce(0) { $0 << 8 | Int($1) }
        guard length <= MosaicWire.maxFrameBytes else { throw TransportError.frameTooLarge(length) }
        return try await incoming.readExact(size: UInt32(length))
    }

    public func close() async {
        try? connection.close(errorCode: 0, reason: Data())
    }
}
