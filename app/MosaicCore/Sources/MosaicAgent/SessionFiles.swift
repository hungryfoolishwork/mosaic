import Foundation
import MosaicCore

/// The files the server of a session without a channel, its doorbell and Claude Code's hooks leave each other.
/// They are three processes: Claude Code starts a hook for each event, and the session's own shell starts the
/// doorbell. So files are how they talk.
public struct SessionFiles: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// Beside the socket the session reaches the host through, in a folder named for the agent's.
    public init(socket: String, folder: String) {
        directory = URL(filePath: socket).deletingLastPathComponent()
            .appending(path: "sessions/\(ChatStore.name(of: folder))", directoryHint: .isDirectory)
    }

    // MARK: The doorbell

    /// There while messages nobody has collected wait in the server: what a doorbell rings for. A file and not
    /// a signal, so a doorbell started after the message came rings all the same.
    var waitingMarker: URL { directory.appending(path: "waiting") }

    var isWaiting: Bool { FileManager.default.fileExists(atPath: waitingMarker.path(percentEncoded: false)) }

    func waitingMark(_ waiting: Bool) {
        if waiting {
            FileManager.default.createFile(atPath: waitingMarker.path(percentEncoded: false), contents: nil)
        } else {
            try? FileManager.default.removeItem(at: waitingMarker)
        }
    }

    /// Held by the server for as long as it is up, so a doorbell can tell a quiet session from one that has gone.
    var servingFile: URL { directory.appending(path: "serving") }
    /// Held by a doorbell for as long as it waits, so the server and the hooks can tell whether the session
    /// is listening.
    var doorbellFile: URL { directory.appending(path: "doorbell") }

    var isServing: Bool { FileHold.isHeld(servingFile) }
    var doorbellArmed: Bool { FileHold.isHeld(doorbellFile) }

    // MARK: Listening

    /// Touched each time the session starts listening: a doorbell that starts, or a look for messages.
    var listeningFile: URL { directory.appending(path: "listening") }
    /// Written each time the `Stop` hook sent Claude back to listening.
    var nudgedFile: URL { directory.appending(path: "nudged") }

    func listeningWrite() {
        try? Data().write(to: listeningFile)
    }

    func nudgedWrite() {
        try? Data().write(to: nudgedFile)
    }

    func nudgedClear() {
        try? FileManager.default.removeItem(at: nudgedFile)
    }

    /// Whether to send Claude back to listening when its turn ends: the first time, and again only if it went
    /// back to listening after the last time. One that ends its turn straight after being sent back is let go,
    /// not sent round in a loop.
    var shouldNudge: Bool {
        guard let nudged = modified(nudgedFile) else { return true }
        guard let listening = modified(listeningFile) else { return false }
        return listening > nudged
    }

    private func modified(_ file: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false)))?[.modificationDate] as? Date
    }
}

/// A file held with `flock` for as long as its holder lives. The kernel lets go when the process ends, however
/// it ends, so nothing is left to clear up after a crash, and whoever asks whether it is held learns whether
/// the holder is still there.
final class FileHold {
    private var descriptor: Int32

    private init(descriptor: Int32) {
        self.descriptor = descriptor
    }

    /// The hold, or nil at once when someone else has it or the folder isn't there.
    static func take(_ file: URL) -> FileHold? {
        let descriptor = open(file.path(percentEncoded: false), O_CREAT | O_RDWR | O_EXLOCK | O_NONBLOCK | O_CLOEXEC, 0o600)
        return descriptor >= 0 ? FileHold(descriptor: descriptor) : nil
    }

    /// Whether anyone holds it, found by taking it for a moment. A file that isn't there is held by nobody, and
    /// isn't made by asking.
    static func isHeld(_ file: URL) -> Bool {
        let descriptor = open(file.path(percentEncoded: false), O_RDWR | O_EXLOCK | O_NONBLOCK | O_CLOEXEC)
        guard descriptor < 0 else {
            close(descriptor)
            return false
        }
        return errno == EWOULDBLOCK
    }

    func release() {
        guard descriptor >= 0 else { return }
        close(descriptor)
        descriptor = -1
    }

    deinit { release() }
}
