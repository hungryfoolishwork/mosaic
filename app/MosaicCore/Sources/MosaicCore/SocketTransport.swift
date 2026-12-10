import Foundation
import Network
import MosaicProtocol

/// Frames over a Unix socket: each one is a four-byte length, then that many bytes.
public final class SocketTransport: Transport {
    private let connection: NWConnection
    private let frames: AsyncThrowingStream<Data, any Error>
    private let continuation: AsyncThrowingStream<Data, any Error>.Continuation

    /// Connects to the socket at `path`. Throws when nothing is listening there.
    public static func connect(to path: String) async throws -> SocketTransport {
        let connection = NWConnection(to: .unix(path: path), using: .tcp)
        let transport = SocketTransport(connection)
        try await transport.start()
        return transport
    }

    init(_ connection: NWConnection) {
        self.connection = connection
        (frames, continuation) = AsyncThrowingStream<Data, any Error>.makeStream()
    }

    /// Returns once the connection is up, and starts reading frames from it.
    func start() async throws {
        let waiter = Waiter()
        connection.stateUpdateHandler = { [continuation] state in
            switch state {
            case .ready:
                waiter.resume(with: .success(()))
            case .failed(let error), .waiting(let error):
                waiter.resume(with: .failure(error))
                continuation.finish(throwing: error)
            case .cancelled:
                waiter.resume(with: .failure(TransportError.closed))
                continuation.finish()
            default:
                break
            }
        }
        connection.start(queue: .global())
        do {
            try await waiter.value()
        } catch {
            connection.cancel()
            throw error
        }
        readHeader()
    }

    private func readHeader() {
        connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { [self] data, _, _, error in
            guard let data, data.count == 4, error == nil else {
                continuation.finish(throwing: error)
                return
            }
            let length = data.reduce(0) { $0 << 8 | Int($1) }
            guard length <= MosaicWire.maxFrameBytes else {
                continuation.finish(throwing: TransportError.frameTooLarge(length))
                connection.cancel()
                return
            }
            guard length > 0 else {
                continuation.yield(Data())
                readHeader()
                return
            }
            connection.receive(minimumIncompleteLength: length, maximumLength: length) { [self] body, _, _, error in
                guard let body, body.count == length, error == nil else {
                    continuation.finish(throwing: error)
                    return
                }
                continuation.yield(body)
                readHeader()
            }
        }
    }

    public func send(_ frame: Data) async throws {
        guard frame.count <= MosaicWire.maxFrameBytes else { throw TransportError.frameTooLarge(frame.count) }
        // The length and the frame go in one write, so two tasks sending at once can't interleave.
        var packet = withUnsafeBytes(of: UInt32(frame.count).bigEndian) { Data($0) }
        packet.append(frame)
        try await withCheckedThrowingContinuation { (sent: CheckedContinuation<Void, any Error>) in
            connection.send(content: packet, completion: .contentProcessed { error in
                if let error { sent.resume(throwing: error) } else { sent.resume() }
            })
        }
    }

    public func receive() async throws -> Data? {
        var iterator = frames.makeAsyncIterator()
        return try await iterator.next()
    }

    public func close() async {
        connection.cancel()
        continuation.finish()
    }
}

/// Resumes one waiting task, once, from whichever callback gets there first.
private final class Waiter: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<Void, any Error>?
    private var continuation: CheckedContinuation<Void, any Error>?

    func resume(with result: Result<Void, any Error>) {
        lock.lock()
        defer { lock.unlock() }
        guard self.result == nil else { return }
        self.result = result
        continuation?.resume(with: result)
        continuation = nil
    }

    func value() async throws {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            defer { lock.unlock() }
            if let result {
                continuation.resume(with: result)
            } else {
                self.continuation = continuation
            }
        }
    }
}

#if os(macOS)
/// Listens on a Unix socket and hands over each connection as a transport.
public final class SocketListener: Sendable {
    private let listener: NWListener
    public let path: String

    /// Starts listening at `path`, replacing a socket file a previous run left behind. Only this user can connect.
    public init(path: String, accept: @escaping @Sendable (SocketTransport) -> Void) async throws {
        self.path = path
        let folder = URL(filePath: path).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        unlink(path)

        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .unix(path: path)
        parameters.allowLocalEndpointReuse = true
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { connection in
            let transport = SocketTransport(connection)
            Task {
                guard (try? await transport.start()) != nil else { return }
                accept(transport)
            }
        }
        let waiter = Waiter()
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready: waiter.resume(with: .success(()))
            case .failed(let error), .waiting(let error): waiter.resume(with: .failure(error))
            case .cancelled: waiter.resume(with: .failure(TransportError.closed))
            default: break
            }
        }
        listener.start(queue: .global())
        try await waiter.value()
        chmod(path, 0o600)
    }

    public func stop() {
        listener.cancel()
        unlink(path)
    }
}
#endif
