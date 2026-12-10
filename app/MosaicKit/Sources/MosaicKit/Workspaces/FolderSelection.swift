import MosaicProtocol
import PaneKit

/// Which row of a folder's list the keyboard has chosen.
///
/// The row is kept by its path, so the selection stays on the same item when the folder changes on disk.
struct FolderSelection: Equatable {
    /// The selected item's path, or nil when nothing is selected.
    private(set) var path: String?

    init(path: String? = nil) {
        self.path = path
    }

    /// What is selected on arriving in `folder`: the item the pane came from, when its history says it came
    /// from inside this folder. Going back leaves that item one step ahead in the history, and opening a
    /// parent, from the breadcrumb say, leaves it one step behind. The step ahead is looked at first. Opening
    /// a folder from the one that holds it selects nothing.
    init(arrivingIn folder: String, history: PaneHistory<Route>) {
        let entries = history.entries
        let neighbors = [history.index + 1, history.index - 1].filter(entries.indices.contains).map { entries[$0] }
        path = neighbors.lazy
            .compactMap(\.workspacePath)
            .compactMap { WorkspacePath.child(of: folder, containing: $0) }
            .first
    }

    /// Moves the selection `offset` rows down the list, or up it when `offset` is negative. With nothing
    /// selected, moving down selects the first row and moving up the last. The selection stops at either end.
    mutating func move(by offset: Int, in entries: [FileEntry]) {
        guard !entries.isEmpty else { return }
        if let current = entries.firstIndex(where: { $0.path == path }) {
            path = entries[min(max(current + offset, 0), entries.count - 1)].path
        } else {
            path = (offset > 0 ? entries.first : entries.last)?.path
        }
    }

    /// Keeps the selection's place when the folder's listing changes from `previous` to `entries`. An item
    /// that is still listed stays selected. When it has gone, the selection falls to the nearest item that is
    /// left, looking below it before above, or to the row where it was when none of the old items is left.
    /// An item that was never listed is not selected.
    mutating func follow(_ entries: [FileEntry], from previous: [FileEntry]) {
        guard let path, !entries.contains(where: { $0.path == path }) else { return }
        guard let old = previous.firstIndex(where: { $0.path == path }), !entries.isEmpty else {
            self.path = nil
            return
        }
        let remaining = Set(entries.map(\.path))
        let below = previous[(old + 1)...].first { remaining.contains($0.path) }
        let above = previous[..<old].last { remaining.contains($0.path) }
        self.path = (below ?? above ?? entries[min(old, entries.count - 1)]).path
    }
}
