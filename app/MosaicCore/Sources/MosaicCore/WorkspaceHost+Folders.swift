import Foundation
import MosaicProtocol

// Opening, closing and finding the folders. They are saved as the app has always saved them, under the same
// keys, so a host that takes over from an earlier build finds the workspaces that build left open.
extension WorkspaceHost {

    static func restoredFolders(
        from defaults: UserDefaults?, reportingTo changes: AsyncStream<Change>.Continuation
    ) -> (open: [Folder], recent: [Folder]) {
        func records(_ key: String) -> [WorkspaceFolder] {
            defaults?.data(forKey: key).flatMap { try? JSONDecoder().decode([WorkspaceFolder].self, from: $0) } ?? []
        }
        let open = records(openKey).map { record in
            var folder = Folder(record: record)
            locate(&folder, reportingTo: changes)
            return folder
        }
        let recent = records(recentKey).map { Folder(record: $0) }
        // Finding a folder again can update where it is recorded.
        save(open: open, recent: recent, to: defaults)
        return (open, recent)
    }

    private static func save(open: [Folder], recent: [Folder], to defaults: UserDefaults?) {
        guard let defaults else { return }
        defaults.set(try? JSONEncoder().encode(open.map(\.record)), forKey: openKey)
        defaults.set(try? JSONEncoder().encode(recent.map(\.record)), forKey: recentKey)
    }

    /// Finds a folder, opens access to it and starts watching it.
    private static func locate(_ folder: inout Folder, reportingTo changes: AsyncStream<Change>.Continuation) {
        let found = folder.record.open()
        // Found where it already was, the access already open is the one to keep.
        guard found?.url != folder.root else { return }
        folder.access = found
        #if os(macOS)
        let id = folder.id
        folder.watcher = found.flatMap { access in
            FolderWatcher(url: access.url) { folders, rescan in
                changes.yield(Change(workspace: id, folders: folders, rescan: rescan))
            }
        }
        #endif
    }

    /// Saves the folders and tells every client what is open now.
    private func publishFolders() {
        Self.save(open: folders, recent: recent, to: defaults)
        publish { .workspaces(visible(folders, to: $0)) }
        publish { .recents(visible(recent, to: $0)) }
        // Which agents there are to see depends on which folders are open.
        publishAgents()
    }

    // MARK: Opening and closing

    /// Opens the folder at a path on this machine as a workspace. A folder that is already open gives back
    /// the workspace it is.
    @discardableResult
    public func open(_ location: String) throws -> WorkspaceInfo {
        guard location.hasPrefix("/") else { throw HostError.invalidPath }
        return try open(URL(filePath: location, directoryHint: .isDirectory))
    }

    /// Opens a folder as a workspace, from the URL a picker gave. Where reading a picked folder needs the
    /// access that comes with that URL, as on a phone, this is the way to open one: a path doesn't carry it.
    /// Only code in the host's own process can call this.
    @discardableResult
    public func open(_ picked: URL) throws -> WorkspaceInfo {
        let url = picked.standardizedFileURL
        if let open = folders.first(where: { $0.record.url == url }) { return open.info }
        // The workspace keeps the picker's access for as long as it is open.
        let access = FolderAccess(picked)
        guard access.isFolder else { throw HostError.invalidPath }

        // A folder that was closed comes back as the workspace it was.
        var folder = recent.first { $0.record.url == url } ?? Folder(record: WorkspaceFolder(url: picked))
        recent.removeAll { $0.record.url == url }
        folder.picked = access
        Self.locate(&folder, reportingTo: changes)
        folders.append(folder)
        publishFolders()
        return folder.info
    }

    /// Closes a workspace. Nothing on disk changes, and its layout goes with it.
    public func close(_ workspace: String) throws {
        guard let index = folders.firstIndex(where: { $0.id == workspace }) else { throw HostError.noSuchWorkspace }
        // Dropping the record's access and watcher is what stops the reading and the watching.
        let record = folders.remove(at: index).record
        recent.removeAll { $0.record.url == record.url }
        recent.insert(Folder(record: record), at: 0)
        recent = Array(recent.prefix(Self.recentsLimit))
        layouts[workspace] = nil
        layoutStore?.remove(workspace)
        publishFolders()
    }

    /// Opens a recently closed workspace again, with the ID it had.
    @discardableResult
    public func reopen(_ workspace: String) throws -> WorkspaceInfo {
        guard let index = recent.firstIndex(where: { $0.id == workspace }) else { throw HostError.noSuchWorkspace }
        var folder = recent.remove(at: index)
        Self.locate(&folder, reportingTo: changes)
        // Its folder was opened again some other way in the meantime.
        if let open = folders.first(where: { $0.record.url == folder.record.url }) {
            publishFolders()
            return open.info
        }
        folders.append(folder)
        publishFolders()
        return folder.info
    }

    // MARK: Changes

    /// Tells every client that something in a workspace's folder changed. A folder's watcher calls this.
    /// `rescan` means anything may have changed, where the folder is included, so it is found again first.
    public func noteChanges(in changed: Set<String>, rescan: Bool, workspace: String) {
        guard let index = folders.firstIndex(where: { $0.id == workspace }) else { return }
        if rescan {
            let before = folders[index].info
            Self.locate(&folders[index], reportingTo: changes)
            if folders[index].info != before { publishFolders() }
        }
        publish { _ in .changed(workspace: workspace, folders: changed.sorted(), rescan: rescan) }
    }

    private static let openKey = "workspaces.open"
    private static let recentKey = "workspaces.recent"
    private static let recentsLimit = 8
}
