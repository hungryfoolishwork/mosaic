import Foundation
import MosaicCore
import MosaicProtocol
import Observation
import PaneKit

/// Every file and folder under a workspace's folder, at any depth, for finding one by name.
///
/// The folder is walked once, off the main thread, the first time something asks for the index (`load(from:)`).
/// After that it is brought up to date from the changes `WorkspaceFiles` hears about: only the folders that
/// changed are read again. A search runs over what was last read and never touches the disk.
///
/// What is in the index is what the folder's own list shows (`FileEntry.list`), one folder after another:
///
/// - What that list hides is not here, which keeps out `.git`, `.build` and every other dot folder.
/// - A package it shows as one file, such as a `.stream` folder or an app, is one entry that isn't looked
///   inside.
/// - A link to a folder is an entry, and isn't followed: it may lead back up or out of the workspace, and
///   nothing reports the changes behind it.
/// - A folder of what a tool fetched or built (`skippedFolders`) is an entry, and isn't looked inside.
///
/// The walk goes down a level at a time, so when a folder holds more than `limit` entries the ones nearest
/// the top are the ones kept, and `isTruncated` says the rest were left out.
///
/// Only a folder on this device has an index. A host lists one folder for each request, so walking a folder on
/// another device would be a request for every folder in it.
@MainActor
@Observable
public final class WorkspaceIndex {
    /// The most entries an index keeps.
    public nonisolated static let limit = 100_000

    /// The names of folders that are listed but not looked inside: what a package manager fetched or a build
    /// left behind, which is many times the size of what the person wrote and never what they are looking for.
    /// The folders whose names start with a dot, `.git` and `.build` among them, are hidden already.
    public nonisolated static let skippedFolders: Set<String> = [
        "node_modules", "bower_components", "DerivedData", "Pods", "Carthage", "__pycache__",
    ]

    /// What a search runs over: everything that was read, as of the last walk or change.
    public private(set) var listing = Listing()
    /// Whether the folder has been walked. Until it has, a search finds nothing.
    public private(set) var isLoaded = false

    /// Whether the folder holds more than the index keeps, so a search doesn't reach all of it.
    public var isTruncated: Bool { listing.isTruncated }
    /// How many files and folders the index has.
    public var count: Int { listing.entries.count }

    /// The most entries this index keeps.
    public nonisolated let limit: Int

    @ObservationIgnored private var root: URL?
    /// What was read, folder by folder. Nil before the first walk, and while a task has it to change.
    @ObservationIgnored private var tree: Tree?
    /// What has changed since the task that is running was started.
    @ObservationIgnored private var pending = Changes()
    @ObservationIgnored private var task: Task<Void, Never>?
    /// The last search and what it found, which is what the next one is given when nothing has changed.
    @ObservationIgnored private var last: (text: String, limit: Int, folder: String?, generation: Int, found: [FileEntry])?

    /// - Parameter limit: The most entries to keep.
    public init(limit: Int = WorkspaceIndex.limit) {
        self.limit = limit
    }

    // MARK: Reading

    /// Starts walking the folder, the first time it is called. It returns at once: `isLoaded` says when the
    /// walk is done, and a view that reads it or searches is drawn again then.
    public func load(from root: URL?) {
        guard self.root == nil, let root else { return }
        self.root = root
        pending.rescan = true
        work()
    }

    /// Takes changes the host reported: the folders that had something directly inside them change, or
    /// `rescan` when anything may have. Nothing is read until the index has been asked for.
    ///
    /// - Parameter root: Where the folder is now. A rescan may mean it has moved.
    func noteChanges(in folders: Set<String>, rescan: Bool, root: URL?) {
        guard self.root != nil else { return }
        if rescan {
            guard let root else { return }
            self.root = root
            pending = Changes(rescan: true)
            // A walk that is under way is of the folder as it was.
            task?.cancel()
        } else if !pending.rescan {
            // Most of what changes is in folders that aren't in the index, as a build's are.
            if let tree {
                pending.folders.formUnion(folders.filter { tree.folders[$0] != nil })
            } else {
                pending.folders.formUnion(folders)
            }
        }
        work()
    }

