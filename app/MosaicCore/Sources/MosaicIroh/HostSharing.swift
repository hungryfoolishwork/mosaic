import Foundation
import IrohLib
import MosaicCore
import MosaicProtocol

/// Lets paired devices attach to a host over Iroh.
///
/// Nothing listens until the first pairing code is asked for. After that the host listens at every launch for
/// as long as a device is paired.
public actor HostSharing: Sharing {
    private let host: WorkspaceHost
    private let desk: PairingDesk
    private let keyFile: URL?
    private let preset: any Preset
    private var starting: Task<IrohNode, any Error>?

    /// - Parameters:
    ///   - keyFile: Where this host's secret key is kept, so its ID is the same at every launch. Nil makes a
    ///     new identity each time, which is for tests.
    ///   - preset: How peers are found. Tests pass `presetMinimal()`.
    public init(host: WorkspaceHost, desk: PairingDesk, keyFile: URL?, preset: any Preset = presetN0()) {
        self.host = host
        self.desk = desk
        self.keyFile = keyFile
        self.preset = preset
    }

    /// Starts listening if any device is paired. Call once at launch.
    public func resume() async {
        if await !desk.devices.isEmpty {
            _ = try? await node()
        }
    }

    public func offer() async throws -> PairingOffer {
        let node = try await node()
        let (secret, expires) = await desk.begin()
        return PairingOffer(hostID: node.id, hostName: host.name, secret: secret, expires: expires)
    }

    public func devices() async -> [PairedDevice] {
        await desk.devices
    }

    public func forget(_ device: String) async {
        await desk.remove(device)
    }

    /// The endpoint, started the first time it is needed. Two callers at once share the one start.
    public func node() async throws -> IrohNode {
        if let starting { return try await starting.value }
        let task = Task { [host, desk, keyFile, preset] in
            let node = try await IrohNode(secretKey: keyFile.flatMap(HostKey.load), listens: true, preset: preset)
            if let keyFile { HostKey.save(node.secretKey, to: keyFile) }
            Task {
                await node.listen(
                    host: host,
                    isPaired: { await desk.isPaired($0) },
                    redeem: { secret, device, name in
                        guard await desk.redeem(secret, device: device, name: name) else { return false }
                        await host.devicesChanged()
                        return true
                    }
                )
            }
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

/// A host's secret key in a file only its user can read.
public enum HostKey {
    public static func load(from file: URL) -> Data? {
        try? Data(contentsOf: file)
    }

    public static func save(_ key: Data, to file: URL) {
        let path = file.path(percentEncoded: false)
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Made with its permissions already set, so the key is never on disk where others could read it.
        FileManager.default.createFile(atPath: path, contents: key, attributes: [.posixPermissions: 0o600])
    }
}
