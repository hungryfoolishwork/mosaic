import Foundation
import MosaicProtocol

/// How devices elsewhere reach a host, and which of them may. `MosaicIroh` provides one.
public protocol Sharing: Sendable {
    /// Starts listening if the host isn't yet, and returns a code that pairs one device.
    func offer() async throws -> PairingOffer
    func devices() async -> [PairedDevice]
    func forget(_ device: String) async
}

extension WorkspaceHost {

    /// Gives the host a way to be reached from other devices. Without one, it serves its own machine only.
    public func share(through sharing: any Sharing) {
        self.sharing = sharing
    }

    public func offerPairing() async throws -> PairingOffer {
        guard let sharing else { throw HostError.notAllowed }
        return try await sharing.offer()
    }

    public func devices() async -> [PairedDevice] {
        await sharing?.devices() ?? []
    }

    public func forget(device: String) async {
        await sharing?.forget(device)
        await devicesChanged()
    }

    /// Tells the owners that a device was paired or removed.
    public func devicesChanged() async {
        let devices = await devices()
        publish { $0 == .owner ? .devices(devices) : nil }
    }
}
