import CoreGraphics
import Foundation
import ImageIO

/// A picture read from a file.
struct LoadedImage: @unchecked Sendable {
    let image: CGImage

    /// Reads a picture at no more than `limit` pixels on its longer side, so a huge one doesn't fill memory.
    /// Nil when the file isn't a picture the system can read.
    @concurrent
    static func load(_ url: URL, limit: Int = 2400) async -> LoadedImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: limit,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return LoadedImage(image: image)
    }
}
