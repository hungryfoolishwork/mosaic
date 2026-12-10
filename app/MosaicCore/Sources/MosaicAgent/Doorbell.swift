import Foundation

/// How a session without a channel listens. Nothing can push the owner's messages into such a session, so it
/// leaves `mosaic agent doorbell` running in the background, with its own shell tool, and ends its turn. The
/// doorbell waits until the owner has written, says so in a line and ends. Claude Code tells a session when a
/// background command has ended, which starts a turn, and the session collects the message with
/// `wait_for_message`. Waiting costs no turns.
///
/// The doorbell only rings. It carries none of the owner's words, because Claude Code hands a background
/// command's output over as something that happened, not as something the owner said, and a session is right
/// to be wary of instructions that arrive that way. The message still comes as the result of a tool it called.
///
/// It runs beside the server, as a hook does, and talks to it through `SessionFiles`: the server leaves a
/// marker while it holds messages nobody has collected. The marker is looked at, not waited on, so a doorbell
/// started after a message came rings at once and nothing is missed between one ring and the next start.
public struct Doorbell: Sendable {
    public var files: SessionFiles
    /// The command that starts one, spelled as the session is told to run it and as the launcher allowed it.
    public var command: String

    public init(files: SessionFiles, command: String) {
        self.files = files
        self.command = command
    }

    /// The command that starts a doorbell, for the `mosaic` program at `program`.
    public static func command(for program: String) -> String {
        "\(Shell.word(program)) agent doorbell"
    }

    enum Outcome: Equatable, Sendable {
        /// A message is waiting.
        case ring
        /// Another doorbell is already waiting for this session.
        case armed
        /// No server is up that listens this way, so nothing can arrive.
        case noServer
        /// Whoever was waiting on it gave up.
        case cancelled
    }

    func wait(interval: Duration = .milliseconds(500)) async -> Outcome {
        guard files.isServing else { return .noServer }
        // One at a time: two would ring twice for one message.
        guard let hold = FileHold.take(files.doorbellFile) else { return .armed }
        defer { hold.release() }
        files.listeningWrite()
        while true {
            if files.isWaiting { return .ring }
            // The session ended, or its server was switched off.
            guard files.isServing else { return .noServer }
            do { try await Task.sleep(for: interval) } catch { return .cancelled }
        }
    }

    /// What the session is told, in the one line the doorbell prints.
    static func text(_ outcome: Outcome) -> String {
        switch outcome {
        case .ring:
            "A message from Mosaic is waiting. Call wait_for_message to read it."
        case .armed:
            "A doorbell is already running for this session, so there's nothing more to start. End your turn; it rings when a message comes."
        case .noServer:
            "No Mosaic server in this session listens with a doorbell, so there's nothing to listen for. Don't start the doorbell again; say so to whoever is at this terminal."
        case .cancelled:
            "The doorbell was stopped before a message came."
        }
    }

    /// Waits, and gives back the line to print and the status to end with: nonzero only when listening can't
    /// work, so Claude Code shows it as a failure.
    public func run() async -> (text: String, status: Int32) {
        let outcome = await wait()
        return (Self.text(outcome), outcome == .noServer ? 1 : 0)
    }

    /// Whether a shell command is a doorbell being started, however its path is quoted.
    static func isDoorbell(_ shellCommand: String) -> Bool {
        let bare = shellCommand.trimmingCharacters(in: .whitespacesAndNewlines).filter { $0 != "'" && $0 != "\"" }
        return bare.hasSuffix("mosaic agent doorbell")
    }
}

public enum Shell {
    /// A word as the shell reads it back: as it is when it's plain, in single quotes otherwise.
    public static func word(_ word: String) -> String {
        let plain = word.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || "_./-".unicodeScalars.contains(scalar))
        }
        return plain && !word.isEmpty ? word : "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
