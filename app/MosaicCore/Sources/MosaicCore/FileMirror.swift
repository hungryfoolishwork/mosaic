import Foundation
import MosaicProtocol

/// A host's files, copied to this device as they are opened, so a viewer can be handed a file on disk.
///
/// The copies sit at the same paths under `root` as the files do in the workspace, so one file's link to
/// another leads to the right place here too.
public actor FileMirror {
    public nonisolated let root: URL

    public init(root: URL) {
        self.root = root
    }

    /// Where a file's copy is, or will be once it is fetched.
    public nonisolated func url(for path: String) -> URL? {
        WorkspacePath.url(for: path, in: root)
    }

    /// Makes sure there is a copy of a file, and says where it is.
    /// - Parameter read: Asks the host for part of the file.
    public func fetch(
        _ path: String, limit: Int64 = 256 << 20,
        read: @Sendable (_ offset: Int64, _ length: Int) async throws -> FileChunk
    ) async throws -> URL {
        guard let destination = url(for: path) else { throw HostError.invalidPath }
        let files = FileManager.default
        if files.fileExists(atPath: destination.path(percentEncoded: false)) { return destination }

        try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Written beside where it will go and moved into place whole, so a viewer never sees half a file.
        let partial = destination.deletingLastPathComponent().appending(path: ".\(UUID().uuidString).partial")
        files.createFile(atPath: partial.path(percentEncoded: false), contents: nil)
        defer { try? files.removeItem(at: partial) }

        let handle = try FileHandle(forWritingTo: partial)
        defer { try? handle.close() }
        var offset: Int64 = 0
        while true {
            let chunk = try await read(offset, MosaicWire.maxChunkBytes)
            guard chunk.size <= limit else { throw HostError.tooLarge }
            try handle.write(contentsOf: chunk.data)
            offset += Int64(chunk.data.count)
            if chunk.data.isEmpty || offset >= chunk.size { break }
        }
        _ = try files.replaceItemAt(destination, withItemAt: partial)
        return destination
    }

    /// Drops the copies of the files directly inside a folder, after the host says something in it changed.
    public func forget(directlyIn folder: String) {
        guard let url = url(for: folder),
              let items = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey]) else { return }
        for item in items where (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory != true {
            try? FileManager.default.removeItem(at: item)
        }
    }

    public func forgetAll() {
        try? FileManager.default.removeItem(at: root)
    }
}
