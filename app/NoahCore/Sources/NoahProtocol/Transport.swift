import Foundation

/// A connection that carries whole frames, in order, in both directions.
public protocol Transport: Sendable {
    /// Sends one frame. Safe to call from several tasks: frames never interleave.
    func send(_ frame: Data) async throws
    /// The next frame, or nil once the other side has closed.
    func receive() async throws -> Data?
    /// Closes both directions. A `receive()` that is waiting returns.
    func close() async
}

public enum TransportError: Error {
    case closed
    case frameTooLarge(Int)
}