    /// Returns once everything the index has been told about has been read. For tests.
    func settle() async {
        while let task {
            await task.value
        }
    }

    /// Starts on what is pending, unless a task is already at work. One task runs at a time, and each starts
    /// from what the one before it left.
    private func work() {
        guard task == nil, !pending.isEmpty, let root else { return }
        let changes = pending
        pending = Changes()
        let tree = changes.rescan ? nil : tree
        self.tree = nil
        let limit = limit
        let generation = listing.generation + 1
        task = Task(priority: .userInitiated) { [weak self] in
            let outcome = await WorkspaceIndex.apply(changes, to: tree, root: root, limit: limit, generation: generation)
            guard let self else { return }
            self.task = nil
            // A walk that was called off left nothing, and the rescan that called it off is pending.
            if let outcome {
                self.tree = outcome.tree
                if let listing = outcome.listing { self.listing = listing }
                if !self.isLoaded { self.isLoaded = true }
            }
            self.work()
        }
    }

    /// Walks the folder, or reads again the folders that changed. Nil when the task was cancelled.
    ///
    /// - Returns: What is now known, and the listing made from it when anything is different.
    @concurrent
    private static func apply(
        _ changes: Changes, to tree: Tree?, root: URL, limit: Int, generation: Int
    ) async -> (tree: Tree, listing: Listing?)? {
        var updated = tree ?? Tree()
        var isChanged = false
        if changes.rescan || tree == nil {
            updated = Tree()
            guard updated.walk([WorkspacePath.root], root: root, limit: limit) else { return nil }
            isChanged = true
        } else {
            // A folder before the folders inside it, so one that has just appeared is walked once.
            for folder in changes.folders.sorted() {
                guard !Task.isCancelled else { return nil }
                if updated.read(folder, root: root, limit: limit) { isChanged = true }
            }
        }
        return (updated, isChanged ? Listing(updated, generation: generation) : nil)
    }

    private struct Changes: Sendable {
        var folders: Set<String> = []
        var rescan = false

        var isEmpty: Bool { folders.isEmpty && !rescan }
    }

    // MARK: Searching

    /// The entries that best match what was typed, best first, and no more than `limit` of them. An entry
    /// matches by its name or by its path, as a command does by its title or a keyword (`PaneCommandQuery`), so
    /// a name that matches comes before a path that matches as well, and part of a folder's name finds what is
    /// in the folder. Nothing is found for an empty text.
    ///
    /// Asking again for the same text hands back what was found the first time, until the index changes.
    ///
    /// - Parameter folder: A folder to look below, in place of the whole workspace: only what is in the
    ///   folders inside it is found, each by its path from that folder on (`Listing.best`).
    public func search(_ text: String, limit: Int = 50, below folder: String? = nil) -> [FileEntry] {
        let listing = listing
        if let last, last.text == text, last.limit == limit, last.folder == folder, last.generation == listing.generation {
            return last.found
        }
        let found = listing.best(limit, matching: PaneCommandQuery(text), below: folder)
        last = (text, limit, folder, listing.generation, found)
        return found
    }
}

extension WorkspaceIndex {

    /// What was read of a folder and the folders inside it: for each folder that was read, what its list
    /// shows.
    struct Tree: Sendable {
        /// What is directly inside each folder that was read, by the folder's path.
        private(set) var folders: [String: [FileEntry]] = [:]
        /// How many entries there are in all.
        private(set) var count = 0
        /// Whether something was left out to stay within the limit.
        private(set) var isTruncated = false

        /// Reads the folders in `queue` and every folder inside them that is to be looked inside, a level at
        /// a time, until there is nothing more to read or the limit is reached.
        ///
        /// - Returns: False when the task was cancelled before the walk was done.
        @discardableResult
        mutating func walk(_ queue: [String], root: URL, limit: Int) -> Bool {
            var queue = queue
            var next = 0
            while next < queue.count {
                guard !Task.isCancelled else { return false }
                let folder = queue[next]
                next += 1
                guard count < limit else {
                    isTruncated = true
                    break
                }
                // A folder that can't be read has nothing to find in it.
                guard var entries = try? FileEntry.list(in: folder, root: root) else { continue }
                if count + entries.count > limit {
                    entries.removeLast(count + entries.count - limit)
                    isTruncated = true
                }
                folders[folder] = entries
                count += entries.count
                queue += entries.filter { Self.isLookedInside($0, root: root) }.map(\.path)
            }
            return true
        }

