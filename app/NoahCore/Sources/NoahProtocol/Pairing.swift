import Foundation

/// A device that may attach to a host from elsewhere.
public struct PairedDevice: Identifiable, Hashable, Codable, Sendable {
    /// The device's Iroh ID, which its connections prove.
    public let id: String
    public var name: String
    public var added: Date

    public init(id: String, name: String, added: Date = .now) {
        self.id = id
        self.name = name
        self.added = added
    }
}

/// What a device needs in order to pair: which host to dial, and a secret that works once.
public struct PairingOffer: Hashable, Codable, Sendable {
    public var hostID: String
    public var hostName: String
    public var secret: String
    public var expires: Date

    public init(hostID: String, hostName: String, secret: String, expires: Date) {
        self.hostID = hostID
        self.hostName = hostName
        self.secret = secret
        self.expires = expires
    }
}
