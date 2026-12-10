import CoreImage.CIFilterBuiltins
import Foundation
import MosaicProtocol
import SwiftUI

/// What a pairing QR code holds: which host to dial, and the secret that proves the code was seen.
public struct PairingCode: Hashable, Sendable {
    public var hostID: String
    /// What the host calls itself. It is shown when asking whether to pair, and proves nothing.
    public var hostName: String
    public var secret: String

    /// The scheme of the app's links. A test has no app around it to say, so there it is assumed.
    static let scheme = Bundle.main.object(forInfoDictionaryKey: "AppURLScheme") as? String ?? "mosaic"

    public init(hostID: String, hostName: String, secret: String) {
        self.hostID = hostID
        self.hostName = hostName
        self.secret = secret
    }

    /// The code for an offer a host made.
    public init(_ offer: PairingOffer) {
        self.init(hostID: offer.hostID, hostName: offer.hostName, secret: offer.secret)
    }

    /// The code in a link, as the Camera hands it over after reading the QR code.
    public init?(_ url: URL) {
        guard url.scheme == Self.scheme, url.host() == "pair",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard let hostID = value("host"), KnownHost.isValid(id: hostID), let secret = value("secret"), !secret.isEmpty else { return nil }
        self.init(hostID: hostID, hostName: value("name") ?? "Mac", secret: secret)
    }

    public var url: URL {
        var components = URLComponents()
        components.scheme = Self.scheme
        components.host = "pair"
        components.queryItems = [
            URLQueryItem(name: "host", value: hostID),
            URLQueryItem(name: "name", value: hostName),
            URLQueryItem(name: "secret", value: secret),
        ]
        return components.url!
    }

    /// The link as a QR code, or nil when it couldn't be drawn. Show it with `.interpolation(.none)`.
    public var qrCode: Image? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)),
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return Image(decorative: image, scale: 1)
    }
}
