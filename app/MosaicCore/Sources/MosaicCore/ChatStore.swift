import CryptoKit
import Foundation
import MosaicProtocol

/// Conversations with agents, on the host's disk: a folder for each agent, a line of JSON for each message.
public struct ChatStore: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// A folder's path, spelled the one way every part of Mosaic spells it.
    public static func key(for folder: URL) -> String {
        let path = folder.resolvingSymlinksInPath().path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    /// The folders that have a conversation.
    public func folders() -> [String] {
        let items = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return items.compactMap { try? String(contentsOf: $0.appending(path: "folder"), encoding: .utf8) }
    }

    /// A folder's conversation, oldest first. A message that was written more than once is as it was last written.
    public func messages(for folder: String) -> [ChatMessage] {
        guard let data = try? Data(contentsOf: home(of: folder).appending(path: "chat.jsonl")) else { return [] }
        var messages: [ChatMessage] = []
        var places: [String: Int] = [:]
        for line in data.split(separator: UInt8(ascii: "\n")) {
            guard let message = try? JSONDecoder().decode(ChatMessage.self, from: line) else { continue }
            if let place = places[message.id] {
                messages[place] = message
            } else {
                places[message.id] = messages.count
                messages.append(message)
            }
        }
        return messages
    }

    /// Adds a message to the end of a folder's conversation, or a newer version of one already in it.
    public func append(_ message: ChatMessage, for folder: String) {
        let home = home(of: folder)
        let log = home.appending(path: "chat.jsonl")
        let files = FileManager.default
        if !files.fileExists(atPath: log.path(percentEncoded: false)) {
            try? files.createDirectory(at: home, withIntermediateDirectories: true)
            try? Data(folder.utf8).write(to: home.appending(path: "folder"))
            files.createFile(atPath: log.path(percentEncoded: false), contents: nil)
        }
        guard var line = try? JSONEncoder().encode(message), let handle = try? FileHandle(forWritingTo: log) else { return }
        defer { try? handle.close() }
        line.append(UInt8(ascii: "\n"))
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: line)
    }

    /// Deletes a folder's conversation, and with it the record that the folder has one.
    public func remove(_ folder: String) {
        try? FileManager.default.removeItem(at: home(of: folder))
    }

    /// A name for what is kept for a folder: a hash, since a path can't be a file name.
    public static func name(of folder: String) -> String {
        SHA256.hash(data: Data(folder.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// Where a folder's conversation is kept.
    private func home(of folder: String) -> URL {
        directory.appending(path: Self.name(of: folder))
    }
}
