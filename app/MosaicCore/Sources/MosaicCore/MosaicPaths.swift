import Foundation

/// Where Mosaic keeps what the host owns on a Mac.
public enum MosaicPaths {
    /// `MOSAIC_SUPPORT` names another folder, for trying a host without touching the real one's.
    public static var support: URL {
        if let folder = ProcessInfo.processInfo.environment["MOSAIC_SUPPORT"] {
            return URL(filePath: folder, directoryHint: .isDirectory)
        }
        return URL.applicationSupportDirectory.appending(path: "Mosaic", directoryHint: .isDirectory)
    }

    /// Whether `MOSAIC_SUPPORT` is set, so this is a host being tried beside the real one, or a client of one.
    public static var isTrial: Bool {
        ProcessInfo.processInfo.environment["MOSAIC_SUPPORT"] != nil
    }

    /// The defaults the host keeps its folders in: the app's own, so nothing saved before the host moved out
    /// is lost. A trial host keeps its own.
    public static var defaultsSuite: String {
        isTrial ? "work.hungryfoolish.Mosaic.trial" : "work.hungryfoolish.Mosaic"
    }

    /// The socket clients on this Mac attach through. A Unix socket's path can be 103 bytes at most, which
    /// this stays well under.
    public static var hostSocket: String {
        support.appending(path: "host.sock").path(percentEncoded: false)
    }

    public static var layouts: URL {
        support.appending(path: "layouts", directoryHint: .isDirectory)
    }

    /// The socket agents' helpers connect to.
    public static var agentSocket: String {
        support.appending(path: "agent.sock").path(percentEncoded: false)
    }

    /// Where the conversations with agents are kept.
    public static var chats: URL {
        support.appending(path: "agents", directoryHint: .isDirectory)
    }
}
