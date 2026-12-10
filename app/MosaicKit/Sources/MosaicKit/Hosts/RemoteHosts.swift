import Foundation
import MosaicCore
import MosaicIroh
import MosaicProtocol

/// A host on another device that this one is paired with.
public struct KnownHost: Identifiable, Hashable, Codable, Sendable {
    /// The host's Iroh ID, which is how it is dialed.
    public let id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    /// Whether an ID could be a host's. It names a folder for the host's files, so letters and digits only.
    public static func isValid(id: String) -> Bool {
        !id.isEmpty && id.count <= 128 && id.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) }
    }
}

public enum PairingError: Error {
    /// The host didn't take the code. It was used already, or it has expired.
    case refused
}

/// How this device reaches hosts on other devices. The app goes through Iroh. Tests hand over pipes.
struct RemoteHosts: Sendable {
    /// Where copies of those hosts' files are kept, a folder for each host.
    var mirrors: URL = URL.cachesDirectory.appending(path: "hosts", directoryHint: .isDirectory)
    /// A connection to the host with an ID, for a session to attach over.
    var dial: @Sendable (_ hostID: String) async throws -> any Transport
    /// Spends a pairing code. Returns what the host calls itself, or nil when it didn't take the code.
    var pair: @Sendable (_ code: PairingCode, _ deviceName: String) async throws -> String?

    /// Over Iroh, as the device whose key is in the Keychain.
    static let iroh: RemoteHosts = {
        let device = IrohDevice()
        return RemoteHosts(
            dial: { hostID in
                let node = try await device.node()
                return try await node.dial(node.address(of: hostID))
            },
            pair: { code, deviceName in
                let node = try await device.node()
                let reply = try await node.pair(with: node.address(of: code.hostID), secret: code.secret, deviceName: deviceName)
                return reply.accepted ? reply.hostName : nil
            }
        )
    }()
}

/// This device's endpoint, made the first time a host is dialed. A device that is paired with nothing never
/// makes one, and never touches the Keychain.
private actor IrohDevice {
    private var starting: Task<IrohNode, any Error>?

    func node() async throws -> IrohNode {
        if let starting { return try await starting.value }
        let task = Task {
            let saved = IdentityStore.load()
            let node = try await IrohNode(secretKey: saved, listens: false)
            if saved == nil { IdentityStore.save(node.secretKey) }
            return node
        }
        starting = task
        do {
            return try await task.value
        } catch {
            // A start that failed isn't kept, so the next call tries again.
            starting = nil
            throw error
        }
    }
}
