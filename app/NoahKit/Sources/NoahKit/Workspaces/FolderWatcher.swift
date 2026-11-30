#if os(macOS)
import CoreServices
import Foundation

/// Watches a folder and everything under it, and reports which folders had something in them change.
///
/// Watching stops when the watcher is released.
final class FolderWatcher: @unchecked Sendable {

    /// - Parameters:
    ///   - folders: The folders whose contents changed, as paths relative to the watched folder.
    ///   - rescan: True when changes were missed or the watched folder itself moved, so anything may have
    ///     changed.
    typealias Handler = @Sendable (_ folders: Set<String>, _ rescan: Bool) -> Void

    private let stream: FSEventStreamRef
    private let queue = DispatchQueue(label: "noah.folder-watcher")

    /// Returns nil when the folder can't be watched, such as when it doesn't exist.
    init?(url: URL, handler: @escaping Handler) {
        // Events name real paths, so links in the folder's path are resolved before comparing against it.
        guard let real = realpath(url.path(percentEncoded: false), nil) else { return nil }
        let root = String(cString: real)
        free(real)

        // The stream owns the box and releases it when the stream is, so a callback already under way never
        // outlives what it uses.
        let box = Box(root: root, handler: handler)
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passRetained(box).toOpaque(), retain: nil,
            release: { info in
                if let info { Unmanaged<Box>.fromOpaque(info).release() }
            },
            copyDescription: nil
        )
        let flags = kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot
        guard let stream = FSEventStreamCreate(
            nil,
            { _, info, count, paths, flags, _ in
                guard let info else { return }
                let box = Unmanaged<Box>.fromOpaque(info).takeUnretainedValue()
                let paths = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
                box.report(paths, flags: Array(UnsafeBufferPointer(start: flags, count: count)))
            },
            &context, [root] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.25,
            FSEventStreamCreateFlags(flags)
        ) else {
            Unmanaged<Box>.fromOpaque(context.info!).release()
            return nil
        }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
    }

    deinit {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    private final class Box: Sendable {
        let root: String
        let handler: Handler

        init(root: String, handler: @escaping Handler) {
            self.root = root
            self.handler = handler
        }

        func report(_ paths: [String], flags: [FSEventStreamEventFlags]) {
            let rescanFlags = kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged
            let rescan = flags.contains { Int($0) & rescanFlags != 0 }
            var folders = Set<String>()
            for path in paths where path == root || path.hasPrefix(root + "/") {
                let relative = path.dropFirst(root.count)
                folders.insert(relative.split(separator: "/").joined(separator: "/"))
            }
            guard rescan || !folders.isEmpty else { return }
            handler(folders, rescan)
        }
    }
}
#endif