        /// Reads one folder again after something directly inside it changed, walks the folders that are new
        /// to it, and forgets the ones that are gone. A folder that was never read is left alone: it is
        /// hidden, or inside something that isn't looked inside.
        ///
        /// - Returns: Whether anything is different.
        mutating func read(_ folder: String, root: URL, limit: Int) -> Bool {
            guard let old = folders[folder] else { return false }
            guard var entries = try? FileEntry.list(in: folder, root: root) else {
                // The folder is gone, or closed. The folder holding it says so too, when it is read.
                forget(folder)
                return true
            }
            // What was left out of a folder that was cut short is still left out.
            let room = limit - (count - old.count)
            if entries.count > room {
                entries.removeLast(entries.count - max(room, 0))
                isTruncated = true
            }
            guard entries != old else { return false }

            let kept = Set(entries)
            for entry in old where !kept.contains(entry) {
                forget(entry.path)
            }
            let known = Set(old)
            folders[folder] = entries
            count += entries.count - old.count
            walk(entries.filter { !known.contains($0) && Self.isLookedInside($0, root: root) }.map(\.path), root: root, limit: limit)
            return true
        }

        /// Forgets what was read of a folder and of every folder inside it.
        private mutating func forget(_ folder: String) {
            guard let entries = folders.removeValue(forKey: folder) else { return }
            count -= entries.count
            for entry in entries where entry.kind == .folder {
                forget(entry.path)
            }
        }

        /// Whether the walk goes into an entry: a folder that isn't a link and isn't one of the skipped ones.
        private static func isLookedInside(_ entry: FileEntry, root: URL) -> Bool {
            guard entry.kind == .folder, !WorkspaceIndex.skippedFolders.contains(entry.name) else { return false }
            guard let url = WorkspacePath.url(for: entry.path, in: root) else { return false }
            return (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink != true
        }

        /// Every entry, the ones nearest the top first, and within a folder in the order its list has them.
        var entries: [FileEntry] {
            var entries: [FileEntry] = []
            entries.reserveCapacity(count)
            var queue = [WorkspacePath.root]
            var next = 0
            while next < queue.count {
                let listed = folders[queue[next]] ?? []
                next += 1
                entries += listed
                for entry in listed where entry.kind == .folder && folders[entry.path] != nil {
                    queue.append(entry.path)
                }
            }
            return entries
        }
    }

    /// Everything in an index, laid out to be searched at every key: the entries, and beside them every path
    /// in the form it is matched in, end to end in one run of bytes.
    public struct Listing: Sendable {
        /// The entries, the ones nearest the top of the workspace first.
        public private(set) var entries: [FileEntry] = []
        /// Whether the folder holds more than this.
        public private(set) var isTruncated = false
        /// A number that is different for each listing an index has had.
        fileprivate var generation = 0

        /// Every entry's path, folded for matching (`PaneCommandQuery.folded`), one after another.
        private var text: [UInt8] = []
        /// Where each entry's path starts in `text`, and after the last of them, where `text` ends.
        private var starts: [Int32] = [0]
        /// Where each entry's name starts in `text`. The name is the end of the path.
        private var names: [Int32] = []
        /// Whether each entry's path is all ASCII, so that its characters are its bytes and need no counting.
        private var isASCII: [Bool] = []

        public init() {}

