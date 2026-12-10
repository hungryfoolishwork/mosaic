import Foundation
import MosaicProtocol

/// The devices that may attach from elsewhere, and the one pairing secret that is outstanding.
public actor PairingDesk {
    public private(set) var devices: [PairedDevice]
    private var outstanding: (secret: String, expires: Date)?
    private let defaults: UserDefaults?
    private static let key = "host.devices"

    /// - Parameter defaults: Where the paired devices are kept between launches. Nil keeps nothing.
    public init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        devices = defaults?.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([PairedDevice].self, from: $0) } ?? []
    }

    /// Makes a fresh secret that pairs one device within the next two minutes. Any earlier one stops working.
    public func begin(lasting seconds: TimeInterval = 120) -> (secret: String, expires: Date) {
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<16).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        let offer = (secret: Data(bytes).base64EncodedString(), expires: Date.now.addingTimeInterval(seconds))
        outstanding = offer
        return offer
    }

    /// Spends the outstanding secret to pair a device. True only for the right secret, once, in time.
    public func redeem(_ secret: String, device: String, name: String) -> Bool {
        guard let outstanding, outstanding.expires > .now, outstanding.secret == secret else { return false }
        // Cleared before anything else, so it can't be used twice.
        self.outstanding = nil
        devices.removeAll { $0.id == device }
        devices.append(PairedDevice(id: device, name: name))
        save()
        return true
    }

    public func isPaired(_ device: String) -> Bool {
        devices.contains { $0.id == device }
    }

    public func remove(_ device: String) {
        devices.removeAll { $0.id == device }
        save()
    }

    private func save() {
        defaults?.set(try? JSONEncoder().encode(devices), forKey: Self.key)
    }
}
