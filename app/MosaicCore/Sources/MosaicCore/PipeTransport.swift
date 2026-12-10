import Foundation
import MosaicProtocol

/// Two ends of a connection inside one process.
public struct PipeTransport: Transport {
    private let incoming: AsyncStream<Data>
    private let outgoing: AsyncStream<Data>.Continuation
    private let closeIncoming: AsyncStream<Data>.Continuation

    public static func pair() -> (PipeTransport, PipeTransport) {
        let (aStream, aContinuation) = AsyncStream<Data>.makeStream()
        let (bStream, bContinuation) = AsyncStream<Data>.makeStream()
        return (
            PipeTransport(incoming: aStream, outgoing: bContinuation, closeIncoming: aContinuation),
            PipeTransport(incoming: bStream, outgoing: aContinuation, closeIncoming: bContinuation)
        )
    }

    public func send(_ frame: Data) async throws {
        if case .terminated = outgoing.yield(frame) { throw TransportError.closed }
    }

    public func receive() async throws -> Data? {
        var iterator = incoming.makeAsyncIterator()
        return await iterator.next()
    }

    public func close() async {
        outgoing.finish()
        closeIncoming.finish()
    }
}
