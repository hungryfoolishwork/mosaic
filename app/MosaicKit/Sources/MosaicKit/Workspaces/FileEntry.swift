import Foundation
import MosaicProtocol

extension FileEntry {

    public var route: Route {
        kind == .folder ? .folder(path) : .file(path)
    }

    /// What kind of file this is, going by its name.
    public var type: FileType {
        FileType(name: name, isDirectory: kind != .file)
    }
}

/// What a file holds, as far as it can be shown.
public enum FileContents: Hashable, Sendable {
    /// The file's text. When the file is longer than the limit, only the start of it.
    case text(String, isTruncated: Bool)
    /// Not text.
    case unsupported
    case missing

    /// The most of a file that is read, in bytes.
    public static let limit = 1 << 20

    /// How much of the start of a file is looked at to tell whether it is text.
    static let sniffLength = 8192

    /// Whether a file that starts with `bytes` is text. Text has no zero bytes, unless it says up front that
    /// it is UTF-16. Anything else that has one is some other kind of file.
    static func isText(_ bytes: Data) -> Bool {
        hasUTF16Mark(bytes) || !bytes.prefix(sniffLength).contains(0)
    }

    private static func hasUTF16Mark(_ bytes: Data) -> Bool {
        bytes.starts(with: [0xFF, 0xFE]) || bytes.starts(with: [0xFE, 0xFF])
    }

    public static func read(_ url: URL, limit: Int = FileContents.limit) -> FileContents {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory) else {
            return .missing
        }
        guard !isDirectory.boolValue else { return .unsupported }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return .missing }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: limit + 1) else { return .missing }
        return decode(data.prefix(limit), isTruncated: data.count > limit)
    }

    /// Reads the bytes at the start of a file as text.
    ///
    /// - Parameter isTruncated: Whether the file goes on past `bytes`.
    static func decode(_ bytes: Data, isTruncated: Bool) -> FileContents {
        if hasUTF16Mark(bytes) {
            return String(data: bytes, encoding: .utf16).map { .text($0, isTruncated: isTruncated) } ?? .unsupported
        }
        guard isText(bytes) else { return .unsupported }
        // Cutting a file short can split a character, so a truncated file is decoded leniently.
        if !isTruncated, let text = String(data: bytes, encoding: .utf8) {
            return .text(text, isTruncated: false)
        }
        return .text(String(decoding: bytes, as: UTF8.self), isTruncated: isTruncated)
    }
}