        /// A listing of entries that were found some other way than by walking a folder.
        public init(_ entries: [FileEntry], isTruncated: Bool = false) {
            self.entries = entries
            self.isTruncated = isTruncated
            text.reserveCapacity(entries.count * 48)
            starts.reserveCapacity(entries.count + 1)
            names.reserveCapacity(entries.count)
            isASCII.reserveCapacity(entries.count)
            let slash = UInt8(ascii: "/")
            for entry in entries {
                let start = text.count
                text.append(contentsOf: PaneCommandQuery.folded(entry.path).utf8)
                names.append(Int32((text[start...].lastIndex(of: slash).map { $0 + 1 }) ?? start))
                isASCII.append(text[start...].allSatisfy { $0 < 0x80 })
                starts.append(Int32(text.count))
            }
        }

        fileprivate init(_ tree: Tree, generation: Int) {
            self.init(tree.entries, isTruncated: tree.isTruncated)
            self.generation = generation
        }

        /// The `limit` entries that best match a query, best first. An entry's name is matched as a command's
        /// title is and its path as a keyword, and the better of the two is its match (`PaneCommandQuery.Match`).
        /// Of two that match equally, a file comes before a folder, and then the one nearer the top of the
        /// workspace. An empty query matches nothing.
        ///
        /// - Parameter folder: A folder to look below. Only what is in the folders inside it is matched, at
        ///   any depth, and not what is directly in it, which its own list has. A path is matched from that
        ///   folder on, so the names of the folders leading to it earn nothing. Nil for the whole workspace.
        public func best(_ limit: Int, matching query: PaneCommandQuery, below folder: String? = nil) -> [FileEntry] {
            guard !query.isEmpty, limit > 0 else { return [] }
            // What the path of everything in the folder starts with, in the form `text` has it.
            let prefix: [UInt8] = folder.map { $0.isEmpty ? [] : Array(PaneCommandQuery.folded($0).utf8) + [UInt8(ascii: "/")] } ?? []
            let isBelow = folder != nil
            // The best so far, best first, with where each is in `entries`.
            var best: [(match: PaneCommandQuery.Match, isFile: Bool, index: Int)] = []
            best.reserveCapacity(limit + 1)
            text.withUnsafeBufferPointer { text in
                starts.withUnsafeBufferPointer { starts in
                    names.withUnsafeBufferPointer { names in
                        isASCII.withUnsafeBufferPointer { isASCII in
                            guard let bytes = text.baseAddress else { return }
                            var index = 0
                            while index < names.count {
                                var start = Int(starts[index])
                                let name = Int(names[index])
                                let end = Int(starts[index + 1])
                                let known = isASCII[index]
                                let entry = index
                                index += 1
                                if isBelow {
                                    // A name that starts right after the folder's path is directly in it.
                                    guard name > start + prefix.count, memcmp(bytes + start, prefix, prefix.count) == 0 else { continue }
                                    start += prefix.count
                                }
                                // The name is part of the path, so what the path doesn't match the name doesn't.
                                guard let pathScore = query.score(
                                    inFolded: UnsafeBufferPointer(start: bytes + start, count: end - start),
                                    characters: known ? end - start : nil
                                ) else { continue }
                                let nameScore = query.score(
                                    inFolded: UnsafeBufferPointer(start: bytes + name, count: end - name),
                                    characters: known ? end - name : nil
                                )
                                guard let match = PaneCommandQuery.Match(title: nameScore, keywords: pathScore) else { continue }

                                // Entries come in order, so one that only equals another already kept goes after it.
                                if best.count == limit, let last = best.last, match <= last.match {
                                    guard match == last.match, !last.isFile, entries[entry].kind != .folder else { continue }
                                }
                                let isFile = entries[entry].kind != .folder
                                var place = best.count
                                while place > 0, Self.isBetter(match, isFile, than: best[place - 1]) { place -= 1 }
                                best.insert((match, isFile, entry), at: place)
                                if best.count > limit { best.removeLast() }
                            }
                        }
                    }
                }
            }
            return best.map { entries[$0.index] }
        }

        private static func isBetter(
            _ match: PaneCommandQuery.Match, _ isFile: Bool, than other: (match: PaneCommandQuery.Match, isFile: Bool, index: Int)
        ) -> Bool {
            match != other.match ? match > other.match : isFile && !other.isFile
        }
    }
}
